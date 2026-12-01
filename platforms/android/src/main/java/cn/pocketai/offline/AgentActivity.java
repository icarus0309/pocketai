package cn.pocketai.offline;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.util.Pair;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;
import com.alibaba.mnnllm.android.llm.LlmSession;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayInputStream;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Host adapter only: the genuine Pi Agent loop runs in the shared JavaScript bundle. */
public final class AgentActivity extends Activity {
    private static final String ASSET_URL = "file:///android_asset/agent/index.html";
    private static final int MAX_FILE_BYTES = 65536;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private WebView web;
    private File workspace;
    private volatile LlmSession session;
    private volatile String activeRequest = "";
    private String loadedModel = "";
    private String selectedModel = "";
    private final JSONArray trace = new JSONArray();

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        workspace = new File(getFilesDir(), "agent-workspace");
        workspace.mkdirs();
        web = new WebView(this);
        web.setBackgroundColor(0xfff5f7fb);
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setDomStorageEnabled(true);
        web.getSettings().setAllowFileAccess(false);
        web.getSettings().setAllowContentAccess(false);
        web.getSettings().setAllowFileAccessFromFileURLs(false);
        web.getSettings().setAllowUniversalAccessFromFileURLs(false);
        web.addJavascriptInterface(new HostBridge(), "PocketAndroid");
        web.setWebViewClient(new WebViewClient() {
            @Override public void onPageFinished(WebView view, String url) {
                if (!ASSET_URL.equals(url) ||
                        (getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0) return;
                String prompt = getIntent().getStringExtra("agent_test_prompt");
                if (prompt == null) return;
                String script = "(()=>{let n=0;function start(){const app=window.PocketAIAgent;"
                        + "if(!app||!app.runtime){if(++n<400)return setTimeout(start,50);"
                        + "return PocketAndroid.testComplete(JSON.stringify({status:'error',error:'Pi runtime did not initialize'}));}"
                        + "document.getElementById('new-chat').click();const events=[];"
                        + "const unsub=app.runtime.agent.subscribe(e=>{events.push(JSON.parse(JSON.stringify(e)));"
                        + "if(e.type==='agent_end'){unsub();setTimeout(()=>{const messages=app.runtime.exportMessages();"
                        + "const last=messages.filter(m=>m.role==='assistant').at(-1);"
                        + "PocketAndroid.testComplete(JSON.stringify({status:last?.stopReason==='error'?'error':'ok',"
                        + "piVersion:app.PI_VERSION,messages,events}));},0);}});"
                        + "document.getElementById('input').value=" + JSONObject.quote(prompt) + ";"
                        + "document.getElementById('composer').requestSubmit();}start();})();";
                view.evaluateJavascript(script, null);
            }
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return !request.getUrl().toString().startsWith("file:///android_asset/agent/");
            }
            @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                String scheme = request.getUrl().getScheme();
                if (!"file".equals(scheme)) {
                    return new WebResourceResponse("text/plain", "UTF-8", new ByteArrayInputStream(new byte[0]));
                }
                return null;
            }
        });
        setContentView(web);
        web.loadUrl(ASSET_URL);
    }

    private final class HostBridge {
        @JavascriptInterface public void testComplete(String raw) {
            if ((getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0 || raw == null || raw.length() > 2 * 1024 * 1024) return;
            try {
                JSONObject result = new JSONObject(raw);
                Files.write(new File(getExternalFilesDir(null), "agent-test-result.json").toPath(), result.toString(2).getBytes(StandardCharsets.UTF_8));
            } catch (Exception ignored) { }
        }
        @JavascriptInterface public void postMessage(String raw) {
            if (raw == null || raw.length() > 1024 * 1024) return;
            try {
                JSONObject request = new JSONObject(raw);
                long id = request.getLong("id");
                String method = request.getString("method");
                JSONObject payload = request.optJSONObject("payload");
                if (payload == null) payload = new JSONObject();
                final JSONObject parameters = payload;
                if ("cancel".equals(method)) {
                    String requested = parameters.optString("requestId");
                    LlmSession current = session;
                    if (current != null && (requested.isEmpty() || requested.equals(activeRequest))) current.requestStop();
                    respond(id, new JSONObject().put("cancelled", true), null);
                    return;
                }
                if ("openChat".equals(method)) {
                    worker.execute(() -> {
                        try {
                            if (session != null) session.close();
                            session = null; loadedModel = "";
                            runOnUiThread(() -> startActivity(new Intent(AgentActivity.this, MainActivity.class)));
                            respond(id, new JSONObject().put("opened", true), null);
                        } catch (Exception error) { respond(id, null, error.getMessage()); }
                    });
                    return;
                }
                worker.execute(() -> {
                    try {
                        Object result;
                        if ("capabilities".equals(method)) result = capabilities();
                        else if ("generate".equals(method)) result = generate(parameters);
                        else if ("executeTool".equals(method)) result = executeTool(parameters);
                        else throw new IllegalArgumentException("Unknown host method: " + method);
                        respond(id, result, null);
                    } catch (Throwable error) {
                        respond(id, null, error.getClass().getSimpleName() + ": " + String.valueOf(error.getMessage()));
                    }
                });
            } catch (Throwable error) {
                runOnUiThread(() -> Toast.makeText(AgentActivity.this, "Invalid host request", Toast.LENGTH_SHORT).show());
            }
        }
    }

    private JSONObject capabilities() throws Exception {
        JSONArray installed = new JSONArray();
        File modelBase = new File(getExternalFilesDir(null), "models");
        File[] directories = modelBase.listFiles();
        if (directories != null) {
            Arrays.sort(directories, Comparator.comparing(File::getName));
            for (File folder : directories) {
                if (folder.isDirectory() && folder.getName().matches("[A-Za-z0-9._-]+") &&
                        new File(folder, "config.json").isFile() && new File(folder, "llm.mnn.weight").isFile() &&
                        (new File(folder, ".installed.json").isFile() || new File(folder, ".pocket-installed").isFile())) {
                    installed.put(new JSONObject().put("id", folder.getName()).put("name", folder.getName()).put("installed", true));
                }
            }
        }
        String forced = getIntent().getStringExtra("model_id");
        if (selectedModel.isEmpty()) {
            for (int i = 0; i < installed.length(); i++) {
                String id = installed.getJSONObject(i).getString("id");
                if (selectedModel.isEmpty() || id.equals("qwen3.5-2b-mnn")) selectedModel = id;
            }
            for (int i = 0; i < installed.length(); i++)
                if (installed.getJSONObject(i).getString("id").equals(forced)) selectedModel = forced;
        }
        return new JSONObject().put("platform", "android").put("model", selectedModel)
                .put("ready", installed.length() > 0).put("models", installed)
                .put("workspace", workspace.getAbsolutePath())
                .put("tools", new JSONArray(Arrays.asList("list_files", "read_file", "write_file")))
                .put("harness", "@mariozechner/pi-agent-core@0.73.1");
    }

    private JSONObject generate(JSONObject payload) throws Exception {
        String model = payload.optString("model", selectedModel);
        if (!model.matches("[A-Za-z0-9][A-Za-z0-9._-]{0,150}")) throw new IllegalArgumentException("Invalid model ID");
        File config = new File(getExternalFilesDir(null), "models/" + model + "/config.json");
        if (!config.isFile()) throw new IllegalStateException("Install the model in model management first");
        int maxTokens = Math.min(512, Math.max(32, payload.optInt("max_tokens", 256)));
        long began = System.currentTimeMillis();
        long loadMs = 0;
        if (session == null || !model.equals(loadedModel)) {
            if (session != null) session.close();
            LlmSession candidate = new LlmSession();
            JSONObject overrides = new JSONObject().put("backend_type", "cpu").put("thread_num", 4)
                    .put("memory", "low").put("precision", "low").put("max_new_tokens", maxTokens)
                    .put("max_all_tokens", 4096).put("sampler_type", "greedy").put("reuse_kv", false);
            candidate.load(config.getAbsolutePath(), null, overrides.toString(), "");
            session = candidate;
            loadedModel = model;
            selectedModel = model;
            loadMs = System.currentTimeMillis() - began;
        }
        session.setMaxNewTokens(maxTokens);
        session.reset();
        JSONArray messages = payload.getJSONArray("messages");
        List<Pair<String, String>> history = new ArrayList<>();
        int characters = 0;
        for (int i = 0; i < messages.length(); i++) {
            JSONObject message = messages.getJSONObject(i);
            String role = message.getString("role");
            String content = textContent(message.opt("content"));
            if ("assistant".equals(role) && message.has("tool_calls")) {
                JSONArray calls = message.getJSONArray("tool_calls");
                for (int c = 0; c < calls.length(); c++) {
                    JSONObject fn = calls.getJSONObject(c).getJSONObject("function");
                    Object args = fn.opt("arguments");
                    if (args instanceof String) args = new JSONObject((String) args);
                    content += "\n<tool_call>" + new JSONObject().put("name", fn.getString("name"))
                            .put("arguments", args).toString() + "</tool_call>";
                }
            }
            if ("tool".equals(role)) { role = "user"; content = "<tool_response>\n" + content + "\n</tool_response>"; }
            if (!role.equals("system") && !role.equals("user") && !role.equals("assistant"))
                throw new IllegalArgumentException("Unsupported message role");
            characters += content.length();
            if (characters > 24000) throw new IllegalArgumentException("Conversation is too long for the mobile test model; start a new task");
            history.add(new Pair<>(role, content));
        }
        if (history.isEmpty()) throw new IllegalArgumentException("Messages are empty");
        activeRequest = payload.optString("requestId");
        StringBuilder text = new StringBuilder();
        HashMap<String, Object> metrics;
        try { metrics = session.submitHistory(history, fragment -> {
            if (fragment != null) text.append(fragment);
            // A complete tool call is a generation boundary, not a second local Agent loop.
            int opening = text.indexOf("<tool_call>");
            int closing = text.indexOf("</tool_call>");
            return opening >= 0 && closing > opening && text.indexOf("<tool_call>", opening + 1) < 0;
        }); }
        finally { activeRequest = ""; }
        JSONObject result = new JSONObject().put("text", text.toString()).put("model", model)
                .put("elapsed_ms", System.currentTimeMillis() - began).put("load_ms", loadMs)
                .put("metrics", new JSONObject(metrics));
        record("generate", new JSONObject().put("messages", messages).put("result", result));
        return result;
    }

    private static String textContent(Object content) throws Exception {
        if (content == null || content == JSONObject.NULL) return "";
        if (content instanceof String) return (String) content;
        if (content instanceof JSONArray) {
            StringBuilder result = new StringBuilder();
            JSONArray blocks = (JSONArray) content;
            for (int i = 0; i < blocks.length(); i++) {
                JSONObject part = blocks.getJSONObject(i);
                if (!"text".equals(part.optString("type"))) throw new IllegalArgumentException("Agent currently accepts text; use local chat for media");
                result.append(part.getString("text"));
            }
            return result.toString();
        }
        throw new IllegalArgumentException("Unsupported message content");
    }

    private File resolveWorkspace(String path) throws Exception {
        if (path == null || path.indexOf('\0') >= 0 || new File(path).isAbsolute()) throw new IllegalArgumentException("Use a relative workspace path");
        File result = new File(workspace, path).getCanonicalFile();
        String base = workspace.getCanonicalPath();
        if (!result.getPath().equals(base) && !result.getPath().startsWith(base + File.separator))
            throw new SecurityException("Path leaves the agent workspace");
        return result;
    }

    private JSONObject executeTool(JSONObject payload) throws Exception {
        String name = payload.getString("name");
        JSONObject args = payload.getJSONObject("args");
        JSONObject result;
        try {
            File target = resolveWorkspace(args.optString("path", "."));
            if ("list_files".equals(name)) {
                if (!target.isDirectory()) throw new IllegalArgumentException("Directory does not exist");
                File[] children = target.listFiles();
                JSONArray entries = new JSONArray();
                if (children != null) {
                    Arrays.sort(children, Comparator.comparing(File::getName));
                    for (int i = 0; i < Math.min(children.length, 200); i++) {
                        File child = children[i];
                        resolveWorkspace(workspace.toPath().relativize(child.toPath()).toString());
                        entries.put(new JSONObject().put("name", child.getName()).put("type", child.isDirectory() ? "directory" : "file").put("bytes", child.length()));
                    }
                }
                result = new JSONObject().put("entries", entries);
            } else if ("read_file".equals(name)) {
                if (!target.isFile() || target.length() > MAX_FILE_BYTES) throw new IllegalArgumentException("File is missing or larger than 64 KiB");
                byte[] bytes = Files.readAllBytes(target.toPath());
                if (bytes.length > MAX_FILE_BYTES) throw new IllegalArgumentException("File is larger than 64 KiB");
                result = new JSONObject().put("path", args.getString("path")).put("content", new String(bytes, StandardCharsets.UTF_8)).put("bytes", bytes.length);
            } else if ("write_file".equals(name)) {
                byte[] bytes = args.getString("content").getBytes(StandardCharsets.UTF_8);
                if (bytes.length > MAX_FILE_BYTES || target.equals(workspace)) throw new IllegalArgumentException("Invalid file or content larger than 64 KiB");
                File parent = target.getParentFile();
                if (!parent.isDirectory() && !parent.mkdirs()) throw new IllegalStateException("Cannot create parent directory");
                File temporary = new File(parent, ".pocketai-" + UUID.randomUUID() + ".tmp");
                Files.write(temporary.toPath(), bytes);
                Files.move(temporary.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING);
                result = new JSONObject().put("path", args.getString("path")).put("bytes", bytes.length);
            } else throw new IllegalArgumentException("Unknown workspace tool");
            result = new JSONObject().put("ok", true).put("result", result);
        } catch (Exception error) { result = new JSONObject().put("ok", false).put("error", error.getMessage()); }
        record("tool", new JSONObject().put("name", name).put("args", args).put("result", result));
        return result;
    }

    private void record(String kind, JSONObject data) {
        if ((getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0) return;
        try {
            trace.put(new JSONObject().put("kind", kind).put("timestamp_ms", System.currentTimeMillis()).put("data", data));
            JSONObject report = new JSONObject().put("harness", "pi-agent-core@0.73.1").put("model", loadedModel).put("events", trace);
            Files.write(new File(getExternalFilesDir(null), "agent-host-trace.json").toPath(), report.toString(2).getBytes(StandardCharsets.UTF_8));
        } catch (Exception ignored) { }
    }

    private void respond(long id, Object result, String error) {
        try {
            JSONObject envelope = new JSONObject();
            if (error == null) envelope.put("result", result); else envelope.put("error", error);
            String js = "window.PocketAIBridge&&window.PocketAIBridge.resolve(" + id + "," + envelope.toString() + ");";
            runOnUiThread(() -> { if (web != null) web.evaluateJavascript(js, null); });
        } catch (Exception ignored) { }
    }

    @Override protected void onDestroy() {
        LlmSession current = session;
        if (current != null) current.requestStop();
        worker.execute(() -> { if (session != null) session.close(); session = null; });
        worker.shutdown();
        if (web != null) { web.removeJavascriptInterface("PocketAndroid"); web.destroy(); web = null; }
        super.onDestroy();
    }
}
