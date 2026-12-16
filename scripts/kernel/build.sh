#!/usr/bin/env bash
# 内核移植构建（解锁后使用；本机现在只验证"能不能编过"）
#   bash scripts/kernel/build.sh            # 前台
#   bash scripts/kernel/build.sh -b         # 后台（日志 /tmp/kbuild.log）
# 环境变量：SRC=/tmp/kernel_src  DEFCONFIG=k6853v1_64_6360_defconfig  JOBS=nproc
set -euo pipefail
SRC=${SRC:-/tmp/kernel_src}
DEFCONFIG=${DEFCONFIG:-k6853v1_64_6360_defconfig}
JOBS=${JOBS:-$(nproc)}
CLANG=${CLANG:-clang}
CROSS=${CROSS:-aarch64-linux-gnu-}
LOG=${LOG:-/tmp/kbuild.log}

[ -d "$SRC" ] || { echo "源码不在 $SRC"; exit 1; }
cd "$SRC"

echo "== 1/4 defconfig $DEFCONFIG"
make ARCH=arm64 O=out "$DEFCONFIG" >/dev/null

echo "== 2/4 覆盖设备 config + KSU 开关"
[ -f /tmp/kconfig.txt ] && cp /tmp/kconfig.txt out/.config
scripts/config --file out/.config \
  --enable KALLSYMS_ALL \
  --disable MODULE_SIG_FORCE \
  --enable KPROBES \
  --enable KSU \
  --enable KSU_MANUAL_HOOK || true
make ARCH=arm64 O=out olddefconfig >/dev/null

echo "== 3/4 构建 Image（$JOBS 线程，clang）"
build() {
  make -j"$JOBS" ARCH=arm64 O=out \
    CC="$CLANG" CLANG_TRIPLE=aarch64-linux-gnu- \
    CROSS_COMPILE="$CROSS" CROSS_COMPILE_ARM32=arm-linux-gnueabi- \
    Image 2>&1 | tail -40
}
build >"$LOG" 2>&1 || { echo "构建失败，看 $LOG"; tail -25 "$LOG"; exit 1; }

echo "== 4/4 产物"
ls -l out/arch/arm64/boot/Image
echo "下一步：magiskboot unpack boot.img; cp out/arch/arm64/boot/Image kernel; magiskboot repack boot.img"
