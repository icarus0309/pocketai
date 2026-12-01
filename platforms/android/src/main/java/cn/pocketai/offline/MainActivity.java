package cn.pocketai.offline;

import android.app.Activity;
import android.app.ActivityManager;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.media.ExifInterface;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.os.Bundle;
import android.os.PowerManager;
import android.os.SystemClock;
import android.text.InputType;
import android.util.Log;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import com.alibaba.mnnllm.android.llm.LlmSession;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

public final class MainActivity extends Activity {
    private static final String TAG = "PocketAI";
    private static final int GREEN = 0xff176b55, INK = 0xff192d27, MUTED = 0xff667a70;
    private static final int PICK_IMAGE = 21, PICK_VIDEO = 22, IMPORT_MODEL = 23;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final AtomicBoolean cancelled = new AtomicBoolean(false);
    private final ArrayList<String> pendingImages = new ArrayList<>();
    private final ArrayList<String[]> history = new ArrayList<>();
    private final JSONArray savedMessages = new JSONArray();
    private List<ModelStore.Model> models;
    private ModelStore.Model selected;
    private LlmSession session;
    private LinearLayout messages;
    private ScrollView scroll;
    private TextView status, attachment, modelLabel;
    private EditText input;
    private Button send;
    private ProgressBar progress;
    private boolean busy = false, downloading = false, inferenceReady = false;
    private String backend = "cpu", source = "auto";
    private PowerManager.WakeLock wakeLock;
    private long lastUiUpdate;
    private TextView responseBubble;
    private final StringBuilder rawAnswer = new StringBuilder();
    private boolean selfTest;
    private long generationStart, firstTokenAt;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        backend = getPreferences(0).getString("backend", "cpu");
        source = getPreferences(0).getString("source", "auto");
        try { models = ModelStore.catalog(this); }
        catch (Exception e) { models = new ArrayList<>(); Log.e(TAG, "Model catalog failed", e); }
        String modelId = getPreferences(0).getString("model", "Qwen3.5-0.8B-MNN");
        for (ModelStore.Model model : models) if (model.id.equals(modelId)) selected = model;
        if (selected == null && !models.isEmpty()) selected = models.get(0);
        makeUi();
        restoreConversation();
        selfTest = getIntent().hasExtra("test_prompt");
        if (selfTest) {
            history.clear(); clearSavedMessages(); messages.removeAllViews();
            String forcedModel = getIntent().getStringExtra("test_model");
            if (forcedModel != null) for (ModelStore.Model m : models) if (m.id.equals(forcedModel)) selected = m;
            String testBackend = getIntent().getStringExtra("test_backend");
            if ("cpu".equals(testBackend) || "opencl".equals(testBackend)) backend = testBackend;
        }
        updateModelLabel();
        if (selected != null && ModelStore.installed(this, selected)) loadModel(selfTest ? this::startSelfTest : null);
        else {
            setStatus("首次使用：点“模型”下载轻量模型，完成后可断网使用");
            if (selfTest) writeTestResult("error", "模型尚未安装", 0, 0);
        }
    }

    private void makeUi() {
        LinearLayout root = new LinearLayout(this); root.setOrientation(1); root.setBackgroundColor(0xfff6f8f4);
        LinearLayout top = new LinearLayout(this); top.setPadding(dp(20), dp(12), dp(14), dp(8)); top.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout heading = new LinearLayout(this); heading.setOrientation(1);
        TextView title = text("口袋 AI", 25, INK); title.setTypeface(null, Typeface.BOLD); heading.addView(title);
        heading.addView(text("本机推理  ·  离线可用", 12, MUTED));
        top.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
        top.addView(button("设置", v -> showSettings())); root.addView(top);
        LinearLayout toolbar = new LinearLayout(this); toolbar.setPadding(dp(14), 0, dp(14), dp(4)); toolbar.setGravity(Gravity.CENTER_VERTICAL);
        modelLabel = text("选择模型", 13, GREEN); modelLabel.setPadding(dp(12), dp(10), dp(12), dp(10));
        modelLabel.setBackground(shape(0xffe7efe7, 14)); modelLabel.setOnClickListener(v -> showModels());
        toolbar.addView(modelLabel, new LinearLayout.LayoutParams(0, -2, 1));
        toolbar.addView(button("新对话", v -> newConversation())); root.addView(toolbar);
        status = text("准备中…", 11, MUTED); status.setPadding(dp(20), dp(4), dp(20), dp(8)); root.addView(status);
        progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal); progress.setVisibility(View.GONE); root.addView(progress, new LinearLayout.LayoutParams(-1, dp(3)));
        scroll = new ScrollView(this); scroll.setFillViewport(true);
        messages = new LinearLayout(this); messages.setOrientation(1); messages.setPadding(dp(16), dp(10), dp(16), dp(14));
        scroll.addView(messages); root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        attachment = text("", 12, GREEN); attachment.setPadding(dp(18), dp(6), dp(18), dp(6)); attachment.setVisibility(View.GONE);
        attachment.setOnClickListener(v -> { if (!busy) { pendingImages.clear(); updateAttachments(); } }); root.addView(attachment);
        LinearLayout composer = new LinearLayout(this); composer.setOrientation(1); composer.setPadding(dp(12), dp(8), dp(12), dp(10)); composer.setBackgroundColor(Color.WHITE);
        input = new EditText(this); input.setTextColor(INK); input.setHintTextColor(0xff8b988e); input.setTextSize(16); input.setHint("输入消息，或添加图片 / 视频");
        input.setMinLines(1); input.setMaxLines(5); input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        input.setFilters(new android.text.InputFilter[]{new android.text.InputFilter.LengthFilter(2000)});
        input.setPadding(dp(12), dp(10), dp(12), dp(10)); input.setBackground(shape(0xfff1f4ef, 14)); composer.addView(input, new LinearLayout.LayoutParams(-1, -2));
        LinearLayout actions = new LinearLayout(this); actions.setGravity(Gravity.CENTER_VERTICAL);
        actions.addView(button("＋ 图片", v -> pickMedia(false))); actions.addView(button("视频", v -> pickMedia(true)));
        TextView local = text("内容留在本机", 11, MUTED); local.setGravity(Gravity.CENTER); actions.addView(local, new LinearLayout.LayoutParams(0, -2, 1));
        send = button("发送", v -> { if (busy) cancelled.set(true); else sendMessage(); }); send.setTextColor(Color.WHITE); send.setBackgroundTintList(android.content.res.ColorStateList.valueOf(GREEN)); actions.addView(send);
        composer.addView(actions); root.addView(composer); setContentView(root);
    }

    private TextView text(String value, int size, int color) { TextView v = new TextView(this); v.setText(value); v.setTextSize(size); v.setTextColor(color); return v; }
    private Button button(String label, View.OnClickListener action) { Button b = new Button(this); b.setText(label); b.setTextSize(13); b.setAllCaps(false); b.setMinWidth(dp(54)); b.setMinimumWidth(dp(54)); b.setOnClickListener(action); return b; }
    private int dp(int n) { return Math.round(n * getResources().getDisplayMetrics().density); }
    private GradientDrawable shape(int color, int radius) { GradientDrawable d = new GradientDrawable(); d.setColor(color); d.setCornerRadius(dp(radius)); return d; }
    private boolean alive() { return !isFinishing() && !isDestroyed(); }
    private void setStatus(String value) { runOnUiThread(() -> { if (alive()) status.setText(value); }); }
    private void toast(String value) { Toast.makeText(this, value, Toast.LENGTH_LONG).show(); }
    private void error(String message) { Log.e(TAG, message); runOnUiThread(() -> { if (!alive()) return; setBusy(false); new AlertDialog.Builder(this).setTitle("暂时无法完成").setMessage(message).setPositiveButton("知道了", null).show(); }); }
    private void updateModelLabel() { modelLabel.setText((selected == null ? "选择模型" : selected.name.replace("-MNN", "")) + "  ▾"); }
    private long totalRam() { ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo(); ((ActivityManager)getSystemService(ACTIVITY_SERVICE)).getMemoryInfo(m); return m.totalMem; }
    private long availableRam() { ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo(); ((ActivityManager)getSystemService(ACTIVITY_SERVICE)).getMemoryInfo(m); return m.availMem; }
    private String gb(long bytes) { return String.format(java.util.Locale.US, "%.1f GB", bytes / 1_000_000_000.0); }

    private void showModels() {
        if (busy) { toast("请先停止当前任务"); return; }
        ArrayList<String> names = new ArrayList<>();
        for (ModelStore.Model m : models) {
            String note = m.bytes > totalRam() * 0.70 ? " · 内存不足，不推荐" : (m.parameters >= 4 ? " · 大模型，需试运行" : "");
            names.add(m.name.replace("-MNN", "") + "\n" + (m.bytes>0?gb(m.bytes):"大小待识别") + (m.vision ? " · 文字 / 图片" : " · 文字") + (ModelStore.installed(this, m) ? " · 已安装" : "") + note);
        }
        names.add("Qwen3.8-27B\n原始权重模型 · 当前 8GB 机型不支持");
        new AlertDialog.Builder(this).setTitle("模型 · 按设备能力选择")
            .setItems(names.toArray(new String[0]), (d, index) -> {
                if (index == models.size()) { toast("27B 超出本机资源预算，且需另行适配移动模型包"); return; }
                selectModel(models.get(index));
            }).setPositiveButton("添加模型仓库", (d,w) -> addRepository()).setNeutralButton("导入本地模型", (d,w) -> importModel()).setNegativeButton("关闭", null).show();
    }

    private void addRepository() {
        LinearLayout fields=new LinearLayout(this);fields.setOrientation(1);fields.setPadding(dp(20),dp(8),dp(20),0);
        TextView note=text("填写已转换的 MNN 模型仓库。原始 safetensors、GGUF 和未知架构不能直接运行。文件大小与完整性会在下载前检查。",13,MUTED);fields.addView(note);
        EditText name=new EditText(this);name.setSingleLine();name.setHint("显示名称（选填）");fields.addView(name);
        EditText hf=new EditText(this);hf.setSingleLine();hf.setHint("HF：作者/模型仓库");hf.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_URI);fields.addView(hf);
        EditText ms=new EditText(this);ms.setSingleLine();ms.setHint("ModelScope：作者/模型仓库（选填）");ms.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_URI);fields.addView(ms);
        android.widget.CheckBox vision=new android.widget.CheckBox(this);vision.setText("包含图片理解模型");fields.addView(vision);
        new AlertDialog.Builder(this).setTitle("添加兼容模型").setView(fields).setPositiveButton("检查并添加",(d,w)->{
            try {
                ModelStore.Model m=new ModelStore.Model();m.hfRepo=hf.getText().toString().trim();m.msRepo=ms.getText().toString().trim();
                m.id="custom-"+java.util.UUID.randomUUID().toString().substring(0,8);String repo=m.hfRepo.isEmpty()?m.msRepo:m.hfRepo;
                m.name=name.getText().toString().trim();if(m.name.isEmpty())m.name=repo.substring(repo.lastIndexOf('/')+1);
                m.vision=vision.isChecked();m.bytes=0;m.parameters=0;ModelStore.register(this,m);models=ModelStore.catalog(this);selectModel(m);
            } catch(Exception e){error("无法添加模型："+describe(e));}
        }).setNegativeButton("取消",null).show();
    }

    private void selectModel(ModelStore.Model m) {
        if (m.bytes > totalRam() * 0.70) { new AlertDialog.Builder(this).setTitle("本机内存不足")
            .setMessage("这个模型仅文件就需要 " + gb(m.bytes) + "，运行还需要缓存和工作区。请选择更小模型。")
            .setPositiveButton("知道了", null).show(); return; }
        Runnable proceed = () -> {
            selected = m; getPreferences(0).edit().putString("model", m.id).apply(); updateModelLabel();
            history.clear(); clearSavedMessages(); messages.removeAllViews(); pendingImages.clear(); updateAttachments();
            if (ModelStore.installed(this, m)) loadModel(null);
            else new AlertDialog.Builder(this).setTitle("下载 " + m.name.replace("-MNN", ""))
                .setMessage("约 " + gb(m.bytes) + "。下载模型后可离线使用。\n来源：" + sourceLabel() + "\n建议使用 Wi-Fi；可停止后续传。")
                .setPositiveButton("下载", (d,w) -> downloadModel(m)).setNegativeButton("稍后", (d,w) -> { inferenceReady=false; setStatus("模型尚未下载，点“模型”继续"); }).show();
        };
        if (m.parameters >= 4) new AlertDialog.Builder(this).setTitle("大模型试运行")
            .setMessage("本机当前可用内存 " + gb(availableRam()) + "。4B 可能加载缓慢或被系统终止。建议先使用 0.8B / 2B。")
            .setPositiveButton("仍然尝试", (d,w) -> proceed.run()).setNegativeButton("取消", null).show(); else proceed.run();
    }

    private String sourceLabel() { return "hf".equals(source) ? "Hugging Face" : "ms".equals(source) ? "ModelScope" : "优先 Hugging Face，失败时切换 ModelScope"; }
    private void downloadModel(ModelStore.Model m) {
        downloading = true; setBusy(true); inferenceReady = false; cancelled.set(false); progress.setVisibility(View.VISIBLE); progress.setProgress(0); holdAwake();
        worker.execute(() -> {
            try {
                releaseSession();
                ModelStore.download(this, m, source, (message, percent) -> runOnUiThread(() -> { status.setText(message); progress.setProgress(percent); }), cancelled);
                runOnUiThread(() -> { releaseAwake(); if (!alive()) return; downloading=false; setBusy(false); progress.setVisibility(View.GONE); loadModel(null); });
            } catch (Throwable t) { releaseAwake(); runOnUiThread(() -> { downloading=false; progress.setVisibility(View.GONE); });
                if (cancelled.get()) { runOnUiThread(() -> { setBusy(false); setStatus("下载已暂停，下次可继续"); }); }
                else error("下载失败：" + describe(t) + "\n可在设置中切换下载源后重试。");
            }
        });
    }

    private void loadModel(Runnable after) {
        if (busy || selected == null) return;
        if (!ModelStore.installed(this, selected)) { setStatus("模型文件尚未准备完整"); return; }
        setBusy(true); inferenceReady=false; cancelled.set(false); setStatus("正在加载 " + selected.name.replace("-MNN", "") + "…"); holdAwake();
        ModelStore.Model m = selected;
        worker.execute(() -> {
            try {
                releaseSession();
                File root = ModelStore.root(this, m); File config = new File(root, "config.json");
                JSONObject overrides = new JSONObject(); overrides.put("backend_type", backend); overrides.put("thread_num", 4);
                overrides.put("precision", "low"); overrides.put("memory", "low"); overrides.put("max_new_tokens", 256);
                overrides.put("reuse_kv", true);
                overrides.put("image_size", 448);
                session = new LlmSession();
                session.load(config.getAbsolutePath(), history, overrides.toString(), new File(getCacheDir(), "mmap").getAbsolutePath());
                inferenceReady = true;
                Log.i(TAG, "MODEL_READY id="+m.id+" backend="+backend);
                runOnUiThread(() -> { releaseAwake(); if (!alive()) return; setBusy(false); setStatus("已就绪 · " + ("cpu".equals(backend) ? "CPU" : "GPU 试验模式") + " · 可断网使用"); if (after != null) after.run(); });
            } catch (Throwable t) { releaseAwake(); inferenceReady=false; if(selfTest)writeTestResult("error",describe(t),0,0); error("模型加载失败：" + describe(t) + "\n如果使用 GPU，请在设置中切回 CPU。"); }
        });
    }

    private void releaseSession() { if (session != null) { session.close(); session = null; } }
    private void setBusy(boolean value) { busy=value; send.setText(value ? (downloading ? "暂停" : "停止") : "发送"); input.setEnabled(!value); }
    private void sendMessage() {
        String question = input.getText().toString().trim();
        if (question.isEmpty() && pendingImages.isEmpty()) return;
        if (!inferenceReady) { toast("请先下载并加载模型"); showModels(); return; }
        if (!pendingImages.isEmpty() && !selected.vision) { toast("当前模型不支持图片，请选择带图片能力的模型"); return; }
        ArrayList<String> attachments = new ArrayList<>(pendingImages);
        String prompt = mediaPrompt(question.isEmpty() ? "请描述这些画面。" : question, attachments);
        input.setText(""); pendingImages.clear(); updateAttachments();
        addBubble("user", question.isEmpty() ? "请描述这些画面。" : question, attachments);
        remember("user", question, prompt, attachments);
        if (history.size() >= 8) {
            while (history.size() > 4) history.remove(0);
            loadModel(() -> generate(prompt));
        } else generate(prompt);
    }

    private String mediaPrompt(String question, List<String> images) {
        StringBuilder out = new StringBuilder();
        for (int i=0;i<images.size();i++) {
            java.util.regex.Matcher timestamp=java.util.regex.Pattern.compile("video-([0-9]+)s-").matcher(new File(images.get(i)).getName());
            if(timestamp.find())out.append("视频约 ").append(timestamp.group(1)).append(" 秒处的画面：");
            else if(images.size()>1)out.append("画面 ").append(i+1).append(": ");
            out.append("<img>").append(images.get(i)).append("</img>\n");
        }
        return out.append(question).toString();
    }

    private void generate(String prompt) {
        cancelled.set(false); setBusy(true); holdAwake();
        responseBubble = addBubble("assistant", "正在思考…", null); rawAnswer.setLength(0); lastUiUpdate=0;
        generationStart=SystemClock.elapsedRealtime(); firstTokenAt=0; setStatus("正在本机生成…");
        worker.execute(() -> {
            try {
                session.generate(prompt, chunk -> {
                    if (chunk != null && !chunk.isEmpty()) {
                        if (firstTokenAt==0) firstTokenAt=SystemClock.elapsedRealtime();
                        rawAnswer.append(chunk); long now=SystemClock.elapsedRealtime();
                        if(now-lastUiUpdate>80){lastUiUpdate=now;String shown=visibleAnswer(rawAnswer.toString());runOnUiThread(()->{responseBubble.setText(shown.isEmpty()?"正在思考…":shown);scrollBottom();});}
                    }
                    return cancelled.get();
                });
                String raw = rawAnswer.toString(); String visible=visibleAnswer(raw);
                if(visible.trim().isEmpty())visible=cancelled.get()?"已停止生成。":"模型本轮未生成可见回答，请尝试缩短问题或重新加载模型。";
                history.add(new String[]{"user",prompt}); history.add(new String[]{"assistant",raw});
                remember("assistant",visible,raw,null);
                long elapsed=SystemClock.elapsedRealtime()-generationStart; String finalText=visible;
                Log.i(TAG,"GENERATION_DONE elapsed_ms="+elapsed+" first_token_ms="+(firstTokenAt==0?0:firstTokenAt-generationStart)+" chars="+raw.length()+" cancelled="+cancelled.get());
                if(selfTest)writeTestResult(cancelled.get()?"cancelled":"ok",visible,elapsed,firstTokenAt==0?0:firstTokenAt-generationStart);
                runOnUiThread(()->{responseBubble.setText(finalText);setBusy(false);releaseAwake();setStatus(String.format(java.util.Locale.CHINA,"本机生成完成 · %.1f 秒 · %s",elapsed/1000.0,"cpu".equals(backend)?"CPU":"GPU 试验模式"));scrollBottom();});
            } catch(Throwable t){releaseAwake();String message=describe(t);if(selfTest)writeTestResult("error",message,SystemClock.elapsedRealtime()-generationStart,0);runOnUiThread(()->{responseBubble.setText("生成失败："+message);setBusy(false);setStatus("可尝试新对话或在设置中重新加载模型");});}
        });
    }

    private String visibleAnswer(String value) {
        String s=value.replace("<|im_end|>","").replace("<|endoftext|>","");
        int close=s.indexOf("</think>"); if(close>=0)return s.substring(close+8).trim();
        int open=s.indexOf("<think>"); if(open>=0)return s.substring(0,open).trim();
        return s;
    }

    private TextView addBubble(String role,String value,List<String> images) {
        boolean user="user".equals(role); LinearLayout box=new LinearLayout(this);box.setOrientation(1);box.setPadding(dp(14),dp(12),dp(14),dp(12));box.setBackground(shape(user?0xffe5eee2:Color.WHITE,16));
        LinearLayout.LayoutParams outer=new LinearLayout.LayoutParams(user?-2:-1,-2);outer.gravity=user?Gravity.END:Gravity.START;outer.setMargins(user?dp(32):0,dp(5),user?0:dp(12),dp(5));
        TextView label=text(user?"你":"口袋 AI",11,user?GREEN:MUTED);box.addView(label);
        if(images!=null&&!images.isEmpty()){
            LinearLayout row=new LinearLayout(this);row.setOrientation(0);
            for(String path:images){ImageView image=new ImageView(this);image.setScaleType(ImageView.ScaleType.CENTER_CROP);BitmapFactory.Options o=new BitmapFactory.Options();o.inSampleSize=2;image.setImageBitmap(BitmapFactory.decodeFile(path,o));LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(dp(70),dp(70));p.setMargins(0,dp(6),dp(5),dp(6));row.addView(image,p);}box.addView(row);
        }
        TextView body=text(value,16,INK);body.setTextIsSelectable(true);body.setLineSpacing(dp(4),1);body.setPadding(0,dp(5),0,0);box.addView(body);messages.addView(box,outer);scrollBottom();return body;
    }
    private void scrollBottom(){scroll.post(()->scroll.fullScroll(View.FOCUS_DOWN));}
    private void updateAttachments(){attachment.setVisibility(pendingImages.isEmpty()?View.GONE:View.VISIBLE);attachment.setText("已添加 "+pendingImages.size()+" 张画面 · 点此移除");}
    private void pickMedia(boolean video){if(busy){toast("请先停止当前任务");return;}Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT);i.addCategory(Intent.CATEGORY_OPENABLE);i.setType(video?"video/*":"image/*");startActivityForResult(i,video?PICK_VIDEO:PICK_IMAGE);}

    @Override protected void onActivityResult(int request,int result,Intent data){super.onActivityResult(request,result,data);if(result!=RESULT_OK||data==null||data.getData()==null)return;Uri uri=data.getData();
        if(request==IMPORT_MODEL){importZip(uri);return;}
        if(request!=PICK_IMAGE&&request!=PICK_VIDEO)return;
        setBusy(true);setStatus(request==PICK_VIDEO?"正在本机提取视频画面…":"正在准备图片…");
        worker.execute(()->{try{ArrayList<String> files=request==PICK_VIDEO?videoFrames(uri):singleImage(uri);runOnUiThread(()->{pendingImages.clear();pendingImages.addAll(files);updateAttachments();setBusy(false);setStatus(request==PICK_VIDEO?"已抽取 "+files.size()+" 帧 · 仅分析画面，不包含音轨":"图片已就绪 · 在下方输入你的问题");});}catch(Throwable t){error("媒体读取失败："+describe(t));}});
    }
    private ArrayList<String> singleImage(Uri uri)throws Exception{BitmapFactory.Options bounds=new BitmapFactory.Options();bounds.inJustDecodeBounds=true;try(InputStream in=getContentResolver().openInputStream(uri)){BitmapFactory.decodeStream(in,null,bounds);}if(bounds.outWidth<=0)throw new Exception("无法解码这张图片");BitmapFactory.Options opts=new BitmapFactory.Options();int sample=1;while(Math.max(bounds.outWidth,bounds.outHeight)/sample>1024)sample*=2;opts.inSampleSize=sample;Bitmap b;try(InputStream in=getContentResolver().openInputStream(uri)){b=BitmapFactory.decodeStream(in,null,opts);}if(b==null)throw new Exception("图片解码失败");try(InputStream in=getContentResolver().openInputStream(uri)){ExifInterface exif=new ExifInterface(in);int o=exif.getAttributeInt(ExifInterface.TAG_ORIENTATION,1);Matrix matrix=new Matrix();if(o==3)matrix.postRotate(180);else if(o==6)matrix.postRotate(90);else if(o==8)matrix.postRotate(270);else if(o==2)matrix.postScale(-1,1);if(!matrix.isIdentity())b=Bitmap.createBitmap(b,0,0,b.getWidth(),b.getHeight(),matrix,true);}catch(Exception ignored){}ArrayList<String> out=new ArrayList<>();out.add(saveBitmap(b,"image"));return out;}
    private String saveBitmap(Bitmap bitmap,String prefix)throws Exception{int max=448;float ratio=Math.min(1f,max/(float)Math.max(bitmap.getWidth(),bitmap.getHeight()));Bitmap b=ratio<1?Bitmap.createScaledBitmap(bitmap,Math.max(1,Math.round(bitmap.getWidth()*ratio)),Math.max(1,Math.round(bitmap.getHeight()*ratio)),true):bitmap;File dir=new File(getFilesDir(),"media");dir.mkdirs();File f=new File(dir,prefix+"-"+System.nanoTime()+".jpg");try(FileOutputStream out=new FileOutputStream(f)){b.compress(Bitmap.CompressFormat.JPEG,88,out);}if(b!=bitmap)b.recycle();bitmap.recycle();return f.getAbsolutePath();}
    private ArrayList<String> videoFrames(Uri uri)throws Exception{MediaMetadataRetriever retriever=new MediaMetadataRetriever();ArrayList<String> out=new ArrayList<>();try{retriever.setDataSource(this,uri);String duration=retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION);long ms=duration==null?0:Long.parseLong(duration);int count=ms<3000?2:4;for(int n=0;n<count;n++){long at=count==1?0:(ms*1000L*n/Math.max(1,count-1));Bitmap b=retriever.getFrameAtTime(at,MediaMetadataRetriever.OPTION_CLOSEST_SYNC);if(b!=null)out.add(saveBitmap(b,"video-"+(at/1000000L)+"s"));}if(out.isEmpty())throw new Exception("未能从视频提取画面");return out;}finally{retriever.release();}}

    private void newConversation(){if(busy){toast("请先停止当前任务");return;}history.clear();clearSavedMessages();messages.removeAllViews();pendingImages.clear();updateAttachments();if(selected!=null&&ModelStore.installed(this,selected))loadModel(null);else welcome();}
    private void welcome(){TextView intro=text("让模型住进手机里",22,INK);intro.setTypeface(null,Typeface.BOLD);intro.setPadding(dp(8),dp(36),dp(8),dp(10));messages.addView(intro);TextView details=text("先下载一个适合设备的模型。\n\n下载后，文字、图片和视频画面都在本机处理。\n\n这台 8GB 手机建议从 Qwen3.5-0.8B 开始。",15,MUTED);details.setLineSpacing(dp(6),1);details.setPadding(dp(8),0,dp(8),dp(16));messages.addView(details);}
    private void clearSavedMessages(){while(savedMessages.length()>0)savedMessages.remove(0);saveConversation();}
    private void remember(String role,String display,String raw,List<String> images){try{JSONObject m=new JSONObject();m.put("role",role);m.put("text",display);m.put("raw",raw);JSONArray arr=new JSONArray();if(images!=null)for(String path:images)arr.put(path);m.put("images",arr);savedMessages.put(m);saveConversation();}catch(Exception e){Log.w(TAG,"save message",e);}}
    private void saveConversation(){try{JSONObject root=new JSONObject();root.put("model",selected==null?"":selected.id);root.put("messages",savedMessages);File temp=new File(getFilesDir(),"conversation.json.part");try(FileOutputStream out=new FileOutputStream(temp)){out.write(root.toString().getBytes(StandardCharsets.UTF_8));}if(!temp.renameTo(new File(getFilesDir(),"conversation.json")))Log.w(TAG,"Conversation rename failed");}catch(Exception e){Log.w(TAG,"Save conversation failed",e);}}
    private void restoreConversation(){try{File f=new File(getFilesDir(),"conversation.json");if(!f.isFile()){welcome();return;}JSONObject root=new JSONObject(readSmallFile(f));if(selected==null||!selected.id.equals(root.optString("model"))){welcome();return;}JSONArray arr=root.optJSONArray("messages");if(arr==null||arr.length()==0){welcome();return;}for(int i=0;i<arr.length();i++){JSONObject m=arr.getJSONObject(i);savedMessages.put(m);ArrayList<String> images=new ArrayList<>();JSONArray a=m.optJSONArray("images");if(a!=null)for(int j=0;j<a.length();j++)if(new File(a.getString(j)).isFile())images.add(a.getString(j));addBubble(m.getString("role"),m.optString("text"),images);history.add(new String[]{m.getString("role"),m.optString("raw",m.optString("text"))});}}catch(Exception e){Log.w(TAG,"Restore failed",e);welcome();}}
    private String readSmallFile(File f)throws Exception{if(f.length()>8_000_000)throw new Exception("文件过大");try(FileInputStream in=new FileInputStream(f)){java.io.ByteArrayOutputStream out=new java.io.ByteArrayOutputStream();byte[] b=new byte[8192];int n;while((n=in.read(b))!=-1)out.write(b,0,n);return out.toString("UTF-8");}}

    private void showSettings(){if(busy){toast("请先停止当前任务");return;}String[] labels={"下载来源："+sourceLabel(),"推理方式："+("cpu".equals(backend)?"CPU（默认）":"GPU（试验）"),"重新加载当前模型","复制设备信息","开源组件与说明"};new AlertDialog.Builder(this).setTitle("设置").setItems(labels,(d,which)->{if(which==0)new AlertDialog.Builder(this).setTitle("下载来源").setSingleChoiceItems(new String[]{"自动：HF 优先，失败切 ModelScope","仅 Hugging Face","仅 ModelScope"},"auto".equals(source)?0:"hf".equals(source)?1:2,(dialog,w)->{source=new String[]{"auto","hf","ms"}[w];getPreferences(0).edit().putString("source",source).apply();dialog.dismiss();}).show();else if(which==1)new AlertDialog.Builder(this).setTitle("选择推理方式").setMessage("GPU 是否更快取决于驱动和模型。麒麟 NPU 尚未适配，不会自动启用。").setPositiveButton("CPU",(a,b)->setBackend("cpu")).setNeutralButton("GPU 试验",(a,b)->setBackend("opencl")).setNegativeButton("取消",null).show();else if(which==2)loadModel(null);else if(which==3){String info=android.os.Build.MANUFACTURER+" "+android.os.Build.MODEL+" / Android "+android.os.Build.VERSION.RELEASE+" / RAM "+gb(totalRam())+" / 当前可用 "+gb(availableRam());((ClipboardManager)getSystemService(CLIPBOARD_SERVICE)).setPrimaryClip(ClipData.newPlainText("设备信息",info));toast(info);}else new AlertDialog.Builder(this).setTitle("口袋 AI · 实验版").setMessage("推理库：Alibaba MNN / MNN Chat 0.8.3（Apache-2.0）。\n模型目录来自 MNN 官方 App；每个模型适用其自身许可证。\n\n对话与媒体在本机处理。网络仅用于主动下载模型。\n视频使用少量抽帧，不分析音轨。\n\n源码与许可见交付目录。尚未适配麒麟 NPU。").setPositiveButton("知道了",null).show();}).setNegativeButton("关闭",null).show();}
    private void setBackend(String value){backend=value;getPreferences(0).edit().putString("backend",value).apply();loadModel(null);}
    private void holdAwake(){getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);if(wakeLock==null)wakeLock=((PowerManager)getSystemService(POWER_SERVICE)).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"PocketAI:work");if(!wakeLock.isHeld())wakeLock.acquire(20*60*1000L);}
    private void releaseAwake(){runOnUiThread(()->getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON));if(wakeLock!=null&&wakeLock.isHeld())wakeLock.release();}
    private String describe(Throwable t){String m=t.getMessage();return t.getClass().getSimpleName()+(m==null?"":": "+m);}

    private void importModel(){Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT);i.addCategory(Intent.CATEGORY_OPENABLE);i.setType("*/*");startActivityForResult(i,IMPORT_MODEL);toast("选择包含 config.json 的兼容 MNN 模型 ZIP 包");}
    private void importZip(Uri uri){setBusy(true);setStatus("正在导入本地模型…");worker.execute(()->{try{
        File root=new File(getExternalFilesDir(null),"models/imported-"+System.currentTimeMillis());root.mkdirs();
        try(java.util.zip.ZipInputStream zip=new java.util.zip.ZipInputStream(getContentResolver().openInputStream(uri))){java.util.zip.ZipEntry e;long bytes=0;int count=0;byte[] buffer=new byte[262144];while((e=zip.getNextEntry())!=null){if(++count>2000)throw new Exception("文件数量过多");String name=e.getName();if(name.startsWith("/")||name.contains("..")||name.contains("\\"))throw new Exception("ZIP 包含不安全路径");File dest=new File(root,name);if(!dest.getCanonicalPath().startsWith(root.getCanonicalPath()+File.separator))throw new Exception("ZIP 路径越界");if(e.isDirectory()){dest.mkdirs();continue;}dest.getParentFile().mkdirs();try(FileOutputStream out=new FileOutputStream(dest)){int n;while((n=zip.read(buffer))!=-1){bytes+=n;if(bytes>totalRam()*0.70)throw new Exception("模型包超出本机内存预算");out.write(buffer,0,n);}}}}
        File config=findConfig(root,0);if(config==null)throw new Exception("未找到 config.json，请导入 MNN 格式而不是原始 safetensors 或 GGUF");
        final File modelRoot=config.getParentFile();File marker=new File(modelRoot,".pocket-installed");try(FileOutputStream out=new FileOutputStream(marker)){out.write("imported".getBytes(StandardCharsets.UTF_8));}
        ModelStore.Model imported=new ModelStore.Model();imported.id="local-"+java.util.UUID.randomUUID().toString().substring(0,8);imported.name="本地模型 "+modelRoot.getName();imported.vision=new File(modelRoot,"visual.mnn").exists();imported.bytes=folderBytes(modelRoot);imported.parameters=0;
        // Custom imports are copied under the same model-root convention.
        File standardRoot=ModelStore.root(this,imported);if(!standardRoot.equals(modelRoot)&&!modelRoot.renameTo(standardRoot))throw new Exception("无法整理模型目录");
        runOnUiThread(()->{models.add(0,imported);selected=imported;getPreferences(0).edit().putString("model",imported.id).apply();updateModelLabel();setBusy(false);loadModel(null);});
    }catch(Throwable t){error("导入失败："+describe(t));}});}
    private File findConfig(File root,int depth){if(depth>3)return null;File f=new File(root,"config.json");if(f.isFile()&&new File(root,"llm.mnn").isFile())return f;File[] files=root.listFiles();if(files!=null)for(File child:files)if(child.isDirectory()){File c=findConfig(child,depth+1);if(c!=null)return c;}return null;}
    private long folderBytes(File root){long sum=0;File[] files=root.listFiles();if(files!=null)for(File f:files)sum+=f.isDirectory()?folderBytes(f):f.length();return sum;}

    private void startSelfTest(){String image=getIntent().getStringExtra("test_image");String video=getIntent().getStringExtra("test_video");try{if(image!=null)pendingImages.add(image);if(video!=null)pendingImages.addAll(videoFrames(Uri.fromFile(new File(video))));input.setText(getIntent().getStringExtra("test_prompt"));sendMessage();}catch(Throwable t){writeTestResult("error",describe(t),0,0);}}
    private void writeTestResult(String result,String answer,long elapsed,long first){try{JSONObject o=new JSONObject();o.put("status",result);o.put("answer",answer);o.put("elapsed_ms",elapsed);o.put("first_token_ms",first);o.put("model",selected==null?"":selected.id);o.put("backend",backend);o.put("available_ram",availableRam());File f=new File(getExternalFilesDir(null),"last_test.json");try(FileOutputStream out=new FileOutputStream(f)){out.write(o.toString(2).getBytes(StandardCharsets.UTF_8));}Log.i(TAG,"SELF_TEST_RESULT "+o.toString());}catch(Exception e){Log.e(TAG,"test result",e);}}
    @Override protected void onDestroy(){cancelled.set(true);releaseAwake();worker.execute(this::releaseSession);worker.shutdown();super.onDestroy();}
}
