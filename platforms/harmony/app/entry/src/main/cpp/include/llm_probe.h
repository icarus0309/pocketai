#pragma once
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Run one synchronous CPU-only turn. Call on a worker thread, serially.
// configPath must identify a complete, app-readable MNN model package.
// output and diagnostics must be distinct, non-null output parameters.
// Both returned strings, when non-null, are malloc-owned; the caller frees them.
// 0 means that real model generation returned nonempty text without an engine
// error. It does not establish NPU execution or guarantee an EOS termination.
int RunLocalLlmProbe(const char *configPath, const char *prompt,
                     char **output, char **diagnostics);

// Every message is a complete JSON OpenAI-compatible message object. The
// published MNN ChatMessages "json" role preserves tool_calls and tool results.
int RunLocalLlmMessages(const char *configPath, const char *const *messagesJson,
                        size_t messageCount, char **output, char **diagnostics);

#ifdef __cplusplus
}
#endif
