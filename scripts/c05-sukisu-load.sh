#!/usr/bin/env bash
# C.05：把 SukiSU（含管理器版）模块经 gl-load 六轮链加载上机，并取证。
#
# 用法（设备需在无线调试中、且刚重启过——一次 boot 只跑一条链）：
#   bash scripts/c05-sukisu-load.sh                 # 加载 + 基础取证
#   bash scripts/c05-sukisu-load.sh --clean         # 先清 /data/local/tmp 测试残留
#   bash scripts/c05-sukisu-load.sh --verify        # 加载后跑内核侧回归检查
#   bash scripts/c05-sukisu-load.sh --clean --verify
#
# 环境变量：
#   DEV_ADDR(192.168.1.3) ADB_PORT(5039) UPTIME_MIN(470)
#   KO(build/c05/modules/sukisu/kernelsu.ko) CHAIN(build/exploit/gl-load-a64.so)
#   STOP_MANAGER(1)=加载前 am force-stop com.sukisu.nova
#
# 前置：build/c05/modules/sukisu/kernelsu.ko、build/exploit/gl-load-a64.so。
# 结果（仓库内，不进 git）：logs/c05/<日期>/load.log、kmsg.log
#       证据摘录：archive/evidence/<日期>/<hhmm>-ko-<sha8>-kmsg.txt（入 git）。
#
# 注意：链跑完后几十秒内建议 adb reboot 收尾（BTK 仍指向我们的 keyring）。
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RUN_DIR=${RUN_DIR:-$ROOT/logs/c05/$(date +%F)}
EV_DIR=${EV_DIR:-$ROOT/archive/evidence/$(date +%F)}
DEV_ADDR=${DEV_ADDR:-192.168.1.3}
ADB_PORT=${ADB_PORT:-5039}
UPTIME_MIN=${UPTIME_MIN:-470}
STOP_MANAGER=${STOP_MANAGER:-1}
KO=${KO:-$ROOT/build/c05/modules/sukisu/kernelsu.ko}
CHAIN=${CHAIN:-$ROOT/build/exploit/gl-load-a64.so}
CLEAN=0; VERIFY=0
for a in "$@"; do
    case "$a" in
        --clean) CLEAN=1 ;;
        --verify) VERIFY=1 ;;
        *) echo "未知参数: $a" >&2; exit 2 ;;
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

D=$(dev); [ -n "$D" ] || { echo "设备未连接（检查无线调试）"; exit 1; }
S="-s $D"
[ -f "$KO" ] || { echo "缺少模块: $KO" ; exit 1; }
[ -f "$CHAIN" ] || { echo "缺少加载链: $CHAIN"; exit 1; }

UP=$(A $S shell cat /proc/uptime 2>/dev/null | awk '{print int($1)}')
echo "device=$D uptime=${UP}s module=$(stat -c%s "$KO")B chain=$(stat -c%s "$CHAIN")B"
if [ "${UP:-0}" -lt "$UPTIME_MIN" ]; then
    echo "[info] uptime ${UP}s < ${UPTIME_MIN}s：设备侧会等到窗口再 fire"
fi
if [ "$(A $S shell 'grep -c kernelsu /proc/modules' | tr -d '\r')" != 0 ]; then
    echo "[fail] 本 boot 已有 kernelsu 模块；不要重复跑链，先 reboot"
    exit 1
fi
if [ "$STOP_MANAGER" = 1 ]; then
    A $S shell 'am force-stop com.sukisu.nova' >/dev/null 2>&1 || true
fi

if [ "$CLEAN" = 1 ]; then
    echo "[clean] /data/local/tmp 测试残留"
    A $S shell 'rm -f /data/local/tmp/c05load.ko /data/local/tmp/gl-load-a64.so \
        /data/local/tmp/gl-load.log' >/dev/null 2>&1 || true
fi

echo "[1/5] push (ko=$(sha256sum "$KO" | cut -c1-12) chain=$(sha256sum "$CHAIN" | cut -c1-12))"
# 每次加载都清掉旧证据，避免把上一轮的 kmsg 当本轮（历史上踩过）
A $S shell 'rm -f /data/local/tmp/gl-load.log /data/local/tmp/ml-kmsg.txt' >/dev/null 2>&1 || true
A $S push "$KO" /data/local/tmp/hello.ko >/dev/null || exit 1
A $S push "$CHAIN" /data/local/tmp/gl-load-a64.so >/dev/null || exit 1
A $S push "$ROOT/tools/hold" /data/local/tmp/hold >/dev/null || exit 1
LKO=$(stat -c%s "$KO"); RKO=$(A $S shell "stat -c %s /data/local/tmp/hello.ko" | tr -d '\r')
LCH=$(stat -c%s "$CHAIN"); RCH=$(A $S shell "stat -c %s /data/local/tmp/gl-load-a64.so" | tr -d '\r')
if [ "$LKO" != "$RKO" ] || [ "$LCH" != "$RCH" ]; then
    echo "[fail] push 大小不一致 ko $LKO/$RKO chain $LCH/$RCH"; exit 1
fi
A $S shell 'chmod 755 /data/local/tmp/hold /data/local/tmp/gl-load-a64.so'

echo "[2/5] fire（设备侧等 uptime 到点立刻开火，避免宿主机推送/轮询吃掉窗口）"
A $S shell "while [ \$(cut -d. -f1 /proc/uptime) -lt $UPTIME_MIN ]; do sleep 0.2; done; nohup env LD_PRELOAD=/data/local/tmp/gl-load-a64.so /data/local/tmp/hold >/dev/null 2>&1 &" || exit 1

echo "[3/5] wait load"
OK=0
for i in $(seq 1 35); do
    sleep 3
    A $S pull /data/local/tmp/gl-load.log "$RUN_DIR/load.log" >/dev/null 2>&1 || true
    if grep -q 'load done' "$RUN_DIR/load.log" 2>/dev/null; then
        sleep 1
        A $S pull /data/local/tmp/gl-load.log "$RUN_DIR/load.log" >/dev/null 2>&1 || true
        OK=1; break
    fi
done
if [ "$OK" != 1 ]; then
    # 兜底：日志可能晚于轮询窗口，直接看 /proc/modules（2026-12-14 修：多次出现"脚本报 fail 但模块已载"）
    if [ "$(A $S shell 'grep -c kernelsu /proc/modules' | tr -d '\r')" = 1 ]; then
        echo "[warn] 未见 load done，但 /proc/modules 已有 kernelsu：按已加载继续"
        OK=1
    else
        echo "[fail] 未见 load done 且模块未载，看 $RUN_DIR/load.log（链失败只 reboot 重试，不归因代码）"
        tail -5 "$RUN_DIR/load.log" 2>/dev/null; exit 1
    fi
fi
grep -a '\[ml\] load done' "$RUN_DIR/load.log"

echo "[4/5] evidence"
A $S shell 'grep kernelsu /proc/modules' 2>&1
A $S pull /data/local/tmp/ml-kmsg.txt "$RUN_DIR/kmsg.log" >/dev/null 2>&1 || true
grep -aE 'ksu_hook\(table\)|hooked nr|Crowning manager|ksu fd installed' "$RUN_DIR/kmsg.log" 2>/dev/null | tail -20

if [ "$VERIFY" = 1 ]; then
    echo "[verify] 内核侧回归检查"
    N=$(grep -ac 'hooked nr' "$RUN_DIR/kmsg.log" 2>/dev/null || echo 0)
    [ "$N" = 6 ] && echo "  R2 hooks=6 OK" || echo "  R2 hooks=$N (期望 6) FAIL"
    grep -aq 'hooked nr 63\|hooked nr 64' "$RUN_DIR/kmsg.log" 2>/dev/null && echo "  R2 调试钩子残留 FAIL" || echo "  R2 无调试钩子 OK"
    M=$(A $S shell 'grep -c kernelsu /proc/modules' | tr -d '\r')
    [ "$M" = 1 ] && echo "  R1 module loaded OK" || echo "  R1 module loaded FAIL"
    A $S shell 'ls -l /data/adb/sh /data/adb/bin/app_process64 2>&1' 2>&1 | sed 's/^/  /'
    echo "[verify] SukiSU 运行状态"
    bash "$ROOT/scripts/c05-status.sh" 2>&1 | sed 's/^/  /'
fi

echo "[5/5] save"
mkdir -p "$RUN_DIR" "$EV_DIR"
KO_SHA=$(sha256sum "$KO" | cut -c1-8)
EVID="$EV_DIR/$(date +%H%M)-ko-$KO_SHA-kmsg.txt"
grep -aE 'ksu_hook\(table\)|hooked nr|KernelSU: (Crowning|ksu fd|extension|late load)|\[ml\] (prep|BTK|load done)' \
    "$RUN_DIR/kmsg.log" > "$EVID" 2>/dev/null || true
echo "log:   $RUN_DIR/load.log  $RUN_DIR/kmsg.log"
echo "evidence: $EVID"
echo "下一步：打开管理器 com.sukisu.nova，看是否识别内核。"
