# Android

Android 8/API 26 以上、ARM64 的开发预览 APK。当前真机目标为 P50 Pro（麒麟 9000、8GB、HarmonyOS 4.2 的安卓兼容环境）。其他机型仍需验收。

首页使用共享 WebView 界面和真实 Pi Agent Core 0.73.1。Java 仅提供本地 MNN 推理、工作区文件工具和取消桥。原生 `MainActivity` 保留模型下载/导入、图片输入、视频抽帧和旧对话功能；首页“图片/视频”进入该页。

## 构建

需要 Node 20+、JDK 17、Python 3、Android SDK platform 35、build-tools 35.0.0。`build.sh` 使用官方 `aapt2`、`d8`、`zipalign`、`apksigner`，没有依赖未提供的 Gradle 工程。

按 [Android 官方命令行工具说明](https://developer.android.com/tools)安装 SDK Command-line Tools，并由使用者阅读、接受所需 SDK 许可。Linux/WSL 中准备：

```bash
sdkmanager "platforms;android-35" "build-tools;35.0.0" "platform-tools"
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export ANDROID_SDK_ROOT=/path/to/android-sdk
npm ci
npm run build
bash platforms/android/build.sh
```

Windows 可调用 WSL 包装脚本：

```powershell
pwsh -File scripts/android/build.ps1 -AndroidSdkLinux /path/to/android-sdk
```

Windows 包装脚本将产物复制到 `artifacts/android/pocketai-android-0.2.0.apk`。Linux 原始产物为 `platforms/android/build/pocket-ai-debug.apk`。

APK 使用本机生成、保留在忽略目录的开发签名；同一个设备更新安装应复用自己的开发签名。不要向 Git 提交 keystore。默认开发 APK 含调试验收入口；设置 `POCKETAI_RELEASE=1` 会关闭 debuggable，但正式发布仍需开发者自行配置正式签名、审核与发布流程。

## 安装和模型准备

手机开启 USB 调试并授权电脑：

```powershell
adb devices -l
adb -s YOUR_DEVICE_SERIAL install -r artifacts/android/pocketai-android-0.2.0.apk
```

华为安装器的风险协议、人机验证或账户确认由设备持有人手动处理，脚本不代过系统认证。

安装后先打开应用一次，创建应用文件目录。可以从原生模型页下载，也可以在电脑上准备已锁定的完整模型：

```powershell
pwsh -File scripts/models/download-mnn.ps1 -ManifestPath model-registry/qwen3.5-2b-mnn.json -Source auto
pwsh -File scripts/android/install-model.ps1 -Adb adb -Serial YOUR_DEVICE_SERIAL -ManifestPath model-registry/qwen3.5-2b-mnn.json
```

`-Source ms` 显式使用 ModelScope。HF/MS 固定版本与每个文件 SHA256 均保存在 registry；不能混用当前 main 的新格式文件。2B 七运行文件共 1,381,346,269 字节；0.8B 共 542,300,560 字节。文件体积不等于峰值内存。

模型位于应用外部私有文件目录的 `models/<modelId>`；Agent 工具工作区位于应用内部 `files/agent-workspace`。工具不能访问工作区之外的路径。CPU、4线程是当前验证配置，没有声称麒麟 NPU 已用于 LLM。

## 使用

打开“口袋 AI”，检查模型列表，选择已安装的 2B 或 0.8B，然后发送消息。可让 Agent 创建、读取、整理工作区里的文本文件；每一步工具调用都会显示，结果由 Pi 回填给模型。当前没有 shell/任意程序执行工具。

Agent 首页顶部显示“本地模型 · Pi Agent”，提供“列出工作区文件”，执行文件任务时会显示 `write_file` / `read_file` 等工具过程。“图片 / 视频”会进入保留的原生问答页；两者都采用对话界面，是否实际执行工具需要查看工具返回与真实文件。文件工具只覆盖应用工作区，不能全局整理手机相册或控制其他应用。

模型就绪后可关闭 Wi‑Fi 和移动数据。下载模型需要网络，推理与文件工具不需要云服务。对话缓存在本机 WebView 存储中；“新对话”清除当前会话。切换模型会开始新对话。

图片/视频使用原生页；视频是抽帧后输入视觉模型，不等于端到端长视频模型或已验证任意视频内容。

## 真机验收

2026-12-01，P50 Pro 的 Qwen3.5-2B CPU 已三次完成真实 Pi `write_file → read_file → 结果回填 → 最终回复`：一次英语任务保持网络开启，两次中文任务确认 Wi-Fi/移动数据均关闭，其中一次使用最终 APK。每次各调用模型 3 次、工具无报错，独立读取的实际文件内容均一致。每项任务三次生成耗时之和分别为 30.27 秒、29.85 秒、28.08 秒，不是稳定性能基准。公开结果见 [P50 Agent 记录](../../docs/validation/2026-12-01-p50-agent.json)。

前两次通过使用早期 0.2.0 单工具格式修正版，SHA256 为 `bd3ed096472a0982fc4129431f53626d5f3daece133c85cf74118fe804b5cdbd`。最终产物 `pocketai-android-0.2.0.apk` 的 SHA256 为 `adf50a0dfa18ee1c6a99430bc00e75b58e05ed9fdb4896de5c4d194ae0740bcb`，增加安装标记兼容、debug guard 和历史展示调整；现已安装并从手机拉回安装包核对 SHA 一致，**该包第三次中文断网闭环也已通过**，独立读回 `P50_AGENT_FINAL_OFFLINE_OK`。公开记录按每次实际测试的 SHA 区分，版本名相同不等于包相同。

此前工具格式解析失败、超出工作区的全局查找请求反复 `list_files` 等情况仍保留为限制。三次合成文件任务仅证明基础闭环可用，没有完成全面稳定性或任意 Agent 任务验收。0.8B/2B 原生页另有断网媒体样例；0.8B 图片回答明显矛盾，关键词检查为真不能算理解质量通过。完整范围见[验收记录](../../docs/validation.md)。

准备测试红色图片与短视频后，可运行：

```powershell
pwsh -File scripts/android/verify-legacy.ps1 -Adb adb -Serial YOUR_DEVICE_SERIAL -Model qwen3.5-2b-mnn -DisableNetwork
pwsh -File scripts/android/verify-agent.ps1 -Adb adb -Serial YOUR_DEVICE_SERIAL -Model qwen3.5-2b-mnn -DisableNetwork
```

第一项用于验收真实文本、图片和视频抽帧推理。第二项用于通过应用内真实 Pi 实例触发写文件、读文件、结果回填和最终模型响应，并独立读回实际文件；没有使用假模型替代。脚本存在不代表本次已通过。`-DisableNetwork` 会临时关闭两种网络并在 finally 恢复原状态。脚本的原始日志保存在未提交的 `artifacts/`，公开结果见[验收记录](../../docs/validation.md)。

模型可能生成不完整的工具格式或错误答案；格式解析失败不会被当成操作成功。此版本按一次一个工具引导小模型，保留最大调用预算。

## 原生依赖

`jniLibs/arm64-v8a` 来自官方 MNN Chat 0.8.3 APK 的未修改库，API adapter 保持原 JNI 包名。0.8.3 是 App 版本，不冒充已核实的 MNN 内核版本。来源、Apache 许可保存在 assets/NOTICE.txt 和 assets/licenses/。新模型格式不保证与此 JNI 兼容；升级推理库须重新验收。
