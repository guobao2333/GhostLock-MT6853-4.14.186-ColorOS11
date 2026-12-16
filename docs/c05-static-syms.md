# C.05 数据符号静态地址（tasklist_lock / uts_sem / mntns_operations）

状态：**参考**
最后更新：2026-12-13（产物路径改为仓库内位置；`mntns_operations` 结论已被运行时方案取代）

目标设备 OPPO PECM30，内核 4.14.186 arm64（C.05）。本内核 `CONFIG_KALLSYMS_ALL=n`
（kallsyms 只有函数符号），数据符号只能用 **链接期 static 地址 + slide** 访问：

```c
slide = (unsigned long)&printk - 0xffffff800813fed4UL;   /* vmlinux 里 printk 文本符号地址 */
addr_runtime = C05_STATIC_xxx + slide;                   /* 直接解引用/读写 */
```

数据来源：`/tmp/vmlinux-c05.elf`（vmlinux-to-elf 从 boot.img 重建）。方法：从源码定位引用函数 →
`nm -n` 取函数地址 → `objdump -d` 反汇编解码 `adrp/add`（数据地址 = adrp 页 + add 低 12 位）；
每个符号要求 ≥2 个跨文件独立引用点，并用结构体语义/初始化值做 sanity check。
已用已知锚点自检解码器：`init_task=0xffffff8009f5d000`（48 个函数引用）、`init_cred`、
`pid_max` 均能命中，说明坐标体系与 `init_task` 一致。

## 结论表

| 符号 | static 地址 | 段 | 结构体 | 置信度 | 证据（一行） |
|---|---|---|---|---|---|
| `tasklist_lock` | `0xffffff8009f46040` | .data (.kernel2) | `rwlock_t`（8B 全 0，64B 对齐） | **高** | `release_task`: `adrp x27,0x9f46000` + `add x27,x27,#0x40` → `bl _raw_write_lock_irq`；同一地址被 `SyS_setpriority`、`copy_process` 等 **60 个函数**引用（exit/fork/ptrace/wait/signal/coredump） |
| `uts_sem` | `0xffffff8009f695a8` | .data (.kernel2) | `struct rw_semaphore` | **高** | 6 个函数引用同一地址：`SyS_newuname`/`SyS_sethostname`/`SyS_gethostname`/`SyS_setdomainname`/`copy_utsname`/`proc_do_uts_string`/`do_coredump`；该地址初值 `{count=0, wait_list.next=&wait_list, prev=&wait_list}`（`0xffffff8009f695b0` 自指），符合 `DECLARE_RWSEM` |
| `mntns_operations` | **未确认** | — | `const struct proc_ns_operations`（.rodata 表） | — | 见下节 |
| `init_mm`（可选备用） | **未确认** | — | — | — | 未做（非阻塞） |

## mntns_operations 未确认说明

已排除的定位途径（都跑过，无命中）：

- 代码引用交集：`alloc_mnt_ns`（`new_ns->ns.ops = &mntns_operations`）和
  `perf_event_namespaces`（`perf_fill_ns_link_info(..., &mntns_operations)`）在本 ELF 里的
  adrp/add 目标**不含任何 .rodata 表地址**（前者只解析出 5 个 .data/.bss 目标）；
  `is_mnt_ns_file`/`mnt_ns_loop`/`exit_notify`/`clone_uts_ns`/`format_corename` 均被内联、
  symtab 里无符号。
- 函数指针表反查：在全镜像里搜 8 字节值 `mntns_get(0xffffff80082bd64c)` /
  `mntns_put` / `mntns_install` / `mntns_owner` 的地址，**0 命中**。
- 名字串反查：全镜像只有一处 ASCII `"mnt\0"`（`0xffffff80096bc593`），
  但没有任何 8 字节指针指向它 → `mntns_operations.name` 字段在镜像里找不到。

推断：该重建 ELF 的 `.rodata` 与设备实际链接结果可能不一致（或该表所在的 rodata 区
没有被 vmlinux-to-elf 正确重建），因此 **不要猜地址**。

> **2026-12-13 补**：这条已不阻塞——运行时改为从 `pid1->nsproxy->mnt_ns->ns.ops` 取
> （`ksu_c05_mntns_ops_of()`，见 [c05-sukisu-lkm.md](c05-sukisu-lkm.md) §4 已知问题修复），
> 不再需要静态地址。原补法（live kallsyms）保留作背景。

## 产物

- 头文件：**在补丁里**——`ports/c05/sukisu/c05-lkm.patch` 的
  `kernel/compat/include/c05_static_syms.h`（只有确认的宏：`C05_STATIC_TASKLIST_LOCK`、
  `C05_STATIC_UTS_SEM`；未确认的不定义，`ksu_c05_mntns_operations()` 返回 NULL 自动跳过）。
- 分析脚本与原始输出（`/tmp` 下，**不入仓、可删**）：如需重跑，按本文"方法"段落现场生成。
