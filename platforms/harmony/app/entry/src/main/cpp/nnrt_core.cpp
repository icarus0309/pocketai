// HAP worker version of the standalone public API probe; no private API or device-node access.
// A shell/loader/driver denial is an inconclusive probe, not proof of absent NPU.
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#include "neural_network_runtime/neural_network_runtime.h"
#include "cann_public_probe_abi.h"
#include "probe_result.h"
#include "cann_singleop_probe.h"
#include <stdarg.h>

static thread_local ProbeResult *activeReport = nullptr;

static int ReportPrintf(const char *format, ...) {
    char temporary[4096];
    va_list args;
    va_start(args, format);
    int written = vsnprintf(temporary, sizeof(temporary), format, args);
    va_end(args);
    if (written <= 0 || !activeReport || !activeReport->log) return written;
    size_t available = activeReport->capacity - activeReport->length - 1;
    size_t length = static_cast<size_t>(written);
    if (length >= sizeof(temporary)) length = sizeof(temporary) - 1;
    if (length > available) length = available;
    memcpy(activeReport->log + activeReport->length, temporary, length);
    activeReport->length += length;
    activeReport->log[activeReport->length] = '\0';
    return written;
}

static int ReportPuts(const char *text) { return ReportPrintf("%s\n", text); }

struct Libraries {
    void *handles[3] = {};
    Libraries() {
        const char *names[] = {"libneural_network_core.so", "libneural_network_runtime.so",
                               "libhiai_foundation.so"};
        for (unsigned i = 0; i < 3; ++i) {
            dlerror();
            handles[i] = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
            const char *error = dlerror();
            ReportPrintf("library=%s loaded=%d error=%s\n", names[i], !!handles[i],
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
        if (required) ReportPrintf("missing_symbol=%s\n", name);
        return nullptr;
    }
};

#define NNRT_APIS(X) \
    X(OH_NNDevice_GetAllDevicesID) X(OH_NNDevice_GetName) X(OH_NNDevice_GetType)

struct Api {
#define DECLARE(name) decltype(&name) name = nullptr;
    NNRT_APIS(DECLARE)
    DECLARE(HMS_HiAI_GetVersion)
#undef DECLARE
    explicit Api(Libraries &libs, bool add) {
#define LOAD(name) name = libs.symbol<decltype(name)>(#name, add);
        NNRT_APIS(LOAD)
#undef LOAD
        HMS_HiAI_GetVersion = libs.symbol<decltype(HMS_HiAI_GetVersion)>("HMS_HiAI_GetVersion", false);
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
    ReportPrintf("stage=%s rc=%d\n", stage, static_cast<int>(rc));
    return rc == OH_NN_SUCCESS;
}

// Huawei's public CANN model-inference guide explicitly selects "HIAI_F".
// https://developer.huawei.com/consumer/cn/doc/harmonyos-Guides/cannkit-model-inference/
// ACCELERATOR alone can also describe DSPs or other vendor backends.
static bool isOfficialCannBackend(const char *name) {
    return name != nullptr && strcmp(name, "HIAI_F") == 0;
}

// CANN computation uses the public single-op entry point below.
// Do not call legacy OH_NNModel graph support queries on HIAI_F.
static int RunProbe(bool add) {
    ReportPrintf("probe=nnrt_public_api_v1 pointer_bits=%zu uid=%u\n", sizeof(void *) * 8,
           static_cast<unsigned>(getuid()));
    Libraries libs;
    Api a(libs, add);
    if (a.HMS_HiAI_GetVersion) {
        const char *version = a.HMS_HiAI_GetVersion();
        ReportPrintf("hiai_version=%s\n", version ? version : "NULL");
    } else ReportPuts("hiai_version=public_symbol_unavailable");
    if (!a.OH_NNDevice_GetAllDevicesID || !a.OH_NNDevice_GetName || !a.OH_NNDevice_GetType) {
        ReportPuts("enumeration=inconclusive_missing_public_api"); return 2;
    }
    const size_t *ids = nullptr;
    uint32_t count = 0;
    if (!ok("enumerate_devices", a.OH_NNDevice_GetAllDevicesID(&ids, &count))) {
        ReportPuts("enumeration=inconclusive_driver_or_permission_failure"); return 3;
    }
    ReportPrintf("device_count=%u\n", count);
    if ((count && !ids) || count > 1024) { ReportPuts("enumeration=invalid_result"); return 3; }
    bool cannBackendFound = false;
    size_t cannBackendID = 0;
    for (uint32_t i = 0; i < count; ++i) {
        const char *name = nullptr;
        OH_NN_DeviceType type = OH_NN_OTHERS;
        const auto nameRc = a.OH_NNDevice_GetName(ids[i], &name);
        const auto typeRc = a.OH_NNDevice_GetType(ids[i], &type);
        ReportPrintf("device_index=%u id=%zu name_rc=%d name=%.512s type_rc=%d type=%d type_name=%s\n",
               i, ids[i], nameRc, name ? name : "NULL", typeRc, type, deviceType(type));
        const bool confirmedCann = nameRc == OH_NN_SUCCESS && isOfficialCannBackend(name) &&
            typeRc == OH_NN_SUCCESS && type == OH_NN_ACCELERATOR;
        ReportPrintf("device_index=%u confirmed_cann_backend=%d\n", i, confirmedCann);
        if (confirmedCann && !cannBackendFound) {
            cannBackendID = ids[i]; cannBackendFound = true;
        }
    }
    ReportPuts("note=NNRt_visible_devices_only;_empty_list_is_not_proof_of_absent_NPU");
    if (!add) return 0;
    if (!cannBackendFound) {
        ReportPuts("add_result=not_attempted_no_confirmed_cann_backend");
        ReportPuts("required_backend=HIAI_F_with_ACCELERATOR_type;_other_devices_are_information_only");
        ReportPuts("未确认官方 CANN 后端 HIAI_F；本次仅列设备，不执行或标注 NPU 加法成功。");
        return 4;
    }
    ReportPrintf("selected_cann_backend=HIAI_F selected_device_id=%zu\n", cannBackendID);
    // The legacy OH_NNModel support query crashed in NNBackend on this CANN
    // backend. Use Huawei's separate public single-op pathway instead.
    char singleOpLog[32768] = {};
    const int result = RunCannSingleOpProbe(singleOpLog, sizeof(singleOpLog));
    ReportPrintf("%s", singleOpLog);
    return result;
}

void RunCapabilityProbe(bool runAdd, ProbeResult *result) {
    memset(result, 0, sizeof(*result));
    result->capacity = 65536;
    result->log = static_cast<char *>(calloc(result->capacity, 1));
    if (!result->log) { result->code = 30; return; }
    activeReport = result;
    ReportPuts("口袋 AI 原生鸿蒙工程验证；本机执行，无网络操作。");
    ReportPuts("加载失败或未枚举出设备不能作为硬件无 NPU 的证据。");
    result->code = RunProbe(runAdd);
    ReportPrintf("probe_exit_code=%d\n", result->code);
    activeReport = nullptr;
}
