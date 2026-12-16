#!/usr/bin/env bash
# root 命令通道（轮询普通文件）的宿主侧操作
#
# 原理：helper（init，permissive）fork 一个 zzsh 循环，每 0.5s 看 rc.cmd 有没有内容：
#   有 → `. rc.cmd > rc.out 2>&1` + `echo __DONE__ >> rc.out`，再清空 rc.cmd。
# rc.cmd / rc.out 必须由 **adb shell 预建**（0666）：init 建的 FIFO/文件 shell 可能碰不到，
# 而 shell 又没有 mkfifo 权限。
#
# 用法：
#   bash scripts/chan.sh prep            # 建 rc.cmd / rc.out（跑 exploit 之前执行）
#   bash scripts/chan.sh send "id"       # 下发一条命令
#   bash scripts/chan.sh out             # 打印当前输出
#   bash scripts/chan.sh check           # 发 `/data/local/tmp/toybox id` 并等 __DONE__
set -uo pipefail
DEV_ADDR=${DEV_ADDR:-192.168.1.3}
ADB_PORT=${ADB_PORT:-5039}
CMD_FILE=${CMD_FILE:-/data/local/tmp/rc.cmd}
OUT=${OUT:-/data/local/tmp/rc.out}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
adb_() { adb -P "$ADB_PORT" "$@"; }
dev() {
  local d
  d=$(adb_ devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
  if [ -z "${d:-}" ]; then
    local p; p=$(python3 "$ROOT/scripts/adbfind.py" "$DEV_ADDR" 2>/dev/null)
    [ -n "$p" ] && adb_ connect "$DEV_ADDR:$p" >/dev/null 2>&1
    d=$(adb_ devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
  fi
  printf '%s' "$d"
}
case "${1:-prep}" in
  prep)
    D=$(dev); [ -n "$D" ] || { echo "设备未连接"; exit 1; }
    adb_ -s "$D" shell "rm -f $CMD_FILE $OUT
      : > $CMD_FILE && chmod 666 $CMD_FILE
      : > $OUT && chmod 666 $OUT
      ls -l $CMD_FILE $OUT" 2>&1
    ;;
  send)
    D=$(dev); [ -n "$D" ] || exit 1
    msg=${2:?需要命令}
    adb_ -s "$D" shell "printf '%s\n' '$msg' > $CMD_FILE" 2>&1
    ;;
  out)
    D=$(dev); [ -n "$D" ] || exit 1
    adb_ -s "$D" shell "cat $OUT" 2>&1
    ;;
  check)
    D=$(dev); [ -n "$D" ] || exit 1
    adb_ -s "$D" shell ": > $OUT
      echo '/data/local/tmp/toybox id' > $CMD_FILE" 2>&1
    for _ in $(seq 1 20); do
      sleep 0.4
      o=$(adb_ -s "$D" shell "cat $OUT" 2>/dev/null)
      case "$o" in *__DONE__*) echo "$o"; exit 0;; esac
    done
    echo "超时：通道没有回应"; adb_ -s "$D" shell "cat $OUT" 2>&1; exit 1
    ;;
  *) echo "用法: $0 prep|send|out|check" >&2; exit 1 ;;
esac
