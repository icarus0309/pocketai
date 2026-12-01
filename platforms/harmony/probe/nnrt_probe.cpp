// No HAP, Java, private API, root, or direct NPU device-node access is used.
// A shell/loader/driver denial is an inconclusive probe, not proof of absent NPU.
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#include "neural_network_runtime/neural_network_runtime.h"
#include "cann_public_probe_abi.h"

struct Libraries {
    void *handles[3] = {};
    Libraries() {
        const char *names[] = {"libneural_network_core.so", "libneural_network_runtime.so",
                               "libhiai_foundation.so"};
        for (unsigned i = 0; i < 3; ++i) {
            dlerror();
            handles[i] = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
            const char *error = dlerror();
            printf("library=%s loaded=%d error=%s\n", names[i], !!handles[i],
                   error ? error : "none");
        }
    }
    ~Libraries() {
        for (unsigned i = 3; i > 0; --i) if (handles[i - 1]) dlclose(handles[i - 1]);
    }
    template<class T> T symbol(const char *name, bool required = true) {
        for (void *h : handles) {
            if (!h) continue;
            dlerror();
            void *p = dlsym(h, name);
            const char *error = dlerror();
            if (!error && p) return reinterpret_cast<T>(p);
        }
        if (required) printf("missing_symbol=%s\n", name);
        return nullptr;
    }
};

#define NNRT_APIS(X) \
    X(OH_NNDevice_GetAllDevicesID) X(OH_NNDevice_GetName) X(OH_NNDevice_GetType) \
    X(OH_NNModel_Construct) X(OH_NNModel_AddTensor) X(OH_NNModel_SetTensorData) \
    X(OH_NNModel_AddOperation) X(OH_NNModel_SpecifyInputsAndOutputs) \
    X(OH_NNModel_Finish) X(OH_NNModel_GetAvailableOperations) X(OH_NNModel_Destroy) \
    X(OH_NNCompilation_Construct) X(OH_NNCompilation_SetDevice) \
    X(OH_NNCompilation_Build) X(OH_NNCompilation_Destroy) \
    X(OH_NNExecutor_Construct) X(OH_NNExecutor_SetInput) X(OH_NNExecutor_SetOutput) \
    X(OH_NNExecutor_Run) X(OH_NNExecutor_Destroy)

struct Api {
#define DECLARE(name) decltype(&name) name = nullptr;
    NNRT_APIS(DECLARE)
    DECLARE(HMS_HiAI_GetVersion)
    DECLARE(HMS_HiAIOptions_SetModelDeviceOrder)
    DECLARE(HMS_HiAIOptions_SetFallbackMode)
#undef DECLARE
    explicit Api(Libraries &libs, bool add) {
#define LOAD(name) name = libs.symbol<decltype(name)>(#name, add);
        NNRT_APIS(LOAD)
#undef LOAD
        HMS_HiAI_GetVersion = libs.symbol<decltype(HMS_HiAI_GetVersion)>("HMS_HiAI_GetVersion", false);
        HMS_HiAIOptions_SetModelDeviceOrder = libs.symbol<decltype(HMS_HiAIOptions_SetModelDeviceOrder)>(
            "HMS_HiAIOptions_SetModelDeviceOrder", false);
        HMS_HiAIOptions_SetFallbackMode = libs.symbol<decltype(HMS_HiAIOptions_SetFallbackMode)>(
            "HMS_HiAIOptions_SetFallbackMode", false);
    }
    bool addReady() const {
        bool ready = true;
#define CHECK(name) ready = ready && name != nullptr;
        NNRT_APIS(CHECK)
#undef CHECK
        return ready;
    }
};

static const char *deviceType(OH_NN_DeviceType t) {
    switch (t) {
        case OH_NN_CPU: return "CPU";
        case OH_NN_GPU: return "GPU";
        case OH_NN_ACCELERATOR: return "ACCELERATOR";
        case OH_NN_OTHERS: return "OTHERS";
    }
    return "UNKNOWN";
}

static bool ok(const char *stage, OH_NN_ReturnCode rc) {
    printf("stage=%s rc=%d\n", stage, static_cast<int>(rc));
    return rc == OH_NN_SUCCESS;
}

// Huawei's public CANN model-inference guide explicitly selects "HIAI_F".
// https://developer.huawei.com/consumer/cn/doc/harmonyos-Guides/cannkit-model-inference/
// ACCELERATOR alone can also describe DSPs or other vendor backends.
static bool isOfficialCannBackend(const char *name) {
    return name != nullptr && strcmp(name, "HIAI_F") == 0;
}

// API 9 tensor helpers remain declared in the official current headers.
// They are deprecated in favour of API 11 TensorDesc/RunSync, not guessed ABIs.
static int addProbe(Api &a, size_t deviceID) {
    if (!a.addReady()) { puts("add_result=missing_public_api"); return 4; }
    if (!a.HMS_HiAIOptions_SetModelDeviceOrder || !a.HMS_HiAIOptions_SetFallbackMode) {
        puts("add_result=not_attempted_strict_npu_options_unavailable");
        puts("note=enumeration_is_still_valid;_no_cpu_fallback_test_is_required");
        return 5;
    }
    OH_NNModel *model = a.OH_NNModel_Construct();
    OH_NNCompilation *compilation = nullptr;
    OH_NNExecutor *executor = nullptr;
    struct Cleanup {
        Api &a; OH_NNModel **m; OH_NNCompilation **c; OH_NNExecutor **e;
        ~Cleanup() {
            if (*e) a.OH_NNExecutor_Destroy(e);
            if (*c) a.OH_NNCompilation_Destroy(c);
            if (*m) a.OH_NNModel_Destroy(m);
        }
    } cleanup{a, &model, &compilation, &executor};
    if (!model) { puts("add_result=model_construct_null"); return 6; }
    int32_t shape[] = {1, 1, 1, 4};
    OH_NN_Tensor tensor{OH_NN_FLOAT32, 4, shape, nullptr, OH_NN_TENSOR};
    // Indices 0/1 are inputs; 2 is output; 3 is the scalar fused activation.
    for (unsigned i = 0; i < 3; ++i)
        if (!ok("add_tensor", a.OH_NNModel_AddTensor(model, &tensor))) return 6;
    OH_NN_Tensor activation{OH_NN_INT8, 0, nullptr, nullptr, OH_NN_ADD_ACTIVATIONTYPE};
    int8_t noActivation = static_cast<int8_t>(OH_NN_FUSED_NONE);
    if (!ok("add_activation", a.OH_NNModel_AddTensor(model, &activation)) ||
        !ok("set_activation", a.OH_NNModel_SetTensorData(model, 3, &noActivation, sizeof(noActivation))))
        return 6;
    uint32_t in[] = {0, 1}, out[] = {2}, param[] = {3};
    OH_NN_UInt32Array inputs{in, 2}, outputs{out, 1}, params{param, 1};
    if (!ok("add_operation", a.OH_NNModel_AddOperation(model, OH_NN_OPS_ADD, &params, &inputs, &outputs)) ||
        !ok("model_io", a.OH_NNModel_SpecifyInputsAndOutputs(model, &inputs, &outputs)) ||
        !ok("model_finish", a.OH_NNModel_Finish(model))) return 6;
    const bool *supported = nullptr;
    uint32_t count = 0;
    if (!ok("available_operations", a.OH_NNModel_GetAvailableOperations(model, deviceID, &supported, &count)))
        return 7;
    printf("add_supported_count=%u add_supported=%d\n", count,
           (count == 1 && supported) ? supported[0] : -1);
    if (count != 1 || !supported || !supported[0]) return 7;
    compilation = a.OH_NNCompilation_Construct(model);
    if (!compilation) { puts("add_result=compilation_construct_null"); return 8; }
    HiAI_ExecuteDevice npu[] = {HIAI_EXECUTE_DEVICE_NPU};
    if (!ok("compilation_device", a.OH_NNCompilation_SetDevice(compilation, deviceID)) ||
        !ok("npu_only", a.HMS_HiAIOptions_SetModelDeviceOrder(compilation, npu, 1)) ||
        !ok("disable_fallback", a.HMS_HiAIOptions_SetFallbackMode(compilation, HIAI_FALLBACK_DISABLED)) ||
        !ok("compilation_build", a.OH_NNCompilation_Build(compilation))) return 8;
    executor = a.OH_NNExecutor_Construct(compilation);
    if (!executor) { puts("add_result=executor_construct_null"); return 9; }
    float x[] = {1.f, 2.f, -3.f, 0.5f}, y[] = {10.f, 20.f, 3.f, 0.25f};
    float result[] = {NAN, NAN, NAN, NAN};
    const float expected[] = {11.f, 22.f, 0.f, 0.75f};
    if (!ok("input_0", a.OH_NNExecutor_SetInput(executor, 0, &tensor, x, sizeof(x))) ||
        !ok("input_1", a.OH_NNExecutor_SetInput(executor, 1, &tensor, y, sizeof(y))) ||
        !ok("output_0", a.OH_NNExecutor_SetOutput(executor, 0, result, sizeof(result))) ||
        !ok("executor_run", a.OH_NNExecutor_Run(executor))) return 9;
    bool verified = true;
    for (unsigned i = 0; i < 4; ++i) {
        printf("output[%u]=%.9g expected=%.9g\n", i, result[i], expected[i]);
        verified = verified && isfinite(result[i]) && fabsf(result[i] - expected[i]) < 0.001f;
    }
    puts(verified ? "add_result=cann_npu_options_accepted_fallback_disabled_numeric_verified" :
                    "add_result=numeric_mismatch");
    puts("note=public_NPU-only_options_and_no-fallback_requests_accepted;_physical_execution_not_traced");
    puts("note=hardware_trace_not_collected;_this_does_not_establish_physical_NPU_execution_or_LLM_compatibility_or_speed");
    return verified ? 0 : 10;
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IONBF, 0);
    bool add = false;
    if (argc == 2 && strcmp(argv[1], "--add") == 0) add = true;
    else if (argc != 1) { fprintf(stderr, "usage: %s [--add]\n", argv[0]); return 64; }
    printf("probe=nnrt_public_api_v1 pointer_bits=%zu uid=%u\n", sizeof(void *) * 8,
           static_cast<unsigned>(getuid()));
    Libraries libs;
    Api a(libs, add);
    if (a.HMS_HiAI_GetVersion) {
        const char *version = a.HMS_HiAI_GetVersion();
        printf("hiai_version=%s\n", version ? version : "NULL");
    } else puts("hiai_version=public_symbol_unavailable");
    if (!a.OH_NNDevice_GetAllDevicesID || !a.OH_NNDevice_GetName || !a.OH_NNDevice_GetType) {
        puts("enumeration=inconclusive_missing_public_api"); return 2;
    }
    const size_t *ids = nullptr;
    uint32_t count = 0;
    if (!ok("enumerate_devices", a.OH_NNDevice_GetAllDevicesID(&ids, &count))) {
        puts("enumeration=inconclusive_driver_or_permission_failure"); return 3;
    }
    printf("device_count=%u\n", count);
    if ((count && !ids) || count > 1024) { puts("enumeration=invalid_result"); return 3; }
    bool cannBackendFound = false;
    size_t cannBackendID = 0;
    for (uint32_t i = 0; i < count; ++i) {
        const char *name = nullptr;
        OH_NN_DeviceType type = OH_NN_OTHERS;
        const auto nameRc = a.OH_NNDevice_GetName(ids[i], &name);
        const auto typeRc = a.OH_NNDevice_GetType(ids[i], &type);
        printf("device_index=%u id=%zu name_rc=%d name=%.512s type_rc=%d type=%d type_name=%s\n",
               i, ids[i], nameRc, name ? name : "NULL", typeRc, type, deviceType(type));
        const bool confirmedCann = nameRc == OH_NN_SUCCESS && isOfficialCannBackend(name) &&
            typeRc == OH_NN_SUCCESS && type == OH_NN_ACCELERATOR;
        printf("device_index=%u confirmed_cann_backend=%d\n", i, confirmedCann);
        if (confirmedCann && !cannBackendFound) {
            cannBackendID = ids[i]; cannBackendFound = true;
        }
    }
    puts("note=NNRt_visible_devices_only;_empty_list_is_not_proof_of_absent_NPU");
    if (!add) return 0;
    if (!cannBackendFound) {
        puts("add_result=not_attempted_no_confirmed_cann_backend");
        puts("required_backend=HIAI_F_with_ACCELERATOR_type;_other_devices_are_information_only");
        return 4;
    }
    printf("selected_cann_backend=HIAI_F selected_device_id=%zu\n", cannBackendID);
    return addProbe(a, cannBackendID);
}
