# 口袋 AI 统信离线版

面向统信 UOS 20 专业版 1070 和兆芯 KX-7000，要求 Linux x86-64、AVX2、FMA、F16C、BMI2、glibc 2.28 或更高，建议 32 GB 内存。使用系统终端、浏览器、常规 Linux 桌面基础库和命令。仅使用 CPU，无需安装显卡驱动。模型只用于文本及工具计划。

## 离线交付

整目录复制 `PocketAI-USB` 到获准使用的 U 盘，所有文件均小于 4 GiB。首次在 U 盘目录中打开终端，运行 `sh start.sh`。启动器校验程序包、合并三个权重分卷，然后对落盘模型做完整 SHA-256 校验。在用户主目录准备至少 8 GiB 空间。安装和推理均无需联网，不改系统库，不调用 sudo。按终端提示弹出 U 盘。以后运行 `sh ~/PocketAI/start.sh`，访问 http://127.0.0.1:17840/ 。详见[用户说明](README.txt)。

浏览器仅访问本机 Node 服务。模型服务只在 127.0.0.1 随机端口监听，使用单次会话密钥。不要将任一端口转发到外部网络。单用户桌面工具，不支持多用户隔离。若设备执行策略要求签名，请按单位流程审批。普通 tar 交付包未做统信应用签名。

## 处理流程

- 共享 `createLocalAgent` 通过可选的 `toolSchemas` 注入专用 Excel 工具。使用上游 Pi 0.73.1 的 Agent 循环、工具校验和事件流，禁用云供应商注册。默认共享文件工具不会暴露给此宿主。
- 读取用户选择的表头与工作表名。Qwen3.5-9B 使用 llama.cpp 的 JSON Schema 约束生成计划。模型不接收整表或本地文件路径。会话可包含用户输入、之前的结果摘要和表头。
- Python 只执行固定的表格操作，不执行模型提供的 Shell、Python 代码或 SQL。利用 openpyxl、xlrd 和 csv 读取，使用 Decimal 求和、逐行写新工作簿并回读计数。成功摘要直接使用工具结果，避免二次生成改写数值。工具失败最多反馈一次重试。规则模式直接调用同一个处理器。
- 已内置 pandas、NumPy 和 DuckDB 供后续扩展和环境自检。当前无任意脚本执行或动态安装入口。批量大表、求和列口径、关联键和金额精度请按样表复核。XLSX 公式拒绝处理。XLS 使用保存的缓存值。输出仅保留数据和来源信息，不保留模板或宏。

## 从源代码打包

在联网的 Ubuntu 24.04 x86-64 或 WSL 中准备 Node 22、npm、Python 3.12、curl、CMake、Ninja、binutils、Git 和 GNU 工具。建议预留 25 GiB 空间。工作目录位于原生 Linux 文件系统时构建更快。切勿在 Git 目录中存放缓存或权重。

```bash
cd platforms/uos
bash build-kit.sh "$HOME/pocketai-cache" "$HOME/PocketAI-USB"
python3 verify_kit.py "$HOME/PocketAI-USB"
```

构建脚本依次完成以下步骤。临时构建目录由 mktemp 创建并打印，便于排错和增量验证。

1. `dependencies.py` 拉取并校验 Node 22.22.0、Astral python-build-standalone CPython 3.12.16、固定版本的 Python wheels、Zig 0.14.1，以及 llama-cpp-python 0.3.38 源码包中附带的 llama.cpp 源码。用 Zig C/C++ 指定 glibc 2.28 目标，关闭 OpenMP、TLS 和本机指令集自动探测。携带 Ubuntu zlib 与许可。替换构建环境后请再次检查所有 ELF 的版本依赖。
2. `fetch_model.py` 分段下载 [Unsloth Qwen3.5-9B Q4_K_M](https://huggingface.co/unsloth/Qwen3.5-9B-GGUF) 的 [ModelScope 副本](https://modelscope.cn/models/unsloth/Qwen3.5-9B-GGUF)。[原模型](https://huggingface.co/Qwen/Qwen3.5-9B)采用 Apache-2.0。权重 5680522464 字节，SHA-256 为 `03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8`。若从其他渠道取得相同文件，放入缓存目录并命名为 `Qwen3.5-9B-Q4_K_M.gguf`。未通过校验请重新下载到空缓存目录。
3. `split_model.py` 拆分传输文件。根目录 npm ci 后由 `build.mjs` 打包本地宿主，检查包含 Pi Agent 及无云 SDK。原生组件在 Linux 构建，打包时保留权限及 Python 符号链接。不得在 Windows 下解压再逐文件复制。
4. `pack.sh` 生成离线目录、使用说明、虚构示例及校验清单。版本未包含企业签名和更新服务。仅向经过批准的终端分发。

## 验证

- 仓库根目录执行 `npm test`，检查共享 Agent 和 UI。
- 在目标系统运行 `sh ~/PocketAI/start.sh --check`，检查运行时和 8 项合成数据测试，不加载模型。
- 服务器已启动时，可在测试机上调用 `OPENBLAS_NUM_THREADS=1 ~/PocketAI/app-*/python/bin/python3 -B validate.py --full`。如果安装过多个版本，请显式替换 app-* 为目标版本目录。这个开发测试会上传虚构的两份 XLSX、校验汇总和输出源行号、确认真实 Pi 调用事件，再执行对账和普通问答。结果将作为新文件保留在测试账户下。

兼容测试环境为 WSL x86-64 的 Debian glibc 2.28 用户空间，网络命名空间仅启用回环。实测不等于已在物理兆芯电脑验证系统策略和推理速度。
