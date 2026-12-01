# MNN Chat 0.8.3 JNI adapter

This app uses the arm64 native libraries from Alibaba's official MNN Chat 0.8.3 APK.
The adapter preserves the Java package/class names because the native JNI symbols
are exported as `Java_com_alibaba_mnnllm_android_llm_LlmSession_*`. The application
ID and UI package may be different. Keep the adapter and listener from obfuscation.

## Native files

Extract `lib/arm64-v8a/libMNN.so` and `lib/arm64-v8a/libmnnllmapp.so` from
`probe/mnn_chat_0_8_3.apk` into the APK's `lib/arm64-v8a/` directory. ELF inspection
of this artifact found the JNI wrapper depends on `libMNN.so`, `libandroid.so`,
`liblog.so`, `libmediandk.so`, and standard Android C/math/dynamic-loader libraries.
`libMNN.so` has only system-library dependencies. Neither of these two binaries
lists `libc++_shared.so` as a DT_NEEDED dependency. Copying that APK's
`libc++_shared.so` is optional for this two-library inference path.

Other APK libraries (Firebase, CameraX, TTS, Sherpa) are unnecessary for text,
image and native video inference via this adapter. Retain upstream license and
attribution notices, pin the source APK hash, and do not imply these are locally
rebuilt binaries.

## Model initialization

Use a complete **MNN-exported** model directory. HF raw `.safetensors`, GGUF,
MLC and QNN-specific packages are not interchangeable with it. The model's
`config.json`, graph, weights, tokenizer and any vision files must match.

Run loading, generation, settings mutation and release on a worker executor:

```java
LlmSession session = new LlmSession(modelDir + "/config.json");
session.load("cpu", 4, 256);
session.submit("请用一句话介绍你自己。", fragment -> {
    if (fragment != null) mainHandler.post(() -> appendText(fragment));
    return false;
});
```

`load()` is equivalent to the parameters above. It retains the model's config,
overrides the backend/thread/output budget, requests low-memory execution,
disables prompt-cache mmap and asks the model's Jinja template to disable
thinking. The exact native initialization ABI is:

```text
initNative(String configPath, List<String> alternatingHistoryOrNull,
           String mergedModelConfigJson, String extraConfigJson) -> long
```

`extraConfigJson` **must** contain `mmap_dir`; this adapter supplies
`{"mmap_dir":"","keep_history":true,"is_r1":false}`. Never pass null JSON strings.

The UI convenience API is also available:

```java
LlmSession session = new LlmSession();
session.load(configPath, roleAndTextHistory, overridesJson, cachePath);
session.generate(prompt, listener);
```

Here `roleAndTextHistory` is `List<String[]>`, each item containing `[role, text]`.
The adapter converts it to the JNI's `android.util.Pair` representation and
`generate()` uses the complete role-aware history. Do not mix `generate()` and
`submit()` on the same session: `generate()` owns a Java conversation snapshot,
whereas `submit()` owns native incremental history. The compatibility cache path
argument is intentionally ignored because mmap remains disabled in this release.

## Building the standalone APK

Run `bash app/build.sh` inside WSL. It uses JDK 17 at
`/usr/lib/jvm/java-17-openjdk-amd64` and SDK build-tools 35.0.0 plus
`platforms/android-35/android.jar` under `/opt/pocket-ai-tools/android-sdk`.
`JAVA_HOME` and `ANDROID_SDK_ROOT` can override these paths.

The script compiles resources with aapt2, Java with javac, DEX with d8, adds the
arm64 shared libraries and existing assets, aligns the APK, and signs it with a
local development key. Output: `app/build/pocket-ai-debug.apk`. The development
key is for local testing only; preserve it for upgrade compatibility while
testing, and choose a separate protected release key before public distribution.
The source manifest is copied and given package `cn.pocketai.offline` during the
build. The MNN Apache license is copied into packaged assets.

## History, streaming and lifecycle

- `submit()` adds the user prompt to native history and keeps the answer.
- `submitHistory()` instead supplies the entire conversation as
  `List<android.util.Pair<String,String>>`, including system/user/assistant roles.
  Do not also append those same messages through `submit()`.
- Callback `onProgress(String)` returns `true` to request cancellation. The
  native end-of-response callback supplies null; do not append null to the UI.
- `requestStop()` is nonblocking and thread-safe. Cancellation can only be
  observed when the native decoder invokes the next callback; it does not
  interrupt model loading or a long prefill immediately.
- `reset()` clears native conversation state while retaining the loaded model.
- `close()`/`release()` releases the native session. It waits for generation;
  therefore never call it on the Android main thread.
- The adapter serializes native operations. `setThinkingEnabled(false)` uses
  `{"jinja":{"context":{"enable_thinking":false}}}`. Its effect depends on
  whether the selected model actually has a switchable thinking template.
- `generate()` keeps a small context window for the 8 GB test device: it prunes
  old role pairs when there are more than three prior turns or approximately
  6,000 text characters, and resets native cached state after pruning. This is
  a character-based guard, not a token or visual-memory estimator. Saved UI
  conversation records remain intact. A single prompt above 8,000 characters
  is rejected with an explicit error.
- Returned metric map includes `prompt_len`, `decode_len`, `vision_time`,
  `audio_time`, `prefill_time`, `decode_time` (timings in microseconds in the
  inspected upstream implementation). Validate them against the pinned binary.

## Images

Copy an image selected through Android's content resolver to app-private storage
and include its absolute, local filesystem path:

```text
<img>/data/user/0/your.package/files/media/example.jpg</img>
这张图片里有什么？
```

Use the model's visual encoder and image-processing config. A text-only model
must reject image attachments in the UI. Merely adding an image tag does not
prove visual inference succeeded; verify with an image containing content not
present in the question.

The current upstream wrapper's generic Android image preprocessor has an
unimplemented loader, but its no-preprocessed-images path passes the original
history to the MNN Omni engine, which can process the original image tag. This
must be verified against the bundled release binary on the actual device.

## Videos

The upstream wrapper recognizes `<video>/absolute/path.mp4</video>`. Its native
MediaCodec/MediaExtractor pipeline generates frames and passes a multimodal
prompt. The shown pipeline formats video prompts for SmolVLM; do not assume
every Qwen model interprets this protocol correctly.

For predictable behavior with Qwen, the application can instead use
`MediaMetadataRetriever` to extract a small fixed number of resized frames and
pass timestamped `<img>...</img>` entries. This is **sampled-frame understanding**,
not full video or audio understanding. Limit duration/frame count/pixels before
allocating bitmaps and process sequentially. Audio tracks require a separate
offline ASR component.

## Boundaries

CPU is the initial verified target; OpenCL and NPU require separate correctness,
memory, sustained-temperature and speed measurements. Neither the upstream
model name nor the presence of a driver proves acceleration or device support.
The adapter by itself has not yet passed a live P40 Pro inference test.

## Device network smoke instrumentation

`cn.pocketai.offline.SmokeInstrumentation` needs a corresponding
`<instrumentation android:name="cn.pocketai.offline.SmokeInstrumentation"
android:targetPackage="cn.pocketai.offline"/>` declaration when enabled.
It has no JUnit dependency and never opens an Activity. Run with
`am instrument -w -e source auto -e model Qwen3.5-0.8B-MNN
cn.pocketai.offline/cn.pocketai.offline.SmokeInstrumentation`.

`source` accepts `hf`, `ms` or `auto`. Auto probes both sources separately, using
each source's own manifest and downloading only `config.json` within a 64 KiB
budget. The production manifest validation and download/hash-verification methods
are invoked reflectively. Reports are written under externalFilesDir as
`network-smoke-{source}.json`; the finish Bundle also includes the JSON and path.
It reports hash verification separately from size-only verification. Success
from one source is enough for auto status `ok`; `all_sources_ok` records whether
both sources worked. This test does not establish cross-source byte identity.
