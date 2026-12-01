package cn.pocketai.offline;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicBoolean;

/** Device-network smoke test; it never starts an Activity or downloads model weights. */
public final class SmokeInstrumentation extends Instrumentation {
    private Bundle arguments;

    @Override
    public void onCreate(Bundle args) {
        super.onCreate(args);
        arguments = args == null ? new Bundle() : new Bundle(args);
        start();
    }

    @Override
    public void onStart() {
        super.onStart();
        new Thread(this::runSmoke, "PocketAI-network-smoke").start();
    }

    private void runSmoke() {
        Bundle output = new Bundle();
        JSONObject report = new JSONObject();
        int resultCode = Activity.RESULT_CANCELED;
        File reportFile = null;
        try {
            String source = arguments.getString("source", "auto").toLowerCase(Locale.ROOT);
            if (!source.equals("auto") && !source.equals("hf") && !source.equals("ms")) {
                throw new IllegalArgumentException("source must be auto, hf or ms");
            }
            Context context = getTargetContext();
            List<ModelStore.Model> models = ModelStore.catalog(context);
            String requested = arguments.getString("model", "Qwen3.5-0.8B-MNN");
            ModelStore.Model selected = null;
            for (ModelStore.Model model : models) {
                if (requested.equals(model.id) || requested.equals(model.name)) {
                    selected = model;
                    break;
                }
            }
            if (selected == null) throw new IllegalArgumentException("Unknown model: " + requested);
            File external = context.getExternalFilesDir(null);
            if (external == null) external = context.getFilesDir();
            File testRoot = new File(external, "network-smoke-" + System.currentTimeMillis());
            if (!testRoot.mkdirs()) throw new IllegalStateException("Cannot create test directory");
            reportFile = new File(external, "network-smoke-" + source + ".json");
            report.put("source", source);
            report.put("model", selected.name);
            report.put("timestamp_ms", System.currentTimeMillis());
            report.put("device", android.os.Build.MANUFACTURER + " " + android.os.Build.MODEL);
            report.put("test_directory", testRoot.getAbsolutePath());
            report.put("model_weights_downloaded", false);

            JSONArray sources = new JSONArray();
            int succeeded = 0;
            String[] candidates = source.equals("auto") ? new String[]{"hf", "ms"} : new String[]{source};
            for (String candidate : candidates) {
                JSONObject result = probe(selected, candidate, new File(testRoot, candidate));
                sources.put(result);
                if (result.optBoolean("ok")) succeeded++;
            }
            report.put("results", sources);
            report.put("successful_sources", succeeded);
            report.put("all_sources_ok", succeeded == candidates.length);
            report.put("status", succeeded > 0 ? "ok" : "error");
            if (source.equals("auto")) {
                report.put("note", "Sources are tested separately using their own metadata; this does not prove cross-source file identity.");
            }
            resultCode = succeeded > 0 ? Activity.RESULT_OK : Activity.RESULT_CANCELED;
        } catch (Throwable error) {
            try {
                report.put("status", "error");
                report.put("error", describe(error));
            } catch (Exception ignored) {
            }
        }
        try {
            if (reportFile == null) {
                File external = getTargetContext().getExternalFilesDir(null);
                if (external == null) external = getTargetContext().getFilesDir();
                reportFile = new File(external, "network-smoke-error.json");
            }
            try (FileOutputStream stream = new FileOutputStream(reportFile)) {
                stream.write(report.toString(2).getBytes(StandardCharsets.UTF_8));
            }
            output.putString("report_path", reportFile.getAbsolutePath());
        } catch (Throwable error) {
            output.putString("report_write_error", describe(error));
            resultCode = Activity.RESULT_CANCELED;
        }
        output.putString("status", report.optString("status", "error"));
        output.putString("report_json", report.toString());
        finish(resultCode, output);
    }

    private JSONObject probe(ModelStore.Model model, String source, File folder) {
        JSONObject result = new JSONObject();
        long began = System.currentTimeMillis();
        try {
            result.put("source", source);
            if (!folder.mkdirs()) throw new IllegalStateException("Cannot create source directory");
            Method manifestMethod = ModelStore.class.getDeclaredMethod(
                    source.equals("hf") ? "hfManifest" : "msManifest",
                    ModelStore.Model.class, AtomicBoolean.class);
            manifestMethod.setAccessible(true);
            JSONObject manifest = (JSONObject) invoke(manifestMethod, model, new AtomicBoolean(false));
            JSONArray files = manifest.getJSONArray("files");
            Method validate = ModelStore.class.getDeclaredMethod("validateRequired", JSONArray.class, boolean.class);
            validate.setAccessible(true);
            invoke(validate, files, model.vision);
            result.put("manifest_valid", true);
            result.put("revision", manifest.optString("revision"));
            result.put("file_count", files.length());
            JSONArray summaries = new JSONArray();
            JSONObject smallFile = null;
            long total = 0;
            for (int i = 0; i < files.length(); i++) {
                JSONObject file = files.getJSONObject(i);
                total += file.getLong("size");
                summaries.put(new JSONObject().put("name", file.getString("name"))
                        .put("size", file.getLong("size"))
                        .put("has_hash", file.has("sha256") || file.has("git_blob_sha1")));
                if ("config.json".equals(file.getString("name")) && file.getLong("size") <= 65536) {
                    smallFile = file;
                }
            }
            result.put("total_model_bytes", total);
            result.put("files", summaries);
            if (smallFile == null) throw new IllegalStateException("No config.json within the 64 KiB smoke-test budget");
            Method fetch = ModelStore.class.getDeclaredMethod("fetchFile", ModelStore.Model.class,
                    JSONObject.class, JSONObject.class, File.class, String.class,
                    long.class, long.class, ModelStore.Progress.class, AtomicBoolean.class);
            fetch.setAccessible(true);
            invoke(fetch, model, manifest, smallFile, folder, source, 0L, smallFile.getLong("size"),
                    null, new AtomicBoolean(false));
            File downloaded = new File(folder, smallFile.getString("name"));
            Method verify = ModelStore.class.getDeclaredMethod("verify", File.class, JSONObject.class, AtomicBoolean.class);
            verify.setAccessible(true);
            boolean verified = (Boolean) invoke(verify, downloaded, smallFile, new AtomicBoolean(false));
            result.put("small_file", smallFile.getString("name"));
            result.put("downloaded_bytes", downloaded.length());
            result.put("hash_verified", verified && (smallFile.has("sha256") || smallFile.has("git_blob_sha1")));
            result.put("verification", verified ? "passed" : "failed");
            if (!verified) throw new IllegalStateException("Downloaded configuration failed verification");
            result.put("ok", true);
        } catch (Throwable error) {
            try {
                result.put("ok", false);
                result.put("error", describe(error));
            } catch (Exception ignored) {
            }
        }
        try {
            result.put("elapsed_ms", System.currentTimeMillis() - began);
        } catch (Exception ignored) {
        }
        return result;
    }

    private static Object invoke(Method method, Object... args) throws Throwable {
        try {
            return method.invoke(null, args);
        } catch (InvocationTargetException error) {
            throw error.getCause() == null ? error : error.getCause();
        }
    }

    private static String describe(Throwable error) {
        return error.getClass().getSimpleName() + ": " + String.valueOf(error.getMessage());
    }
}
