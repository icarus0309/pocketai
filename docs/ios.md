# iOS 本地 Pi Agent

当前交付是可在 Mac 上继续构建的源码工程与官方 SDK 准备脚本。**尚未执行 Xcode 构建、Apple 签名、iPhone 安装或推理测试，也没有生成 IPA。** Windows 上完成的是官方 iOS SDK 的下载、完整哈希核验、ARM64 Mach-O 静态库及 LLM 符号核验。CPU 是默认后端；Metal 可显式选择，但未验证实际 GPU 执行、算子回退、速度或内存峰值。

跨平台证据边界见[验收记录](validation.md)，静态核验细项见 [iOS verification](../platforms/ios/verification.json)。

## 已实现的宿主

- UIKit + WKWebView 加载仓库构建出的 `packages/shared-ui/dist`，使用 `pocketai://ui/` 本地资源协议。界面没有 CDN；CSP 禁止网络连接，导航和 native bridge 限于本地顶层页面。
- 运行共享包固定的真实 `@mariozechner/pi-agent-core@0.73.1`。宿主只完成一次本地模型生成，Agent 的工具循环和后续模型调用由 Pi 执行。
- `window.PocketAIHost.request()` 通过共享桥发送 `{id,method,payload}` 到 `window.webkit.messageHandlers.pocketai`。Swift 以 JSON 序列化回调 `window.PocketAIBridge.resolve(id,{result})` 或 `{error}`。
- `generate` 保留完整的 OpenAI messages 历史。assistant tool calls 序列化为 Qwen `<tool_call>`，工具结果连同 `name`、`tool_call_id` 回填为 `<tool_response>` 用户消息。不会只发送最后一条 prompt，也不会在宿主内另写一个 Agent 循环。
- ObjC++ 调用官方 `Llm::createLLM/set_config/load/reset/apply_chat_template/tokenizer_encode/response(ChatMessages)`。在真实推理返回前不会制造文本或指标。默认 CPU、4 线程、low memory、关闭 thinking，最多 512 个新 token，总上下文预算 4096 token；超限报错，避免静默丢弃工具历史。
- 沙箱工具只有 `list_files`、`read_file`、`write_file`，限于应用 Documents 下的 `agent-workspace`。检查相对路径及符号链接，读写 UTF-8 文件最多 64 KiB，列表最多返回 200 项；没有 shell、联网工具或模型仓库代码执行。
- 提供原生模型文件夹导入：仅接受随应用打包的 0.8B/2B 官方固定版本清单，七文件逐个完整 SHA-256 校验后安装。首次生成及后续生成再次验证文件。没有把原始 safetensors 冒充为可直接运行模型。
- 取消使用原子标记，由推理线程的输出回调合作停止；模型加载或首次 token 前的 prefill 可能不能立即停止。进入后台或内存警告时请求停止并释放引擎。没有宣称支持后台持续推理。

iOS 首版是**文本 Agent**。图片/视频聊天和在线模型下载管理尚未接入；可先在电脑按仓库 registry 下载，再通过“文件”导入。`capabilities` 明确返回 `media:false, openChat:false`。ModelScope/Hugging Face 只是准备权重的来源，离线生成不会请求云端 API。Metal 后端属于 Apple GPU 路线，不能据此称为 Apple Neural Engine 加速。

## 已核实的官方 SDK

| 字段 | 值 |
| --- | --- |
| 发布 | [Alibaba MNN 3.6.2](https://github.com/alibaba/MNN/releases/tag/3.6.2) |
| 资产 | `mnn_3.6.2_ios_armv82_cpu_metal.zip`，3,639,079 bytes |
| 官方地址 | [GitHub Release 资产](https://github.com/alibaba/MNN/releases/download/3.6.2/mnn_3.6.2_ios_armv82_cpu_metal.zip) |
| ZIP SHA-256 | `e095b387a85339d3926ba090e2d48fa2303a43f11e1cb3115f91b77174c9b9dd` |
| framework | `MNN-iOS-CPU-GPU/Static/MNN.framework` |
| 二进制 | 11,882,016 bytes，Apple ARM64 Mach-O object archive，`std::__1` |
| 二进制 SHA-256 | `4942d54ea7d28f966cb2507fc75b09c387c079aa9bf8bb19eaff14b12343fe24` |
| 源码版本 | `7e3c6fb5225d3ccf22807ee641332669df34650d` |
| 许可 | [Apache-2.0 原文](https://github.com/alibaba/MNN/blob/3.6.2/LICENSE.txt) |

Windows LLVM 静态检查实际找到了 `Llm::createLLM`、`destroy`、`load`、`set_config`、`reset`、`response(ChatMessages,...)`、`apply_chat_template(ChatMessages)`、`tokenizer_encode` 的**已定义符号**。framework 自带 `Headers/llm/llm.hpp`。检查记录在 `platforms/ios/sdk-manifest.json`；Mac 准备脚本会重新核对 ZIP、库文件哈希和所需 LLM 符号。使用的是 iOS 真机静态 framework，没有复用 Android/OHOS `.so`，也没有把 ARM64 直接等同于 iOS Simulator 兼容。

## Mac 上构建

需要完整 Xcode/iOS SDK、Xcode Command Line Tools、Node.js 20+、npm 和 XcodeGen。脚本没有自动创建或登录 Apple 账户，也不安装未经核验的第三方 SDK 二进制。可自行用 Homebrew 安装 XcodeGen。官方静态库由较新的 Apple SDK 构建，首次落地建议使用当前完整 Xcode；最低系统兼容性仍以实际链接及设备验收为准，不能仅凭 framework 元数据下结论。

在仓库根执行：

```bash
bash scripts/ios/prepare-sdk.sh
bash scripts/ios/build.sh
```

`build.sh` 会执行固定 lockfile 的 `npm ci --ignore-scripts && npm run build`，复制共享 UI 和两份 model registry，再用 XcodeGen 生成 `platforms/ios/PocketAI.xcodeproj`，最后运行 `xcodebuild ... CODE_SIGNING_ALLOWED=NO`。已构建好共享 UI 时可传 `SKIP_WEB_BUILD=1`。模型权重不会打进 App。生成的 unsigned `.app` 即使构建成功也不能直接安装到生产 iPhone。该脚本只面向 `iphoneos/arm64`；官方资产没有提供本工程可用的 Simulator slice。

需要真机时，在 Xcode 打开项目，在 Signing & Capabilities 中由开发者本人选择自己的 Team、合法签名和可用 Bundle ID，按 [Apple 真机运行指引](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device) 完成设备开发设置与运行。Apple 账户类型、设备注册、系统版本和分发方式会影响签名要求；仓库不会索取或提交账户密码、证书私钥、设备标识。

开发者已在本机准备好签名与 ExportOptions plist 后，才可调用：

```bash
DEVELOPMENT_TEAM=YOUR_TEAM_ID \
BUNDLE_ID=your.own.bundle.id \
EXPORT_OPTIONS_PLIST=/absolute/path/ExportOptions.plist \
bash scripts/ios/package.sh
```

脚本调用正常的 Xcode archive/export，使用已有签名配置；没有 `-allowProvisioningUpdates`，不会代替开发者登录或申请账户。导出是否可用由 Xcode 和实际签名结果决定，目前仓库中没有已验证的 IPA。

## 模型准备与导入

例如在 Windows 仓库根下载锁定的模型：

```powershell
pwsh -File scripts/models/download-mnn.ps1 -ManifestPath model-registry/qwen3.5-0.8b-mnn.json -Source ms
pwsh -File scripts/models/download-mnn.ps1 -ManifestPath model-registry/qwen3.5-2b-mnn.json -Source ms
```

0.8B 七个运行文件共 542,300,560 bytes；2B 共 1,381,346,269 bytes。后者锁定 legacy HQQ 4-bit/block64 导出，避免混入官方 main 在 2026 年 11 月切换的 fused/mtok 文件。文件清单、两源固定 revision 和完整 SHA-256 在 `model-registry`。下载包大小不等于推理峰值内存，也不保证未知型号 iPhone 能运行 2B。

将对应模型文件夹复制到 iPhone 的“文件”，在 App 右上角“模型”选择匹配的 0.8B 或 2B 导入，再选择文件夹。只读取并复制 registry 指定的七个数据文件，不加载目录内的脚本。先以 CPU 验证 0.8B，再尝试 2B；成功后再单独比较 Metal。没有通过实际 iPhone 验收前，不应对外给出速度、功耗、内存或设备覆盖承诺。

## 尚待 macOS／设备验收

1. Xcode 实际编译、ObjC++/Swift 链接和签名安装。
2. 选定 iPhone 的 CPU 0.8B 单轮生成与峰值内存、前后台行为。
3. 真实 Pi Agent 至少完成一次“读取工作区 → 处理 → 写入”的多轮调用，核对工具结果回填。
4. 取消、超上下文、错误哈希、沙箱越界和符号链接拒绝路径。
5. 设备允许时再验证 2B 与 Metal，使用真实耗时和可获得的硬件证据报告结果。
