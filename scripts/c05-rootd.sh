#!/bin/sh
# C.05 常驻 root 通道（gl-load helper 里 fork 的 init 域守护进程）
#
# 前置：跑过一次 ld 链，helper 会建 /data/local/tmp/glrd.cmd + glrd.out
# 用法：bash scripts/c05-rootd.sh "id; rmmod kernelsu; insmod /data/local/tmp/kernelsu.ko"
#       ROOTD_TIMEOUT=20 bash scripts/c05-rootd.sh "cat /dev/kmsg | tail -50"
set -u
ADB_PORT=${ADB_PORT:-5039}
ROOTD_TIMEOUT=${ROOTD_TIMEOUT:-15}
A() { adb -P "$ADB_PORT" "$@"; }

D=$(A devices | awk '$2=="device"{print $1; exit}')
if [ -z "${D:-}" ]; then
    echo "设备未连接（无线调试）" >&2; exit 1
fi
S="-s $D"
CMD=$1
[ -z "${CMD:-}" ] && { echo "用法: $0 [shell 命令]" >&2; exit 2; }

# init 域不能新建 /data/local/tmp 文件（EACCES），通道文件必须由 shell 预建
A $S shell "touch /data/local/tmp/glrd.cmd /data/local/tmp/glrd.out 2>/dev/null; chmod 666 /data/local/tmp/glrd.cmd /data/local/tmp/glrd.out 2>/dev/null" >/dev/null 2>&1
# 注意：/dev/kmsg 无 EOF，读它要自己加 timeout（toybox timeout 2 cat /dev/kmsg）
B64=$(printf %s "$CMD" | base64 | tr -d '\n')
A $S shell ": > /data/local/tmp/glrd.out; printf %s '$B64' | base64 -d > /data/local/tmp/glrd.cmd" >/dev/null

i=0
while [ "$i" -lt "$ROOTD_TIMEOUT" ]; do
    sleep 1; i=$((i+1))
    if A $S shell "grep -q __DONE__ /data/local/tmp/glrd.out 2>/dev/null" 2>/dev/null; then
        A $S shell "cat /data/local/tmp/glrd.out"
        exit 0
    fi
done
echo "[timeout] 无 __DONE__ —— 通道没在跑（本 boot 跑过 ld 链吗？）" >&2
A $S shell "cat /data/local/tmp/glrd.out 2>/dev/null" >&2
exit 3
