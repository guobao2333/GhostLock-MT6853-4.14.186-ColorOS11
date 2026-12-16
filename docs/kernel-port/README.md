# 内核移植留档（解锁 BL 后即可用）

状态：**未构建、未刷写**。本机 BL 锁着（`ro.boot.flash.locked=1`、`verifiedbootstate=green`、AVB 1.1），
任何改过的 boot 都过不了验证；模块路线也被 `MODULE_SIG_FORCE` 焊死（见 `docs/kernel-port/../stability-report.md` 与 HANDOFF §20）。
所以这里保存的是**可复现的构建与集成配方**：一旦拿到解锁资格，按本文一把梭即可。

## 0. 素材

| 东西 | 位置 |
|---|---|
| vendor 源码（A12 `mtk_s_12.1`，HEAD~1 = 2021-05-28） | `/tmp/kernel_src`（1.6 GB） |
| 设备真实 config（从 IKCFG 解出） | `/tmp/kconfig.txt` |
| 原厂 boot.img（C.05，32 MB，逐字节匹配） | `boot.img` |
| 设备内核 ELF（含 56391 个函数符号） | `/tmp/vmlinux-c05.elf` |
| 工具链 | clang 18 / aarch64-linux-gnu-gcc / make |
| 设备 SoC | MT6853 + MT6360 → defconfig `k6853v1_64_6360_defconfig` |

## 1. 配置

```sh
cd /tmp/kernel_src
make ARCH=arm64 k6853v1_64_6360_defconfig
# 用设备真值覆盖，再 olddefconfig 收敛
cp /tmp/kconfig.txt .config
scripts/config --enable KALLSYMS_ALL         # SukiSU/BakaSU 非 GKI 硬要求
scripts/config --disable MODULE_SIG_FORCE    # 内置集成不需要签名；保留 SIG 也无害
scripts/config --enable KPROBES              # 本机现在是 off；LKM/部分 hook 需要
scripts/config --enable KSU
scripts/config --enable KSU_MANUAL_HOOK
make ARCH=arm64 olddefconfig
```

> 注意：`/tmp/kconfig.txt` 是 A11 设备的值，而源码是 A12。`olddefconfig` 会把新增项按默认值补齐；
> 构建后要用 `docs/target-pcm30.md` 的符号表对拍（`init_task`/`commit_creds`/`rb_erase` 等地址必须和
> `vmlinux-c05.elf` 同一量级、`task_struct` 偏移一致），不一致就别刷。

## 2. 集成（二选一）

- SukiSU Nova：`curl -LSs "https://git.zako.shirkneko.top:20004/shirkneko/SukiSU/raw/branch/main/kernel/setup.sh" | bash -s builtin`
- BakaSU：按 <https://bakasu.org/guide/manual-integrate> 打 manual hooks：
  `fs/stat.c`(newfstatat/newfstat/fstat64)、`fs/exec.c`(do_execveat_common)、`fs/open.c`(faccessat)、
  `kernel/reboot.c`、`kernel/sys.c`(setresuid)、`fs/read_write.c`(read)、`drivers/input/input.c`(可选)；
  并把 `write_op[]`、`sel_handle_status_ops`、`selinux_status_page/lock`、`security_dump_masked_av`、
  `context_struct_compute_av`、`inode_doinit_with_dentry`、`selinux_inode_setxattr`、`latest_granting` 去 `static`。

## 3. 构建

```sh
bash scripts/kernel/build.sh          # 后台跑，日志 /tmp/kbuild.log
```

## 4. 重打包与刷入

```sh
# magiskboot 从 Magisk release 取（libmagiskboot.so 改名即可）
./magiskboot unpack boot.img          # 得到 kernel
cp out/arch/arm64/boot/Image kernel
./magiskboot repack boot.img          # 得到 new-boot.img
fastboot flash boot new-boot.img      # 需要 unlocked
```

AVB：解锁后 vbmeta 允许 disable-verification；**不解锁不要刷**，会直接进不了系统。

## 5. 验收

> 2026-12-14 更新：LKM 线的成功判据已改为**管理器数秒内进主界面且 UI 无「获取 Root 失败」**
> （见 [verification.md](../verification.md) §5.2）；本节是"解锁后刷内置内核"路线的验收，暂未执行。

1. 开机后 `uname -a` 的构建时间/版本变了，且系统正常。
2. 装 SukiSU Nova 管理器 → 首页应显示 **工作中**（而不是现在的“未安装”）。
3. `su -c id` 得到 `uid=0` 且 `getenforce` 仍是 Enforcing（内置模式不靠 permissive）。

## 6. 风险

- A12 源码 ↔ A11 固件：驱动/DTB 可能不兼容，最坏不开机；**必须**保留 `boot.img` 原厂件并会 `fastboot flash boot` 回滚。
- 安全补丁级别：刷入补丁级别更旧的内核可能被防回滚挡住。
- 若最终选择 LKM 而不是内置：`CONFIG_MODULE_SIG_FORCE` 必须关，否则本机的 `ENOKEY` 会原样复现。

## 7. C.05 内存态 LKM 端口（2026-12-04）

已完成源码补齐与离线构建；尚未在手机加载：

- 源码真相：内核仓库只带 `../vendor` 悬空链接，vendor 在兄弟仓库
  `oppo-source/android_kernel_modules_oppo_mtk5g`（分支 `oppo/mtk_s_12.1`）。
  把它的 `vendor/` 放到内核根的同级（`/tmp/vendor`）后，23/23 悬空链接可解析，
  `olddefconfig` 与 `prepare` 均通过，不再需要任何 stub Kconfig。
- `archive/ksu-v095/ko/ksu_syscall_hook.h` 已改为 C.05 的 native table `0xffffff8009112000`、
  `sys_execve` `0xffffff8008297920`；旧 cannon 表地址已移除。
- C.05：`CONFIG_KPROBES=n`、`CONFIG_LTO_NONE=y`、无 CFI 符号；SELinux policy 注入仍禁用。
- **符号版本闸门**：C.05 `CONFIG_MODVERSIONS=y` 且 `# CONFIG_MODULE_FORCE_LOAD is not set`，
  没有 `__versions` 的模块会被 `check_version()` 拒绝（`-ENOEXEC`）。cannon 的 ko 没有版本段，
  不能照搬。
  本轮从 `/tmp/vmlinux-c05.elf` 的 `__ksymtab`/`__kcrctab` 提取并按 ksymtab 相对位置索引，
  与 6 个源码 CRC 交叉验证后得到设备值：`module_layout=0xb5869efc`、`printk=0x985558a1`。
  `module_*` 的源码 CRC 与设备不同，说明 A12 源码的 `struct module` 布局与 A11 设备有差异，
  **不能**用源码 CRC 代替设备 CRC。
- 产物：`build/c05/modules/hello/hello.ko`（vermagic 精确、`__versions` 2 条、SHA-512 已签），
  `build/c05/symvers/Module.symvers.hello`。构建配方见 `ports/c05/hello/README.md`。

下一步是 keyring 替换 + 设备加载 hello；KSU 必须复用同一套设备 CRC 提取流程后再构建。
