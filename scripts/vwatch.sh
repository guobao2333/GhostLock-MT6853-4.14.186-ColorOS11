#!/usr/bin/env bash
# 复位/挂死看护：固定采样 N 秒，最后给一行结论
# 用法：SECS=300 bash scripts/vwatch.sh   （ADB_PORT/DEV_ADDR 同上）
set -uo pipefail
DEV_ADDR=${DEV_ADDR:-192.168.1.3}
ADB_PORT=${ADB_PORT:-5039}
SECS=${SECS:-300}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
adb_() { adb -P "$ADB_PORT" "$@"; }

dev=$(adb_ devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
if [ -z "${dev:-}" ]; then
  p=$(python3 "$ROOT/scripts/adbfind.py" "$DEV_ADDR" 2>/dev/null)
  [ -n "$p" ] && adb_ connect "$DEV_ADDR:$p" >/dev/null 2>&1
  dev=$(adb_ devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
fi
[ -n "${dev:-}" ] || { echo "结论：设备不可达（很可能已复位）"; exit 2; }

snap() {
  adb_ -s "$dev" shell '
    printf "up=%s " "$(cut -d. -f1 /proc/uptime)"
    printf "load=%s " "$(cut -d" " -f1 /proc/loadavg)"
    printf "ss=%s " "$(pidof system_server)"
    printf "hd=%s " "$(grep -c hang_detect /sys/fs/pstore/console-ramoops-0 2>/dev/null)"
    printf "hot=%s\n" "$(top -n 1 -b -m 40 2>/dev/null | awk "\$9>50{printf \"%s:%s \",\$1,\$9}")"
  ' 2>&1 | tr -d '\r'
}

first=$(snap); echo "t=0   $first"
echo "$first" | grep -q '^up=' || { echo "结论：初始采样失败（设备状态异常）"; exit 2; }
base_hd=$(echo "$first" | sed -n 's/.*hd=\([0-9]*\).*/\1/p')
base_ss=$(echo "$first" | sed -n 's/.*ss=\([0-9]*\).*/\1/p')
base_up=$(echo "$first" | sed -n 's/.*up=\([0-9]*\).*/\1/p')

bad=0; t=0
while [ "$t" -lt "$SECS" ]; do
  sleep 30; t=$((t+30))
  s=$(snap); echo "t=$t $s"
  echo "$s" | grep -q '^up=' || { bad=2; echo "结论：设备失联 @${t}s"; break; }
  up=$(echo "$s" | sed -n 's/.*up=\([0-9]*\).*/\1/p')
  ss=$(echo "$s" | sed -n 's/.*ss=\([0-9]*\).*/\1/p')
  hd=$(echo "$s" | sed -n 's/.*hd=\([0-9]*\).*/\1/p')
  [ -n "$up" ] && [ "$up" -lt "$base_up" ] && { bad=1; echo "结论：uptime 倒退 ⇒ 已复位 @${t}s"; break; }
  [ -n "$hd" ] && [ "$hd" -gt "${base_hd:-0}" ] && { bad=1; echo "结论：新增 $(($hd-${base_hd:-0})) 条 hang_detect @${t}s"; }
  [ -n "$ss" ] && [ -n "$base_ss" ] && [ "$ss" != "$base_ss" ] && { bad=1; echo "警告：system_server pid 变了 ($base_ss→$ss)"; }
done
[ "$bad" = 0 ] && echo "结论：${SECS}s 内未复位、无新增 hang_detect、system_server 未重启"
exit "$bad"
