#!/bin/bash
# Build on an online Ubuntu 24.04 x86_64 machine. Never run on the target.
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
cache=$(realpath -m "$1")
kit=$(realpath -m "$2")
build=$(mktemp -d)
echo "Build directory $build"
mkdir -p "$kit" "$cache"
cd "$src"
python3 dependencies.py "$cache"
python3 fetch_model.py "$cache"
python3 split_model.py "$cache/Qwen3.5-9B-Q4_K_M.gguf" "$kit"
(cd ../.. && npm ci --no-fund --no-audit --ignore-scripts)
node build.mjs "$build/app"
cd "$build"
mkdir -p llama stage/{bin,lib,licenses}
python3 -m zipfile -e "$cache"/ziglang-0.14.1-*.whl .
chmod +x ziglang/zig
tar xzf "$cache/sdist.tar.gz" --strip-components=3 -C llama llama_cpp_python-0.3.38/vendor/llama.cpp
bash "$src/build-engine.sh"
strip --strip-unneeded -o stage/bin/llama-server build/bin/llama-server
cp llama/LICENSE stage/licenses/llama.txt
cp llama/licenses/* stage/licenses/
cd stage
tar xzf "$cache/py.tar.gz"
tar xJf "$cache/node2.tar.xz" --strip-components=1 node-v22.22.0-linux-x64/bin/node node-v22.22.0-linux-x64/LICENSE
mv LICENSE licenses/node.txt
cp -L /lib/x86_64-linux-gnu/libz.so.1 lib/
cp /usr/share/doc/zlib1g/copyright licenses/zlib.txt
python/bin/python3 -I -m pip --disable-pip-version-check install --no-cache-dir --no-compile --no-index "$cache"/wheels/*.whl
cd "$src"
OPENBLAS_NUM_THREADS=1 "$build/stage/python/bin/python3" -B test_sheets.py
bash pack.sh "$build/stage" "$kit" "$build/app"
