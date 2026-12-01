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

模型就绪后可关闭 Wi‑Fi 和移动数据。下载模型需要网络，推理与文件工具不需要云服务。对话缓存在本机 WebView 存储中；“新对话”清除当前会话。切换模型会开始新对话。

图片/视频使用原生页；视频是抽帧后输入视觉模型，不等于端到端长视频模型或已验证任意视频内容。

## 真机验收

2026-12-01 的 P50 Pro CPU 原生页已完成 0.8B/2B 断网文字、图片及视频抽帧样例；0.8B 图片回答存在明显矛盾，关键词检查为真不能算理解质量通过。旧版 Pi 2B 尝试因工具格式解析失败中止，修订 APK 尚待用户手动确认设备安装风险提示，**文件写入/读取闭环保持待验收**。完整范围见[验收记录](../../docs/validation.md)。

准备测试红色图片与短视频后，可运行：

```powershell
pwsh -File scripts/android/verify-legacy.ps1 -Adb adb -Serial YOUR_DEVICE_SERIAL -Model qwen3.5-2b-mnn -DisableNetwork
pwsh -File scripts/android/verify-agent.ps1 -Adb adb -Serial YOUR_DEVICE_SERIAL -Model qwen3.5-2b-mnn -DisableNetwork
```

第一项用于验收真实文本、图片和视频抽帧推理。第二项用于通过应用内真实 Pi 实例触发写文件、读文件、结果回填和最终模型响应，并独立读回实际文件；没有使用假模型替代。脚本存在不代表本次已通过。`-DisableNetwork` 会临时关闭两种网络并在 finally 恢复原状态。脚本的原始日志保存在未提交的 `artifacts/`，公开结果见[验收记录](../../docs/validation.md)。

模型可能生成不完整的工具格式或错误答案；格式解析失败不会被当成操作成功。此版本按一次一个工具引导小模型，保留最大调用预算。

## 原生依赖

`jniLibs/arm64-v8a` 来自官方 MNN Chat 0.8.3 APK 的未修改库，API adapter 保持原 JNI 包名。0.8.3 是 App 版本，不冒充已核实的 MNN 内核版本。来源、Apache 许可保存在 assets/NOTICE.txt 和 assets/licenses/。新模型格式不保证与此 JNI 兼容；升级推理库须重新验收。
