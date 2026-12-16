# C.05 设备符号 CRC 提取与 KSU 模块构建

状态：**历史**（v0.9.5 线的构建记录；CRC 提取方法仍有效）
最后更新：2026-12-14（加"当前构建以 b006368 为基线"提示，内容未改）

> 当前可用模块构建基线是 `b006368` 补丁（见 [root-known-good](root-known-good.md)），不是本页的 v0.9.5 线。

## 1. 为什么必须用设备 CRC

C.05：`CONFIG_MODVERSIONS=y`、`CONFIG_MODULE_FORCE_LOAD` 未开。外部模块的
`__versions` 必须与设备 `__kcrctab` 里的 CRC **逐条相等**，否则
`check_version()` → `-ENOEXEC`。

内核树是 A12 源（`android_kernel_4.14_oppo_mtk5g`），设备是 A11 镜像（C.05, 2021-12-30），
`struct module` 等布局有差异：`module_*` 的源码 CRC 与设备不同（上一轮已交叉验证），
所以**不能用源码 genksyms 的 CRC**，必须从设备镜像提取。

## 2. 提取方法（tools/extract-c05-symvers.py）

关键点：由 boot.img 重建的 ELF 里**指针字段是未应用 relocation 的**（ksymtab 全 0），
直接按 16 字节结构扫是扫不到的。

1. 应用 `.rela.dyn`（195228 条：RELATIVE/ABS64/GLOB_DAT/JUMP_SLOT）；
2. 由 `"module_layout"` 字符串绝对地址反查 8 字节 name 指针，回推条目 VA，
   前后扩展得到整个 ksymtab 连续区间；
3. 内核 `each_symbol_section()` 里的 `static struct symsearch arr[]` 是
   `{start, stop, crcs}` 三元组；用已知 `module_layout` CRC 反查该三元组，
   顺读 `arr[0..2]` 得到两个段：
   - `__ksymtab`：6525 条（EXPORT_SYMBOL）
   - `__ksymtab_gpl`：4842 条（EXPORT_SYMBOL_GPL）
4. 按“ksymtab 与 kcrctab 同序并联”逐条配对输出 `Module.symvers`；
5. 自校验：`printk=0x985558a1`、`module_layout=0xb5869efc`。

```sh
python3 tools/extract-c05-symvers.py /tmp/vmlinux-c05.elf /tmp/c05-device.symvers
# relocations applied: 195228
# ksymtab run: ffffff800990aee8..ffffff8009937558 (11367 entries)
# self-check OK
```

## 3. 构建 KSU 模块（archive/ksu-v095/ko，KernelSU v0.9.5 table-hook 变体）

前置（一次性）：

```sh
# 内核树配套：/tmp/kernel_src + /tmp/vendor（悬空链接），O=/tmp/c05mod
# SELinux 生成头（KSU 的 selinux shim 需要）
mkdir -p /tmp/c05mod/security/selinux
(cd /tmp/c05mod && ./scripts/selinux/genheaders/genheaders \
    security/selinux/flask.h security/selinux/av_permissions.h)
cp /tmp/c05mod/security/selinux/flask.h /tmp/c05mod/security/selinux/av_permissions.h \
   /tmp/kernel_src/security/selinux/include/
```

构建 + 签名：

```sh
make -C /tmp/kernel_src O=/tmp/c05mod ARCH=arm64 \
  CROSS_COMPILE=aarch64-linux-gnu- CC=clang CLANG_TRIPLE=aarch64-linux-gnu- \
  KCFLAGS='-Wno-strict-prototypes -Wno-error=strict-prototypes -Wno-int-conversion \
           -Wno-implicit-function-declaration -Wno-incompatible-pointer-types' \
  KBUILD_EXTRA_SYMBOLS=/tmp/c05-device.symvers M=archive/ksu-v095/ko modules
# 然后用与 hello.ko 相同的规则签名：detached PKCS#7 + 内嵌证书 + no-attr
#   + 12 字节 module_signature + "~Module signature appended~\n"
```

产物：`kernelsu.ko`（3.1 MB，内嵌 ksud），94 个导入符号，`__versions` 95 条，
全部命中设备 CRC；vermagic 与设备一致。

## 4. 加载

与 hello.ko / probe.ko 走同一条 `ld` 链（把 `kernelsu.ko` 推到
`/data/local/tmp/hello.ko`）。注意：

- `kernelsu.ko` 超过旧 128KB 缓冲，exploit 的 `ML_IMG_MAX` 已提到 4MB；
- 模块的 sys_call_table 定位/打补丁**自带 sanity check**（先校验 execve/prctl/reboot/
  setresuid 四个表项再打补丁），失败是“加载返回 -EINVAL + 日志”，不会直接 panic；
- 离线地址 `KSU_OFFLINE_SYS_CALL_TABLE=0xffffff8009112000`、
  `KSU_OFFLINE_SYS_EXECVE=0xffffff8008297920` 与 C.05 手册一致，
  `kallsyms_lookup_name` 在 4.14 是 GPL 导出（CRC `0xe007de41`）。
