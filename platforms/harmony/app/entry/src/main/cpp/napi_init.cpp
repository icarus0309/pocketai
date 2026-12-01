#include <napi/native_api.h>
#include <stdlib.h>
#include <string.h>
#include "include/llm_probe.h"
#include "probe_result.h"

struct ProbeWork {
    napi_deferred deferred;
    napi_async_work work;
    bool runAdd;
    ProbeResult result;
};

static bool busy = false;

static void Execute(napi_env, void *data) {
    auto *work = static_cast<ProbeWork *>(data);
    RunCapabilityProbe(work->runAdd, &work->result);
}

static void Complete(napi_env env, napi_status status, void *data) {
    auto *work = static_cast<ProbeWork *>(data);
    napi_value response = nullptr;
    napi_value code = nullptr;
    napi_value log = nullptr;
    napi_create_object(env, &response);
    napi_create_int32(env, status == napi_ok ? work->result.code : 31, &code);
    const char *text = work->result.log ? work->result.log :
        "原生工作线程未能创建结果缓冲区；尚无 NPU 执行结论。";
    napi_create_string_utf8(env, text, NAPI_AUTO_LENGTH, &log);
    napi_set_named_property(env, response, "code", code);
    napi_set_named_property(env, response, "log", log);
    napi_resolve_deferred(env, work->deferred, response);
    napi_delete_async_work(env, work->work);
    free(work->result.log);
    free(work);
    __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
}

static napi_value RunProbe(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    bool runAdd = false;
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, argv[0], &runAdd) != napi_ok) {
        napi_throw_type_error(env, nullptr, "runProbe requires one boolean argument");
        return nullptr;
    }
    if (__atomic_exchange_n(&busy, true, __ATOMIC_ACQ_REL)) {
        napi_throw_error(env, nullptr, "A probe is already running");
        return nullptr;
    }
    auto *work = static_cast<ProbeWork *>(calloc(1, sizeof(ProbeWork)));
    if (!work) {
        __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
        napi_throw_error(env, nullptr, "Cannot allocate probe work");
        return nullptr;
    }
    work->runAdd = runAdd;
    napi_value promise = nullptr;
    napi_value resourceName = nullptr;
    const bool prepared = napi_create_promise(env, &work->deferred, &promise) == napi_ok &&
        napi_create_string_utf8(env, "PocketAiNnrtProbe", NAPI_AUTO_LENGTH, &resourceName) == napi_ok &&
        napi_create_async_work(env, nullptr, resourceName, Execute, Complete, work, &work->work) == napi_ok;
    if (!prepared || napi_queue_async_work(env, work->work) != napi_ok) {
        if (work->work) napi_delete_async_work(env, work->work);
        free(work);
        __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
        napi_throw_error(env, nullptr, "Cannot queue probe work");
        return nullptr;
    }
    return promise;
}


struct LocalLlmWork {
    napi_deferred deferred;
    napi_async_work work;
    char *configPath;
    char *prompt;
    char **messagesJson;
    size_t messageCount;
    char *output;
    char *diagnostics;
    int code;
};

static void ReleaseLocalLlmWork(LocalLlmWork *work) {
    if (!work) return;
    free(work->configPath);
    free(work->prompt);
    if (work->messagesJson) {
        for (size_t i = 0; i < work->messageCount; ++i) free(work->messagesJson[i]);
        free(work->messagesJson);
    }
    if (work->diagnostics != work->output) free(work->diagnostics);
    free(work->output);
    free(work);
}

static void RejectLocalLlm(napi_env env, napi_deferred deferred, const char *message) {
    napi_value error = nullptr;
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending)
        napi_get_and_clear_last_exception(env, &error);
    if (!error) {
        napi_value text = nullptr;
        if (napi_create_string_utf8(env, message, NAPI_AUTO_LENGTH, &text) == napi_ok)
            napi_create_error(env, nullptr, text, &error);
    }
    if (error) napi_reject_deferred(env, deferred, error);
}

static bool SetLocalLlmText(napi_env env, napi_value object, const char *name, const char *text) {
    const char *value = text ? text : "";
    const size_t maxLength = 1024 * 1024;
    const size_t length = strnlen(value, maxLength + 1);
    if (length > maxLength) return false;
    napi_value result = nullptr;
    return napi_create_string_utf8(env, value, length, &result) == napi_ok &&
        napi_set_named_property(env, object, name, result) == napi_ok;
}

static void ExecuteLocalLlm(napi_env, void *data) {
    auto *work = static_cast<LocalLlmWork *>(data);
    work->code = work->messageCount > 0
        ? RunLocalLlmMessages(work->configPath, work->messagesJson, work->messageCount,
                              &work->output, &work->diagnostics)
        : RunLocalLlmProbe(work->configPath, work->prompt, &work->output, &work->diagnostics);
}

static void CompleteLocalLlm(napi_env env, napi_status status, void *data) {
    auto *work = static_cast<LocalLlmWork *>(data);
    if (status != napi_ok) {
        RejectLocalLlm(env, work->deferred, "本地文本任务未完成，尚无推理成功结论。");
    } else {
        napi_value response = nullptr;
        napi_value code = nullptr;
        const char *log = work->diagnostics ? work->diagnostics : "原生接口未返回诊断日志。";
        const bool created = napi_create_object(env, &response) == napi_ok &&
            napi_create_int32(env, work->code, &code) == napi_ok &&
            napi_set_named_property(env, response, "code", code) == napi_ok &&
            SetLocalLlmText(env, response, "output", work->output) &&
            SetLocalLlmText(env, response, "log", log);
        if (created) napi_resolve_deferred(env, work->deferred, response);
        else RejectLocalLlm(env, work->deferred, "本地结果超过大小限制或无法转换为界面数据。");
    }
    napi_delete_async_work(env, work->work);
    ReleaseLocalLlmWork(work);
    __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
}

static bool ReadLocalLlmText(napi_env env, napi_value argument, size_t limit, char **destination) {
    size_t length = 0;
    if (napi_get_value_string_utf8(env, argument, nullptr, 0, &length) != napi_ok) {
        napi_throw_type_error(env, nullptr, "模型路径和问题必须为字符串。");
        return false;
    }
    if (length == 0 || length > limit) {
        napi_throw_range_error(env, nullptr, "模型路径或问题为空，或超过 UTF-8 长度限制。");
        return false;
    }
    char *text = static_cast<char *>(malloc(length + 1));
    if (!text) {
        napi_throw_error(env, nullptr, "无法分配输入缓冲区。");
        return false;
    }
    size_t copied = 0;
    if (napi_get_value_string_utf8(env, argument, text, length + 1, &copied) != napi_ok ||
        copied != length || memchr(text, '\0', length) != nullptr) {
        free(text);
        napi_throw_type_error(env, nullptr, "输入包含无效字符串或空字符。");
        return false;
    }
    *destination = text;
    return true;
}

static napi_value RunLocalLlm(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 2) {
        napi_throw_type_error(env, nullptr, "runLocalLlm requires configPath and prompt strings");
        return nullptr;
    }
    auto *work = static_cast<LocalLlmWork *>(calloc(1, sizeof(LocalLlmWork)));
    if (!work) {
        napi_throw_error(env, nullptr, "无法分配本地任务内存。");
        return nullptr;
    }
    if (!ReadLocalLlmText(env, argv[0], 4096, &work->configPath) ||
        !ReadLocalLlmText(env, argv[1], 8192, &work->prompt)) {
        ReleaseLocalLlmWork(work);
        return nullptr;
    }
    if (work->configPath[0] != '/') {
        ReleaseLocalLlmWork(work);
        napi_throw_type_error(env, nullptr, "模型配置必须为本机沙箱中的绝对文件路径。");
        return nullptr;
    }
    if (__atomic_exchange_n(&busy, true, __ATOMIC_ACQ_REL)) {
        ReleaseLocalLlmWork(work);
        napi_throw_error(env, nullptr, "另一项本地任务正在运行，请等待完成。");
        return nullptr;
    }
    napi_value promise = nullptr;
    if (napi_create_promise(env, &work->deferred, &promise) != napi_ok) {
        ReleaseLocalLlmWork(work);
        __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
        napi_throw_error(env, nullptr, "无法创建本地任务 Promise。");
        return nullptr;
    }
    napi_value resourceName = nullptr;
    const bool prepared = napi_create_string_utf8(env, "PocketAiLocalLlm", NAPI_AUTO_LENGTH, &resourceName) == napi_ok &&
        napi_create_async_work(env, nullptr, resourceName, ExecuteLocalLlm, CompleteLocalLlm,
            work, &work->work) == napi_ok;
    if (!prepared || napi_queue_async_work(env, work->work) != napi_ok) {
        RejectLocalLlm(env, work->deferred, "无法启动本地原生工作线程。");
        if (work->work) napi_delete_async_work(env, work->work);
        ReleaseLocalLlmWork(work);
        __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
    }
    return promise;
}

static napi_value RunLocalChat(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    uint32_t count = 0;
    bool isArray = false;
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 2 ||
        napi_is_array(env, argv[1], &isArray) != napi_ok || !isArray ||
        napi_get_array_length(env, argv[1], &count) != napi_ok || count == 0 || count > 32) {
        napi_throw_type_error(env, nullptr, "runLocalChat requires configPath and 1..32 JSON message strings");
        return nullptr;
    }
    auto *work = static_cast<LocalLlmWork *>(calloc(1, sizeof(LocalLlmWork)));
    if (!work) {
        napi_throw_error(env, nullptr, "Cannot allocate local chat task");
        return nullptr;
    }
    work->messageCount = count;
    work->messagesJson = static_cast<char **>(calloc(count, sizeof(char *)));
    if (!work->messagesJson) {
        ReleaseLocalLlmWork(work);
        napi_throw_error(env, nullptr, "Cannot allocate local chat messages");
        return nullptr;
    }
    if (!ReadLocalLlmText(env, argv[0], 4096, &work->configPath)) {
        ReleaseLocalLlmWork(work);
        return nullptr;
    }
    size_t bytes = 0;
    for (uint32_t i = 0; i < count; ++i) {
        napi_value message = nullptr;
        if (napi_get_element(env, argv[1], i, &message) != napi_ok ||
            !ReadLocalLlmText(env, message, 32768, &work->messagesJson[i])) {
            ReleaseLocalLlmWork(work);
            return nullptr;
        }
        bytes += strlen(work->messagesJson[i]);
        if (bytes > 32768) {
            ReleaseLocalLlmWork(work);
            napi_throw_range_error(env, nullptr, "Local chat messages exceed 32 KiB");
            return nullptr;
        }
    }
    if (work->configPath[0] != '/') {
        ReleaseLocalLlmWork(work);
        napi_throw_type_error(env, nullptr, "Model config must be an absolute sandbox path");
        return nullptr;
    }
    if (__atomic_exchange_n(&busy, true, __ATOMIC_ACQ_REL)) {
        ReleaseLocalLlmWork(work);
        napi_throw_error(env, nullptr, "Another local native task is running");
        return nullptr;
    }
    napi_value promise = nullptr;
    if (napi_create_promise(env, &work->deferred, &promise) != napi_ok) {
        ReleaseLocalLlmWork(work);
        __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
        napi_throw_error(env, nullptr, "Cannot create local chat Promise");
        return nullptr;
    }
    napi_value resourceName = nullptr;
    const bool prepared = napi_create_string_utf8(env, "PocketAiPiLocalChat", NAPI_AUTO_LENGTH, &resourceName) == napi_ok &&
        napi_create_async_work(env, nullptr, resourceName, ExecuteLocalLlm, CompleteLocalLlm,
            work, &work->work) == napi_ok;
    if (!prepared || napi_queue_async_work(env, work->work) != napi_ok) {
        RejectLocalLlm(env, work->deferred, "Cannot queue the local chat worker");
        if (work->work) napi_delete_async_work(env, work->work);
        ReleaseLocalLlmWork(work);
        __atomic_store_n(&busy, false, __ATOMIC_RELEASE);
    }
    return promise;
}

static napi_value Init(napi_env env, napi_value exports) {
    const napi_property_descriptor functions[] = {
        {"runProbe", nullptr, RunProbe, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"runLocalLlm", nullptr, RunLocalLlm, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"runLocalChat", nullptr, RunLocalChat, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    if (napi_define_properties(env, exports, sizeof(functions) / sizeof(functions[0]), functions) != napi_ok)
        return nullptr;
    return exports;
}

static napi_module module = {
    1, 0, nullptr, Init, "entry", nullptr, {nullptr, nullptr, nullptr, nullptr}
};

extern "C" __attribute__((constructor)) void RegisterPocketAiProbe() {
    napi_module_register(&module);
}
