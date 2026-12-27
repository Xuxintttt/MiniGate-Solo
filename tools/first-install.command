#!/bin/zsh -f
# The release builder embeds both digests. Verify the ZIP separately before opening.
set -eu
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd -P "$(dirname "$0")"
[[ "$(uname -m)" == arm64 && "$(id -u)" != 0 ]] || { echo '请从 Apple 芯片 Mac 的本机管理员桌面打开。'; exit 1; }
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find python3 >/dev/null 2>&1; then
  echo '请先安装 Apple 命令行工具，再重新打开。可在终端运行 xcode-select --install。'
  exit 1
fi
exec /usr/bin/python3 -I -B -c '
import sys, hashlib
from pathlib import Path
entry=Path("first-install.py")
code=entry.read_bytes()
if hashlib.sha256(code).hexdigest()!="__SCRIPT_SHA__": raise SystemExit("安装工具校验失败。")
sys.argv[0]=str(entry)
scope={"__file__":str(entry.resolve()),"__name__":"__main__","MANIFEST_SHA":"__MANIFEST_SHA__"}
exec(compile(code,str(entry),"exec"),scope)
' "$@"
