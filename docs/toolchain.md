# 工具链：在手机上交叉编译 Android 目标

状态：**参考**
最后更新：2026-12-14（`/opt/android-sysroot` 已重建并通过真实编译验证；deb 缓存放 `/opt/cache/deb/`，勿放 /tmp）

## 结论：Termux / ACS IDE 都**不能**复用

这台机器上的 DSH 跑在 proot Ubuntu 里，proot **只挂了三个目录**：

```
/sdcard  -> /storage/emulated/0   （读写）
/system  -> /system               （只读可用）
/proc    -> proc (hidepid=invisible)
```

- Android 的 `/data` **根本没有挂进来**，所以 `/data/data/com.termux/...` 不存在，
  `/proc/<pid>/root` 也因 hidepid 看不到。
- `su` 能用，但只提到 **uid 0**，SELinux 域**仍是 `u:r:untrusted_app_27`**、`CapEff=0`：
  `su -c 'cat /proc/self/attr/current'` → `u:r:untrusted_app_27:s0:…`
- 因此 `su -c 'ls /sdcard/Android/data'` 仍然 **Permission denied**，
  ACS IDE（`com.nullij.androidcodestudio`）的私有目录同理不可达。
- `/system/bin/pm` 依赖 `cmd`，在 proot 里也跑不起来，连 APK 路径都拿不到。

⇒ **root 在这里是「DAC 意义上的 uid 0」，不是能穿透 proot 的 root。**

## 实际方案：Ubuntu clang + Termux 的 bionic sysroot

宿主是 aarch64，Google 官方 NDK 只有 x86_64 宿主二进制（要跑 qemu，太慢）。
所以用 **Ubuntu 自带的 clang（aarch64 原生）** 交叉到 Android，
sysroot 直接用 Termux 打包的 `ndk-sysroot`（纯头文件 + 少量 stub 库，架构无关）：

```sh
apt-get install -y clang lld
# bionic sysroot（Termux 仓库，公开下载）
curl -LO https://packages.termux.dev/apt/termux-main/pool/main/n/ndk-sysroot/ndk-sysroot_30_aarch64.deb
dpkg-deb -x ndk-sysroot_30_aarch64.deb /tmp/ndk
cp -a /tmp/ndk/data/data/com.termux/files/usr/{include,lib} /opt/android-sysroot/
```

编译（见 `build.sh`）：

```sh
clang --target=aarch64-linux-android26 \
      --sysroot=/opt/android-sysroot \
      -isystem /opt/android-sysroot/include/aarch64-linux-android \
      -shared -fPIC -O2 -nostdlib -o exploit.so exploit.c
```

要点：

- `-nostdlib`：产物不带 `NEEDED`，libc 符号留作未定义，由注入进程的 bionic libc 解析。
- **必须 `-isystem .../include/aarch64-linux-android`**，否则 `asm/types.h` 找不到。
- 32 位：`--target=armv7a-linux-androideabi26`，arch 头在 `include/arm-linux-androideabi`。
- 产物里出现的 `__FD_SET_chk` / `__FD_ISSET_chk` 是 bionic ≥ API 24 的 fortify 符号，正常。

## 真机验证状态（2026-12-13 更新）

- 2026-11-13 起已在目标机（PECM30，后降级到 C.05 / 4.14.186 / Android 11）反复验证：
  `probe-a64.so` 经 `LD_PRELOAD` 进入 `/system/bin/sh` 成功执行（见 [target-test.md](target-test.md) §已验证），
  之后整条漏洞链、模块加载、SukiSU 全部用这套产物跑通。
- 因此下文"已知未验证"一节只保留**宿主与目标内核不同**这一条限制：能在本机编译，
  但**不能在本机验证利用效果**（本机是 6.6.118 / Android 15，目标是 4.14.186 / Android 11）。

## 已知限制

## 兜底：真要用 Termux 的 clang

理论上可行 —— 它是 aarch64 bionic 二进制，可以直接用 `/system/bin/linker64` 跑。
但需要把 `clang`/`lld`/`libllvm` 等 deb 从 Termux 仓库下下来解包到某个目录，
再设 `LD_LIBRARY_PATH`，依赖链长、容易踩 bionic 的坑。
当前方案已经够用，**除非将来需要 Termux 特有的东西（比如它的 `pkg` 或 python 生态）再回头搞。**
