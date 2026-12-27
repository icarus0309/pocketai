#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")"
app=$PWD
export POCKETAI_HOME="$(dirname "$app")"
export LANG=C.UTF-8 LC_ALL=C.UTF-8
unset NODE_OPTIONS NODE_PATH LD_PRELOAD
export LD_LIBRARY_PATH="$app/lib"
if [ ! -x "$app/bin/node" ] || [ ! -x "$app/bin/llama-server" ]; then
  echo '运行文件无法执行，请检查目录权限或联系管理员核准应用。' >&2
  exit 1
fi
if [ ! -r "$POCKETAI_HOME/models/model.gguf" ] || [ "$(stat -c %s "$POCKETAI_HOME/models/model.gguf")" != 5680522464 ]; then
  echo '模型文件缺失或不完整，请从原 U 盘重新运行 sh start.sh。' >&2
  exit 1
fi
if [ "$#" -gt 0 ] && [ "$1" = "--check" ]; then
  "$app/bin/node" --version
  "$app/bin/llama-server" --version
  OPENBLAS_NUM_THREADS=1 "$app/python/bin/python3" -I -B -X utf8 -c "import pandas,duckdb,numpy,xlrd,openpyxl,sys; print('Python',sys.version.split()[0], 'openpyxl',openpyxl.__version__)"
  OPENBLAS_NUM_THREADS=1 "$app/python/bin/python3" -B -E -s -X utf8 test_sheets.py
  echo '工具自检完成。模型推理请在界面用示例表格验证。'
  exit 0
fi
exec "$app/bin/node" "$app/app.mjs"
