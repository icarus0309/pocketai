// Minimal declarations transcribed from Huawei's public CANN Kit C API reference.
// https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit/
// https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit-hiai-helper-8h/
// Keep these exact public declarations; do not substitute private C++ HiAI ABIs.
#pragma once
#include "neural_network_runtime/neural_network_core.h"

extern "C" {
enum HiAI_ExecuteDevice {
    HIAI_EXECUTE_DEVICE_NPU = 0,
    HIAI_EXECUTE_DEVICE_CPU = 1,
    HIAI_EXECUTE_DEVICE_GPU = 2
};
enum HiAI_FallbackMode {
    HIAI_FALLBACK_ENABLED = 0,
    HIAI_FALLBACK_DISABLED = 1
};
const char *HMS_HiAI_GetVersion(void);
OH_NN_ReturnCode HMS_HiAIOptions_SetModelDeviceOrder(
    OH_NNCompilation *compilation, HiAI_ExecuteDevice *executeDevices, size_t deviceCount);
OH_NN_ReturnCode HMS_HiAIOptions_SetFallbackMode(
    OH_NNCompilation *compilation, HiAI_FallbackMode fallbackMode);
}
