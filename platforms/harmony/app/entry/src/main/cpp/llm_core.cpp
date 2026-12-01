// Single-turn integration of the exact MNN 3.6.2 public C++ LLM API.
// Reference: alibaba/MNN, release commit 7e3c6fb5225d3ccf22807ee641332669df34650d.
// This file does not select, probe, or claim Huawei NPU acceleration.
#include "include/llm_probe.h"

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

#include "llm/llm.hpp"

namespace {
using MNN::Transformer::ChatMessages;
using MNN::Transformer::Llm;
using MNN::Transformer::LlmStatus;

constexpr size_t kMaxConfigBytes = 4096;
constexpr size_t kMaxPromptBytes = 8192;
constexpr size_t kMaxPromptTokens = 1920;
constexpr int kMaxNewTokens = 128;

char *OwnedCopy(const std::string &value) {
    char *copy = static_cast<char *>(std::malloc(value.size() + 1));
    if (copy) std::memcpy(copy, value.c_str(), value.size() + 1);
    return copy;
}

int Finish(int code, const std::string &text, const std::string &log,
           char **output, char **diagnostics) {
    *output = OwnedCopy(text);
    *diagnostics = OwnedCopy(log);
    if (!*output || !*diagnostics) {
        std::free(*output);
        std::free(*diagnostics);
        *output = nullptr;
        *diagnostics = nullptr;
        return 6;
    }
    return code;
}

const char *StatusName(LlmStatus status) {
    switch (status) {
        case LlmStatus::NOT_LOADED: return "NOT_LOADED";
        case LlmStatus::RUNNING: return "RUNNING";
        case LlmStatus::NORMAL_FINISHED: return "NORMAL_FINISHED";
        case LlmStatus::MAX_TOKENS_FINISHED: return "MAX_TOKENS_FINISHED";
        case LlmStatus::USER_CANCEL: return "USER_CANCEL";
        case LlmStatus::INTERNAL_ERROR: return "INTERNAL_ERROR";
        case LlmStatus::TIMEOUT: return "TIMEOUT";
    }
    return "UNKNOWN";
}

bool EngineError(LlmStatus status) {
    return status == LlmStatus::NOT_LOADED || status == LlmStatus::USER_CANCEL ||
           status == LlmStatus::INTERNAL_ERROR || status == LlmStatus::TIMEOUT;
}

bool ReadableFile(const char *path) {
    struct stat info {};
    return stat(path, &info) == 0 && S_ISREG(info.st_mode) &&
           info.st_size > 0 && access(path, R_OK) == 0;
}

// JSON escaping is necessary even for a path received from the app sandbox.
std::string JsonString(const std::string &text) {
    static const char hex[] = "0123456789abcdef";
    std::string escaped = "\"";
    for (unsigned char c : text) {
        if (c == '"' || c == '\\') {
            escaped += '\\';
            escaped += static_cast<char>(c);
        } else if (c < 0x20) {
            escaped += "\\u00";
            escaped += hex[c >> 4];
            escaped += hex[c & 15];
        } else {
            escaped += static_cast<char>(c);
        }
    }
    return escaped + '"';
}

bool EnsureDirectory(const std::string &path) {
    if (mkdir(path.c_str(), 0700) != 0 && errno != EEXIST) return false;
    struct stat info {};
    return stat(path.c_str(), &info) == 0 && S_ISDIR(info.st_mode) &&
           access(path.c_str(), W_OK) == 0;
}
} // namespace

static int RunLocalLlmWithMessages(const char *configPath, const char *prompt,
                                  const ChatMessages *roleMessages,
                                  char **output, char **diagnostics) {
    if (!output || !diagnostics || output == diagnostics) return 1;
    *output = nullptr;
    *diagnostics = nullptr;
    std::ostringstream log;
    log << "engine=MNN_3.6.2_OHOS_ARM64_CPU\n"
        << "mode=" << (roleMessages ? "pi_role_messages" : "single_turn")
        << " backend=cpu threads=4 memory=low\n"
        << "npu_execution=not_requested\n";
    if (!configPath || !prompt || !configPath[0] || !prompt[0] ||
        strnlen(configPath, kMaxConfigBytes + 1) > kMaxConfigBytes ||
        strnlen(prompt, kMaxPromptBytes + 1) > kMaxPromptBytes) {
        log << "stage=arguments result=invalid_or_too_long\n";
        return Finish(1, "", log.str(), output, diagnostics);
    }
    if (!ReadableFile(configPath)) {
        log << "stage=config result=not_a_readable_nonempty_file errno=" << errno << '\n';
        return Finish(2, "", log.str(), output, diagnostics);
    }

    const std::string config(configPath);
    const size_t slash = config.find_last_of("/\\");
    const std::string modelDirectory = slash == std::string::npos ? "." : config.substr(0, slash);
    const std::string cache = modelDirectory + "/.pocket-mnn-3.6.2-cache";
    if (!EnsureDirectory(cache)) {
        log << "stage=cache result=not_writable errno=" << errno << '\n';
        return Finish(2, "", log.str(), output, diagnostics);
    }

    const auto started = std::chrono::steady_clock::now();
    std::unique_ptr<Llm, void (*)(Llm *)> llm(Llm::createLLM(config), &Llm::destroy);
    if (!llm) {
        log << "stage=createLLM result=null\n";
        return Finish(3, "", log.str(), output, diagnostics);
    }
    // Override runtime settings only; never rewrite the verified model files.
    std::ostringstream settings;
    const int maxNewTokens = roleMessages ? 256 : kMaxNewTokens;
    const size_t maxPromptTokens = roleMessages ? 3840 : kMaxPromptTokens;
    settings << R"({"backend_type":"cpu","thread_num":4,"precision":"low","memory":"low",)"
             << "\"max_new_tokens\":" << maxNewTokens << ','
             << "\"max_all_tokens\":" << (maxPromptTokens + maxNewTokens) << ','
             << R"("chunk":128,"async":false,)"
             << R"("timeout_ms":120000,"reuse_kv":false,"use_mmap":false,)"
             << R"("use_cached_mmap":false,"kvcache_mmap":false,)"
             << "\"tmp_path\":" << JsonString(cache) << ','
             << "\"prefix_cache_path\":" << JsonString(cache + "/prefix") << ','
             << R"("mllm":{"backend_type":"cpu","thread_num":4,"precision":"normal","memory":"low"},)"
             << R"("jinja":{"context":{"enable_thinking":false}}})";
    if (!llm->set_config(settings.str())) {
        log << "stage=set_config result=failed\n";
        return Finish(3, "", log.str(), output, diagnostics);
    }
    if (!llm->load()) {
        log << "stage=load result=failed; inspect app HiLog for the engine error\n";
        return Finish(4, "", log.str(), output, diagnostics);
    }
    const auto loaded = std::chrono::steady_clock::now();
    log << "stage=load result=success elapsed_ms="
        << std::chrono::duration_cast<std::chrono::milliseconds>(loaded - started).count() << '\n';

    const ChatMessages messages = roleMessages ? *roleMessages : ChatMessages{{"user", std::string(prompt)}};
    const std::string formatted = llm->apply_chat_template(messages);
    if (formatted.empty()) {
        log << "stage=chat_template result=empty\n";
        return Finish(5, "", log.str(), output, diagnostics);
    }
    // Budget the exact chat template before prefill; never silently truncate.
    // This entry point accepts text only; image/video handling is a later API.
    const auto tokens = llm->tokenizer_encode(formatted);
    const auto *context = llm->getContext();
    if (!context || EngineError(context->status) || tokens.empty() || tokens.size() > maxPromptTokens) {
        log << "stage=token_budget result=rejected prompt_tokens=" << tokens.size()
            << " limit=" << maxPromptTokens << '\n';
        return Finish(5, "", log.str(), output, diagnostics);
    }
    log << "prompt_tokens_checked=" << tokens.size() << " max_new_tokens=" << maxNewTokens << '\n';

    std::ostringstream generated;
    llm->response(messages, &generated, nullptr, maxNewTokens);
    const auto finished = std::chrono::steady_clock::now();
    context = llm->getContext();
    const std::string text = generated.str();
    if (!context) {
        log << "stage=response result=missing_context\n";
        return Finish(5, text, log.str(), output, diagnostics);
    }
    log << "stage=response status=" << StatusName(context->status)
        << " status_code=" << static_cast<int>(context->status)
        << " output_bytes=" << text.size() << '\n'
        << "engine_prompt_len=" << context->prompt_len
        << " engine_generated_tokens=" << context->gen_seq_len << '\n'
        << "engine_load_us=" << context->load_us
        << " engine_prefill_us=" << context->prefill_us
        << " engine_decode_us=" << context->decode_us << '\n'
        << "generation_wall_ms="
        << std::chrono::duration_cast<std::chrono::milliseconds>(finished - loaded).count() << '\n'
        << "note=engine_counters_are_not_independent_hardware_measurements\n";
    if (EngineError(context->status) || context->gen_seq_len <= 0 || text.empty()) {
        log << "result=generation_failed_or_empty\n";
        return Finish(5, text, log.str(), output, diagnostics);
    }
    log << "result=real_cpu_text_generated; eos_termination_not_asserted\n";
    return Finish(0, text, log.str(), output, diagnostics);
}

extern "C" int RunLocalLlmProbe(const char *configPath, const char *prompt,
                                 char **output, char **diagnostics) {
    return RunLocalLlmWithMessages(configPath, prompt, nullptr, output, diagnostics);
}

extern "C" int RunLocalLlmMessages(const char *configPath, const char *const *messagesJson,
                                    size_t messageCount, char **output, char **diagnostics) {
    if (!output || !diagnostics || output == diagnostics) return 1;
    *output = nullptr;
    *diagnostics = nullptr;
    if (!messagesJson || messageCount == 0 || messageCount > 32)
        return Finish(1, "", "Invalid message count; expected 1..32 JSON messages.", output, diagnostics);
    size_t bytes = 0;
    ChatMessages messages;
    messages.reserve(messageCount);
    for (size_t i = 0; i < messageCount; ++i) {
        if (!messagesJson[i]) return Finish(1, "", "Null message JSON.", output, diagnostics);
        const size_t length = strnlen(messagesJson[i], 32769);
        if (length == 0 || length > 32768 || bytes > 32768 - length)
            return Finish(1, "", "Role messages exceed the 32 KiB request budget.", output, diagnostics);
        bytes += length;
        messages.emplace_back("json", std::string(messagesJson[i], length));
    }
    return RunLocalLlmWithMessages(configPath, "Pi role-message request", &messages, output, diagnostics);
}
