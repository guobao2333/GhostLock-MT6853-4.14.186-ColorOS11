#!/bin/sh
# C.05 上把 SukiSU 编成可加载 LKM（sys_call_table 直挂）并签名
#
# 依赖：
#   - 内核树：/tmp/kernel_src + O=/tmp/c05mod（见 docs/c05-modvars.md）
#   - 设备符号表：/tmp/c05-device.symvers（tools/extract-c05-symvers.py 生成）
#   - 签名证书：ports/c05/keys/c05-test.{key,crt}
#
# 用法：
#   ./build.sh            # 首次：克隆固定 commit + 打补丁 + 编译 + 签名
#   ./build.sh build      # 复用已 prep 的工作区，只重编 + 签名
#
# 环境变量：
#   KSU_MANAGER=0        关闭管理器（CONFIG_KSU_DISABLE_MANAGER=y；默认开启，
#                        用于让已安装的 com.sukisu.nova 识别并接管内核）
#   ./build.sh prep       # 只重建工作区（会覆盖本地修改）
set -e

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
# 2026-12-16 换到维护中的新仓库（原 GitHub 上游封了；codeberg 镜像可用）
REPO=$SUKISU_REPO
[ -z "$REPO" ] && REPO=https://codeberg.org/ShirkNeko/SukiSU.git
COMMIT=$SUKISU_COMMIT
[ -z "$COMMIT" ] && COMMIT=984090319df41ee8bb8246cca8fd7af4e5405158
# 该 commit 的提交总数（KSU_VERSION = 30996 + LOCAL_COUNT；shallow clone 下 git rev-list 只有几十条）
# 注意：内核 uapi/版本必须与已装管理器一致——manager 35175-6 对应 d481f4d(uapi6)；
# manager 35192-7 对应 HEAD 9840903(uapi7)；不一致会显示「需要更新管理器/内核」并可能获取 Root 失败。
LOCAL_COUNT=${LOCAL_COUNT:-4196}
WORK=$SUKISU_WORK
# 权威工作区：/tmp/sukisu-mine（/tmp/sukisu-c05-lkm 是热重载实验存档，勿用）
[ -z "$WORK" ] && WORK=/tmp/sukisu-mine
KSRC=$KERNEL_SRC
[ -z "$KSRC" ] && KSRC=/tmp/kernel_src
KOUT=$KERNEL_OUT
[ -z "$KOUT" ] && KOUT=/tmp/c05mod
SYMVERS=$DEVICE_SYMVERS
[ -z "$SYMVERS" ] && SYMVERS=/tmp/c05-device.symvers
KO_OUT=$ROOT/build/c05/modules/sukisu

prep() {
    rm -rf "$WORK"
    git clone -q "$REPO" "$WORK"
    git -C "$WORK" checkout -q "$COMMIT"
    mkdir -p "$WORK/kernel/uapi"
    cp -r "$WORK/uapi/." "$WORK/kernel/uapi/"
    patch -p1 -d "$WORK" -i "$ROOT/ports/c05/sukisu/c05-lkm.patch"
    echo "[ok] 工作区就绪：$WORK"
}

build() {
    [ -d "$WORK/kernel" ] || { echo "先跑 ./build.sh prep" >&2; exit 1; }
    if [ "${KSU_MANAGER:-1}" = "0" ]; then
        MGR_DEF=CONFIG_KSU_DISABLE_MANAGER=y
    else
        MGR_DEF=CONFIG_KSU_DISABLE_MANAGER=n
    fi
    echo "[build] manager=${KSU_MANAGER:-1} ($MGR_DEF)"
    make -C "$KSRC" O="$KOUT" ARCH=arm64 \
        CROSS_COMPILE=aarch64-linux-gnu- CC=clang CLANG_TRIPLE=aarch64-linux-gnu- \
        CONFIG_KSU=m CONFIG_KSU_TABLE_HOOK=1 "$MGR_DEF" LOCAL_COUNT="$LOCAL_COUNT" \
        KCFLAGS='-Wno-strict-prototypes -Wno-error=strict-prototypes -Wno-int-conversion -Wno-implicit-function-declaration -Wno-incompatible-pointer-types' \
        KBUILD_EXTRA_SYMBOLS="$SYMVERS" \
        M="$WORK/kernel" modules > /tmp/ksu-build-version.log 2>&1
    BRC=$?
    tail -5 /tmp/ksu-build-version.log
    if [ "$BRC" -ne 0 ]; then
        echo "[fail] make 失败（rc=$BRC），看 /tmp/ksu-build-version.log" >&2
        grep -m5 -E 'error:' /tmp/ksu-build-version.log >&2
        exit 1
    fi
    KO="$WORK/kernel/kernelsu.ko"
    [ -f "$KO" ] || { echo "构建失败：$KO 不存在" >&2; exit 1; }

    # 版本号守卫：KSU_VERSION = 30000 + LOCAL_COUNT + 996，LOCAL_COUNT 来自网络 API
    # 或 git rev-list。用无 .git 的树（例如 tar 拷贝）且网络不通时会退化成 30000；
    # 管理器看到版本不对就直接报「获取 Root 失败」，表现跟 root 通道无关。
    KVER=$(sed -n 's/.*SukiSU version: \([0-9]*\).*/\1/p' /tmp/ksu-build-version.log | head -1)
    echo "[build] KSU_VERSION=$KVER"
    if [ -z "$KVER" ] || [ "$KVER" = "30000" ]; then
        echo "[fail] 版本号退化（$KVER），请在带 .git 的工作区构建" >&2
        echo "       SUKISU_WORK=/tmp/sukisu-mine bash ports/c05/sukisu/build.sh build" >&2
        exit 1
    fi
    mkdir -p "$KO_OUT"
    python3 "$ROOT/ports/c05/sukisu/sign.py" \
        --in "$KO" \
        --key "$ROOT/ports/c05/keys/c05-test.key" \
        --crt "$ROOT/ports/c05/keys/c05-test.crt" \
        --out "$KO_OUT/kernelsu.ko"
    sha256sum "$KO_OUT/kernelsu.ko" | tee "$KO_OUT/kernelsu.ko.sha256"
}

CMD=$1
[ -z "$CMD" ] && CMD=all
case "$CMD" in
    prep) prep ;;
    build) build ;;
    all) prep; build ;;
    *) echo "用法: $0 [prep|build|all]" >&2; exit 2 ;;
esac
