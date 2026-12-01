# MNN 3.6.2 OHOS ARM64 CPU dependency

This directory contains unchanged public headers from MNN release commit
`7e3c6fb5225d3ccf22807ee641332669df34650d`, the official OHOS CPU library,
and the matching OpenHarmony API 20 SDK C++ shared runtime.

## Files and provenance

- `runtime/libMNN.so`: extracted from the official release asset
  `mnn_3.6.2_harmony_arm64_cpu.zip` (2,100,550 bytes).
- Release ZIP SHA256, also matched against the GitHub asset digest:
  `9e9fda36e7193d7842ca9731d2c93e5e00eed68244d567cef7acbc393ce731a0`.
- `include/MNN` and `include/llm`: exact release headers, including their
  transitive public include dependencies; do not replace them with current master.
- `LICENSE.txt`: original MNN Apache License 2.0 text from that release.
- `provenance.json`: source URLs, sizes, and hashes for MNN dependency files.
- `runtime/libc++_shared.so`: unchanged runtime from the prepared official
  OpenHarmony public SDK native component 6.0.0.49 / API 20.
- `SDK-NOTICE.txt` and `sdk-runtime-provenance.json`: the SDK's original notices
  and the runtime source/hash record.
- `abi-check.json`: static symbol availability checks, without loading or
  running the ARM64 library.

Official MNN asset:
https://github.com/alibaba/MNN/releases/download/3.6.2/mnn_3.6.2_harmony_arm64_cpu.zip

MNN source and license:
https://github.com/alibaba/MNN/tree/3.6.2
https://github.com/alibaba/MNN/blob/3.6.2/LICENSE.txt

## Integration requirements

Use the OHOS SDK toolchain for `aarch64-linux-ohos` with `c++_shared`, the
`include` directory here, and `runtime/libMNN.so`. Package the corresponding
`runtime/libc++_shared.so` with it. Remove a target-wide `-nostdlib++` setting
when integrating C++ LLM calls.

The SDK's OHOS header selection defines `std::__n1`; all 138 undefined
`std::__n1` symbols required by this MNN binary are defined by the bundled SDK
runtime. The five direct MNN public API references emitted by `llm_core.cpp`
are present in `libMNN.so`. No ABI namespace macro was manually overridden.
This does not establish final link, HAP load, inference success, or compatibility
with any system-private `std::__h` library.

`llm_core.cpp` compiles with `-fno-exceptions -fno-rtti`; no extra exception/RTTI
flags are required. Its C entry point returns malloc-owned strings which the
caller must free. Call it on a worker thread and serialize native model work.

The package supplies CPU LLM and Omni code. It does not prove Huawei NPU model
execution. Keep model files outside this vendor directory and outside the HAP.
