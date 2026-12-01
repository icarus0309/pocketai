package cn.pocketai.offline;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.os.SystemClock;

import com.alibaba.mnnllm.android.llm.LlmSession;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** Verifies live multi-turn context and role-aware restoration without opening an Activity. */
public final class ConversationInstrumentation extends Instrumentation {
    private static final String EXPECTED_CODE = "星河47";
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
        new Thread(this::runConversation, "PocketAI-conversation-smoke").start();
    }

    private void runConversation() {
        JSONObject report = new JSONObject();
        Bundle output = new Bundle();
        LlmSession session = null;
        File reportFile = null;
        int resultCode = Activity.RESULT_CANCELED;
        long began = SystemClock.elapsedRealtime();
        try {
            Context context = getTargetContext();
            File external = context.getExternalFilesDir(null);
            if (external == null) external = context.getFilesDir();
            reportFile = new File(external, "conversation-smoke.json");
            String configPath = arguments.getString("config");
            String modelName = arguments.getString("model", "Qwen3.5-0.8B-MNN");
            if (configPath == null || configPath.isEmpty()) {
                ModelStore.Model selected = null;
                for (ModelStore.Model model : ModelStore.catalog(context)) {
                    if (modelName.equals(model.id) || modelName.equals(model.name)) {
                        selected = model;
                        break;
                    }
                }
                if (selected == null) throw new IllegalArgumentException("Unknown model: " + modelName);
                if (!ModelStore.installed(context, selected)) {
                    throw new IllegalStateException("The selected model is not installed");
                }
                ModelStore.download(context, selected, "auto", null,
                        new java.util.concurrent.atomic.AtomicBoolean(false));
                report.put("installed_model_reverified", true);
                configPath = new File(ModelStore.root(context, selected), "config.json").getAbsolutePath();
            }
            report.put("model", modelName);
            report.put("config", configPath);
            report.put("backend", "cpu");
            report.put("expected_code", EXPECTED_CODE);
            report.put("timestamp_ms", System.currentTimeMillis());
            report.put("device", android.os.Build.MANUFACTURER + " " + android.os.Build.MODEL);
            JSONArray rounds = new JSONArray();
            report.put("rounds", rounds);
            List<String[]> history = new ArrayList<>();
            JSONObject overrides = new JSONObject();
            overrides.put("backend_type", "cpu");
            overrides.put("thread_num", 4);
            overrides.put("precision", "low");
            overrides.put("memory", "low");
            overrides.put("max_new_tokens", 128);
            String overrideJson = overrides.toString();

            long loadBegan = SystemClock.elapsedRealtime();
            session = new LlmSession();
            session.load(configPath, history, overrideJson, "");
            report.put("initial_load_ms", SystemClock.elapsedRealtime() - loadBegan);

            String firstPrompt = "请记住一个代号：星河47。请只回复“记住了”，不要解释。";
            String firstAnswer = generateRound(session, firstPrompt, "remember", rounds);
            history.add(new String[]{"user", firstPrompt});
            history.add(new String[]{"assistant", firstAnswer});

            String secondPrompt = "刚才让你记住的代号是什么？只输出代号。";
            String secondAnswer = generateRound(session, secondPrompt, "same_session_recall", rounds);
            boolean sameSessionContains = secondAnswer.contains(EXPECTED_CODE);
            report.put("same_session_contains_code", sameSessionContains);
            history.add(new String[]{"user", secondPrompt});
            history.add(new String[]{"assistant", secondAnswer});

            session.close();
            session = null;
            loadBegan = SystemClock.elapsedRealtime();
            session = new LlmSession();
            session.load(configPath, history, overrideJson, "");
            report.put("restored_load_ms", SystemClock.elapsedRealtime() - loadBegan);
            report.put("restored_history_messages", history.size());

            String restoredPrompt = "请回忆我们此前约定的代号，只输出代号。";
            String restoredAnswer = generateRound(session, restoredPrompt, "restored_session_recall", rounds);
            boolean restoredContains = restoredAnswer.contains(EXPECTED_CODE);
            report.put("restored_session_contains_code", restoredContains);
            boolean passed = sameSessionContains && restoredContains;
            report.put("status", passed ? "passed" : "failed");
            resultCode = passed ? Activity.RESULT_OK : Activity.RESULT_CANCELED;
        } catch (Throwable error) {
            try {
                report.put("status", "error");
                report.put("error", error.getClass().getSimpleName() + ": " + String.valueOf(error.getMessage()));
            } catch (Exception ignored) {
            }
        } finally {
            if (session != null) {
                try {
                    session.close();
                } catch (Throwable error) {
                    try {
                        report.put("release_error", error.getClass().getSimpleName() + ": " + error.getMessage());
                    } catch (Exception ignored) {
                    }
                    resultCode = Activity.RESULT_CANCELED;
                }
            }
        }
        try {
            report.put("elapsed_ms", SystemClock.elapsedRealtime() - began);
            if (reportFile == null) {
                File external = getTargetContext().getExternalFilesDir(null);
                if (external == null) external = getTargetContext().getFilesDir();
                reportFile = new File(external, "conversation-smoke.json");
            }
            try (FileOutputStream stream = new FileOutputStream(reportFile)) {
                stream.write(report.toString(2).getBytes(StandardCharsets.UTF_8));
            }
            output.putString("report_path", reportFile.getAbsolutePath());
        } catch (Throwable error) {
            output.putString("report_write_error", error.getClass().getSimpleName() + ": " + error.getMessage());
            resultCode = Activity.RESULT_CANCELED;
        }
        output.putString("status", report.optString("status", "error"));
        output.putString("report_json", report.toString());
        finish(resultCode, output);
    }

    private String generateRound(LlmSession session, String prompt, String name, JSONArray rounds) throws Exception {
        JSONObject round = new JSONObject();
        round.put("name", name);
        round.put("prompt", prompt);
        rounds.put(round);
        StringBuilder answer = new StringBuilder();
        long began = SystemClock.elapsedRealtime();
        long[] firstToken = {0};
        session.generate(prompt, fragment -> {
            if (fragment != null) {
                if (firstToken[0] == 0) firstToken[0] = SystemClock.elapsedRealtime();
                answer.append(fragment);
            }
            return false;
        });
        String text = answer.toString();
        round.put("answer", text);
        round.put("contains_code", text.contains(EXPECTED_CODE));
        round.put("elapsed_ms", SystemClock.elapsedRealtime() - began);
        round.put("first_token_ms", firstToken[0] == 0 ? JSONObject.NULL : firstToken[0] - began);
        return text;
    }
}
