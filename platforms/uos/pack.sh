#!/bin/bash
# Called from the UOS platform source directory after building JS and the two runtimes.
set -euo pipefail
stage=$(realpath "$1")
kit=$(realpath "$2")
app=$(realpath "$3")
for p in bin/node bin/llama-server python/bin/python3.12;do test -x "$stage/$p";done
cp -r "$app"/. "$stage"/
cp ../../packages/shared-ui/THIRD-PARTY-NOTICES.txt "$stage/licenses/pi.txt"
cp README.txt "$kit/使用说明.txt"
mkdir -p "$kit/示例"
cp examples/*.csv "$kit/示例/"
chmod 755 "$stage/run.sh"
tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='2026-01-01' --exclude='__pycache__' --exclude='*.pyc' -C "$stage" -cf - . | gzip -1n > "$kit/app.tar.gz.tmp"
mv "$kit/app.tar.gz.tmp" "$kit/app.tar.gz"
hash=$(sha256sum "$kit/app.tar.gz" | cut -d' ' -f1)
sed "s/__APP_SHA__/$hash/g" install.sh > "$kit/start.sh"
chmod +x "$kit/start.sh"
python3 verify_kit.py "$kit" --write
