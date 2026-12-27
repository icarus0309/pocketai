#!/bin/bash
set -euo pipefail
export ZIG_GLOBAL_CACHE_DIR="$PWD/zig-cache"
export ZIG_LOCAL_CACHE_DIR="$PWD/zig-temp"
for tool in cc c++; do
    printf '#!/bin/sh\nexec "%s/ziglang/zig" %s -target x86_64-linux-gnu.2.28 "$@"\n' "$PWD" "$tool" > "zig-$tool"
    chmod +x "zig-$tool"
done
export CC="$PWD/zig-cc" CXX="$PWD/zig-c++"
cmake -S llama -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_FLAGS_RELEASE="-O2 -DNDEBUG" -DCMAKE_C_FLAGS_RELEASE="-O3 -DNDEBUG" -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_AVX=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_BMI2=ON -DGGML_AVX512=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_UI=OFF -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_TOOLS=ON -DLLAMA_BUILD_COMMON=ON -DGGML_LLAMAFILE=ON
cmake --build build --parallel 8 --target llama-server llama-gguf-split
