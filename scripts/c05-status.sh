#!/usr/bin/env bash
# C.05：检查 SukiSU 是否在运行（继续修「应用列表」的前提）。
# 用法：bash scripts/c05-status.sh
# 输出：设备/模块/钩子/管理器进程/RootService 进程/管理器最近日志错误。
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEV_ADDR=${DEV_ADDR:-192.168.1.3}
ADB_PORT=${ADB_PORT:-5039}
A() { adb -P "$ADB_PORT" "$@"; }

D=$(A devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
if [ -z "$D" ]; then
  D=$(A devices | awk '$2=="device"{print $1; exit}')
fi
[ -n "$D" ] || { echo "STATUS: no-device"; exit 1; }
S="-s $D"

echo "== device"
A $S shell 'echo uptime=$(cut -d. -f1 /proc/uptime)s boot=$(getprop ro.boot.bootreason) completed=$(getprop sys.boot_completed)'

echo "== kernel"
M=$(A $S shell 'grep -c kernelsu /proc/modules' | tr -d '\r')
echo "module=$( [ "$M" = 1 ] && echo loaded || echo absent )"
A $S shell 'grep kernelsu /proc/modules' 2>/dev/null
# 钩子数：从设备实时拉本次加载的 kmsg 证据（模块加载后由链 dump）
mkdir -p "$ROOT/logs/c05/status"
A $S pull /data/local/tmp/ml-kmsg.txt "$ROOT/logs/c05/status/kmsg.txt" >/dev/null 2>&1 || true
E="$ROOT/logs/c05/status/kmsg.txt"
if [ -f "$E" ]; then
  N=$(grep -ac 'hooked nr' "$E" 2>/dev/null || echo 0)
  echo "hooks=$N (device ml-kmsg.txt)"
  grep -a 'hooked nr' "$E" | sed 's/.*hooked nr/hooked nr/' | head -8 | sed 's/^/  /'
else
  echo "hooks=unknown (设备上无 ml-kmsg.txt；可能 permissive 未落地导致 dump 失败)"
fi

echo "== manager app"
PID=$(A $S shell 'pidof com.sukisu.nova' | tr -d '\r')
if [ -n "$PID" ]; then
  echo "com.sukisu.nova running pid=$PID"
else
  echo "com.sukisu.nova NOT running（可 am start 后再查）"
fi

echo "== libsu RootService / ksud"
A $S shell 'ps -A -o PID,PPID,USER,NAME,ARGS 2>/dev/null | grep -E "RootServerMain|libksud|ksud" | grep -v grep' 2>&1 | head -6

echo "== manager recent errors"
A $S shell 'logcat -d -t 400 2>/dev/null | grep -E "KsuService|RootServer|KsuCli|com.sukisu.nova|Binder" | tail -8' 2>&1 | head -10

echo "== allowlist/sulogd"
A $S shell 'ls -ld /data/adb/ksu /data/adb/ksu/.allowlist 2>&1' 2>&1 | head -3
echo "（/data/adb 是 0700，adb shell 读不到属正常；allowlist 证据看管理器页面/ring）"
