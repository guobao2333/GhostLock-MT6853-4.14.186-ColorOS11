#!/usr/bin/env bash
# 交叉编译 GhostLock PoC 为 Android 共享库（LD_PRELOAD 用）
# 依赖：Ubuntu clang（aarch64 宿主） + bionic sysroot（见 docs/toolchain.md）
set -euo pipefail

SYSROOT=${SYSROOT:-/opt/android-sysroot}
API=${API:-26}
CC=${CC:-clang}
OUT=${OUT:-build/exploit}
SRC=${1:-exploit.c}
DEFS=${DEFS:-}
EXTRA_SRC=${EXTRA_SRC:-}
OUTNAME=${OUTNAME:-${SRC%.c}}

TRIPLE_A64="aarch64-linux-android$API"
TRIPLE_ARM="armv7a-linux-androideabi$API"

mkdir -p "$OUT"

build_so() { # <src> <triple> <arch-inc> <out>
  "$CC" --target="$2" --sysroot="$SYSROOT" \
        -isystem "$SYSROOT/include/$3" \
        -shared -fPIC -O2 -nostdlib -Wall -Wextra $DEFS \
        -o "$4" "$1" $EXTRA_SRC
  echo "built $4"
}

OUTFILE=""
case "${2:-a64}" in
  a64) OUTFILE="$OUT/$OUTNAME-a64.so"
       build_so "$SRC" "$TRIPLE_A64" aarch64-linux-android "$OUTFILE" ;;
  arm) OUTFILE="$OUT/$OUTNAME-arm.so"
       build_so "$SRC" "$TRIPLE_ARM" arm-linux-androideabi  "$OUTFILE" ;;
  *)   echo "usage: $0 [src.c] [a64|arm]" >&2; exit 1 ;;
esac

readelf -h "$OUTFILE" | grep -E 'Class|Machine|Type'
