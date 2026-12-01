# 历史原生验证页面说明（0.1.3）

本文记录 0.1.3 及此前原生 CPU/NNRt 验证页面的实现与当时范围，其中“单轮”“无历史”等描述不适用于新版 Pi 入口。**0.2.0 的共享 Pi Agent、ArkWeb 桥、构建方法与当前验证状态见 [上级平台说明](../README.md)。**

旧页面保留为 `NativeChat.ets`。此前的设备结论只能归属其原版本；0.2.0 本次只完成本地编译，尚未做原生鸿蒙真机验收。

---

# 口袋 AI · 原生鸿蒙能力验证 App

这是 Stage 模型 ArkUI + NAPI 工程，用于验证 Mate 80 Pro Max 普通应用进程
访问公开 NNRt / CANN 接口及本地 CPU 语言模型的能力。**0.1.0—0.1.3均已
完成官方调试签名、真机安装与启动；CANN微型卷积累计三次数值通过，0.1.3已用
MNN 3.6.2 CPU引擎真实生成Qwen3.5-0.8B中文。未采集硬件 trace，LLM未使用NPU。**

当前是**单轮离线文本**原型，无 Internet 权限，不保留聊天历史。图片／视频输入、
在线模型下载、4B／9B与NPU LLM均未验收。中文样例未满足两句话要求且含错误表述，
先前算术也答错；当前通过的是加载与真实生成链路，回答质量尚未通过。

## 工程与依赖

- `build-profile.json5`：public OpenHarmony SDK，compile / target / compatible
  均为数字 `20`，`runtimeOS` 为 `OpenHarmony`。
- `hvigorfile.ts`、`entry/hvigorfile.ts`：使用构建器提供的
  `@ohos/hvigor-ohos-plugin` 的 `appTasks` / `hapTasks`。
- `entry/src/main/ets`：中文验证界面，仅使用公开 `@ohos` API。
- 本工程使用公共 SDK 的 `default` 设备类型。OpenHarmony 6/7 上游安装器
  支持 phone 与 default 的兼容匹配；现已在本机完成签名后的真机安装和运行。
  此结果限于本轮调试验证，不代表已通过手机发布审核。
- `entry/src/main/cpp`：公共 API 探针、NAPI 异步工作线程和类型声明。
- 0.1.1 探针原生链接依赖为 `libace_napi.z.so`、`libhilog_ndk.z.so`、`libdl`、
  `libm`，CANN 公共接口从系统库动态加载；不依赖商业 `hms` SDK 链接库。
  0.1.2／0.1.3另接入 MNN 3.6.2 OHOS ARM64 CPU库，已在本机加载0.8B模型生成文本。
- 官方 NNRt 头文件复制自相邻 `../probe/include`，CANN 的少量公开声明复制自
  `../probe/cann_public_probe_abi.h`；ABI 原始来源与固定提交见
  [独立探针说明](../probe/README.md)。
- `cann_singleop_probe.cpp` 另外按华为当前[单算子公共 API 参考](https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit-hiai-single-op-8h/)
  核对了函数签名与两个按值传递的参数结构体，原始链接保留在源码头部。

构建器由主任务准备：Hvigor / ohos plugin `6.26.22`、与它兼容的 Node、JDK，
以及 public API 20 SDK 的 `ets`、`native`、`toolchains`、`js`、`previewer` 组件。
`native` 应包含 CMake、Ninja、LLVM 和 sysroot；`ets` 应含对应的 ArkTS
编译工具。SDK 必须保持组件版本一致。缺组件时报告缺失项，不编造下载内容。
仅需 public API 20 组件；本工程不依赖整套 API 26 SDK。

本次 Hvigor 使用 `OHOS_BASE_SDK_HOME`，或通过 `local.properties` 的 `sdk.dir`
指向标准 SDK 根目录：

```text
<SDK root>/
└── 20/
    ├── ets/
    ├── native/
    ├── toolchains/
    ├── js/
    └── previewer/
```

实际 SDK 位置、构建器可执行文件和全局依赖由主任务管理。本目录没有安装或
修改主任务的 npm / ohpm 工具。

`syscap.json` 仅将界面、Ability、NAPI、窗口和 HiLog 六项公开能力设为安装要求。
其 `removedSysCaps` 从本次官方 API20 的 `device-define/default.json` 中扣除
这六项生成，避免将默认设备全部无关能力变成探针安装前提。NNRt/HiAI 不作为
必需安装能力，实际可用性由探针动态查询；没有修改 SDK 的设备定义或校验器。

## 构建与调试签名

当前仓库统一使用相邻的 [../build.ps1](../build.ps1) 与[新平台说明](../README.md)构建：脚本复制源码到 ASCII 路径构建，
保留工作区源码，并使用物理 ASCII native SDK，避免 Hvigor/Ninja 中文路径问题。
当前 SDK 根为 `D:\pocketai-harmony-sdk`，可通过 `-SdkRoot` 覆盖。
仓库不附带 `hvigorw` wrapper；构建脚本通过提供的 Hvigor 安装执行对应任务。

标准产物通常位于 `entry/build/default/outputs/default/`，以实际构建日志为准。
先检查 HAP 含 `ets/modules.abc`、资源、模块配置和
`libs/arm64-v8a/libentry.so`，再计算产物 SHA-256。

根配置的 `signingConfigs` 为空，也没有 product `signingConfig` 引用。
构建脚本的未签名 HAP 仍须通过相邻 `../signing/sign.ps1` 使用合法材料签名。
**历史 0.1.0—0.1.3 使用正常调试签名完成安装与启动；该结果不属于新版 0.2.0 验收。** 私钥、口令和设备
UDID 不写入此说明；没有生成虚假 Profile、关闭验签或绕过 shell 执行限制。

## 界面操作与结论

1. **读取设备能力**：动态加载公开系统库，查询 HiAI 版本、NNRt 可见设备 ID、
   名称和类型，将逐步返回码显示在界面。
2. **验证 NPU 卷积**：先确认名称精确为 `HIAI_F` 且类型为 ACCELERATOR 的
   CANN 后端可见；其他加速器只列信息。通过独立 `HMS_HiAISingleOp*` 公共
   接口执行 FP32 NCHW `1×16×2×2` depthwise 1×1卷积，每通道输入
   `[1,2,3,4]`、权重2、偏置1，使用 ION 输入／输出及 workspace，同步执行
   后逐一核对64个输出，预期每通道 `[3,5,7,9]`。未确认后端或接口缺失则停止。
   依据见[华为单算子应用指南](https://developer.huawei.com/consumer/en/doc/HarmonyOS-Guides/cannkit-single-operator-application/)。
3. **单轮 CPU 文本生成**：使用本地 Qwen3.5-0.8B-MNN、MNN3.6.2 CPU四线程、
   low memory。0.1.3输入 `请用两句话介绍西安。` 后真实生成中文，加载wall971ms、
   生成wall830ms，18个prompt tokens、38个generated tokens，状态`NORMAL_FINISHED`。
   实际只回答一句且含“大唐天城”不准确表述；这是链路通过，不是回答准确性或
   指令遵循通过，也没有断言EOS终止。完整输出与诊断见tests中的验收记录。

0.1.2先前对 `What is 6 times 7? Reply only with the number.` 输出 `49`，正确答案
为42。该失败保留在历史开发日志；原始日志未随本仓库发布。期间应用被
切到后台，43,191ms生成wall不能当作纯前台性能基准。0.1.3的830ms同样是一次
观测值，不是独立硬件测量或稳定吞吐基准。

模型实际读取 App `filesDir=/data/storage/el2/base/haps/entry/files` 下的
`models/qwen3.5-0.8b-mnn/config.json`。7个模型文件的手机SHA256均与电脑一致，见
历史开发环境的实际模型目录校验记录（未随仓库发布）。此前传到
`/data/storage/el2/base/files` 的旁路副本未被此次模型读取，不能混用其目录证据。
即使本地存在视觉权重文件，也不代表图片／视频功能已实现。

旧 Add 图在系统 `NNBackend::GetSupportedOperation` 支持查询中两次崩溃：
首次为 `SIGBUS @0x1`，冷启动直测为 `SIGSEGV @0x38`。0.1.1 已移除该运算
入口对 `OH_NNModel_GetAvailableOperations` 的调用，采用上述独立单算子路线；
没有把两种故障统称为 SIGBUS，也没有将它们推断为全部 NPU 接口不可用。

0.1.1探针调用在 NAPI worker 中串行运行，界面等待期间禁用探针按钮。
该版本日志在内存中保存，下一次操作覆盖上一结果；不写用户文件、不后台上传。
界面日志可以长按选择复制。0.1.2／0.1.3的LLM入口已实际完成上述单轮生成，
不保留上一轮聊天历史，不通过网络推理或上传。

本机三次独立卷积（0.1.1两次、0.1.3接入MNN后一次）均为 `Init=0`、`Execute=0`，
64元素最大误差0，资源清理
返回码均为0。此结果证明该 API 路径与该微型算例的数值正确性。**尚未收集
硬件 trace，不能独立认定物理 NPU 执行，不能声称 LLM 已接入 NPU**，也不能
推出 ViT、MatMul 或任意模型的兼容性、速度和内存占用。单算子路径没有使用
旧整网编译接口的 NPU-only／禁回退配置，不将旧配置写成本次验证结果。
加载失败、设备列表为空、公共参数读取 error 1002 等，均不能单独证明手机
硬件没有 NPU。它们应按具体失败阶段继续分析。

## 已完成验收与待办

- 探针 C++ 已通过本地 API20 LLVM / AArch64 语法检查；单算子实现还通过
  `-fsyntax-only -Wall -Wextra -Werror` 与 ARM64 参数结构体尺寸断言。
- 探针 JSON／JSON5 配置与 SVG 已解析，调试签名材料由主流程单独管理。
- 完整 Hvigor、ArkTS、CMake/Ninja、资源和 HAP 打包均已通过。
- 早期未签名包曾返回 `9568320: no signature file`；后续官方证书、Profile 与
  HAP 签名已校验，0.1.0—0.1.3均已在手机安装、启动和完成页面验收。
- NNRt 枚举出 `HIAI_F` 与另一个 NPU 设备；独立卷积在北京时间2026年11月30日
  22:02:03和22:02:30两次通过；0.1.3接入MNN后再通过一次，共三次。
- CPU0.8B已完成真实中文生成；模型7文件已在实际App目录校验。回答质量未通过，
  0.1.2算术失败与后台计时限制保留，没有只展示成功样例。
- 多轮历史、在线下载、4B／9B、离线图像／视频对话、NPU LLM、峰值内存、
  稳定token/s基准、NPU加速比与硬件trace均未验收。

上述中文结果、诊断、CANN 复验及硬件探索记录属于历史开发日志，未随本仓库发布；
本页保留当时结论范围，不将缺失原始日志写成可复现的新验收。当前公开状态见
[本轮验收记录](../../../docs/validation.md)。独立 `../probe` 目录
中的旧实验说明保留历史，不将其替换为当前 App 的新验收结果。
