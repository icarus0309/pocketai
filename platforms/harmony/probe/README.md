# Public NNRt / CANN capability probe

This is an unsigned native **CLI executable**, not a HAP. It uses public C APIs
via `dlopen` / `dlsym` and does not require root. Whether the production device's
shell security domain can load these libraries or call the driver is a separate
question to be measured; the public app API is not a promise of shell access.
No device was accessed when preparing this source.

Default mode only reads the CANN version and enumerates NNRt-visible devices.
`--add` requires the exact backend name `HIAI_F` with the ACCELERATOR type,
following Huawei's public CANN model-inference guide. ACCELERATOR alone can
refer to a DSP or another backend and is insufficient. The probe creates a
four-element float32 addition graph, queries support, requests NPU-only and
disabled CPU fallback, compiles, executes once, and checks `[11, 22, 0, 0.75]`.
It refuses this execution test if the public CANN NPU-only/fallback controls are
unavailable. It does not silently rerun on the CPU.

## Build

Use the already verified HarmonyOS native toolchain / sysroot. A Windows example
(the SDK root contains `llvm` and `sysroot`):

```powershell
$probeDir = Join-Path (Get-Location).Path 'platforms\harmony\probe' # repository root
$nativeSdk = $env:POCKETAI_HARMONY_NATIVE_SDK # native SDK directory containing llvm and sysroot
if (-not $nativeSdk) { throw 'Set POCKETAI_HARMONY_NATIVE_SDK to the native SDK directory.' }
& "$nativeSdk\llvm\bin\clang++.exe" `
  --target=aarch64-linux-ohos --sysroot="$nativeSdk\sysroot" `
  -std=c++17 -O2 -fPIE -pie -fno-exceptions -fno-rtti -nostdlib++ `
  -Wall -Wextra -Wno-deprecated-declarations `
  "-I$probeDir\include" "$probeDir\nnrt_probe.cpp" `
  -ldl -lm -o "$probeDir\nnrt_probe"
```

The source uses no C++ runtime facilities; `-nostdlib++ -fno-exceptions -fno-rtti`
avoids a dependency on a separately deployed `libc++_shared.so`. The toolchain
agent should retain its validated target flags if they differ. Confirm the ELF
is AArch64 and inspect `DT_NEEDED` before the parent agent deploys it. This
research task does not upload or execute anything on the phone.

```text
nnrt_probe           # enumeration and CANN version only
nnrt_probe --add     # optional CANN Add with explicit NPU-only/no-fallback requests
```

The legacy API 9 `AddTensor` / `SetInput` / `Run` interfaces used by the optional
addition test remain declared in current official headers. They are deprecated
in favour of `TensorDesc` / `RunSync`, so missing legacy symbols on a particular
future runtime are reported, not worked around with invented declarations.

## Reading results

- `library=... loaded=0`: loader namespace, library availability, or permission
  issue. This does not establish whether hardware NPU exists.
- `hiai_version=NULL` / `public_symbol_unavailable`: no conclusive CANN support
  result. A system-property read returning error 1002 is likewise inconclusive.
- `device_count=0`: no devices visible to this process through this NNRt route.
  It does not establish hardware absence or whether a signed HAP can use CANN.
- `type_name=ACCELERATOR`: a dedicated accelerator driver is visible. This is
  enumeration evidence, not proof that an operation has run or that it is NPU.
- `confirmed_cann_backend=1`: the name is exactly `HIAI_F` and the type is
  ACCELERATOR. Unknown names are only listed; no prefix-based guess is made.
- `not_attempted_no_confirmed_cann_backend`: no exact public CANN backend was
  confirmed. The probe will not execute on an arbitrary accelerator or silently
  fall back to device ID zero.
- `stage=... rc=...`: the first failure localizes the failing API stage. Preserve
  the code and system logs; do not turn every nonzero code into a permission
  diagnosis or a claim that the model is unsupported.
- `add_result=cann_npu_options_accepted_fallback_disabled_numeric_verified`:
  the selected CANN backend accepted the public NPU-only and disabled-fallback
  controls, compiled the graph, and returned correct numbers. No hardware trace
  was collected. This does not independently establish physical NPU execution
  or transformer / multimodal model compatibility or performance.
- A tiny Add failure does not imply MatMul/ViT failure. Shape, dtype, driver
  graph restrictions, SDK/runtime compatibility and shell permissions can each
  matter. MatMul is a sensible next graph after enumeration/Add succeeds; it is
  intentionally not implemented here to keep the first test small and clear.

If shell loading or driver access is denied, use the same public APIs inside a
properly signed native HarmonyOS HAP. Do not bypass namespace/SELinux policy,
change device security settings, or copy arbitrary private system libraries.

## ABI provenance

The three complete Apache-2.0 headers under `include/neural_network_runtime/`
are unchanged copies from official OpenHarmony commit
`86d76a05f79d2c82c34b402d035afd552033dc13`:

- [neural_network_core.h](https://github.com/openharmony/ai_neural_network_runtime/blob/86d76a05f79d2c82c34b402d035afd552033dc13/interfaces/kits/c/neural_network_runtime/neural_network_core.h)
- [neural_network_runtime.h](https://github.com/openharmony/ai_neural_network_runtime/blob/86d76a05f79d2c82c34b402d035afd552033dc13/interfaces/kits/c/neural_network_runtime/neural_network_runtime.h)
- [neural_network_runtime_type.h](https://github.com/openharmony/ai_neural_network_runtime/blob/86d76a05f79d2c82c34b402d035afd552033dc13/interfaces/kits/c/neural_network_runtime/neural_network_runtime_type.h)

Function pointer types use `decltype(&official_function)` from these headers.
The small `cann_public_probe_abi.h` declarations are transcribed from Huawei's
current public API documentation, including enum values and exact prototypes:

- [CANN C APIs, NPU device order and fallback controls](https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit/)
- [hiai_helper.h, GetVersion signature and official library name](https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit-hiai-helper-8h/)
- [Huawei NNRt core C API](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/capi-neural-network-core-h/)
- [Official CANN support/version probe semantics](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/cannkit-issupported/)
- [Official CANN backend selection by exact name HIAI_F](https://developer.huawei.com/consumer/cn/doc/harmonyos-Guides/cannkit-model-inference/)
- [Official Add builder uses scalar int8 activation value 0](https://github.com/openharmony/ai_neural_network_runtime/blob/86d76a05f79d2c82c34b402d035afd552033dc13/test/unittest/ops/add_test.cpp)

Downloaded header SHA-256 values:

```text
58835241af7da90e8358ee907d877f3e5a84a615bfdfccc6b5d3308a2485145a  neural_network_core.h
e1b05155df4d8013a3c1ebbdca2cc26d28bfe34022df20222804136c2a725b4c  neural_network_runtime.h
8a11724bf544651f5674f34049a9fa349b417e37b82374e5ae38c6318984c40f  neural_network_runtime_type.h
```

Prepared from official source and documentation; not yet cross-compiled or
executed as part of the source-preparation task. The parent agent owns actual
build/device validation and should record those results separately.
