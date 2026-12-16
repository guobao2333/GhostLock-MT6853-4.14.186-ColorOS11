/* 最小 LD_PRELOAD 宿主：不碰 stdio，_start 里只 pause()。
 * 构建（与 build.sh 相同的 bionic sysroot）：
 *   clang --target=aarch64-linux-android26 --sysroot=/opt/android-sysroot \
 *         -fPIE -pie -nostdlib -o hold tools/hold.c
 * （若链接失败，可用设备上已有的 /data/local/tmp/hold）
 */
extern int pause(void);
void _start(void){ for(;;) pause(); }
