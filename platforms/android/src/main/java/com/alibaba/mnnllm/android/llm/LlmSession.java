package com.alibaba.mnnllm.android.llm;

import android.util.Pair;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;

/** JNI adapter for the unmodified MNN Chat 0.8.3 arm64 inference libraries. */
public final class LlmSession implements AutoCloseable {
    private static final int MAX_HISTORY_MESSAGES = 7;
    private static final int MAX_CONTEXT_CHARACTERS = 6000;
    private static final int MAX_PROMPT_CHARACTERS = 8000;
    static {
        System.loadLibrary("MNN");
        System.loadLibrary("mnnllmapp");
    }

    private File configFile;
    private final List<Pair<String, String>> conversation = new ArrayList<>();
    private String systemPrompt = "You are a helpful assistant.";
    private volatile boolean stopRequested;
    private volatile boolean generating;
    private volatile long nativePtr;

    public LlmSession() {
    }

    public LlmSession(String configPath) {
        configFile = new File(configPath).getAbsoluteFile();
    }

    /** Call on a worker thread. Defaults are intended for the first P40 Pro test. */
    public synchronized void load() throws IOException {
        load("cpu", 4, 256);
    }

    public synchronized void load(String backendType, int threads, int maxNewTokens) throws IOException {
        try {
            JSONObject overrides = new JSONObject();
            overrides.put("backend_type", backendType);
            overrides.put("thread_num", threads);
            overrides.put("max_new_tokens", maxNewTokens);
            loadInternal(null, overrides);
        } catch (JSONException exception) {
            throw new IOException("Invalid inference configuration", exception);
        }
    }

    /** The mmap path is accepted for API compatibility; the first release keeps mmap disabled. */
    public synchronized void load(String configPath, List<String[]> history,
                                  String overridesJson, String mmapDir) throws IOException {
        configFile = new File(configPath).getAbsoluteFile();
        try {
            loadInternal(history, new JSONObject(overridesJson == null ? "{}" : overridesJson));
        } catch (JSONException exception) {
            throw new IOException("Invalid inference overrides", exception);
        }
    }

    private void loadInternal(List<String[]> history, JSONObject overrides) throws IOException {
        if (nativePtr != 0) {
            throw new IllegalStateException("The session is already loaded");
        }
        if (configFile == null || !configFile.isFile()) {
            throw new IOException("Model config is missing: " + configFile);
        }
        try {
            JSONObject config = new JSONObject(new String(
                    Files.readAllBytes(configFile.toPath()), StandardCharsets.UTF_8));
            config.put("backend_type", "cpu");
            config.put("thread_num", 4);
            config.put("max_new_tokens", 256);
            config.put("memory", "low");
            mergeJson(config, overrides);
            if (config.optInt("thread_num", 0) < 1 || config.optInt("max_new_tokens", 0) < 1) {
                throw new IllegalArgumentException("Threads and output token limit must be positive");
            }
            config.put("use_mmap", false);
            config.put("prompt_cache", false);
            JSONObject jinja = config.optJSONObject("jinja");
            if (jinja == null) jinja = new JSONObject();
            JSONObject context = jinja.optJSONObject("context");
            if (context == null) context = new JSONObject();
            context.put("enable_thinking", false);
            jinja.put("context", context);
            config.put("jinja", jinja);

            JSONObject extra = new JSONObject();
            extra.put("mmap_dir", "");
            extra.put("keep_history", true);
            extra.put("is_r1", false);
            nativePtr = initNative(configFile.getAbsolutePath(), null,
                    config.toString(), extra.toString());
            if (nativePtr == 0) throw new IOException("Native model loading failed");
            systemPrompt = config.optString("system_prompt", "You are a helpful assistant.");
            conversation.clear();
            if (history != null) {
                for (String[] message : history) {
                    if (message == null || message.length < 2 || message[0] == null || message[1] == null) {
                        continue;
                    }
                    conversation.add(new Pair<>(message[0], message[1]));
                }
            }
        } catch (JSONException exception) {
            throw new IOException("Invalid model configuration", exception);
        }
    }

    private static void mergeJson(JSONObject target, JSONObject changes) throws JSONException {
        java.util.Iterator<String> keys = changes.keys();
        while (keys.hasNext()) {
            String key = keys.next();
            Object value = changes.get(key);
            if (value instanceof JSONObject && target.opt(key) instanceof JSONObject) {
                mergeJson(target.getJSONObject(key), (JSONObject) value);
            } else {
                target.put(key, value);
            }
        }
    }

    public boolean isLoaded() {
        return nativePtr != 0;
    }

    public boolean isGenerating() {
        return generating;
    }

    /** Blocking generation; the callback executes on the calling worker thread. */
    public synchronized HashMap<String, Object> submit(String prompt, GenerateProgressListener listener) {
        ensureLoaded();
        if (prompt == null) throw new IllegalArgumentException("Prompt is null");
        stopRequested = false;
        generating = true;
        try {
            return submitNative(nativePtr, prompt, true, guardedListener(listener));
        } finally {
            generating = false;
        }
    }

    /** Generates with restored role-aware history and retains this turn for the next call. */
    public synchronized HashMap<String, Object> generate(String prompt, GenerateProgressListener listener) {
        ensureLoaded();
        if (prompt == null) throw new IllegalArgumentException("Prompt is null");
        if (prompt.length() > MAX_PROMPT_CHARACTERS) {
            throw new IllegalArgumentException("单条消息过长，请缩短到 8000 字符以内");
        }
        List<Pair<String, String>> messages = new ArrayList<>(conversation);
        if (messages.isEmpty() || !"system".equals(messages.get(0).first)) {
            messages.add(0, new Pair<>("system", systemPrompt));
        }
        boolean trimmed = false;
        while (messages.size() > 1 && (messages.size() > MAX_HISTORY_MESSAGES
                || countCharacters(messages) + prompt.length() > MAX_CONTEXT_CHARACTERS)) {
            messages.remove(1);
            if (messages.size() > 1 && "assistant".equals(messages.get(1).first)) messages.remove(1);
            trimmed = true;
        }
        if (trimmed) resetNative(nativePtr);
        messages.add(new Pair<>("user", prompt));
        StringBuilder answer = new StringBuilder();
        HashMap<String, Object> result = submitHistory(messages, fragment -> {
            if (fragment != null) answer.append(fragment);
            return listener != null && listener.onProgress(fragment);
        });
        conversation.clear();
        conversation.addAll(messages);
        if (answer.length() > 0) conversation.add(new Pair<>("assistant", answer.toString()));
        return result;
    }

    private static int countCharacters(List<Pair<String, String>> messages) {
        long count = 0;
        for (Pair<String, String> message : messages) count += message.second.length();
        return (int) Math.min(Integer.MAX_VALUE, count);
    }

    /** The supplied list contains the complete system/user/assistant conversation. */
    public synchronized HashMap<String, Object> submitHistory(
            List<Pair<String, String>> history, GenerateProgressListener listener) {
        ensureLoaded();
        if (history == null || history.isEmpty()) {
            throw new IllegalArgumentException("History is empty");
        }
        List<Pair<String, String>> snapshot = new ArrayList<>(history.size());
        for (Pair<String, String> item : history) {
            if (item == null || item.first == null || item.second == null) {
                throw new IllegalArgumentException("History roles and text must not be null");
            }
            snapshot.add(new Pair<>(item.first, item.second));
        }
        stopRequested = false;
        generating = true;
        try {
            return submitFullHistoryNative(nativePtr, snapshot, guardedListener(listener));
        } finally {
            generating = false;
        }
    }

    /** Cancellation is cooperative and is observed at the next native callback. */
    public void requestStop() {
        stopRequested = true;
    }

    public synchronized void reset() {
        ensureLoaded();
        resetNative(nativePtr);
        conversation.clear();
    }

    public synchronized void setMaxNewTokens(int value) {
        ensureLoaded();
        if (value < 1) throw new IllegalArgumentException("Output token limit must be positive");
        updateMaxNewTokensNative(nativePtr, value);
    }

    public synchronized void setThinkingEnabled(boolean enabled) {
        ensureLoaded();
        updateConfigNative(nativePtr,
                "{\"jinja\":{\"context\":{\"enable_thinking\":" + enabled + "}}}");
    }

    public synchronized void setSystemPrompt(String prompt) {
        ensureLoaded();
        if (prompt == null) throw new IllegalArgumentException("System prompt is null");
        systemPrompt = prompt;
        if (!conversation.isEmpty() && "system".equals(conversation.get(0).first)) {
            conversation.set(0, new Pair<>("system", prompt));
        }
        updateSystemPromptNative(nativePtr, prompt);
    }

    public synchronized String getDebugInfo() {
        ensureLoaded();
        return getDebugInfoNative(nativePtr);
    }

    public synchronized String dumpConfig() {
        ensureLoaded();
        return dumpConfigNative(nativePtr);
    }

    /** Call on a worker thread; waits for a running native operation to finish. */
    @Override
    public void close() {
        requestStop();
        synchronized (this) {
            if (nativePtr != 0) {
                long pointer = nativePtr;
                nativePtr = 0;
                releaseNative(pointer);
            }
        }
    }

    public void release() {
        close();
    }

    private GenerateProgressListener guardedListener(GenerateProgressListener listener) {
        return fragment -> {
            if (stopRequested) return true;
            return listener != null && listener.onProgress(fragment);
        };
    }

    private void ensureLoaded() {
        if (nativePtr == 0) throw new IllegalStateException("Load a model first");
    }

    private native long initNative(String configPath, List<String> history,
                                   String mergedConfigJson, String extraConfigJson);
    private native HashMap<String, Object> submitNative(long instanceId, String prompt,
                                                        boolean keepHistory,
                                                        GenerateProgressListener listener);
    private native HashMap<String, Object> submitFullHistoryNative(long instanceId,
            List<Pair<String, String>> history, GenerateProgressListener listener);
    private native void resetNative(long instanceId);
    private native void releaseNative(long instanceId);
    private native String getDebugInfoNative(long instanceId);
    private native String dumpConfigNative(long instanceId);
    private native void updateMaxNewTokensNative(long instanceId, int count);
    private native void updateSystemPromptNative(long instanceId, String prompt);
    private native void updateConfigNative(long instanceId, String configJson);
}
