#!/usr/bin/env bash
# 设备实验驱动（只做“连接/推送/运行/回收日志”，不构建、不改 exploit 参数）
#
# 用法：
#   SO=build/exploit/gl-sc2-a64.so LOGNAME=gl-sc2 scripts/devexp.sh run
#   scripts/devexp.sh status
#   scripts/devexp.sh pull gl-sc2.log
#
# 可改的边界参数（环境变量可覆盖）：
#   DEV_ADDR   设备 IP                 默认 192.168.1.3
#   ADB_PORT   adb server 端口          默认 5039（本机 5037 坏了）
#   PORTS      已知无线调试端口（可选）  默认空：用 scripts/adbfind.py 自动找
#   HOSTPROG   LD_PRELOAD 宿主          默认 /data/local/tmp/hold
#   RUN_TIMEOUT 运行超时（秒）           默认 40
set -uo pipefail

DEV_ADDR=${DEV_ADDR:-192.168.1.3}
ADB_PORT=${ADB_PORT:-5039}
PORTS=${PORTS:-""}
HOSTPROG=${HOSTPROG:-/data/local/tmp/hold}
RUN_TIMEOUT=${RUN_TIMEOUT:-40}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOCAL_DIR=${LOCAL_DIR:-$ROOT/logs/exploit/$(date +%F)}

adb_() { adb -P "$ADB_PORT" "$@"; }

dev_connect() {
  local d p
  # 先试已知端口
  for p in $PORTS; do adb_ connect "$DEV_ADDR:$p" >/dev/null 2>&1; done
  d=$(adb_ devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2 == "device" {print $1; exit}')
  if [ -z "$d" ]; then
    p=$(python3 "$ROOT/scripts/adbfind.py" "$DEV_ADDR" $PORTS 2>/dev/null)
    [ -n "$p" ] && adb_ connect "$DEV_ADDR:$p" >/dev/null 2>&1
    d=$(adb_ devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2 == "device" {print $1; exit}')
  fi
  [ -n "${d:-}" ] || return 1
  DEV=$d
}

dev_sh() { adb_ -s "$DEV" shell "$@"; }

cmd_status() {
  dev_connect || { echo "设备未连接"; return 1; }
  echo "device : $DEV"
  dev_sh 'uptime; getprop ro.boot.bootreason; getenforce' 2>&1
}

cmd_pull() {
  local name=${1:?需要远端日志名}
  dev_connect || return 1
  mkdir -p "$LOCAL_DIR"
  adb_ -s "$DEV" pull "/data/local/tmp/$name" "$LOCAL_DIR/$name" 2>&1
}

cmd_run() {
  local so=${SO:?用法: SO=build/xxx-a64.so LOGNAME=xxx scripts/devexp.sh run}
  local name=${LOGNAME:-$(basename "$so" .so)}
  local remote_so=/data/local/tmp/$(basename "$so")
  local remote_log=/data/local/tmp/$name.log
  local local_log="$LOCAL_DIR/$name.log"

  dev_connect || { echo "设备未连接"; return 1; }
  echo "device : $DEV"
  mkdir -p "$LOCAL_DIR"
  adb_ -s "$DEV" push "$so" "$remote_so" >/dev/null || return 1
  adb_ -s "$DEV" shell "rm -f $remote_log" >/dev/null 2>&1
  echo "run    : LD_PRELOAD=$remote_so $HOSTPROG"
  adb_ -s "$DEV" logcat -c >/dev/null 2>&1
  ( adb_ -s "$DEV" logcat -s ghostlock >"$local_log.ctx" 2>&1 ) &
  CATPID=$!
  adb_ -s "$DEV" shell "LD_PRELOAD=$remote_so nohup $HOSTPROG >/dev/null 2>&1 &" 2>&1 | tail -2
  sleep "${RUN_WAIT:-15}"
  kill $CATPID 2>/dev/null
  dev_connect || true
  if adb_ -s "$DEV" pull "$remote_log" "$local_log" >/dev/null 2>&1; then
    echo "log    : $local_log ($(wc -l <"$local_log") 行)"
  else
    echo "log    : 取不到（设备可能已重启）"
  fi
  echo "---- 设备状态 ----"
  cmd_status
}

case "${1:-}" in
  run)    cmd_run ;;
  status) cmd_status ;;
  pull)   cmd_pull "${2:-}" ;;
  *)      sed -n '2,14p' "$0"; exit 1 ;;
esac
