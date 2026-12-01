package com.alibaba.mnnllm.android.llm;

/** Receives UTF-8 text fragments; return true to request cancellation. */
public interface GenerateProgressListener {
    boolean onProgress(String fragment);
}
