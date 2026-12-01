# 正常华为调试签名准备

本目录仅保存脚本和说明。密钥、CSR、证书、Profile 与 DPAPI 状态应保存在源码外，
不能提交到公开仓库。本文描述正常调试签名流程，不代表本次 0.2.0 已签名或安装。

流程使用现有官方 `hap-sign-tool.jar`：

1. 主任务先确认真实的未签名 HAP 已经成功构建。
2. `prepare.ps1` 在源码外创建或复用同一份 ECC P-256 密钥，输出公开 CSR。
3. 用户在华为开发者网站／AppGallery Connect 使用该 CSR 申请调试证书，
   并为实际 bundleName 和真机 UDID 申请正式签名的调试 Profile。
4. `sign.ps1` 使用这一密钥、下载的 `.cer` 和 `.p7b` 签名 HAP，并运行工具验证。

不生成自签的应用证书／Profile，不冒充华为，不使用生产机验签绕过。
`prepare.ps1` 的主体是
`CN=PocketAiDebug,OU=Personal,O=Personal,L=Xian,ST=Shaanxi,C=CN`。
本地 p12 是私钥容器；用于生产机调试签名的证书与 Profile 必须由正常华为
流程获取。工具验签成功也不等于已经在目标手机安装成功。

## 目录和依赖

默认 StageRoot 使用当前用户的 `LOCALAPPDATA`，不固定 Windows 用户名：

```text
%LOCALAPPDATA%/Temp/pocketai-harmony-stage/
├── jre21/bin/java.exe
├── sdk/20/toolchains/lib/hap-sign-tool.jar # build.ps1 建立的 SDK junction
├── public/signing/PocketAiDebug.csr      # 仅此公开请求文件用于网页申请
├── private/                            # 不放入源码、Git、ZIP 或共享附件
│   ├── PocketAiDebug.p12
│   ├── PocketAiDebug.password.dpapi
│   ├── PocketAiDebug.metadata.json
│   └── ...                            # 官方输入副本与本地验证结果
└── artifacts/pocketai-harmony-probe-signed.hap
```

需要 Windows、PowerShell 7、现有 JRE 21 和官方签名 jar。
`StageRoot` 必须存在、使用 ASCII 路径并位于源码项目之外。
若当前用户的默认路径含中文等非 ASCII 字符，请显式传入源码外的 ASCII
`-StageRoot`，例如 `C:\pocketai-signing-stage`，并始终复用原有签名身份所在目录。
脚本检查实际未签名 HAP 至少含 `module.json`、`ets/modules.abc`；这些 ZIP
条目不证明不存在 HAP 签名块，所以仍需主任务先确认传入的是 unsigned 构建产物。

私钥及密码保存在 `StageRoot/private`。密码由系统加密随机数生成，密钥密码和
密钥库密码相同；只用 Windows DPAPI CurrentUser 密文落盘。目录 ACL 限于
当前用户和 SYSTEM。DPAPI 密文不能直接搬到其他机器／其他 Windows 用户使用。
Java CLI 要求把密码作为进程参数传递，密码会在签名进程期间短暂存在内存及
进程参数中；DPAPI 保护的是本地静态存储，不应误称硬件密钥隔离。

脚本不输出密码或子进程原始日志。工具运行目录也是 `private`，避免工具自身
可能生成的日志进入源码。失败时只报告阶段和退出码；已有材料保留，不自动重建。

## 生成或复用密钥与公开 CSR

仅在主任务完成未签名 HAP 验收后执行；以下路径替换为实际构建产物：

```powershell
$repoRoot = (Get-Location).Path # 在 pocketai 仓库根目录执行
$signingDir = Join-Path $repoRoot 'platforms\harmony\signing'
$stageRoot = Join-Path $env:LOCALAPPDATA 'Temp\pocketai-harmony-stage'
$unsignedHap = Join-Path $repoRoot 'artifacts\harmony\pocketai-harmony-pi-0.2.0-unsigned.hap'
& "$signingDir\prepare.ps1" -StageRoot $stageRoot -UnsignedHap $unsignedHap
```

输出只有公开 CSR 路径、CSR / 未签名 HAP 的 SHA-256、主体和是否复用旧密钥。
已有合法签名身份时必须沿用其原 StageRoot；不要为了新版本换 StageRoot 并重新建钥。
请把 `public/signing/PocketAiDebug.csr` 提交给正常华为网页申请流程。
不要上传 `.p12` 或 `.dpapi`。真机 UDID 由主任务另行读取，不在这些脚本中读取。

密钥算法固定为 `ECC`，曲线 `NIST-P-256`，CSR 算法 `SHA256withECDSA`。
已有 p12 与 DPAPI 文件时复用；缺少其中任一项则停止。
已有 CSR 会核对记录的 SHA-256，不覆盖。生成中断导致状态不完整时先人工检查，
脚本不删除文件、不换一把随机密钥；否则之前申请的证书将与新密钥不匹配。

## 使用正式下载的证书和 Profile 签名

网页申请时核实 bundleName 为 `com.pocketai.harmonyprobe`，调试 Profile
绑定本次真机、关联刚刚用该 CSR 申请的证书。具体账号准入和网页字段以华为
当前页面为准。用户提供真实 `.cer` / `.p7b` 后运行：

```powershell
$downloadsDir = Join-Path $env:USERPROFILE 'Downloads' # 按实际下载目录调整
& "$signingDir\sign.ps1" `
  -StageRoot $stageRoot `
  -UnsignedHap $unsignedHap `
  -CertificateFile (Join-Path $downloadsDir 'debug.cer') `
  -ProfileFile (Join-Path $downloadsDir 'debug.p7b')
```

输入文件可在中文路径下；脚本会在 `private` 内以内容哈希建立 ASCII 名称副本，
不会覆盖不同内容的原文件。会先检查证书公钥与已有 p12 是否匹配，再执行
`verify-profile`、`sign-app`、`verify-app`。明确设置 `profileSigned=1` 和
`signCode=1`；未提供正式签名材料则停止。

当前工程最低 API 为 20，因此默认 `CompatibleVersion=20`。
若工程最低 API 真正改变，应同步该参数；它不是设备当前 API 26 的别名。
默认输出已存在时停止，不覆盖；需要另一次产物可用 `-OutputFile` 提供新的
ASCII `.hap` 路径。脚本不安装、不启动应用，也不承诺设备端验收结果。

`verify-profile` 的签名验证不能单独证明这个 Profile 已获目标生产手机许可；
真实发证流程、bundleName／设备关联，以及手机自身安装验签仍然不可省略。

## 官方参数依据与本次验证范围

- [华为：命令行构建、生成密钥与 CSR、申请调试签名、签名 HAP](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-hmos-command-line-building-app/)
- 本地官方 jar 已在 ASCII StageRoot 使用 `java -jar ... -h` 只读检查，确认
  `generate-keypair`、`generate-csr`、`sign-app`、`verify-profile`、`verify-app`
  的参数；该版本 `sign-app` 要求 `compatibleVersion`。
- 0.2.0 的脚本迁移只做 PowerShell AST 语法解析检查；未在此次迁移中执行签名脚本，
  未生成或读取私钥，未以此声称已经取得真机安装结果。
