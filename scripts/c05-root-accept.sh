#!/usr/bin/env bash
# [已作废 2026-12-13] 本脚本的"12 次重启管理器 + logcat install result"判据被用户判定错误：
#   获取 Root 失败是实现问题，与重启管理器无关；同日实测 logcat true 而界面仍失败。
#   新判据见 docs/verification.md §5.2（UI 文本不含失败字样）。本文件仅留作反面案例。
#
# C.05 root 握手验收：一次开机内连续 N 次"重启管理器"，每次以 logcat 判据
# `install result: true` 计为通过。判据与失败归因见 docs/verification.md CAP-21 / §5.2。
#
# 用法：
#   bash scripts/c05-root-accept.sh                 # 默认 12 次（用户指定的验收口径）
#   bash scripts/c05-root-accept.sh --iters 1       # 冒烟，先核对输出格式
#   bash scripts/c05-root-accept.sh --iters 12 --wait 180
#   bash scripts/c05-root-accept.sh --log logs/c05/accept.csv   # 默认即此
#
# 环境变量：DEV_ADDR(192.168.1.3) ADB_PORT(5039) APP(com.sukisu.nova)
# 退出码：0 全通过；1 有失败；2 设备/前置不满足
#
# 重要口径（2026-12-13）：
#   - 这是**单 boot 内**的重复验收，不等于"每次开机都不失败"（后者是 per-boot 属性）；
#   - 结果必须连同 KO sha（`sha256sum build/c05/modules/sukisu/kernelsu.ko`）一起记录；
#   - UI 横幅出现时间 ~80s，若改用截图判定，采样必须 ≥90s（见 c05-hist-build-report §5）；
#   - 本脚本 2026-12-13 新增，**尚未上机验证**，首次请用 --iters 1。
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEV_ADDR=${DEV_ADDR:-192.168.1.3}
ADB_PORT=${ADB_PORT:-5039}
APP=${APP:-com.sukisu.nova}
KO=${KO:-$ROOT/build/c05/modules/sukisu/kernelsu.ko}
LOG=${LOG:-$ROOT/logs/c05/accept.csv}
ITERS=12
WAIT=120

while [ $# -gt 0 ]; do
  case "$1" in
    --iters) ITERS=${2:?--iters 需要数字}; shift 2 ;;
    --wait)  WAIT=${2:?--wait 需要秒数}; shift 2 ;;
    --log)   LOG=${2:?--log 需要路径}; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

A() { adb -P "$ADB_PORT" "$@"; }
dev() {
  local d p
  d=$(A devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
  if [ -z "${d:-}" ]; then
    p=$(python3 "$ROOT/scripts/adbfind.py" "$DEV_ADDR" 2>/dev/null)
    [ -n "$p" ] && A connect "$DEV_ADDR:$p" >/dev/null 2>&1
    d=$(A devices | awk -v a="$DEV_ADDR" '$1 ~ a && $2=="device"{print $1; exit}')
  fi
  printf '%s' "$d"
}

D=$(dev)
[ -n "${D:-}" ] || { echo "RESULT: no-device（先开无线调试，端口用 scripts/adbfind.py 找）"; exit 2; }
S="-s $D"

UP=$(A $S shell 'cut -d. -f1 /proc/uptime' | tr -d '\r')
KOLINE=$(A $S shell 'grep kernelsu /proc/modules' | tr -d '\r')
BC=$(A $S shell 'getprop sys.boot_completed' | tr -d '\r')
echo "device=$D uptime=${UP}s boot_completed=${BC:-?}"
echo "module: ${KOLINE:-<absent>}"
[ -n "$KOLINE" ] || { echo "RESULT: module-not-loaded（本验收要求 kernelsu 已在载）"; exit 2; }
[ "${BC:-0}" = 1 ] || { echo "RESULT: boot-not-completed"; exit 2; }

# 供 B-13（uptime 与成败）记录：每次验收追加一行，字段固定
mkdir -p "$(dirname "$LOG")"
KOSHA=$( [ -f "$KO" ] && sha256sum "$KO" | cut -c1-8 || echo "?" )
KOSZ=$( [ -f "$KO" ] && stat -c%s "$KO" || echo "?" )

pass=0
for i in $(seq 1 "$ITERS"); do
  A $S shell "logcat -c >/dev/null 2>&1; am force-stop $APP" >/dev/null 2>&1
  A $S shell "monkey -p $APP -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1
  t0=$(date +%s)
  line=""
  while [ $(( $(date +%s) - t0 )) -lt "$WAIT" ]; do
    line=$(A $S shell "logcat -d -v brief 2>/dev/null | grep -a 'install result' | tail -1" | tr -d '\r')
    [ -n "$line" ] && break
    sleep 3
  done
  if printf '%s' "$line" | grep -q 'install result: true'; then
    pass=$((pass + 1))
    printf 'iter%02d PASS  %s\n' "$i" "${line#[0-9-]* }"
  else
    printf 'iter%02d FAIL  %s\n' "$i" "${line:-<no install result within ${WAIT}s>}"
    A $S shell "logcat -d -v brief 2>/dev/null \
      | grep -aE 'ksu failed|su failed|Shell check timeout|Unable to create a shell' | tail -3" \
      2>/dev/null | tr -d '\r' | sed 's/^/         /'
  fi
done

echo "RESULT: ${pass}/${ITERS} pass"
printf '%s,%s,%s,%s,%s,%s\n' "$(date '+%F %T')" "$UP" "$KOSHA" "$KOSZ" "$ITERS" "$pass" >> "$LOG"
echo "log: $LOG（追加 uptime=$UP ko=$KOSHA）"
echo "提示：记录本次 KO sha256（宿主机）与 uptime；失败归因见 docs/verification.md §2/§5.2"
[ "$pass" = "$ITERS" ]
