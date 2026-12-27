#!/bin/sh
# PocketAI · x86_64 Linux · no network or elevated permissions required.
set -eu
umask 077
die(){ printf '\n%s\n' "$1" >&2; exit 1; }
cd "$(dirname "$0")"
kit=$PWD
[ "$(uname -m)" = x86_64 ] || die '需要 x86_64 Linux。'
for cpu in avx avx2 f16c fma bmi2; do
  grep -qw "$cpu" /proc/cpuinfo || die "CPU 缺少 $cpu，无法使用此版本。"
done
if command -v getconf >/dev/null 2>&1; then
  getconf GNU_LIBC_VERSION | awk '{split($2,v,"."); exit !(v[1]>2 || (v[1]==2 && v[2]>=28))}' || die '需要 glibc 2.28 或更高版本。'
fi
root="$HOME/PocketAI"
mkdir -p "$root/models" "$root/结果"
hash=__APP_SHA__
dest="$root/app-$(printf %.12s "$hash")"
model="$root/models/model.gguf"
msum=03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8
sig(){ sha256sum "$1" | awk '{print $1}'; }
space(){
  n=$(stat -f -c '%a %S' "$1" 2>/dev/null | awk '$1~/^[0-9]+$/ && $2~/^[0-9]+$/{printf "%.0f",$1*$2/1024}')
  if [ -z "$n" ];then n=$(df -Pk "$1" 2>/dev/null | awk 'END{if($4~/^[0-9]+$/)print $4}');fi
  [ -n "$n" ] || die '无法查询目标目录的可用空间。'
  printf '%s\n' "$n"
}
if [ ! -e "$dest/.ready" ];then
  echo '1/3  正在校验离线应用包…'
  [ -r "$kit/app.tar.gz" ] && [ "$(sig "$kit/app.tar.gz")" = "$hash" ] || die '应用包缺失或校验失败，请重新拷贝 app.tar.gz。'
  [ "$(space "$root")" -gt 650000 ] || die '主目录空间不足，程序需约 650 MB。'
  [ ! -e "$dest" ] || die '应用目录已存在且不完整，请核对后将其改名，再试一次。'
  staging=$(mktemp -d "$root/.app.XXXXXX")
  tar -xzf "$kit/app.tar.gz" -C "$staging" || die '解包失败，请检查剩余空间和目录写入权限。'
  chmod u+x "$staging/bin/node" "$staging/bin/llama-server" "$staging/python/bin/python3.12"
  printf '%s\n' "$hash" >"$staging/.ready"
  mv "$staging" "$dest"
fi
py="$dest/python/bin/python3"
modelhash(){
  "$py" -I -B -X utf8 -c 'import hashlib,sys
h=hashlib.sha256()
with open(sys.argv[1],"rb") as stream:
    for data in iter(lambda:stream.read(4194304), b""):h.update(data)
print(h.hexdigest())' "$1"
}
"$py" -I -B -c 'import hashlib,shutil' || die '内置 Python 未能启动，请联系管理员核对应用权限。'
good=no
if [ -f "$model" ];then
  echo '2/3  校验已有模型…'
  if [ "$(modelhash "$model")" = "$msum" ];then good=yes;fi
fi
if [ "$good" != yes ];then
  for i in 1 2 3;do
    [ -r "$kit/model.part$i" ] || die "缺少 model.part$i。请将整个 PocketAI-USB 目录完整复制到 U 盘。"
  done
  [ "$(space "$root/models")" -gt 5800000 ] || die '模型需要至少 5.8 GiB 剩余空间。'
  part=$(mktemp "$root/models/.copy.XXXXXX")
  trap 'rm -f "$part"' EXIT
  trap 'exit 1' INT TERM HUP
  "$py" -I -B -X utf8 -c 'import os,sys,shutil
with open(sys.argv[1],"wb") as target:
    for i in (1,2,3):
        print(f"2/3  正在导入模型分卷 {i} / 3，请保留 U 盘连接…",flush=True)
        with open(f"model.part{i}","rb") as src:
            shutil.copyfileobj(src,target,4194304)
    target.flush()
    os.fsync(target.fileno())' "$part" || die '读取失败，请检查 U 盘和剩余空间。'
  echo '正在校验 5.68 GB 模型，请稍候…'
  [ "$(modelhash "$part")" = "$msum" ] || die '模型校验失败，请重新拷贝三个分卷。'
  if [ -e "$model" ];then mv "$model" "$model.damaged.$$";fi
  mv "$part" "$model"
  trap - EXIT INT TERM HUP
fi
if [ -e "$root/start.sh" ] && ! grep -q '^# PocketAI launcher' "$root/start.sh";then die '主目录下 PocketAI/start.sh 已有其他内容，已保留。';fi
launcher=$(mktemp "$root/.start.XXXXXX")
printf '%s\n' '#!/bin/sh' '# PocketAI launcher' 'cd "$(dirname "$0")" || exit 1' "exec sh ./$(basename "$dest")/run.sh \"\$@\"" > "$launcher"
chmod 700 "$launcher"
mv -f "$launcher" "$root/start.sh"
cd "$root"
echo '3/3  校验通过，应用和模型均已复制到主目录。可以安全弹出 U 盘。'
echo '下次在终端运行  sh ~/PocketAI/start.sh'
exec sh "$root/start.sh" "$@"
