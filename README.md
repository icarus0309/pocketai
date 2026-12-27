# PocketAI

把 **Pi Agent Harness、本地模型和本地工具** 组合成可离线运行的应用。共享 Agent 循环使用真实的 `@mariozechner/pi-agent-core@0.73.1`，通过宿主适配器调用设备上的推理引擎。

当前是开发预览版。共用的文件工具为 `list_files`、`read_file`、`write_file`，仅访问应用工作区。这里使用 Pi Agent Core；并未宣称把 Pi CLI 的 Bash、完整开发终端或所有扩展能力搬进手机。

## 平台状态

| 平台 | 运行方式 | 当前状态 | 编译、打包和使用 |
|---|---|---|---|
| Android | APK；WebView + Pi + MNN JNI | P50 Pro 2B CPU 的 Pi 写入→读取→最终回复已三次通过，含最终 APK 中文断网样例；0.8B 图像质量仍不足 | [Android 说明](platforms/android/README.md) |
| 原生 HarmonyOS | HAP；ArkWeb + Pi + MNN OHOS | 0.2 Pi 版本本地编译；今天未进行鸿蒙真机测试。此前 Mate 80 原生 CPU/NPU 小算例属于 0.1.x 验证 | [HarmonyOS 说明](platforms/harmony/README.md) |
| iOS | WKWebView + Pi + MNN iOS framework | 源码、SDK 准备与 Xcode 构建流程；需要 macOS/Xcode/Apple 签名，尚无 IPA 或 iPhone 验收 | [iOS 说明](docs/ios.md) |
| Windows x64 | 自带 Node + llama.cpp + Pi UI + GGUF + 启动脚本 | 当前 Windows 11 / i7-1270P 已完成真实模型与 Pi 文件工作流测试；详见平台说明 | [Windows 说明](platforms/windows/README.md) |
| 信创 · 统信 UOS 20 | x86-64 AVX2、glibc 2.28，Pi + Qwen3.5-9B + Python 表格工具 | 隔离 Linux 环境完成真实模型和合成表格测试，兆芯真机待验 | [离线安装和构建](platforms/uos/README.md) |

[本轮验收记录](docs/validation.md)区分构建通过、真实推理通过、工具闭环通过和回答质量。P50 Pi 的前两次通过使用早期 0.2.0 包（SHA256 `bd3ed096…b5cdbd`）；最终包 `adf50a0d…740bcb` 已安装、核对手机包 SHA，并完成第三次中文断网闭环。三个文件任务通过不代表模型在复杂任务上的可靠性，也不提供手机全局文件或应用控制权限。

## 代码复用

```text
packages/agent-core/       真实 Pi Agent 循环、本地 provider、消息转换、工具 schema
packages/shared-ui/        共用离线界面与 Android/ArkWeb/WKWebView/localhost Promise 桥
platforms/android/         Java + MNN JNI；保留原生模型管理和媒体聊天
platforms/harmony/         ArkTS + NAPI + MNN OHOS；保留旧 CPU/CANN 验证页
platforms/ios/             Swift + Objective-C++ + MNN iOS
platforms/windows/         Node 本地服务、工作区工具、运行环境清单
platforms/uos/             统信离线 Excel 工作台、分卷安装与自检
model-registry/            固定版本、完整文件大小/SHA256、Hugging Face/ModelScope 双源
scripts/                   各平台构建、下载、启动、打包和验收脚本
```

Pi 负责模型调用、工具执行、结果回填与续轮。宿主 `generate` 每次只进行一次真实模型推理，不在 Java/ArkTS/Swift 中另外仿写 Agent 循环。模型权重格式分别采用 MNN 或 GGUF，不能把 Android、OHOS、iOS 的原生库互相复制使用。

共享接口：

```js
window.PocketAIHost.request('capabilities', {})
window.PocketAIHost.request('generate', { messages, tools, model, requestId })
window.PocketAIHost.request('executeTool', { name, args, requestId })
window.PocketAIHost.request('cancel', { requestId })
```

## 共享代码构建

需要 Node.js 20 或以上。Windows 便携准备脚本会下载受校验的 Node，无需将全局 Node 作为最终运行依赖。

```bash
git clone https://github.com/icarus0309/pocketai.git
cd pocketai
npm ci
npm run build
npm test
```

输出 `packages/shared-ui/dist/`，包括 HTML、JavaScript、CSS 和第三方许可。浏览器包包含真实 Pi Agent loop；不会包含未使用的云模型 provider SDK，也不依赖远程 CDN。

## Android 快速开始

先按 [Android 说明](platforms/android/README.md)准备 JDK 17、Android SDK 35 和构建工具。Windows 可通过 WSL 构建：

```powershell
pwsh -File scripts/android/build.ps1 -AndroidSdkLinux /opt/pocket-ai-tools/android-sdk
adb install -r artifacts/android/pocketai-android-0.2.0.apk
```

安装后先打开应用一次，再下载兼容的 2B 模型并导入或传入手机。首次准备需要网络，模型就绪后可断网运行：

```powershell
pwsh -File scripts/models/download-mnn.ps1 -ManifestPath model-registry/qwen3.5-2b-mnn.json -Source auto
pwsh -File scripts/android/install-model.ps1 -Adb adb -Serial YOUR_DEVICE_SERIAL -ManifestPath model-registry/qwen3.5-2b-mnn.json
```

中国境内 Hugging Face 不可用时可显式使用 `-Source ms`。两个来源分别锁定版本并校验相同 SHA256，不将不同来源的断点数据混接。0.8B/2B 使用已锁定的旧格式导出；不能把当前 `main` 的新 tokenizer/图格式随意混入旧 JNI 模型包。

## Windows 快速开始

在 Windows PowerShell 中：

```powershell
.\scripts\windows\bootstrap.ps1
.\scripts\windows\start.cmd
```

打开 `http://127.0.0.1:17840/`。推理服务仅监听 `127.0.0.1:17841`，模型和工具工作区均在本机；不需要云 API key。停止时运行：

```powershell
.\scripts\windows\stop.cmd
```

生成含解释器、运行库、共享 UI、模型权重和启动脚本的分发目录：

```powershell
.\scripts\windows\package.ps1 -WithModel -Compress
```

包中提供微软官方 VC 运行库安装器和缺失检测；纯净机器可能需要先安装随包运行库。当前电脑的成功测试不等于验证了所有 Windows 机器的零依赖运行。CPU 是已测试路径，Vulkan 为可选实验路径。

## HarmonyOS 与 iOS

- HarmonyOS：使用 [平台构建脚本](platforms/harmony/build.ps1)，提供 API 20 公共 SDK、Hvigor 和 JRE 工具路径；安装真机还需开发者本人证书与绑定该设备的调试 Profile。见[完整步骤](platforms/harmony/README.md)。
- iOS：在 Mac 上准备官方 MNN iOS framework、共享 Pi 资源和 Xcode 项目，再由 Xcode 编译、签名、安装。Windows 上连接 iPhone 不能替代 macOS/iOS SDK。见 [iOS 步骤与当前限制](docs/ios.md)。
- 信创平台暂不处理。

## 模型、依赖与边界

- 运行模型必须适配目标推理引擎；原始 Transformers 权重不能直接当作 MNN/GGUF 使用。
- 默认先验证小模型。27B、NPU 大模型推理、存储换页推理均没有在本版本验收，不能由微型 CANN 卷积成功推导出来。
- Android 原生媒体页可进行图片与视频抽帧输入；共享 Agent 当前以文本和文件工具为验收范围。各平台媒体能力并不等同。
- Pi 的停止会请求宿主取消；部分原生引擎在 prefill 阶段无法立即打断，平台说明会注明。
- Git 仓库保存源码、必要的可分发原生库、固定依赖清单和脚本；不提交模型大权重、SDK、用户工作区、API 凭据、Apple/Huawei 私钥、证书或 Profile。

## 开源来源

- [Pi](https://github.com/badlogic/pi-mono)：MIT；精确 npm 版本与完整性记录在 `package-lock.json`。
- [MNN](https://github.com/alibaba/MNN)：Apache-2.0；各原生包保留相应许可与来源。
- [llama.cpp](https://github.com/ggml-org/llama.cpp)：MIT；Windows 固定版本和 SHA256 见运行环境清单。
- Qwen 模型遵守其各自许可；Windows GGUF 为明确标注的社区转换，不冒充 Qwen 官方量化发布。

完整许可随相应源码、原生库或发行包附带。
