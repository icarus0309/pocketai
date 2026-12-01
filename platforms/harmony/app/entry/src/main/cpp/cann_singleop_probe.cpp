// Public CANN Kit ABI, checked against Huawei's reference and worked example:
// https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit-hiai-single-op-8h/
// https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit-sopdesc-convparam/
// https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit-sopexec-convparam/
// https://developer.huawei.com/consumer/en/doc/HarmonyOS-Guides/cannkit-single-operator-application/
// The public OpenHarmony SDK does not ship hiai_single_op.h. These declarations
// contain only the documented opaque handles, public enum values and signatures.
// In particular, both convolution parameter structs are passed BY VALUE.
#include "cann_singleop_probe.h"

#include <dlfcn.h>
#include <hilog/log.h>
#include <math.h>
#include <neural_network_runtime/neural_network_core.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

namespace {
struct HiAI_SingleOpTensorDesc;
struct HiAI_SingleOpBuffer;
struct HiAI_SingleOpTensor;
struct HiAI_SingleOpOptions;
struct HiAI_SingleOpDescriptor;
struct HiAI_SingleOpExecutor;

enum HiAI_SingleOpDataType { HIAI_SINGLEOP_DT_FLOAT = 0 };
enum HiAI_SingleOpFormat { HIAI_SINGLEOP_FORMAT_NCHW = 0 };
enum HiAI_SingleOpConvMode { HIAI_SINGLEOP_CONV_MODE_DEPTHWISE = 2 };
enum HiAI_SingleOpPadMode { HIAI_SINGLEOP_PAD_MODE_VALID = 4 };

struct HiAISingleOpDescriptor_ConvolutionParam {
    HiAI_SingleOpConvMode convMode;
    int64_t strides[2];
    int64_t dilations[2];
    int64_t pads[4];
    int64_t groups;
    HiAI_SingleOpPadMode padMode;
};
struct HiAI_SingleOpExecutorConvolutionParam {
    HiAI_SingleOpOptions *options;
    HiAI_SingleOpDescriptor *opDesc;
    HiAI_SingleOpTensorDesc *input;
    HiAI_SingleOpTensorDesc *output;
    HiAI_SingleOpTensor *filter;
    HiAI_SingleOpTensor *bias;
};
static_assert(sizeof(HiAI_SingleOpConvMode) == 4, "Public C enum ABI");
static_assert(offsetof(HiAISingleOpDescriptor_ConvolutionParam, strides) == 8,
              "ARM64 convolution struct alignment");
static_assert(sizeof(HiAISingleOpDescriptor_ConvolutionParam) == 88,
              "ARM64 convolution struct size");
static_assert(sizeof(HiAI_SingleOpExecutorConvolutionParam) == 48,
              "ARM64 executor struct size");

struct Log {
    char *text;
    size_t capacity;
    size_t used = 0;

    void Write(const char *format, ...) {
        char line[1024];
        va_list args;
        va_start(args, format);
        const int count = vsnprintf(line, sizeof(line), format, args);
        va_end(args);
        if (count < 0) return;
        line[sizeof(line) - 1] = '\0';
        // Emit immediately, including BEFORE each vendor call: an in-process
        // backend fault must still leave the last entered stage in hilog.
        OH_LOG_Print(LOG_APP, LOG_INFO, 0xD003, "PocketAiSingleOp", "%{public}s", line);
        if (!text || capacity == 0 || used >= capacity - 1) return;
        const size_t length = strlen(line);
        const size_t available = capacity - 1 - used;
        const size_t copied = length < available ? length : available;
        memcpy(text + used, line, copied);
        used += copied;
        if (used < capacity - 1) text[used++] = '\n';
        text[used] = '\0';
    }
};

struct Api {
    void *library = nullptr;
    HiAI_SingleOpTensorDesc *(*TensorDescCreate)(const int64_t *, size_t,
        HiAI_SingleOpDataType, HiAI_SingleOpFormat, bool) = nullptr;
    void (*TensorDescDestroy)(HiAI_SingleOpTensorDesc **) = nullptr;
    HiAI_SingleOpBuffer *(*BufferCreate)(size_t) = nullptr;
    size_t (*BufferGetSize)(const HiAI_SingleOpBuffer *) = nullptr;
    void *(*BufferGetData)(const HiAI_SingleOpBuffer *) = nullptr;
    OH_NN_ReturnCode (*BufferDestroy)(HiAI_SingleOpBuffer **) = nullptr;
    HiAI_SingleOpTensor *(*TensorCreate)(const HiAI_SingleOpTensorDesc *) = nullptr;
    HiAI_SingleOpTensor *(*TensorCreateConst)(const HiAI_SingleOpTensorDesc *, void *, size_t) = nullptr;
    HiAI_SingleOpBuffer *(*TensorGetBuffer)(const HiAI_SingleOpTensor *) = nullptr;
    OH_NN_ReturnCode (*TensorDestroy)(HiAI_SingleOpTensor **) = nullptr;
    HiAI_SingleOpOptions *(*OptionsCreate)(void) = nullptr;
    void (*OptionsDestroy)(HiAI_SingleOpOptions **) = nullptr;
    HiAI_SingleOpDescriptor *(*DescriptorCreate)(HiAISingleOpDescriptor_ConvolutionParam) = nullptr;
    void (*DescriptorDestroy)(HiAI_SingleOpDescriptor **) = nullptr;
    HiAI_SingleOpExecutor *(*ExecutorCreate)(HiAI_SingleOpExecutorConvolutionParam) = nullptr;
    size_t (*WorkspaceSize)(const HiAI_SingleOpExecutor *) = nullptr;
    OH_NN_ReturnCode (*Init)(HiAI_SingleOpExecutor *, void *, size_t) = nullptr;
    OH_NN_ReturnCode (*Execute)(HiAI_SingleOpExecutor *, HiAI_SingleOpTensor *[], int32_t,
        HiAI_SingleOpTensor *[], int32_t) = nullptr;
    OH_NN_ReturnCode (*ExecutorDestroy)(HiAI_SingleOpExecutor **) = nullptr;

    template<class T> bool Resolve(T &target, const char *name, Log &log) {
        dlerror();
        target = reinterpret_cast<T>(dlsym(library, name));
        const char *error = dlerror();
        if (!target || error) {
            log.Write("singleop_missing_symbol=%s error=%s", name, error ? error : "NULL");
            return false;
        }
        return true;
    }

    bool Load(Log &log) {
        log.Write("singleop_stage=dlopen library=libhiai_foundation.so");
        library = dlopen("libhiai_foundation.so", RTLD_NOW | RTLD_LOCAL);
        if (!library) {
            const char *error = dlerror();
            log.Write("singleop_dlopen_failed=%s", error ? error : "unknown");
            return false;
        }
#define LOAD(member, name) if (!Resolve(member, "HMS_HiAI" name, log)) return false
        LOAD(TensorDescCreate, "SingleOpTensorDesc_Create");
        LOAD(TensorDescDestroy, "SingleOpTensorDesc_Destroy");
        LOAD(BufferCreate, "SingleOpBuffer_Create");
        LOAD(BufferGetSize, "SingleOpBuffer_GetSize");
        LOAD(BufferGetData, "SingleOpBuffer_GetData");
        LOAD(BufferDestroy, "SingleOpBuffer_Destroy");
        LOAD(TensorCreate, "SingleOpTensor_CreateFromTensorDesc");
        LOAD(TensorCreateConst, "SingleOpTensor_CreateFromConst");
        LOAD(TensorGetBuffer, "SingleOpTensor_GetBuffer");
        LOAD(TensorDestroy, "SingleOpTensor_Destroy");
        LOAD(OptionsCreate, "SingleOpOptions_Create");
        LOAD(OptionsDestroy, "SingleOpOptions_Destroy");
        LOAD(DescriptorCreate, "SingleOpDescriptor_CreateConvolution");
        LOAD(DescriptorDestroy, "SingleOpDescriptor_Destroy");
        LOAD(ExecutorCreate, "SingleOpExecutor_CreateConvolution");
        LOAD(WorkspaceSize, "SingleOpExecutor_GetWorkspaceSize");
        LOAD(Init, "SingleOpExecutor_Init");
        LOAD(Execute, "SingleOpExecutor_Execute");
        LOAD(ExecutorDestroy, "SingleOpExecutor_Destroy");
#undef LOAD
        log.Write("singleop_public_symbols=19_resolved");
        return true;
    }

    ~Api() { if (library) dlclose(library); }
};

struct Resources {
    Api &api;
    Log &log;
    HiAI_SingleOpTensorDesc *inputDesc = nullptr;
    HiAI_SingleOpTensorDesc *outputDesc = nullptr;
    HiAI_SingleOpTensorDesc *filterDesc = nullptr;
    HiAI_SingleOpTensorDesc *biasDesc = nullptr;
    HiAI_SingleOpTensor *input = nullptr;
    HiAI_SingleOpTensor *output = nullptr;
    HiAI_SingleOpTensor *filter = nullptr;
    HiAI_SingleOpTensor *bias = nullptr;
    HiAI_SingleOpOptions *options = nullptr;
    HiAI_SingleOpDescriptor *descriptor = nullptr;
    HiAI_SingleOpExecutor *executor = nullptr;
    HiAI_SingleOpBuffer *workspace = nullptr;

    ~Resources() {
        // Keep workspace and constant backing arrays alive through executor
        // destruction. Execute is synchronous; there is no outstanding job.
        if (executor) {
            log.Write("singleop_stage=cleanup_executor");
            log.Write("singleop_cleanup_executor_rc=%d", api.ExecutorDestroy(&executor));
        }
        HiAI_SingleOpTensor **tensors[] = {&output, &input, &bias, &filter};
        for (size_t i = 0; i < 4; ++i) {
            if (*tensors[i]) {
                log.Write("singleop_stage=cleanup_tensor index=%zu", i);
                log.Write("singleop_cleanup_tensor_index=%zu rc=%d", i, api.TensorDestroy(tensors[i]));
            }
        }
        if (workspace) {
            log.Write("singleop_stage=cleanup_workspace");
            log.Write("singleop_cleanup_workspace_rc=%d", api.BufferDestroy(&workspace));
        }
        if (descriptor) {
            log.Write("singleop_stage=cleanup_descriptor");
            api.DescriptorDestroy(&descriptor);
        }
        if (options) {
            log.Write("singleop_stage=cleanup_options");
            api.OptionsDestroy(&options);
        }
        HiAI_SingleOpTensorDesc **descs[] = {&biasDesc, &filterDesc, &outputDesc, &inputDesc};
        for (size_t i = 0; i < 4; ++i) {
            if (*descs[i]) {
                log.Write("singleop_stage=cleanup_desc index=%zu", i);
                api.TensorDescDestroy(descs[i]);
            }
        }
        log.Write("singleop_stage=cleanup_complete");
    }
};
} // namespace

int RunCannSingleOpProbe(char *text, size_t capacity) {
    if (text && capacity) text[0] = '\0';
    Log log{text, capacity};
    log.Write("singleop_probe=public_CANN_Kit_depthwise_convolution");
    log.Write("singleop_hardware_trace=not_collected;_numeric_success_is_not_independent_hardware_proof");
    Api api;
    if (!api.Load(log)) return 40;

    // Sixteen independent channels, each with [1,2,3,4], kernel [2] and bias [1].
    // References are fixed literals, not output from a CPU convolution fallback.
    const int64_t shape[] = {1, 16, 2, 2};
    const int64_t filterShape[] = {16, 1, 1, 1};
    const int64_t biasShape[] = {16};
    float filterData[16];
    float biasData[16];
    for (size_t i = 0; i < 16; ++i) { filterData[i] = 2.0f; biasData[i] = 1.0f; }
    Resources r{api, log};

    log.Write("singleop_stage=create_options");
    r.options = api.OptionsCreate();
    if (!r.options) { log.Write("singleop_error=options_null"); return 41; }
    const HiAISingleOpDescriptor_ConvolutionParam conv = {
        HIAI_SINGLEOP_CONV_MODE_DEPTHWISE, {1, 1}, {1, 1}, {0, 0, 0, 0}, 1,
        HIAI_SINGLEOP_PAD_MODE_VALID
    };
    log.Write("singleop_stage=create_descriptor mode=depthwise stride=1 dilation=1 pad=valid");
    r.descriptor = api.DescriptorCreate(conv);
    if (!r.descriptor) { log.Write("singleop_error=descriptor_null"); return 42; }

    log.Write("singleop_stage=create_input_desc shape=1x16x2x2 dtype=fp32 format=NCHW");
    r.inputDesc = api.TensorDescCreate(shape, 4, HIAI_SINGLEOP_DT_FLOAT, HIAI_SINGLEOP_FORMAT_NCHW, false);
    if (!r.inputDesc) { log.Write("singleop_error=input_desc_null"); return 43; }
    log.Write("singleop_stage=create_output_desc");
    r.outputDesc = api.TensorDescCreate(shape, 4, HIAI_SINGLEOP_DT_FLOAT, HIAI_SINGLEOP_FORMAT_NCHW, false);
    if (!r.outputDesc) { log.Write("singleop_error=output_desc_null"); return 43; }
    log.Write("singleop_stage=create_filter_desc shape=16x1x1x1");
    r.filterDesc = api.TensorDescCreate(filterShape, 4, HIAI_SINGLEOP_DT_FLOAT, HIAI_SINGLEOP_FORMAT_NCHW, false);
    if (!r.filterDesc) { log.Write("singleop_error=filter_desc_null"); return 43; }
    log.Write("singleop_stage=create_bias_desc shape=16");
    r.biasDesc = api.TensorDescCreate(biasShape, 1, HIAI_SINGLEOP_DT_FLOAT, HIAI_SINGLEOP_FORMAT_NCHW, false);
    if (!r.biasDesc) { log.Write("singleop_error=bias_desc_null"); return 43; }
    log.Write("singleop_stage=create_filter_tensor");
    r.filter = api.TensorCreateConst(r.filterDesc, filterData, sizeof(filterData));
    if (!r.filter) { log.Write("singleop_error=filter_tensor_null"); return 44; }
    log.Write("singleop_stage=create_bias_tensor");
    r.bias = api.TensorCreateConst(r.biasDesc, biasData, sizeof(biasData));
    if (!r.bias) { log.Write("singleop_error=bias_tensor_null"); return 44; }

    const HiAI_SingleOpExecutorConvolutionParam param = {
        r.options, r.descriptor, r.inputDesc, r.outputDesc, r.filter, r.bias
    };
    log.Write("singleop_stage=create_executor");
    r.executor = api.ExecutorCreate(param);
    if (!r.executor) { log.Write("singleop_error=executor_null;_shape_or_backend_may_be_unsupported"); return 45; }
    log.Write("singleop_stage=create_input_tensor_ION");
    r.input = api.TensorCreate(r.inputDesc);
    if (!r.input) { log.Write("singleop_error=input_tensor_null"); return 46; }
    log.Write("singleop_stage=create_output_tensor_ION");
    r.output = api.TensorCreate(r.outputDesc);
    if (!r.output) { log.Write("singleop_error=output_tensor_null"); return 46; }

    log.Write("singleop_stage=get_input_buffer");
    HiAI_SingleOpBuffer *inputBuffer = api.TensorGetBuffer(r.input);
    log.Write("singleop_stage=get_output_buffer");
    HiAI_SingleOpBuffer *outputBuffer = api.TensorGetBuffer(r.output);
    if (!inputBuffer || !outputBuffer) { log.Write("singleop_error=tensor_buffer_null"); return 47; }
    log.Write("singleop_stage=get_buffer_sizes");
    const size_t inputBytes = api.BufferGetSize(inputBuffer);
    const size_t outputBytes = api.BufferGetSize(outputBuffer);
    constexpr size_t requiredBytes = 64 * sizeof(float);
    if (inputBytes < requiredBytes || outputBytes < requiredBytes) {
        log.Write("singleop_error=buffer_too_small input_bytes=%zu output_bytes=%zu", inputBytes, outputBytes);
        return 47;
    }
    log.Write("singleop_stage=get_input_data");
    float *inputData = static_cast<float *>(api.BufferGetData(inputBuffer));
    log.Write("singleop_stage=get_output_data");
    float *outputData = static_cast<float *>(api.BufferGetData(outputBuffer));
    if (!inputData || !outputData) { log.Write("singleop_error=tensor_data_null"); return 47; }
    const float inputPattern[] = {1.0f, 2.0f, 3.0f, 4.0f};
    const float expectedPattern[] = {3.0f, 5.0f, 7.0f, 9.0f};
    for (size_t i = 0; i < 64; ++i) { inputData[i] = inputPattern[i % 4]; outputData[i] = NAN; }
    log.Write("singleop_input_initialized=64_values output_initialized=NaN input_bytes=%zu output_bytes=%zu",
              inputBytes, outputBytes);

    log.Write("singleop_stage=query_workspace_size");
    const size_t workspaceBytes = api.WorkspaceSize(r.executor);
    log.Write("singleop_workspace_bytes=%zu", workspaceBytes);
    // A tiny probe should never allocate unbounded memory on a backend error.
    if (workspaceBytes > 64 * 1024 * 1024) { log.Write("singleop_error=workspace_exceeds_64MiB_probe_limit"); return 48; }
    void *workspaceData = nullptr;
    if (workspaceBytes) {
        log.Write("singleop_stage=create_workspace_ION");
        r.workspace = api.BufferCreate(workspaceBytes);
        if (!r.workspace) { log.Write("singleop_error=workspace_null"); return 48; }
        log.Write("singleop_stage=get_workspace_data");
        workspaceData = api.BufferGetData(r.workspace);
        log.Write("singleop_stage=get_workspace_buffer_size");
        const size_t allocated = api.BufferGetSize(r.workspace);
        if (!workspaceData || allocated < workspaceBytes) {
            log.Write("singleop_error=invalid_workspace allocated=%zu", allocated);
            return 48;
        }
    }
    log.Write("singleop_stage=init_executor");
    OH_NN_ReturnCode rc = api.Init(r.executor, workspaceData, workspaceBytes);
    log.Write("singleop_init_rc=%d", rc);
    if (rc != OH_NN_SUCCESS) return 49;

    HiAI_SingleOpTensor *inputs[] = {r.input};
    HiAI_SingleOpTensor *outputs[] = {r.output};
    log.Write("singleop_stage=execute_sync");
    rc = api.Execute(r.executor, inputs, 1, outputs, 1);
    log.Write("singleop_execute_rc=%d", rc);
    if (rc != OH_NN_SUCCESS) return 50;
    size_t mismatches = 0;
    float maxError = 0.0f;
    for (size_t i = 0; i < 64; ++i) {
        const float error = fabsf(outputData[i] - expectedPattern[i % 4]);
        if (!isfinite(outputData[i]) || error > 0.001f) {
            if (mismatches < 4) log.Write("singleop_mismatch_index=%zu actual=%.9g expected=%.9g",
                                         i, outputData[i], expectedPattern[i % 4]);
            ++mismatches;
        }
        if (isfinite(error) && error > maxError) maxError = error;
    }
    log.Write("singleop_output_first_channel=[%.9g,%.9g,%.9g,%.9g]", outputData[0], outputData[1], outputData[2], outputData[3]);
    log.Write("singleop_checked_elements=64 mismatches=%zu max_abs_error=%.9g", mismatches, maxError);
    log.Write("singleop_numeric_verified=%s hardware_trace=nohardwaretrace CPU_fallback_in_probe=none",
              mismatches == 0 ? "true" : "false");
    return mismatches == 0 ? 0 : 51;
}
