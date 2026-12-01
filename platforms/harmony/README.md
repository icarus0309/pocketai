# PocketAI 原生鸿蒙

0.2.0 将共享 Pi Agent 界面嵌入 ArkWeb，由官方 `@mariozechner/pi-agent-core@0.73.1` 负责模型调用、工具执行与结果回填。宿主提供 MNN CPU 单次生成和应用沙箱内的三个文件工具，没有在 ArkTS/C++ 中重写 Agent loop。

## 当前验证范围

- 0.2.0 已在 Windows 使用 OpenHarmony API 20 SDK 完成本地 ArkTS、C++、NAPI 与 unsigned HAP 构建。
- 新的 ArkWeb Pi 对话、角色消息模板与多轮工具流程尚未在原生鸿蒙真机验收；本次未操作鸿蒙设备。
- `NativeChat.ets` 保留早期单轮 CPU 文字与硬件接口验证页面，通过页顶“原生验证”进入。旧版验收不能替代 0.2.0 Pi 的设备验收。
- 当前 Harmony Agent 接口仅接收文字消息，没有图片/视频上传或模型在线下载界面。共享 UI 的“图片/视频”入口在此平台隐藏。
- MNN 3.6.2 官方 OHOS ARM64 CPU 运行库已随应用打包，来源、许可证、SHA256 记录在 `app/vendor/mnn-3.6.2/`。没有宣称模型在 NPU 上运行。

跨平台结论与本轮 HAP 的脱敏构建摘要见[验收记录](../../docs/validation.md)。

## 构建

先在仓库根目录构建共享前端：

```powershell
npm ci
npm run build
```

准备 Java 21、Hvigor 与 OpenHarmony API 20 SDK 后，执行：

```powershell
& .\platforms\harmony\build.ps1 `
  -ToolsRoot 'D:\pocketai-tools\harmony' `
  -SdkRoot 'D:\pocketai-harmony-sdk' `
  -StageRoot "$env:LOCALAPPDATA\Temp\pocketai-harmony-stage"
```

`ToolsRoot` 需要包含 `jre21/<runtime>/bin/java.exe` 和 `hvigor/node_modules/@ohos/hvigor/bin/hvigor.js`，也可通过 `POCKETAI_HARMONY_TOOLS` 指定。SDK 参数独立于仓库父目录。构建脚本复制共享离线资源，并在 ASCII 路径编译源码副本，避免 Hvigor 对中文工程路径的限制。

输出 `artifacts/harmony/pocketai-harmony-pi-0.2.0-unsigned.hap`。这是**未签名构建产物**；真机安装还需要匹配 bundleName `com.pocketai.harmonyprobe`、真实设备与开发者身份的调试签名。沿用既有合法签名时请保留源码外的原密钥与 Profile，参见 `signing/`，不要重新生成一套不匹配的身份。构建不会自动签名、安装或读取设备。

## 本地模型与桥接口

模型文件须事先完整放入应用 `context.filesDir/models/<model-id>/`；支持的目录 ID 为 `qwen3.5-2b-mnn`、`qwen3.5-0.8b-mnn`、`qwen3.5-4b-mnn`。检测 `config.json`、`llm_config.json`、`llm.mnn`、`llm.mnn.weight` 与 `tokenizer.txt` 或 `tokenizer.mtok`。仅文件存在不会证明来源、校验和或真机推理成功，当前页面不会声称已验证。模型不随 HAP 分发。

浏览器通过 `PocketHarmony.postMessage(JSON.stringify({id,method,payload}))` 调用宿主。宿主以 `PocketAIBridge.resolve(id,{result:...})` 或 `{error:...}` 返回。详细共享合同见 [Agent 集成说明](../../packages/agent-core/INTEGRATION.md)。

- `capabilities` 返回已检测模型、平台与可用工具。
- `generate` 将完整 OpenAI 角色消息传给 `runLocalChat(configPath, messagesJson[])`。MNN 的公开 `ChatMessages` API 使用 `{"json",fullMessageJSON}`，保留 `system/user/assistant/tool` 以及 `tool_calls`/`tool_call_id`；不把工具结果伪装成新用户消息。
- `executeTool` 支持 `list_files({path?})`、`read_file({path})`、`write_file({path,content})`。根目录固定为 `filesDir/workspace`，拒绝绝对路径、`..` 与符号链接，读写上限 64 KiB，目录列表最多 200 项，不提供 shell 或网络工具。
- `cancel` 只标记取消并丢弃原生完成后的结果；不能中断当前 native prefill/decode。界面随后调用新任务仍可能收到“正在运行”。

当前每次 `generate` 创建并释放 MNN 模型实例，以避免不确定的原生缓存历史污染。CPU 4 线程、关闭 thinking/mmap；最多 32 条、合计 32 KiB JSON 消息，实际模板输入限 3840 tokens、输出限 256 tokens，超限明确报错，不静默截断。宿主没有流式 token 回调，界面在单次生成结束后显示文本。

## 待真机验收

安装正常调试签名的 0.2.0 后，需要检查离线资源能加载、模型实际生成、两轮对话角色保留，以及 Pi 的 `write_file → read_file → 最终回答` 工具结果回填。只有完成这些真实设备检查后，才能将新版本标记为 Harmony Agent 已验证。
