#import "PocketMNNEngine.h"
#include <MNN/llm/llm.hpp>
#include <atomic>
#include <chrono>
#include <exception>
#include <memory>
#include <sstream>
#include <string>
#include <streambuf>

namespace {
using MNN::Transformer::ChatMessages;
using MNN::Transformer::Llm;
using MNN::Transformer::LlmContext;
using MNN::Transformer::LlmStatus;
constexpr int kContextTokens = 4096;
constexpr size_t kMaxOutputBytes = 1024 * 1024;
struct LlmDeleter {
    void operator()(Llm *value) const { if (value) Llm::destroy(value); }
};
using LlmOwner = std::unique_ptr<Llm, LlmDeleter>;

bool EngineError(LlmStatus state) {
    return state == LlmStatus::NOT_LOADED || state == LlmStatus::INTERNAL_ERROR ||
           state == LlmStatus::TIMEOUT || state == LlmStatus::USER_CANCEL;
}

// This buffer is called synchronously on the inference queue. Only the atomic
// cancellation flag crosses threads; the UI never writes MNN's context status.
class OutputBuffer final : public std::streambuf {
public:
    OutputBuffer(Llm *llm, std::atomic<bool> &cancel) : llm_(llm), cancel_(cancel) {}
    std::string text;
    bool overflowed = false;
protected:
    std::streamsize xsputn(const char *data, std::streamsize count) override {
        if (count <= 0) return 0;
        const size_t n = static_cast<size_t>(count);
        if (text.size() + n > kMaxOutputBytes) overflowed = true;
        else text.append(data, n);
        if (overflowed || cancel_.load(std::memory_order_relaxed)) {
            // Same thread as the decoder; stop is observed at its next check.
            auto *context = const_cast<LlmContext *>(llm_->getContext());
            if (context) context->status = LlmStatus::USER_CANCEL;
        }
        return count;
    }
    int_type overflow(int_type value) override {
        if (traits_type::eq_int_type(value, traits_type::eof())) return traits_type::not_eof(value);
        const char byte = traits_type::to_char_type(value);
        xsputn(&byte, 1);
        return value;
    }
private:
    Llm *llm_;
    std::atomic<bool> &cancel_;
};

NSDictionary *Fail(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"cn.pocketai.mnn" code:code
        userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}
std::string UTF8(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length == 0) return {};
    return std::string(static_cast<const char *>(data.bytes), data.length);
}
} // namespace

@implementation PocketMNNEngine {
    LlmOwner _llm;
    std::string _loadedKey;
    std::atomic<bool> _cancelled;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _cancelled.store(false);
    }
    return self;
}
- (void)resetCancellation { _cancelled.store(false, std::memory_order_relaxed); }
- (void)cancel { _cancelled.store(true, std::memory_order_relaxed); }
- (void)unload { _llm.reset(); _loadedKey.clear(); }

- (NSDictionary<NSString *, id> *)generate:(NSDictionary<NSString *, id> *)request error:(NSError **)error {
    @try {
        try {
            NSString *config = request[@"configPath"];
            NSString *cache = request[@"cachePath"];
            NSString *backend = request[@"backend"] ?: @"cpu";
            NSArray *messages = request[@"messages"];
            if (![config isKindOfClass:NSString.class] || ![cache isKindOfClass:NSString.class] ||
                ![messages isKindOfClass:NSArray.class] || messages.count == 0 ||
                !([backend isEqualToString:@"cpu"] || [backend isEqualToString:@"metal"])) {
                return Fail(error, 1, @"Invalid local inference request.");
            }
            int maxTokens = MAX(1, MIN(512, [request[@"maxTokens"] intValue] ?: 256));
            double temperature = MAX(0.0, MIN(2.0, [request[@"temperature"] doubleValue]));
            NSDictionary *settings = @{
                @"backend_type": backend, @"thread_num": @4, @"memory": @"low", @"precision": @"low",
                @"max_all_tokens": @(kContextTokens), @"max_new_tokens": @(maxTokens),
                @"reuse_kv": @NO, @"async": @NO, @"chunk": @128, @"timeout_ms": @300000,
                @"use_mmap": @NO, @"use_cached_mmap": @NO, @"kvcache_mmap": @NO,
                @"tmp_path": cache, @"prefix_cache_path": [cache stringByAppendingPathComponent:@"prefix"],
                @"sampler_type": temperature > 0 ? @"mixed" : @"greedy",
                @"mixed_samplers": @[@"penalty", @"topK", @"topP", @"temperature"],
                @"penalty": @1.1, @"temperature": @(temperature), @"topK": @20, @"topP": @0.95,
                @"jinja": @{@"context": @{@"enable_thinking": @NO}},
                @"mllm": @{@"backend_type": @"cpu", @"thread_num": @4, @"memory": @"low", @"precision": @"normal"}
            };
            NSData *settingsJSON = [NSJSONSerialization dataWithJSONObject:settings options:NSJSONWritingSortedKeys error:error];
            if (!settingsJSON) return nil;
            const std::string settingsText(static_cast<const char *>(settingsJSON.bytes), settingsJSON.length);
            // The sampler is created by load(). Reload when its settings change.
            const std::string key = UTF8(config) + "\n" + UTF8(backend) + "\n" + std::to_string(temperature);
            const auto began = std::chrono::steady_clock::now();
            int64_t loadMs = 0;
            if (!_llm || key != _loadedKey) {
                [self unload];
                LlmOwner candidate(Llm::createLLM(UTF8(config)));
                if (!candidate || !candidate->set_config(settingsText) || !candidate->load()) {
                    return Fail(error, 2, @"MNN model load failed. Check the model bundle and try CPU.");
                }
                _llm = std::move(candidate);
                _loadedKey = key;
                loadMs = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - began).count();
            }
            if (_cancelled.load()) return Fail(error, 3, @"Local inference cancelled.");
            ChatMessages history;
            for (id value in messages) {
                if (![value isKindOfClass:NSDictionary.class]) return Fail(error, 1, @"Invalid message object.");
                NSString *role = value[@"role"];
                NSString *content = value[@"content"];
                if (![role isKindOfClass:NSString.class] || ![content isKindOfClass:NSString.class] ||
                    ![@[@"system", @"user", @"assistant"] containsObject:role]) {
                    return Fail(error, 1, @"Messages must already be serialized with their complete role history.");
                }
                history.emplace_back(UTF8(role), UTF8(content));
            }
            _llm->reset();
            const std::string formatted = _llm->apply_chat_template(history);
            const auto tokens = _llm->tokenizer_encode(formatted);
            if (tokens.empty() || tokens.size() + maxTokens > kContextTokens) {
                return Fail(error, 4, @"Conversation exceeds the 4096-token local budget. Start a new task.");
            }
            if (_cancelled.load()) return Fail(error, 3, @"Local inference cancelled.");
            OutputBuffer buffer(_llm.get(), _cancelled);
            std::ostream output(&buffer);
            _llm->response(history, &output, nullptr, maxTokens);
            const auto *context = _llm->getContext();
            if (_cancelled.load() || buffer.overflowed || (context && context->status == LlmStatus::USER_CANCEL)) {
                return Fail(error, 3, buffer.overflowed ? @"Model output exceeded its byte limit." : @"Local inference cancelled.");
            }
            if (!context || EngineError(context->status) ||
                (context->status != LlmStatus::NORMAL_FINISHED && context->status != LlmStatus::MAX_TOKENS_FINISHED) ||
                context->gen_seq_len <= 0 || buffer.text.empty()) {
                [self unload];
                return Fail(error, 5, @"MNN returned an error or no generated text.");
            }
            NSString *text = [[NSString alloc] initWithBytes:buffer.text.data() length:buffer.text.size() encoding:NSUTF8StringEncoding];
            if (!text) return Fail(error, 5, @"Model returned invalid UTF-8 output.");
            const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - began).count();
            return @{
                @"text": text,
                @"finish_reason": context->status == LlmStatus::MAX_TOKENS_FINISHED ? @"length" : @"stop",
                @"requested_backend": backend,
                @"metrics": @{
                    @"elapsed_ms": @(elapsed), @"load_ms": @(loadMs),
                    @"prompt_tokens": @(context->prompt_len), @"generated_tokens": @(context->gen_seq_len),
                    @"prefill_us": @(context->prefill_us), @"decode_us": @(context->decode_us),
                    @"status_code": @(static_cast<int>(context->status)),
                    @"source": @"MNN counters; no independent hardware trace"
                }
            };
        } catch (const std::exception &exception) {
            [self unload];
            NSString *message = [NSString stringWithUTF8String:exception.what()] ?: @"C++ inference error";
            return Fail(error, 6, message);
        } catch (...) {
            [self unload];
            return Fail(error, 6, @"Unknown C++ inference error.");
        }
    } @catch (NSException *exception) {
        [self unload];
        return Fail(error, 7, exception.reason ?: @"Objective-C inference error.");
    }
}
@end
