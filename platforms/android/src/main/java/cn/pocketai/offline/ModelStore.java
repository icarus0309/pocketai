package cn.pocketai.offline;

import android.content.Context;
import android.app.ActivityManager;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.*;

/** Downloads engine-compatible MNN artifacts. It never executes repository code. */
public final class ModelStore {
    private ModelStore() {}
    public static final class Model {
        public String id, name, hfRepo, msRepo;
        public long bytes;
        public boolean vision;
        public float parameters;
        public String toString() { return name; }
    }
    public interface Progress { void update(String message, int percent); }
    private static final String MARKER = ".installed.json";
    private static final String MANIFEST = ".manifest.json";
    private static final String CUSTOM = "custom-models.json";
    private static final Pattern PARAMS = Pattern.compile("(?i)([0-9]+(?:\\.[0-9]+)?)B(?:[-_]|$)");

    public static List<Model> catalog(Context context) throws Exception {
        JSONObject market;
        try (InputStream in = context.getAssets().open("model_market.json")) {
            market = new JSONObject(readText(in));
        }
        JSONArray items = market.getJSONArray("models");
        List<Model> out = new ArrayList<>();
        for (int i = 0; i < items.length(); i++) {
            JSONObject j = items.getJSONObject(i);
            String name = j.optString("modelName");
            JSONObject sources = j.optJSONObject("sources");
            if (sources == null || name.isEmpty() || !name.endsWith("-MNN")) continue;
            JSONArray tags = j.optJSONArray("tags");
            String allTags = tags == null ? "" : tags.toString();
            if (allTags.contains("ImageGen") || allTags.contains("AudioGen")) continue;
            Model m = new Model();
            m.name = name;
            m.id = name.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9._-]", "-");
            m.hfRepo = sources.optString("HuggingFace");
            m.msRepo = sources.optString("ModelScope");
            if (m.hfRepo.isEmpty() && m.msRepo.isEmpty()) continue;
            m.bytes = j.optLong("file_size", 0);
            m.vision = allTags.contains("Vision");
            Matcher matcher = PARAMS.matcher(name);
            m.parameters = matcher.find() ? Float.parseFloat(matcher.group(1)) : 0f;
            out.add(m);
        }
        File customFile = new File(context.getFilesDir(),CUSTOM);
        if (customFile.isFile()) {
            JSONArray custom = readJson(customFile).optJSONArray("models");
            if (custom != null) for (int i=0;i<custom.length();i++) {
                try {
                    Model added = modelFromJson(custom.getJSONObject(i));
                    validateModel(added);
                    boolean duplicate = false;
                    for (Model known : out) if (known.id.equals(added.id)) { duplicate=true; break; }
                    if (!duplicate) out.add(added);
                } catch (Exception ignored) { /* Ignore invalid individual custom entries. */ }
            }
        }
        File external = context.getExternalFilesDir(null);
        File modelsRoot = new File(external == null ? context.getFilesDir() : external, "models");
        File[] localFolders = modelsRoot.listFiles();
        if (localFolders != null) for (File folder : localFolders) {
            if (!folder.isDirectory() || !new File(folder,".pocket-installed").isFile()) continue;
            boolean alreadyListed = false;
            for (Model known : out) if (known.id.equals(folder.getName())) { alreadyListed = true; break; }
            if (alreadyListed || !folder.getName().matches("[A-Za-z0-9][A-Za-z0-9._-]{0,150}")) continue;
            Model local = new Model();
            local.id = folder.getName(); local.name = "本地 · " + folder.getName();
            local.hfRepo = ""; local.msRepo = "";
            try {
                JSONObject config = readJson(new File(folder,"llm_config.json"));
                local.vision = config.optBoolean("is_visual",false);
                Matcher pm = PARAMS.matcher(folder.getName());
                local.parameters = pm.find() ? Float.parseFloat(pm.group(1)) : 0f;
                File[] children = folder.listFiles();
                if (children != null) for (File f : children) if (f.isFile()) local.bytes += f.length();
                if (installed(context,local)) out.add(local);
            } catch (Exception ignored) {}
        }
        Collections.sort(out, (a,b) -> {
            int rank = Integer.compare(rank(a.name), rank(b.name));
            return rank != 0 ? rank : a.name.compareToIgnoreCase(b.name);
        });
        return out;
    }

    /** Registers an online compatible MNN package, without downloading or executing anything. */
    public static synchronized void register(Context context, Model model) throws Exception {
        validateModel(model);
        if (isOfficial(context,model.id)) throw new IOException("该标识属于内置模型，请使用不同的自定义标识");
        File file = new File(context.getFilesDir(),CUSTOM);
        JSONObject data = file.isFile() ? readJson(file) : new JSONObject().put("version",1);
        JSONArray old = data.optJSONArray("models");
        JSONArray updated = new JSONArray();
        if (old != null) for (int i=0;i<old.length();i++) {
            JSONObject entry=old.optJSONObject(i);
            if (entry != null && !model.id.equals(entry.optString("id"))) updated.put(entry);
        }
        updated.put(modelJson(model));
        data.put("models",updated);
        atomicJson(file,data);
    }

    private static void validateModel(Model model) throws IOException {
        if (model==null || model.id==null || !model.id.matches("[A-Za-z0-9][A-Za-z0-9._-]{0,150}"))
            throw new IOException("模型标识只能包含字母、数字、点、下划线和短横线");
        model.name=model.name==null?model.id:model.name.trim();
        if (model.name.isEmpty() || model.name.length()>200 || model.name.matches("(?s).*[\\p{Cntrl}].*"))
            throw new IOException("模型名称无效");
        model.hfRepo=model.hfRepo==null?"":model.hfRepo.trim();
        model.msRepo=model.msRepo==null?"":model.msRepo.trim();
        if (model.hfRepo.isEmpty() && model.msRepo.isEmpty()) throw new IOException("至少填写一个模型仓库：组织名/仓库名");
        if (!model.hfRepo.isEmpty()) validRepo(model.hfRepo);
        if (!model.msRepo.isEmpty()) validRepo(model.msRepo);
        if (model.bytes<0 || Float.isNaN(model.parameters) || Float.isInfinite(model.parameters) || model.parameters<0)
            throw new IOException("模型大小或参数量无效");
    }

    private static boolean isOfficial(Context context,String id) throws Exception {
        JSONObject market;
        try(InputStream in=context.getAssets().open("model_market.json")) { market=new JSONObject(readText(in)); }
        JSONArray models=market.getJSONArray("models");
        for(int i=0;i<models.length();i++) {
            String modelName=models.getJSONObject(i).optString("modelName");
            if (id.equals(modelName.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9._-]","-"))) return true;
        }
        return false;
    }

    private static JSONObject modelJson(Model m) throws Exception {
        return new JSONObject().put("id",m.id).put("name",m.name).put("hfRepo",m.hfRepo)
                .put("msRepo",m.msRepo).put("bytes",m.bytes).put("vision",m.vision).put("parameters",m.parameters);
    }
    private static Model modelFromJson(JSONObject j) {
        Model m=new Model();m.id=j.optString("id");m.name=j.optString("name");
        m.hfRepo=j.optString("hfRepo");m.msRepo=j.optString("msRepo");
        m.bytes=j.optLong("bytes",0);m.vision=j.optBoolean("vision",false);
        m.parameters=(float)j.optDouble("parameters",0);return m;
    }
    private static int rank(String name) {
        String[] first = {"Qwen3.5-0.8B-MNN", "Qwen3.5-2B-MNN", "Qwen3.5-4B-MNN", "Qwen3.5-9B-MNN"};
        for (int i = 0; i < first.length; i++) if (first[i].equals(name)) return i;
        return name.contains("Distill") || name.contains("distill") ? 100 : 20;
    }

    public static File root(Context context, Model model) {
        if (model.id == null || !model.id.matches("[A-Za-z0-9][A-Za-z0-9._-]{0,150}"))
            throw new IllegalArgumentException("无效模型标识");
        File external = context.getExternalFilesDir(null);
        File base = new File(external == null ? context.getFilesDir() : external, "models");
        File result = new File(base,model.id);
        try {
            if (!result.getCanonicalPath().startsWith(base.getCanonicalPath()+File.separator))
                throw new IllegalArgumentException("模型目录越界");
        } catch (IOException e) { throw new IllegalArgumentException("无效模型目录",e); }
        return result;
    }

    /** Fast integrity check for UI: completion marker plus every installed file and its size. */
    public static boolean installed(Context context, Model model) {
        try {
            File folder = root(context, model);
            if (new File(folder,".pocket-installed").isFile() && validLocalBundle(folder,model.vision)) return true;
            JSONObject manifest = readJson(new File(folder, MARKER));
            if (!model.id.equals(manifest.optString("modelId"))) return false;
            JSONArray files = manifest.getJSONArray("files");
            validateRequired(files, model.vision);
            for (int i = 0; i < files.length(); i++) {
                JSONObject entry = files.getJSONObject(i);
                File f = child(folder, entry.getString("name"));
                if (!f.isFile() || f.length() != entry.getLong("size")) return false;
            }
            return true;
        } catch (Exception ignored) { return false; }
    }

    private static boolean validLocalBundle(File folder,boolean vision) throws Exception {
        JSONObject config = readJson(child(folder,"config.json"));
        JSONObject llmConfig = readJson(child(folder,"llm_config.json"));
        File graph = child(folder,config.optString("llm_model","llm.mnn"));
        if (!graph.isFile() || graph.length() < 64) return false;
        String weightName = config.optString("llm_weight","llm.mnn.weight");
        File weight = child(folder,weightName);
        if (!weight.isFile() || weight.length() < 64) return false;
        boolean tokenizer = false;
        for (String candidate : new String[]{"tokenizer.txt","tokenizer.mtok","tokenizer.json"})
            if (child(folder,candidate).isFile() && child(folder,candidate).length() > 0) tokenizer = true;
        if (!tokenizer) return false;
        if (vision || llmConfig.optBoolean("is_visual",false)) {
            File visual = child(folder,"visual.mnn");
            if (!visual.isFile() || visual.length()<64) return false;
            File visualWeight = child(folder,"visual.mnn.weight");
            if (!visualWeight.isFile() || visualWeight.length()<64) return false;
        }
        return true;
    }

    public static synchronized void download(Context context, Model model, String source,
                                               Progress progress, AtomicBoolean cancel) throws Exception {
        validateModel(model);
        if (cancel == null) cancel = new AtomicBoolean(false);
        String requested = source == null ? "auto" : source.toLowerCase(Locale.ROOT);
        if (!Arrays.asList("auto", "hf", "ms").contains(requested)) throw new IOException("未知下载源");
        File folder = root(context, model);
        if (!folder.isDirectory() && !folder.mkdirs()) throw new IOException("无法创建模型目录");
        checkCancel(cancel);
        JSONObject manifest = pinnedManifest(context, model);
        if (manifest != null) manifest.put("source", requested.equals("ms") ? "ms" : "hf");
        File cache = new File(folder, MANIFEST);
        if (manifest == null && cache.isFile()) {
            try {
                JSONObject cached = readJson(cache);
                if (model.id.equals(cached.optString("modelId"))) {
                    validateRequired(cached.getJSONArray("files"), model.vision);
                    manifest = cached;
                }
            } catch (Exception ignored) {}
        }
        if (manifest == null) {
            notify(progress, "读取模型文件清单…", 0);
            Exception firstError = null;
            if (!requested.equals("ms") && !model.hfRepo.isEmpty()) {
                try { manifest = hfManifest(model, cancel); }
                catch (Exception e) { firstError = e; }
            }
            if (manifest == null && !requested.equals("hf") && !model.msRepo.isEmpty()) {
                checkCancel(cancel);
                notify(progress, "正在读取 ModelScope 文件清单…", 0);
                try { manifest = msManifest(model, cancel); }
                catch (Exception e) { if (firstError != null) e.addSuppressed(firstError); throw e; }
            }
            if (manifest == null) throw new IOException("无法获取兼容模型清单", firstError);
            validateRequired(manifest.getJSONArray("files"), model.vision);
            atomicJson(cache, manifest);
        }
        JSONArray files = manifest.getJSONArray("files");
        long total = 0;
        for (int i = 0; i < files.length(); i++) total = Math.addExact(total,files.getJSONObject(i).getLong("size"));
        if (total <= 0) throw new IOException("模型清单为空");
        ActivityManager manager=(ActivityManager)context.getSystemService(Context.ACTIVITY_SERVICE);
        ActivityManager.MemoryInfo memoryInfo=new ActivityManager.MemoryInfo();
        if (manager==null) throw new IOException("无法读取设备内存，暂不下载模型");
        manager.getMemoryInfo(memoryInfo);
        if (memoryInfo.totalMem<=0 || total>(long)(memoryInfo.totalMem*0.70d))
            throw new IOException("模型文件超过设备物理内存的70%，已阻止下载；请选更小的量化模型");
        boolean hasVisual=false;
        for (int i=0;i<files.length();i++) if ("visual.mnn".equals(files.getJSONObject(i).getString("name"))) hasVisual=true;
        if (hasVisual) model.vision=true;
        validateRequired(files,model.vision);
        model.bytes=total;
        if (!isOfficial(context,model.id)) register(context,model);
        long existing = 0;
        for (int i = 0; i < files.length(); i++) {
            JSONObject f = files.getJSONObject(i);
            File local = child(folder, f.getString("name"));
            if (local.isFile() && local.length() == f.getLong("size")) existing += local.length();
        }
        if (folder.getUsableSpace() < total - existing + 128L * 1024 * 1024)
            throw new IOException("剩余存储不足，请清理空间后重试");
        // Validate tiny MNN metadata before downloading the large binary weights.
        notify(progress,"检查 MNN 配置兼容性…",0);
        for (int i=0;i<files.length();i++) {
            JSONObject entry=files.getJSONObject(i);
            if (!entry.getString("name").equals("config.json") && !entry.getString("name").equals("llm_config.json")) continue;
            if (entry.getLong("size")>1024*1024) throw new IOException("模型配置文件异常大");
            if (!verify(child(folder,entry.getString("name")),entry,cancel))
                fetchWithFallback(model,manifest,entry,folder,requested,0,total,progress,cancel);
        }
        validateMetadata(folder,files,model.vision);
        long complete = 0;
        for (int i = 0; i < files.length(); i++) {
            checkCancel(cancel);
            JSONObject entry = files.getJSONObject(i);
            String name = entry.getString("name");
            File target = child(folder, name);
            long size = entry.getLong("size");
            if (verify(target, entry, cancel)) {
                complete += size;
                notify(progress, "已校验 " + name, percent(complete,total));
                continue;
            }
            fetchWithFallback(model,manifest,entry,folder,requested,complete,total,progress,cancel);
            complete += size;
            notify(progress, "已下载并校验 " + name, percent(complete,total));
        }
        atomicJson(new File(folder, MARKER), manifest);
        notify(progress, "模型已就绪，可离线使用", 100);
    }

    /** Checked-in compatibility pins prevent a remote main update changing the tokenizer/graph format. */
    private static JSONObject pinnedManifest(Context context, Model model) throws Exception {
        if (!model.id.equals("qwen3.5-0.8b-mnn") && !model.id.equals("qwen3.5-2b-mnn")) return null;
        try (InputStream input = context.getAssets().open("model-registry/" + model.id + ".json")) {
            JSONObject manifest = new JSONObject(readText(input));
            if (!model.id.equals(manifest.getString("modelId"))) throw new IOException("Pinned model ID mismatch");
            validateRequired(manifest.getJSONArray("files"), model.vision);
            return manifest;
        }
    }

    private static void validateMetadata(File folder,JSONArray files,boolean vision) throws Exception {
        JSONObject config=readJson(child(folder,"config.json"));
        JSONObject llm=readJson(child(folder,"llm_config.json"));
        if (!"llm.mnn".equals(config.optString("llm_model","llm.mnn"))
                || !"llm.mnn.weight".equals(config.optString("llm_weight","llm.mnn.weight")))
            throw new IOException("该包使用了首版尚不支持的 MNN 模型文件布局");
        if (llm.optInt("hidden_size",0)<=0 || llm.optString("model_type").trim().isEmpty())
            throw new IOException("缺少有效的 MNN llm_config 元数据；不能直接使用原始 Transformers 权重");
        if (llm.optBoolean("is_visual",false) && !vision) throw new IOException("视觉模型缺少完整视觉文件");
        for (String key:new String[]{"llm_model","llm_weight","tokenizer_file","visual_model","visual_weight"}) {
            if (config.has(key)) child(folder,config.getString(key));
        }
        if (config.has("base_dir") && !config.optString("base_dir").isEmpty()
                && !".".equals(config.optString("base_dir")) && !"./".equals(config.optString("base_dir")))
            throw new IOException("在线模型包不允许指定外部 base_dir");
        if (config.has("external_weight_path") && !config.optString("external_weight_path").isEmpty())
            throw new IOException("在线模型包不允许指定外部权重路径");
        validateRequired(files,vision);
    }

    private static void fetchWithFallback(Model model,JSONObject manifest,JSONObject entry,File folder,
                                           String requested,long complete,long total,Progress progress,
                                           AtomicBoolean cancel) throws Exception {
        String primary=requested.equals("auto")?manifest.getString("source"):requested;
        String secondary=primary.equals("hf")?"ms":"hf";
        try { fetchFile(model,manifest,entry,folder,primary,complete,total,progress,cancel); }
        catch(Exception first) {
            checkCancel(cancel);
            if (!requested.equals("auto")) throw first;
            notify(progress,"当前源失败，切换来源并重新校验 "+entry.getString("name"),percent(complete,total));
            try { fetchFile(model,manifest,entry,folder,secondary,complete,total,progress,cancel); }
            catch(Exception second) { second.addSuppressed(first);throw second; }
        }
    }

    private static JSONObject hfManifest(Model m, AtomicBoolean cancel) throws Exception {
        validRepo(m.hfRepo);
        JSONObject info = new JSONObject(getText("https://huggingface.co/api/models/" + m.hfRepo + "/revision/main",cancel));
        String rev = info.getString("sha");
        if (!rev.matches("[0-9a-fA-F]{40,64}")) throw new IOException("HF 返回无效版本");
        JSONArray tree = new JSONArray(getText("https://huggingface.co/api/models/" + m.hfRepo + "/tree/" + rev + "?recursive=true&limit=1000",cancel));
        JSONArray files = new JSONArray();
        for (int i = 0; i < tree.length(); i++) {
            JSONObject x = tree.getJSONObject(i);
            String name = x.optString("path");
            if (!wanted(name) || x.optString("type").equals("directory")) continue;
            JSONObject f = new JSONObject().put("name",name).put("size",x.getLong("size"));
            JSONObject lfs = x.optJSONObject("lfs");
            if (lfs != null && !lfs.optString("oid").isEmpty()) f.put("sha256", lfs.getString("oid"));
            else if (x.optString("oid").matches("[a-fA-F0-9]{40}")) f.put("git_blob_sha1",x.getString("oid"));
            files.put(f);
        }
        return new JSONObject().put("modelId",m.id).put("source","hf").put("revision",rev).put("files",files);
    }

    private static JSONObject msManifest(Model m, AtomicBoolean cancel) throws Exception {
        validRepo(m.msRepo);
        // Root= is required by ModelScope; omitting it can return HTTP 403.
        JSONObject response = new JSONObject(getText("https://modelscope.cn/api/v1/models/" + m.msRepo + "/repo/files?Revision=master&Recursive=true&Root=",cancel));
        if (!response.optBoolean("Success", response.optInt("Code") == 200)) throw new IOException("ModelScope：" + response.optString("Message"));
        JSONArray tree = response.getJSONObject("Data").getJSONArray("Files");
        JSONArray files = new JSONArray();
        for (int i = 0; i < tree.length(); i++) {
            JSONObject x = tree.getJSONObject(i);
            String name = x.optString("Path");
            if (!wanted(name) || x.optString("Type").equals("tree")) continue;
            JSONObject f = new JSONObject().put("name",name).put("size",x.getLong("Size"));
            String hash = x.optString("Sha256");
            if (hash.matches("[a-fA-F0-9]{64}")) f.put("sha256",hash.toLowerCase(Locale.ROOT));
            String fileRevision = x.optString("Revision");
            if (fileRevision.matches("[a-fA-F0-9]{40,64}")) f.put("msRevision",fileRevision);
            files.put(f);
        }
        return new JSONObject().put("modelId",m.id).put("source","ms").put("revision","master").put("files",files);
    }

    private static void fetchFile(Model m, JSONObject manifest, JSONObject entry, File folder,
                                  String source, long complete, long total, Progress progress,
                                  AtomicBoolean cancel) throws Exception {
        String repo = source.equals("hf") ? m.hfRepo : m.msRepo;
        validRepo(repo);
        String name = entry.getString("name");
        String rev = source.equals("hf") && manifest.getString("source").equals("hf") ? manifest.getString("revision")
                : source.equals("ms") && manifest.getString("source").equals("ms") ? entry.optString("msRevision","master") : "main";
        if (source.equals("ms") && rev.equals("main")) rev = "master";
        String url = (source.equals("hf") ? "https://huggingface.co/" : "https://modelscope.cn/models/")
                + repo + "/resolve/" + rev + "/" + pathEncode(name);
        JSONObject pinnedUrls = entry.optJSONObject("urls");
        if (pinnedUrls != null && !pinnedUrls.optString(source).isEmpty()) {
            String pinned = pinnedUrls.getString(source);
            String requiredPrefix = (source.equals("hf") ? "https://huggingface.co/" : "https://modelscope.cn/models/") + repo + "/resolve/";
            if (!pinned.startsWith(requiredPrefix)) throw new IOException("Pinned model URL is outside its registered source");
            url = pinned;
        }
        File target = child(folder,name);
        File part = child(folder,name + "." + source + ".part");
        File partMeta = child(folder,name + "." + source + ".part.json");
        String identity = url + "|" + entry.toString();
        boolean samePart = false;
        if (partMeta.isFile()) try { samePart = identity.equals(readJson(partMeta).optString("identity")); } catch (Exception ignored) {}
        if (!samePart) {
            if (part.exists() && !part.delete()) throw new IOException("无法重建下载临时文件");
            atomicJson(partMeta,new JSONObject().put("identity",identity));
        }
        if (part.length() > entry.getLong("size")) {
            if (!part.delete()) throw new IOException("无法清理无效临时文件");
        }
        long offset = part.length();
        if (offset < entry.getLong("size")) {
            HttpURLConnection connection = open(url);
            if (offset > 0) connection.setRequestProperty("Range","bytes=" + offset + "-");
            int status = connection.getResponseCode();
            if (status != 200 && status != 206) { connection.disconnect(); throw new IOException(source + " 下载 HTTP " + status); }
            if (status == 206) {
                String range = connection.getHeaderField("Content-Range");
                if (range == null || !range.startsWith("bytes " + offset + "-")) { connection.disconnect(); throw new IOException("下载源返回了错误分片位置"); }
            } else offset = 0;
            try (InputStream in = connection.getInputStream(); FileOutputStream out = new FileOutputStream(part,offset > 0)) {
                byte[] buffer = new byte[128*1024];
                int n; long done = offset; long lastNotify = 0;
                while ((n=in.read(buffer))!=-1) {
                    checkCancel(cancel);
                    if (done + n > entry.getLong("size")) throw new IOException("下载文件超过预期大小");
                    out.write(buffer,0,n); done += n;
                    long now = System.currentTimeMillis();
                    if (now-lastNotify > 250) {
                        notify(progress, (source.equals("hf")?"Hugging Face":"ModelScope") + " · " + name + " · " + (done/1048576) + "/" + (entry.getLong("size")/1048576) + " MB",percent(complete+done,total));
                        lastNotify=now;
                    }
                }
            } finally { connection.disconnect(); }
        }
        if (part.length()!=entry.getLong("size"))
            throw new IOException("下载中断，已保留进度，可重试续传：" + name);
        if (!verify(part,entry,cancel)) {
            // A failed mirror must never poison a later resume or be mixed with another source.
            part.delete(); partMeta.delete();
            throw new IOException("文件完整性校验失败：" + name);
        }
        if (target.exists() && !target.delete()) throw new IOException("无法替换模型文件");
        if (!part.renameTo(target)) throw new IOException("无法完成模型文件安装");
        partMeta.delete();
    }

    private static boolean verify(File file, JSONObject entry, AtomicBoolean cancel) throws Exception {
        if (!file.isFile() || file.length()!=entry.getLong("size")) return false;
        String sha = entry.optString("sha256");
        String git = entry.optString("git_blob_sha1");
        if (!sha.isEmpty()) return sha.equalsIgnoreCase(digest(file,"SHA-256",false,cancel));
        if (!git.isEmpty()) return git.equalsIgnoreCase(digest(file,"SHA-1",true,cancel));
        // Unknown hashes are explicitly represented in the marker. Size is the only check available.
        return true;
    }
    private static String digest(File f, String algo, boolean gitBlob, AtomicBoolean cancel) throws Exception {
        MessageDigest md = MessageDigest.getInstance(algo);
        if (gitBlob) md.update(("blob " + f.length() + "\0").getBytes(StandardCharsets.UTF_8));
        try (InputStream in = new FileInputStream(f)) {
            byte[] buffer=new byte[128*1024]; int n;
            while ((n=in.read(buffer))!=-1) { checkCancel(cancel); md.update(buffer,0,n); }
        }
        StringBuilder hex=new StringBuilder();
        for (byte b:md.digest()) hex.append(String.format(Locale.ROOT,"%02x",b & 255));
        return hex.toString();
    }
    private static boolean wanted(String name) {
        if (name.isEmpty() || name.startsWith(".") || name.contains("/") || name.contains("\\")) return false;
        return name.equals("config.json") || name.equals("llm_config.json") || name.equals("tokenizer.txt")
                || name.equals("tokenizer.mtok") || name.equals("tokenizer.json") || name.equals("tokenizer_config.json")
                || name.equals("embeddings_bf16.bin") || name.equals("LICENSE") || name.equals("LICENSE.txt")
                || name.matches("(?:llm|visual|audio|embedding|lm)[A-Za-z0-9_.-]*\\.mnn(?:\\.weight)?");
    }
    private static void validateRequired(JSONArray files, boolean vision) throws Exception {
        Set<String> names=new HashSet<>();
        if (files.length()>100) throw new IOException("模型文件数量异常");
        for(int i=0;i<files.length();i++) {
            JSONObject f=files.getJSONObject(i); String name=f.getString("name");
            if(!wanted(name) || !names.add(name) || f.getLong("size")<=0) throw new IOException("无效模型文件清单");
        }
        if(!names.contains("config.json") || !names.contains("llm.mnn") || !names.contains("llm.mnn.weight") || !names.contains("llm_config.json")
                || !(names.contains("tokenizer.txt") || names.contains("tokenizer.mtok") || names.contains("tokenizer.json")))
            throw new IOException("仓库不是完整的兼容 MNN 模型包");
        if(vision && (!names.contains("visual.mnn") || !names.contains("visual.mnn.weight"))) throw new IOException("模型缺少完整视觉编码器");
    }
    private static File child(File root,String relative) throws IOException {
        if(relative.isEmpty() || relative.contains("/") || relative.contains("\\") || relative.equals(".") || relative.equals(".."))
            throw new IOException("不安全的模型文件路径");
        File out=new File(root,relative);
        if(!out.getCanonicalPath().startsWith(root.getCanonicalPath()+File.separator)) throw new IOException("模型路径越界");
        return out;
    }
    private static void validRepo(String repo) throws IOException {
        if(repo==null || !repo.matches("[A-Za-z0-9._-]+/[A-Za-z0-9._-]+")) throw new IOException("下载源无效或缺失");
        for (String part:repo.split("/")) if (part.equals(".") || part.equals("..")) throw new IOException("下载源路径无效");
    }
    private static String pathEncode(String path) throws Exception { return URLEncoder.encode(path,"UTF-8").replace("+","%20"); }
    private static HttpURLConnection open(String url) throws Exception {
        HttpURLConnection c=(HttpURLConnection)new URL(url).openConnection();
        c.setConnectTimeout(10000); c.setReadTimeout(30000);
        c.setRequestProperty("User-Agent","PocketAI-Android/1.0");
        c.setRequestProperty("Accept-Encoding","identity");
        c.setInstanceFollowRedirects(true);
        return c;
    }
    private static String getText(String url,AtomicBoolean cancel) throws Exception {
        checkCancel(cancel); HttpURLConnection c=open(url);
        try {
            int status=c.getResponseCode(); if(status!=200) throw new IOException("获取模型清单 HTTP "+status);
            try(InputStream in=c.getInputStream()) { return readText(in); }
        } finally { c.disconnect(); }
    }
    private static String readText(InputStream in) throws IOException {
        ByteArrayOutputStream out=new ByteArrayOutputStream(); byte[] b=new byte[16384]; int n;
        while((n=in.read(b))!=-1) { if(out.size()+n>16*1024*1024) throw new IOException("元数据过大"); out.write(b,0,n); }
        return new String(out.toByteArray(),StandardCharsets.UTF_8);
    }
    private static JSONObject readJson(File file) throws Exception {
        try(InputStream in=new FileInputStream(file)) { return new JSONObject(readText(in)); }
    }
    private static void atomicJson(File file,JSONObject json) throws Exception {
        File temp=new File(file.getPath()+".tmp");
        try(FileOutputStream out=new FileOutputStream(temp)) { out.write(json.toString(2).getBytes(StandardCharsets.UTF_8)); out.getFD().sync(); }
        if(file.exists()&&!file.delete()) throw new IOException("无法保存下载状态");
        if(!temp.renameTo(file)) throw new IOException("无法完成下载状态保存");
    }
    private static int percent(long done,long total) { return (int)Math.max(0,Math.min(99,done*100/Math.max(1,total))); }
    private static void notify(Progress callback,String message,int percent) { if(callback!=null)callback.update(message,percent); }
    private static void checkCancel(AtomicBoolean cancel) throws InterruptedIOException {
        if(cancel.get() || Thread.currentThread().isInterrupted()) throw new InterruptedIOException("下载已暂停，可稍后继续");
    }
}
