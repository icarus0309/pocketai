# Windows 本地 Agent

Windows x64 首版采用 **Pi 0.73.1 + llama.cpp b12774 + Qwen3.5-2B Q4_K_M + Node 24.18.1**。Pi 与依赖编译进共享前端 `pocketai.js`；便携包自带官方 Node 解释器和 llama-server，不依赖电脑预装 Node、Python、CUDA 或付费 API。纯净 Windows 首次可能还需安装包内附带的微软官方 VC x64 运行库；启动脚本会检查并给出离线安装命令，不自动改动系统。

模型是 **bartowski 社区量化版**，不是 Qwen 官方发布的 GGUF。模型下载固定 Hugging Face revision；国内备用 ModelScope 文件固定 commit，两个仓库的文件 SHA256、字节数已核对一致。运行时和模型的精确 URL / SHA256 见 `runtime-manifest.json`。默认只有文本权重，没有视觉投影器，首版不能在 Windows 上理解图片、视频。

## 从源码首次准备

在仓库根目录运行（下载阶段需要联网）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/windows/bootstrap.ps1
```

它下载、校验、解压官方 Node 与 llama.cpp CPU 运行时，下载约 1.40 GB 的模型，再用便携 Node/npm 安装锁定依赖并编译 Pi 共享 UI。已有 `package-lock.json` 时使用 `npm ci`。不自动启动服务、不修改系统 PATH、不要求管理员权限。

也可以分别执行：

```powershell
./scripts/windows/download_runtime.ps1 -Backend cpu
./scripts/windows/download_model.ps1                         # 先 HF，失败再 ModelScope
./scripts/windows/download_model.ps1 -Source modelscope      # 国内直连备用
npm ci --ignore-scripts
npm run build
```

`curl.exe` 下载时复用当前 Windows 系统代理；ModelScope 备用下载使用直连。支持 `.partial` 断点续传；只有 SHA256 完全匹配才安装。校验不符的文件不自动覆盖，也不会降低校验标准。

## 启动、工作区与停止

双击 `scripts/windows/start.cmd`，或运行：

```powershell
./scripts/windows/start.ps1 -Backend cpu
./scripts/windows/start.ps1 -NoBrowser -Threads 8 -ContextSize 4096
./scripts/windows/start.ps1 -Workspace 'D:/我的 Agent 工作区' -Port 17840 -ModelPort 17841
./scripts/windows/stop.ps1
```

默认地址 `http://127.0.0.1:17840/`，推理 API `127.0.0.1:17841`，均只绑定本机。首次载入模型后，断网可继续对话和执行文件工具。端口占用会报错，不会关闭占用端口的其他软件。

默认工作区是 `platforms/windows/data/workspace/`，会话由共享 UI 保存到该浏览器的本地存储。工具仅支持 `list_files`、`read_file`、`write_file`，可列出、读取、创建或覆盖工作区内文本。单文件上限 64 KiB；拒绝目录穿越、Windows ADS、符号链接/目录联接、常见私钥与 `.env` 路径。此处是文件访问范围约束，不提供通用 Shell 或执行任意模型代码的权限。

停止脚本只结束本安装记录的 PID，并同时核对可执行文件路径、进程启动时间，防止 PID 被其他进程复用。日志保存在 `platforms/windows/data/logs/`，不上传服务器。

如需尝试 Vulkan：

```powershell
./scripts/windows/download_runtime.ps1 -Backend vulkan
./platforms/windows/runtime/llama-b12774-vulkan-x64/llama-server.exe --list-devices
./scripts/windows/start.ps1 -Backend vulkan
```

Vulkan 是显式可选项。能枚举 GPU 也不代表对当前模型更快，应结合实际生成时间和日志判断。默认 CPU 路径适合先完成基线验收。

## 制作独立便携包

完成首次准备与共享 UI 编译后：

```powershell
./scripts/windows/package.ps1 -WithModel
# 可选：直接生成 ZIP
./scripts/windows/package.ps1 -WithModel -Compress
# 轻量包不含权重；使用方先双击 download.cmd 下载固定权重
./scripts/windows/package.ps1
```

产物在 `platforms/windows/artifacts/PocketAI-Windows-x64-<版本>/`。复制整个文件夹到另一台 Windows x64 电脑，双击包根目录 `start.cmd`；包含模型的包在运行库齐全后启动与推理不需要联网。`stop.cmd` 用于停止。轻量包先运行 `download.cmd`，已有共享 UI 不重新安装 npm 依赖。

微软 VC x64 安装器版本固定为 14.52.37029.0，下载时校验 SHA256 和有效 Microsoft Corporation Authenticode 签名。它保存在 `platforms/windows/runtime/vc-redist-14.52.37029.0/VC_redist.x64.exe`。本机已有运行库，未运行安装器；其他电脑若缺失，可手动执行 `VC_redist.x64.exe /install /passive /norestart` 后重试。没有从本机 System32 复制系统 DLL。

包内只放运行时、固定模型（指定 `-WithModel` 时）、共享 UI、许可说明和启动脚本，**不打包工作区、会话、日志、账号、签名私钥**。Node 官方发行包包含其自身许可；llama.cpp 发行包许可随运行时保留；Pi 依赖声明在共享 UI 的 `THIRD-PARTY-NOTICES.txt`。分发前仍需遵守各上游模型和软件许可。

## 验证状态

另见[本轮各平台验收记录](../../docs/validation.md)。

- 当前电脑：Windows 11 x64，i7-1270P，Intel Iris Xe，约 32 GB RAM。
- 已通过：官方 Node / llama.cpp CPU ZIP 与完整 2B GGUF 的 SHA256；微软 VC 安装器 SHA256 与有效 Microsoft 签名；使用下载的便携 Node 执行中文文件、越界、私密路径、大文件、二进制和目录联接拒绝测试。
- 2026-12-01 已实际在本机运行 2B CPU 推理：源码目录与复制后的完整便携目录各完成一次中文对话，以及真实 Pi 的 `read_file → write_file → 最终回复` 闭环，每次 3 次模型调用。复制目录短句响应约 0.94 秒（单个样例，不代表通用速度）；实际写出的文件已读回核对。HTTP 越界工具访问与跨源请求拒绝也通过。证据保存在源码目录的 `platforms/windows/data/tests/windows-e2e.json`。
- 已验证 Windows PowerShell 5 的中文路径启动、停止与进程身份检查；复制包实际使用自身的 Node、模型与 DLL。运行库已存在于这台电脑，没有执行附带的 VC 安装器。
- 2B 模型是能力基线：一次任务要求“一行”时曾实际写成三行，格式遵循仍有限；工具闭环通过不等于任意复杂 Agent 任务可靠。
- 已通过主任务的 CUA 浏览器真实操作：Pi 创建 `ui-proof.txt`，再读取文件并给出最终回复；磁盘独立核对内容为 `LOCAL_PI_OK`。共享界面的历史文本恢复显示已修复，刷新后的回显由主任务另行复核。
- 未验证：Vulkan 加速、纯净或独立离线电脑、Windows 图片/视频理解。
