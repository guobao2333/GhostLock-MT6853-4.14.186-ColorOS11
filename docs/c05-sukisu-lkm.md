# C.05：SukiSU-Ultra 分支 LKM 移植（历史快照，2026-12-13 前）

状态：**历史快照**——当前事实、可用版本与判据以 [HANDOFF](../HANDOFF.md) / [baseline](baseline.md) 为准
最后更新：2026-12-14（只加状态与作废标记，正文未改）

> **阅读警告**：本文成文于旧流程时期。以下内容已作废，不要引用：
> - §6/§6.1/§6.3 里以 logcat `install result: true` 判成功的段落（代理判据）；
> - §11.2/§11.5/§11.6/§11.8 的"当前产物""12/12""收窄实测"（12-13 22:00 前数据不可采用，且 12/12 判据作废）；
> - §7 的"下一步"清单（多数已完成或已被清理/回退）。
> 当前可用版本是 `b006368` 重编的 5,334,047/`62796cc5`（2/2 boots UI 通过），见 [root-known-good](root-known-good.md) §7。
最后更新：2026-12-13（2026-12-12 之后的结论按产物 sha 绑定，谱系见 [verification.md](verification.md) §3）
判据与复现：本文只写"发现了什么 / 跑出了什么"，怎么判定归 [verification.md](verification.md)。

> 章节重排说明（2026-12-13，只移动未改内容）：`§6.3` 提前到 §6 之后、`§11.5` 提到 §11.6 之前、
> 原重复的 `§8`（05:0x 清理后的接口）改为 `§12`；其余章节号不变，历史引用可直接对上。

承接 [docs/c05-ksu-load.md](c05-ksu-load.md)：旧 KernelSU v0.9.5 已能在 C.05 加载并 hook，
但上游停维护，本 port 转向**维护中的分支**。当前优先 SukiSU-Ultra（BakaSU 的改动留在
`ports/c05` 之外的临时树里，未固化，见 §12）。

## 0. 状态速览（历史快照，2026-12-13 前）

> 这一段原文列出的"补丁 50 文件/3621 行、产物 5,312,975/d9849d33…、真机 12/12"等属于旧流程记录，
> 数字与判据均已失效。**当前**：可用 KO `62796cc5`（5,334,047 B）、判据 = 管理器数秒进主界面且
> UI 无「获取 Root 失败」。详见 [HANDOFF](../HANDOFF.md) §0 与 [baseline](baseline.md)。

## 1. 为什么是这条路

- C.05 bootloader 锁死，不能刷内核，**只能 LKM**（自签模块链已打通，见 docs/hello-ko-verify.md）；
- v0.9.5 端口能跑但有已知/未知隐患（`ksu_selinux: triple check failed`、CFI 路径、sepolicy 注入时机）；
- SukiSU 支持 `tristate KSU` + `ifdef KBUILD_EXTMOD` 的官方 LKM 构建，但 hook 默认走
  tracepoint/GKI 或 manual hook。C.05 无 `KPROBES`、无 `FTRACE_SYSCALLS`，所以在
  `CONFIG_KSU_TABLE_HOOK=1` 下走**自定义 sys_call_table 直挂后端**（思路同 `archive/ksu-v095/ko`，代码独立）。

## 2. 产物与复现

| 路径 | 作用 |
|---|---|
| `ports/c05/sukisu/build.sh` | `prep`（克隆固定 commit + 复制 uapi + 打补丁）/ `build`（编译 + 签名）/ `all` |
| `ports/c05/sukisu/c05-lkm.patch` | 48 个内核文件的移植改动（另有 1 个误入文件），**不含 `kernel/uapi`**（那是复制步骤）；口径见 §0 |
| `ports/c05/sukisu/sign.py` | 分离 PKCS#7 CMS + module_signature trailer + MODULE_SIG_STRING |
| `kernel/compat/lkm_shim.c`（新增） | 4.14 语义 shim + 未导出函数的 kallsyms 转发（20 个符号，见 §4） |
| `kernel/compat/c05_syscalls.c`（新增） | 4.14「直接传参」syscall ABI 的内核内调用包装（close/unshare/setns） |
| `kernel/compat/c05_static_data.c` + `include/c05_static_syms.h`（新增） | 数据符号 static 地址 + slide（见 [docs/c05-static-syms.md](c05-static-syms.md)） |
| `kernel/compat/c05_manager_stub.c`（新增） | `CONFIG_KSU_DISABLE_MANAGER=y` 时 manager 相关符号的空实现 |
| `kernel/compat/c05_debug.c` + `include/c05_debug.h`（新增） | 诊断层：事件环 + `/proc/c05ksu` + 内核侧落盘 `/data/local/tmp/c05ksu.txt`（C.05 上 shell 读不到 dmesg/proc） |
| `ports/c05/keys/` | 测试签名材料（CN=C05-hello-test），设备侧不校验 CN |
| `build/c05/modules/sukisu/kernelsu.ko` | 产物（被 .gitignore 忽略，只提交源码/补丁） |

依赖（详见 [docs/c05-modvars.md](c05-modvars.md)）：
`/tmp/kernel_src` + `O=/tmp/c05mod`、`/tmp/c05-device.symvers`（11,367 条设备 CRC）、
clang 18 + aarch64 binutils。

```sh
sh ports/c05/sukisu/build.sh        # prep + build + sign
sh ports/c05/sukisu/build.sh build  # 复用 /tmp/sukisu-mine 只重编
```

补丁验证方式：把目标树导出到临时目录 → `patch -p1 --batch --dry-run`，`grep -c '^+++ b/'`
的每个条目都 `checking file` 且无 fuzz/无 skip（当前条目数见 §0）。

## 3. 已完成的移植改动（编译打平的最小集合）

| 类别 | 文件 | 原因 |
|---|---|---|
| Kbuild 门禁 | `hook/lsm_hook`→`lsm_hook_stub` | 4.14 `security_hook_heads` 是 list_head，不是现代 hlist |
| | `infra/file_wrapper`→stub | 4.14 `file_operations` 没有 iopoll/remap_file_range/fadvise |
| | `infra/seccomp_cache`→stub | 无 `SECCOMP_ARCH_NATIVE_NR` 等新接口 |
| | `selinux/rules`、`selinux/sepolicy`→stub | `selinux_state.policy/policy_mutex` 布局不同 |
| | `feature/selinux_hide`→stub | `selinux_state.status_lock/status_page` 不存在 |
| | `extension/cpu_spoof`→stub | 4.14 无 `vdso/datapage.h` |
| | `hook/arm64/table_backend.o`（新增） | 表直挂后端，delta 定位 `sys_call_table` |
| compat 头 | `compat/include/ksu_c05_compat.h` | `__poll_t` / eventpoll |
| | `compat/include/ksu_c05_defs.h` | `fallthrough`、`TWA_RESUME` |
| | `compat/include/linux/{minmax,pgtable}.h` | 4.14 缺这些头 |
| 源文件 | `core/init.c` | TABLE 后端先于 manual hook 初始化；`MODULE_IMPORT_NS` 加版本门 |
| 本轮新增 | `compat/lkm_shim.c` | 4.14 语义 shim + 未导出函数转发（20 个符号，§4） |
| | `compat/c05_syscalls.c` + `include/util.h` | 4.14 直接传参 syscall ABI 的内核内调用包装 |
| | `compat/c05_static_data.c` + `include/c05_static_syms.h` | 数据符号 static + slide（§4.D） |
| | `hook/arm64/patch_memory.c` 重写 | vmap 别名写，去掉 6 个拿不到的符号 |
| | `hook/syscall_hook.h` + `syscall_event_bridge.c` | aarch64 `syscall_fn_t` 定义、`ksu_orig_call()` 转发 |
| | `infra/event_queue.h` | 4.14 epoll 类型/宏 |
| | `infra/su_mount_ns.c`、`supercall/dispatch.c`、`policy/app_profile.c` | 补头、裁剪 4.14 没有的字段 |

## 4. 符号层收口（38 → 0 undefined，2026-12-04 23:0x）

原 38 个未定义符号按处理方式分 5 组，均已解决；改动集中在 `kernel/compat/` 与少数调用点：

| 组 | 符号 | 处理 |
|---|---|---|
| A 内部符号（5） | `ksu_install_file_wrapper`、`ksu_dynamic_manager_load`、`ksu_extension_dynamic_manager_{ops,io}`、`ksu_hook_clone` | file_wrapper_stub 补空实现（-EOPNOTSUPP）；manager 关闭时由 `compat/c05_manager_stub.c` 提供空实现；table_backend 摘掉 clone(220) 槽（本阶段只验证 execve） |
| B 4.14 无接口（11） | `copy_{from,to}_user_nofault`、`strncpy_from_user_nofault`、`strscpy_pad`、`kvcalloc`、`task_work_add`、`put_task_struct`、`ext4_unregister_sysfs`、`path_mount`、`path_umount`、`seccomp_filter_release` | 全在 `compat/lkm_shim.c`：能用 4.14 内联/导出符号拼的就地实现（inatomic copy、strscpy、kzalloc/vzalloc、`__put_task_struct`、`put_seccomp_filter`）；`task_work_add`/`do_mount`(≡`path_mount`)/`ext4_unregister_sysfs` 走 kallsyms 转发；`path_umount` 无 4.14 等价物 → 返回 -EOPNOTSUPP（kernel_umount 降级） |
| C 未导出函数（9） | `find_task_by_vpid`、`change_pid`、`get_task_cred`、`alloc_uid`、`free_uid`、`ns_get_path`、`selinux_inode`、`selinux_cred`、`kallsyms_lookup` | 前 6 个在 `lkm_shim.c` 里同名转发到 `find_kernel_symbol_exact()`；`selinux_inode/cred` 直接用 4.14 的 `inode->i_security`/`cred->security`；`kallsyms_lookup` 从 `infra/symbol_resolver.c` 删掉（4.14 未导出，且 `kallsyms_lookup_name` 本就不含模块符号） |
| D 数据符号（3） | `tasklist_lock`、`uts_sem`（已确认）、`mntns_operations`（未确认） | `compat/c05_static_data.c` 用 static 地址 + slide；调用点（tp_marker/dispatch/uts_spoof/su_mount_ns）改为取助手指针，取不到时打警告并跳过该功能。地址见 [docs/c05-static-syms.md](c05-static-syms.md) |
| E ABI（4） | `__arm64_sys_{close,unshare,setns}`、`__tracepoint_sys_enter` | 4.14 arm64 的 `syscall_fn_t` 改为 `long(*)(6 long)`；table_backend 用 6-long 包装器合成 `pt_regs`；`util.h` 的 `__ksyscall` 改走 `compat/c05_syscalls.c`（kallsyms 解析 sys_close/unshare/setns）；tracepoint 路径按 `CONFIG_FTRACE_SYSCALLS` 门控（本内核未开） |

顺带修掉的两个真 bug：
- `sucompat.c`/`preinit.c` 直调 `ksu_syscall_table[nr](regs)`：表直挂模式下会递归进自己的包装器，
  统一改走 `ksu_orig_call(nr, regs)`；
- `patch_memory.c` 重写为 `__pa_symbol → pfn_to_page → vmap` 别名写（v0.9.5 端口已实测同款做法），
  一次去掉 `init_mm`/`__set_fixmap`/`__pte_to_phys`/`__flush_dcache_area`/`__flush_icache_range`/
  `copy_to_kernel_nofault` 六个符号。

### 已知问题修复（2026-12-04 23:2x，第二轮）
- `mntns_operations`：不再需要静态地址，运行时从 `pid1->nsproxy->mnt_ns->ns.ops` 取
  （`ksu_c05_mntns_ops_of()`），su 的 global mount ns 恢复可用；
- `path_umount`：用 4.14 的 `do_umount(real_mount(path->mnt), flags)` 实现（kallsyms 转发），
  kernel_umount 恢复可用；
- **reboot magic 通道**：4.14 没有 kprobes（上游用 kprobe 挂 `sys_reboot`），改为在
  sys_call_table 直挂 nr 142，调用 `ksu_handle_sys_reboot_c05()` 复刻同一 task_work
  install-fd 逻辑 —— 管理器/ksud 拿 anon `[ksu_driver]` fd 的前提；
- **管理器已启用**：`build.sh` 默认 `CONFIG_KSU_DISABLE_MANAGER=n`（`KSU_MANAGER=0` 可关）；
  `manager/*` 做了 4.14 适配（fsnotify 旧 `handle_event` API、`free_mark`、`fsnotify_add_mark`）；
  4.14 未导出的 6 个 `fsnotify_*` 走 `lkm_shim.c` kallsyms 转发；
- 模块缓冲：SukiSU 管理器版 5.0MB，`exploit.c` 的 `ML_IMG_MAX` 提到 8MB 并重编 `gl-load`。

### 仍是阶段二
- sepolicy 注入（`selinux/rules.c` + `sepolicy.c` 目前被 stub）：4.14 的 `selinux_state`/
  `selinux_ss` 偏移已定位（[docs/c05-static-syms.md](c05-static-syms.md) 同目录的
  `compat/include/c05_selinux_layout.h`），但没有 ksu 域时 `setup_ksu_cred` 失败、
  su 进程只能拿到 root uid + 原域（SELinux 仍会拦大部分操作）；

## 5. 两个关键结论（下一位必读）

### 5.1 本内核 syscall ABI 是 4.14 直接传参，不是 5.x 的 pt_regs

- 离线 ELF 佐证：`nm /tmp/vmlinux-c05.elf | grep -c " SyS_"` = **292**，
  `__arm64_sys_` = **0**；`SyS_close` 与 `sys_close` 同址（4.14 `SYSCALL_DEFINEx` 生成
  `SyS_*` 实体 + `sys_*` alias）。
- 所以 `sys_call_table[nr]` 是 `long (*)(long, long, long, long, long[, long])`；
  `archive/ksu-v095/ko` 的 `ksu_syscall_fn_t` 就是这种（v0.9.5 端口实测能用）。
- 因此 `table_backend.c` 现在把 `syscall_fn_t` 定义为 `long(*)(6 long)`，包装器收 6 个 long
  → 填 `struct pt_regs{regs[0..5]}`（`regs[8]=nr`）→ 交给 `ksu_hook_*(nr, regs)`；
  `ksu_orig_call()` 再把（可能被桥接层改过的）`regs[0..5]` 还原成 6 个 long 调原函数。
  已实测可行的依据：bridge 只读/写 `PT_REGS_PARM1..5(regs)`，arm64 上就是 `regs->regs[i]`。

### 5.2 符号解析边界

- 函数：`kallsyms_lookup_name` 可用；
- 数据：`KALLSYMS_ALL=n`，只能用 static + slide（§4.D）；
- 导出的完整集合在 `/tmp/c05-device.symvers`（11,367 条），`MODVERSIONS=y` 所以导入符号的
  `__versions` 必须按它重建（`KBUILD_EXTRA_SYMBOLS`）。

## 6. 真机实测（2026-12-04 23:11，uptime 3549s，boot #9）

链：`ld` 六轮（init cred → init permissive ×4 → BTK 交换）→ `init_module` 加载
`/data/local/tmp/hello.ko`（= 本产物 `kernelsu.ko`，sha `a4984a3f…`）。

```
[ml] img=4181375 open_errno=0
[ml] prep=1 self=1 euid=0 caps=0000003fffffffff adb=0 probe_n=3 probe=-1/126 cert=244877023/0 stage=4
[ml] BTK ffffff9ba60d76a0 <- keyring ffffffd25dd39f00 owner=ffffffd1d854b400 ready=1
[ml] load done=1 stage=4 ret=0 err=0
[ml] kmsg=524196 dump_err=0 wrote=524196
KernelSU: ksu_hook(table): sys_call_table @ ffffff9ba4f12000 (delta=0x1b9be00000)
KernelSU: ksu_hook(table): hooked nr 221 (execve)
KernelSU: ksu_hook(table): hooked nr 281 (execveat)
KernelSU: ksu_hook(table): hooked nr 48 (faccessat)
KernelSU: ksu_hook(table): hooked nr 79 (newfstatat)
KernelSU: ksu_hook(table): hooked nr 147 (setresuid)
```

| 项 | 结果 |
|---|---|
| 加载（签名+CRC+vermagic） | ✅ `load ret=0 err=0`，`/proc/modules`: `kernelsu 364544 0 - Live (O)` |
| sys_call_table 定位 | ✅ `ffffff9ba4f12000` = static `ffffff8009112000` + delta `0x1b9be00000`（sanity check 通过） |
| 挂钩 | ✅ 5 个槽全部 hook，无 panic |
| hook 透传 | ✅ 挂钩后 `id`/`ls` 正常（shell 命令不受影响） |
| 设备稳定性 | ✅ 加载后存活、uptime 单调（随后主动 reboot 收尾） |
| 预期内告警 | `Failed to cache kernel su domain SID: -22` / `setup ksu cred failed` / `transive domain failed` / `avc_spoof: SID resolution failed: -22`（sepolicy 里还没有 ksu 域，策略注入本就延后）、`load_allow_list -2`（无白名单文件）、`reboot kprobe failed: -38`（4.14 无 kprobes）、`late load mode, skipping kprobe hooks`（预期） |

证据：`gl-sukisu-r1-kmsg.txt`（内核关键行摘录，已在历史 commit；当前工作区已移除，
用 `git show HEAD:gl-sukisu-r1-kmsg.txt`）；PoC 完整日志在设备侧
`/data/local/tmp/gl-load.log`（原始日志按仓库惯例不入 git）。
与 v0.9.5 的对照：v0.9.5 只在 mask 0x1 下挂 execve，本产物直接 5 槽全挂仍稳定。


## 6.1 管理器识别与 root 接管（2026-12-05，boot #10–#14）

目标：让设备上已安装的 `com.sukisu.nova`（v3.0.0 / 35000-6）识别我们的 LKM 并接管。
管理器侧走 anon inode `[ksu_driver]` + ioctl（`ksu_supercall_handle_ioctl`）；4.14 无
kprobes，reboot magic 通道用 sys_call_table 的 nr 142 复刻。

| 环节 | 结果 |
|---|---|
| 模块加载 | ✅ `load done=1 stage=4 ret=0 err=0`，`/proc/modules` 见 `kernelsu` |
| 挂钩 | ✅ 6 槽：221 execve / 281 execveat / 48 faccessat / 79 newfstatat / 147 setresuid / 142 reboot |
| 管理器识别 | ✅ 内核日志 `Crowning manager: uid=10263`、`Found manager base.apk … is_manager: 1`；UI 显示 `Built-in`、`工作中`、`4.14.186+`、`v3.0.0-5ceb2b83@HEAD`、钩子类型 `Syscall Table Hook (tamper)` |
| 管理器命令 | ✅ ksud 能起（`ksud::cli: command: …`），不再报 `blocked by seccomp` |
| 「获取 Root 失败」 | ❌ 仍出现，原因见下三条 |

本轮修的两个真问题（都是「之前跳过的环节」）：

1. **seccomp / driver fd**：4.14 没有 seccomp action_cache，`ksu_seccomp_allow_cache()` 是空实现，
   管理器 exec 出来的 `libksud.so` 继承不到父进程的 `O_CLOEXEC` fd，`init_driver_fd()` 只能
   fallback 到 reboot magic，被 App 的 seccomp 直接挡下（`install syscall was blocked by seccomp`）。
   修复：`CONFIG_KSU_TABLE_HOOK` 下，在 execve/execveat 桥接里对 `is_uid_manager(current_uid())`
   的进程 **exec 之前**补装一个非 CLOEXEC 的 driver fd（`kernel/hook/syscall_event_bridge.c`），
   exec 后 ksud 的 `/proc/self/fd` 里就有 `anon_inode:[ksu_driver]`。修复后 seccomp 报错消失。
2. **SELinux 域**：策略里没有 `u:r:ksu`（sepolicy 注入端未移植），`security_secctx_to_secid()`
   必然失败，`escape_with_root_profile()` 虽把 uid 改成 0，域却停在 `untrusted_app`。
   修复：`CONFIG_KSU_TABLE_HOOK` 下 `transive_to_domain()` 失败时退回 `cached_init_sid`
   （`kernel/selinux/selinux.c`）——加载链的 PMAP 已把 init type（type 721）设为 permissive，
   root/su 进程用 init 域即可在 enforcing 下工作。

仍未打通的（OPPO 侧）：

- **ColorOS 安全检测**：`grant_root` 一发生，系统日志出现 `OPLUS_KEVENT_RECORD: KEVENT_ROOT_EVENT uid_num:10263`，
  `com.coloros.exsystemservice` 立刻弹「安全警告 / 系统已阻止本次破坏行为」，打断管理器，
  于是 UI 仍显示「获取 Root 失败」；
- **late load 无初始化脚本**：没走 init.rc 的 `post-fs-data`，`/data/adb/ksu` 与 ksud 守护进程都不存在，
  因此 ksud 的 `Install` 步骤报 `/data/adb/ is not a regular directory`（该进程当时没有 root 凭据）。

诊断设施：C.05 上 shell 读 `dmesg`/`/proc/kmsg` 被 SELinux 拒（errno 13），加载器自己的
kmsg dump 也拿不到内容。模块因此自带 `kernel/compat/c05_debug.c`：64 行事件环 +
`/proc/c05ksu`（0444，但 shell 域仍读不了）+ 内核侧用 init 凭据落盘 `/data/local/tmp/c05ksu.txt`
（由 supercall 入口 1s 限流触发）。adb shell 直接 `cat /data/local/tmp/c05ksu.txt` 即可看到
`grant_root`/域切换/`escape`/fd 安装等最近事件与 `type721_permissive=YES/NO`。


## 6.2 OPPO 内核 root 检测（boot #18–#22 定位，已摘除）

C.05 的 ColorOS 在内核里给 sys_call_table 包了一层 `oplus_root_check`：

```
oplus_root_check(nr, ...)            // 保存进入时的 uid/gid → 调原 syscall → 比较
  └─ 发现 uid 变成 0（且 bootloader 锁着）时：
       bl oplus_root_check_succ      → 组 "oplus_root_check_succ,payload:..." + kevent 给用户态
                                        （com.coloros.exsystemservice 弹「安全警告」）
       bl oplus_root_reboot          → printk + do_group_exit(9)
                                        ← 直接把整个进程组 SIGKILL
```

实测证据（纯 root 埋点抓到的内核日志，`sys_call_number@@29` 就是 GRANT_ROOT 用的 ioctl）：

```
oplus_root_check_succ,payload:10263$$old_euid@@10263$$sys_call_number@@29$$
curr_uid@@0$$curr_name@@liblaapkjdiji.s$$enforce@@1
```

这解释了之前两个现象：管理器每次提权都被「系统已阻止」并杀进程组，ksud 永远走不到
`exec sh`，所以 libsu 报 `Created process is not a shell`。

摘除方式（`kernel/compat/c05_oplus.c`，仅 `CONFIG_KSU_TABLE_HOOK`）：

1. `oplus_root_check_succ` 入口改 `mov w0,wzr; ret` —— 不再发 kevent，弹窗消失；
2. **不能**把 `oplus_root_reboot` 本体系改成 ret：它被设计成永不返回，调用点后面没有
   恢复 x30/ret 的代码，返回后会掉进下一个函数、内核态满核乱跑（boot #20 实测：
   拿 root 的进程 utime=0、stime 每秒 +104 tick）。正确做法是 patch 调用点
   `oplus_root_check+0xe0` 的 `bl oplus_root_reboot`，改成直接跳到函数自带 epilogue
   （`b oplus_root_check+0x78`，编码 `0x17ffffe6`）。

摘除后实测：弹窗不再出现，内核态乱跑消失，ksud 能真正 `exec sh`（`exec uid=0 ... fn=sh`
→ `exec ret=0 comm=sh`），管理器里不再有 root 进程被杀。

## 6.3 root / app root：ColorOS 把「root 进程 exec 系统二进制」的 stdio 锁成 /dev/null（boot #23–#32）

### 现象与证据链

1. 管理器 libsu 起 `libksud.so debug su`：exec 时 fd0/1/2 是匿名管道（`mgr exec fd0=…/10600`）。
2. ksud `grant_root ret=0` 后 exec `sh`（`exec uid=0 … path=/system/bin/sh`，5 次 PATH 尝试）。
3. **execve 成功返回的那一瞬间（仍在内核里）**，fd0/1/2 以及当时进程内其它 fd 已全部指向同一个
   `/dev/null`（app 命名空间 ino 23，正是 ksud 启动时 linker 打开过的那个 file），fd3 被关：
   - 前：`save chk 60840/10600,60841/10600,60842/10600 fp=…`（三个不同 struct file，都是管道）
   - 后：`post ret=0 fd0=23/20666 fd3=0/0 s=23/20666,23/20666,23/20666 comm=sh`
4. 用**字节完全相同**的副本（先 `/data/local/tmp/sh2`，后 `/data/adb/sh`）exec → `post ret=0 fd0=<pipe>/10600`，
   stdio 完整保留；`/system/bin/id`、`/system/bin/cat` 等系统命令同理被锁，换成 `/data/adb/<name>` 副本即正常。

结论：**判定依据是「被执行的系统分区文件/路径」，不是文件内容、也不是进程**。
排除项：ksud 的 `reset_std()`（Nova v3.0.0 `debug su` 路径没有）、OPPO rootguard（只做 kevent+杀进程组）、
内核自己开 `/dev/null`（设备 vmlinux 里**没有** `/dev/null` 字符串，exec 路径也无 vendor `fd_install`）。

### 当前绕行实现（已上机验证）

- **内核 init 落盘 helpers**到 root-only 的 `/data/adb/`：`ksud`、`sh`（mksh 副本）、`id`。
  读写前必须 `override_creds(ksu_cred)`——加载时 `current` 还带 shell 域，直接 `filp_open` 会被
  SELinux 拒（`err -13`）。每次都强制重拷，保证 0755（否则 sucompat exec ksud 报 EACCES）。
- **execve 桥改写**（`kernel/hook/syscall_event_bridge.c`）：
  - uid==0 且 basename 为 `sh` → 改写为 `/data/adb/sh`（记录 root shell pid）；
  - **只在该 root shell 及其子孙**里，把 `/system|/vendor|/system_ext|/product|/apex|/odm` 路径
    改写为 `/data/adb/<basename>`（存在才改写）。不能全局改写：此前对所有 uid0 进程改写，
    连带影响 init/系统服务（logcat 出现 `IPackageManager … DeadObjectException`）。
- 效果：libsu 握手通过（`Created process is not a shell` 消失），管理器 UI `Built-in / 工作中`、
  `install result: true`；`Syscall Table Hook (tamper)`。

### app 级 root（sucompat）

- KernelSU 的 app root = 内核 sucompat 拦 `execve("/system/bin/su")` → 改 exec `/data/adb/ksud`；
  前提是该 uid 在 allowlist 里。
- 实测：授权后错误从 `127 inaccessible or not found` 变成 `126 EACCES`（说明拦截已生效）；
  EACCES 是 `/data/adb/ksud` 无可执行位，已改为每次重拷 0755。
- 用户侧确认：**MT 管理器（uid 10250）已拿到 root**。
- 未决：allowlist 跨 boot 落盘 `/data/adb/ksu/.allowlist`（目录需内核 init 创建，见 §7）与
  管理器「超级用户」列表加载。

### 软链是否也会被锁（待结论）

`/data/adb/shl -> /system/bin/sh` 已在模块 init 创建。用 root shell 执行后看 ring 的
`exec uid=0 path=/data/adb/shl` 之后 `post fd0`：
- 是管道 → 规则只看**传入路径字符串**，可全部用软链（零复制、无版本漂移）；
- 是 `/dev/null` → 规则看**解析后的文件/标签**，只能放真实副本。

### 参考：`archive/cannon`（同类 4.14.186 运行时漏洞 + KernelSU LKM）

- 其 ko v3 修了「allowlist save 以 manager uid 跑 → `/data/adb` 0700 必拒 → 授权从不落盘，
  override 到 kernel-root cred 后跨 boot 留存」。我方 `do_persistent_allow_list()` 已带
  `override_creds(ksu_cred)`，真正的差距是 `/data/adb/ksu` 目录不存在 → save 直接失败（已加目录创建与打点）。
- 其 4.14 表钩固定 6 站（execve/execveat/faccessat/newfstatat/reboot/setresuid）与本 port 收敛后一致。
- 其运维纪律可抄：模块已在载时 finit 报 EEXIST 按幂等继续、切 ko 必须重启后首跑、跑链前停管理器。
- MIUI 无 ColorOS 这条 stdio 锁，故「系统二进制/软链」部分对它是空白，只能本 port 自己实测。

## 7. 下一步（2026-12-06 02:3x 快照；第 1–4 项已完成，保留作历史）

> 状态（2026-12-13）：第 1 项"软链结论"已被清理回退（统一真实副本，§12.3）；第 2 项 allowlist 跨 boot
> 已于 12-10 实测（`present size=2360`、`version: 4`）；第 3 项"超级用户列表"已于 12-06 打通；
> 第 4 项后门已删（HANDOFF §41）。只有第 5 项（sepolicy/late-load 完整初始化）仍开放。

**已解决**：libsu 的 shell 握手（`Created process is not a shell`）——root sh 现在 exec 的是
`/data/adb/sh`（副本），ColorOS 的 stdio 锁不再命中（详见 §6.3）。管理器 `Built-in / 工作中`，
app 级 `su`（sucompat → `/data/adb/ksud`）已能让 MT 管理器拿到 root。

剩余项，按优先级：

1. **软链规则结论**（一次加载即可取）：模块 init 已建 `/data/adb/shl -> /system/bin/sh` 与
   `/data/adb/<cmd>` 软链农场；在 root shell 里 exec 后看 ring 的 `post ret=0 fd0=`：
   - `*/010600`（管道）→ 规则只看**传入路径字符串** → 可全部软链、删掉副本；
   - `23/020666`（/dev/null）→ 规则看**解析后的文件** → 只能继续放真实副本（当前做法）。
2. **allowlist 跨 boot 落盘**：`/data/adb/ksu`、`/data/adb/ksu/bin` 已由内核 init 创建，
   `allowlist save: ok off=` 打点已加。验证：授权后 `ls -l /data/adb/ksu/.allowlist` 有内容 →
   重启再加载 → 管理器里授权仍在。
3. **管理器「超级用户」列表加载不出来**：三步取证 =
   ring（root shell 实际 exec 了哪些系统命令、哪些没被改写/不存在）+ logcat（PackageManager / KsuCli）
   + 页面 uiautomator dump。已定位的坑：`/system/bin/cat` 这类命令若 `/data/adb/<cmd>` 不存在
   就退回系统路径 → 又被 ColorOS 锁 stdio → 命令输出丢失。修法：按 ring 里出现的命令补副本/软链。
4. **收尾清理**：内核里 `c05_auto_allow("bin.mt.plus")` 是验证用后门，列表修好后删除
   （授权只走管理器 ioctl）；确认最终版无热路径调试钩子（已移除）。
5. sepolicy 注入 / late-load 完整初始化仍是长期项，不阻塞当前目标。

**2026-12-06 04:5x 本轮（应用列表专项，未上机成功）**：管理器源码已确认「应用列表」与
「超级用户」同源 —— 都走 `SuperUserRepositoryImpl.getAppList()` → libsu `RootService` →
`IKsuInterface.getPackages()`，而 libsu 起 root 服务时让 root shell 直接
`exec /system/bin/app_process64`（RootServiceManager 源码里的命令），被 ColorOS 锁 stdio
后 binder 回传链路起不来，列表就是空的。据此本轮改了三处（详见 `HANDOFF.md §40`）：

- root shell 追踪从「只记最后一个 pid」改为 **8 槽集合 + 上溯 16 层**（管理器 shell 会被
  MT 后开的 shell 顶掉，导致 app_process64 不被改写）；
- 新增 `/data/adb/bin/` helper：toybox 副本 + applet 相对软链（`/data/local/tmp/applets.txt`）
  + `app_process64/app_process/sh/toolbox/cmd/dumpsys/logcat/am/pm/settings` 静态副本，
  `execve` 改写优先 `/data/adb/bin/<name>`，再回退旧 `/data/adb/<name>`；
- 打点：`track sh`、`bin: ok/fail`、`no copy for`、`post ... pid=`、`allowlist file: size=`。

构建 5,364,111 B / sha `3b1271c9…`；补丁 47 文件 / 4104 行（干净树 dry-run 全绿，不含热重载实现）。
04:55 单链 fire 后设备 `kernel_panic` 复位（04:55:17），push 与链日志被 ext4 日志回滚吃掉，
本轮无有效证据，**等用户发话再重试**；一次 boot 一条链的纪律不变。

## 8. 运行纪律 / 风险

- **本产物可以加载**（0 undefined、`__versions` 全设备 CRC、vermagic 匹配）；
- 上机纪律不变：一次 boot 只跑一条链、加载后几十秒内取完证据、小心 ~85s 的
  `hang_detect: init set reboot command`（会复位手机）；
- 每轮只放开一个 hook 槽（mask 递增），便于定位；
- `archive/ksu-v095/ko`（v0.9.5）保留作为可工作的对照组与 ABI 参考，不要删。

## 9. 其它分支（BakaSU，暂停）

BakaSU 的工作区在 `/tmp/bakasu-c05`（临时，未固化），遇到同样的问题：
manual hook 会触发上游的 "integrate BakaSU in your kernel" 检查、LSM 的
`list_head.pprev` 不兼容、`selinux_state` 等一堆未导出符号。
若要恢复：优先照本文 §4/§5 的方案先做**符号层 + ABI 层**，再接分支自己的 hook 代码——
这部分对 SukiSU / BakaSU 是共用的。

## 10. 参考

- [docs/c05-ksu-load.md](c05-ksu-load.md)：v0.9.5 在 C.05 加载成功实测
- [docs/c05-modvars.md](c05-modvars.md)：内核树/工具链/签名/`Module.symvers`
- [docs/c05-module-gate.md](c05-module-gate.md)：为什么必须 init+permissive+BTK
- [docs/c05-probe-module.md](c05-probe-module.md)：slide 反推与数据符号读取
- [tools/extract-c05-symvers.py](../tools/extract-c05-symvers.py)：设备 CRC 提取

## 11. 2026-12-06 下午：模块安装 / 超级用户列表 / 永久授权打通；软重启评估

### 11.1 模块安装（已修）

管理器刷模块 = root shell 里跑 `ksud module install <zip>`。本环境卡在 installer 的 `grep_prop`：
其实现是 `cat | dos2unix | sed -n | head -n1 | xargs`，其中 **`xargs` 在 ksud 的安装脚本环境里输出为空**
（glprobe/glprobe2 诊断模块实测：cat/dos2unix/sed/head 均正常，只有 xargs 空）。
后果：`MODID` 为空 → `MODPATH=/data/adb/modules_update/` → 脚本 `rm -rf $MODPATH` 清掉 staging，
ksud 收尾 `copy(modules_update/<id>/module.prop, …)` 报 `ENOENT`；副作用是 `modules/update`、
`modules/module.prop` 被写到 modules 根。

修法：`/data/local/tmp/xargs`（shell 脚本，内建实现去空行/拼接）→ `/data/adb/bin/xargs`，
execve 桥在 root-shell 子树把 `/system/bin/xargs` 改写过去；另加 `/data/local/tmp/busybox` →
`/data/adb/ksu/bin/busybox` 兜底。
验证：gltest 与真实模块（metamodule `hybrid_mount`）安装成功，日志 `Metamodule mount script executed successfully`。

### 11.2 超级用户列表 / 永久授权（已修）

- `RootServerMain` 由 `app_process64`（改写副本）启动，但 `checkService("package")` 报
  `FAILED BINDER TRANSACTION`：binder handle 传递检查的**源**是 servicemanager，链只 permissive 了 init。
- 设备 `CONFIG_SECURITY_SELINUX_DEVELOP=n`（无 setenforce），改为模块 init 重建 policy `permissive_map`；
  4.14 ebitmap 只有 node 链表（每节点 384 类型），覆盖 **0–16383 全类型**（43 节点）后列表加载成功。
- 实测收窄数据：init=721、shell/priv_app≈779/784、**servicemanager=1172**、untrusted_app≈1177、
  system_server≈1190；仅 {init,servicemanager,system_server} 时 `RootServerMain` 起来但管理器
  `FAILED BINDER TRANSACTION (parcel 152)` —— **app→init 的 binder call 也需 permissive**；
  扫描 app 类型那版导致管理器获取 root 失败，已回退全量。
- 永久授权崩溃：pstore `ksu_mark_running_process_locked → _raw_read_lock`，地址 32 位截断；
  根因 `tp_marker.c` 调 `ksu_c05_tasklist_lock()` 没 include `c05_static_data.h`（隐式 int）。已修。

> **SUPERSEDED（2026-12-13 注）**：本节"回退全量 permissive"的结论已被 §11.6 取代——
> 现在默认是 **4 域 `init,servicemanager,system_server,untrusted_app`**，全量 `all` 只能在运行时
> 用 `/data/local/tmp/c05-perm` 切回去。收窄到 4 域以下仍属未验证（[verification.md](verification.md) U-06）。

### 11.3 软重启评估（emu 流程完整，但无感）

管理器软重启 = `ksud soft-reboot`：resetprop 把 `sys.boot_completed` 置 0 → 跑 `emulated-soft-reboot` 脚本
→ `stop` → post-fs-data → `start` → 等属性恢复 1。2026-12-06 14:31 实测日志：

```
ksud::soft_reboot: emulating soft_reboot!
ksud::soft_reboot: reset boot complete prop to 0
ksud::soft_reboot: stop
ksud::soft_reboot: waitsys failed while waiting for services to stop: timed out waiting for signal 2
ksud::soft_reboot: post-fs-data
ksud::soft_reboot: start
ksud::soft_reboot: services
ksud::soft_reboot: waiting for boot complete
ksud::init_event: on_boot_completed triggered!
```

- 流程**能走完**，`sys.boot_completed` 最终恢复为 1；
- 但本机 `/system/bin/start`、`/system/bin/stop` 是指向 toolbox 的符号链接，`waitsys` 收不到
  init 的“服务已停”信号（等 5s 超时），`stop` 因此没有让系统真正停一下 → 用户**无感**；
- 试过补 `/data/adb/bin/start` 包装（toolbox start 后 `setprop/resetprop sys.boot_completed 1`）并放宽
  uid0 的 start/stop 改写，但 ring 里没有命中记录（daemonize 后路径/追踪待查），**暂按“不可用”处理**；
- 结论：软重启不修也能用（真重启即可），若后续要修，优先查 `stop` 是否真正停服务与 waitsys 信号源。

### 11.4 加载纪律 / 已知事故

- **严格 uptime 468–470 开火**：一次 642s 晚加载**伴随** `hold` 在 `oplus_root_check+0xc` 空指针 Oops（相关，非因果；baseline B-08b）；
- 硬重启后 `init.svc.adbd` 常为 stopped（无线调试不自动开），需手动打开；端口每次变，用
  `scripts/adbfind.py` 重找（后台挂 `ADB_WAIT=600` 可等用户开启）。

### 11.5 当前产物（2026-12-13 校正：按 sha 绑定，不再写"当前"数字）

- 口径：产物一律看 `build/c05/modules/sukisu/kernelsu.ko.sha256` 与
  `stat -c '%s %y'`；补丁看 `grep -c '^+++ b/'` + `wc -l`。谱系表见
  [verification.md](verification.md) §3。
- **`build/` 里现在这份不是 HEAD 补丁的构建**：它是 12-13 用 `3758aa8`（12-06 快照补丁）重编的
  **5,335,103 B / `aba1e192…`**，12-13 18:08、18:19 两次 `install result: false, ~40055ms`
  （见 [c05-hist-build-report.md](c05-hist-build-report.md)）。
- 已记录过的其它产物（文件均已不在仓库，仅作时间线）：5,312,975 / `d9849d33…`（12-04/05）、
  5,351,031 / `f00f5ebf…`（含热重载 exit，加载 panic）、5,357,383 / `59b0e1fc…`（12-12 A/B）、
  5,359,127 / `fdfe9561…`（12-06 14:3x）、5,367,359 / `f830f150…`（2026-12-13 由 HEAD 补丁重编）、
  **5,334,047 / `62796cc5…`（12-06 08:18 补丁重编，2026-12-13 2/2 boots UI 通过，当前可用版本）**。
- **12-12 的 12/12 验收（§11.8）对应哪份 KO 没有记录**，因此不能把"12/12 通过"贴到上面任何
  一个 sha 上（[verification.md](verification.md) U-01）。
- 复跑：按 [verification.md](verification.md) §5.1 加载 + §5.2 验收，并记录 §6 的最小字段。

### 11.6 运行时可切换 permissive（2026-12-12）

**动机**：本机 `CONFIG_SECURITY_SELINUX_DEVELOP=n`（没 setenforce），只能重建
`policydb->permissive_map`。以前是全量（0–16383，43 节点）写死，收窄一次就要重编 + 重启，
而「一次开机只能跑一条链」，等于每试一个集合烧一次开机。现在改为运行时切换。

**实现**（`kernel/compat/c05_debug.c`）：

- `c05_perm` 参数（load 时传）= `all` / `off` / 逗号分隔类型名；默认 `all`，与历史行为一致；
- 类型名 → permissive 位：走 policydb `p_types` 哈希表（`symtab[3]` @ `policydb+0x38`），
  不写死编号；
- 运行时通道 `/data/local/tmp/c05-perm`：内核线程 1 Hz 读、与上次内容比较后重建。
  **线程无条件启动**（试过“只在控制文件存在时才起线程”的门限，结果加载瞬间文件还没建好 →
  线程没起 → 后续切换全部静默失效，连阶梯数据都被污染过一次，已改回无条件启动）；
- 列表模式自动补 `init`（`perm: +init=N (keepalive)`）：控制通道与 su 本身都在 init 域，
  少了它连“切回来”都做不到；
- 旧 ebitmap 节点故意不释放（开机节点来自 `ebitmap_node_cachep`，新节点来自 kmalloc，释放会错配），
  每次切换泄漏约 2.7 KB。

**实测类型编号**（按名查表，与历史推测值对照）：

| 类型名 | permissive 位 | 备注 |
|---|---|---|
| `init` | **721** | 与历史一致 |
| `servicemanager` | **1172** | 与历史一致 |
| `system_server` | **1190** | 与历史一致 |
| `untrusted_app` | **1208** | 历史推测 1177，**实为 1208** |

`ksu` 这个类型**不存在**于设备策略（`perm: unknown type 'ksu'`，查找失败时整条指令不生效，
保持原集合——安全兜底）。

**切换/回退实测**（同一开机内）：

- 写 `init` → `perm: init=721`、`perm: list -> bits=1 nodes=1 highbit=768`；随后 adb shell 立刻
  读不到 `/proc/c05ksu`（`Permission denied`，shell 域恢复 enforcing），管理器也调不动内核
  （落盘环不再刷新）——**证明收窄真的生效**，不是只改了个数字；
- 写回 `all` → `perm: all -> bits=16384 nodes=43 highbit=16384`，proc 恢复可读、pmap 43 节点全置位；
- 写 `init,servicemanager,system_server,untrusted_app` → 4 位 / 2 节点，管理器能识别内核
  （`工作中 / Built-in / Syscall Table Hook`），但报「获取 Root 失败」。

**收窄实测（2026-12-12 14:08，好 boot，设备端脚本跑完）**：

| permissive 集合 | shell 读 /proc/c05ksu | 环增长 | 管理器 root |
|---|---|---|---|
| all（43 节点） | 可读 | 362→453 | （未记录到） |
| 8 域（+按 shell/adbd/priv_app/system_app） | 可读 | 564→600 | true 163ms |
| 4 域 init,servicemanager,system_server,untrusted_app | **拒绝** | 600→705 | true 151ms |
| 3 域 init,servicemanager,untrusted_app | 拒绝 | 705→809 | true 146ms |
| 2 域 init,untrusted_app | 拒绝 | 809→912 | true 163ms |
| 1 域 init | 拒绝 | 912→1014 | true 148ms |

结论：收窄确实生效（shell 域从可读变拒绝）；即使只留 init，管理器 root
通道仍通、应用仍能调内核。**默认改为 4 域**（保留 binder 链路），
更窄时用 c05_perm / 控制文件。

**同一 boot 内的退化**：该 boot 前 7 次判定全 true，之后变 Shell check timeout。
环里 track sh 计数 30，而原来 pid 槽上限 C05_RS_MAX 只有 32 ——槽即将满时新
root shell 可能挤不进跟踪表，它的 id 不被改写 → ColorOS 把 stdio 换 /dev/null → 超时。
已把槽上限放大到 256（待下一轮开机验证）。

> **SUPERSEDED（2026-12-13）**：这里的"槽满 → shell 超时"退化已由 §11.8 的任务标记方案修复；
> 32→256 只是当时的临时缓解。

**A/B 归因（2026-12-12 二次更正）**：起初以为「旧版通过、新版失败」是代码回归，
更细的对照否掉了它：

| KO | 体积 | 第 1 次开机 | 第 2 次开机 |
|---|---|---|---|
| 已验证提交源码（`f51d5a21`） | 5,334,751 | ✅ `install result: true, 112ms` | ❌ `false, 40049ms` |
| 我的版本（仅多 §11.6 代码，`59b0e1fc`） | 5,357,383 | ❌ `false, 40057ms` | — |
| vmin（我的代码去掉参数注册/线程） | 5,348,055 | ✅ `true, 121ms` | — |
| 旧版源码 + 25KB 全零常量 | 5,360,975 | ❌ `false, 40062ms` | — |

⇒ **同一个 KO 在不同 boot 上结果不同**，所以「体积」「谁的代码」都不是原因；
体积相关性只是错觉（旧版加 25KB 填充也失败，而旧版本身换个 boot 同样失败）。

> **口径警告（2026-12-13）**：本表只证明"同一 KO 换 boot 结果不同"。凡涉及 **permissive 集合**的
> 对照（`all` vs 4 域），在 `4aba1f6` 之前会因控制文件写 `all` 静默失效而作废；修正后**尚未复测**
> （[verification.md](verification.md) U-03）。

**当前已知**：

- 失败是**每次开机**的属性：同一 boot 内连测 3 次都是 `false, ~40050ms`；
- 失败轮里内核侧 root 通道是好的：`grant_root uid=10263 ret=0`、`escape: uid=0`、
  `track sh pid=N` + `rewrite root sh -> /data/adb/sh`、
  `rewrite copy /system/bin/id -> /data/adb/bin/id` 出现 28 次（每次 root shell 一次）
  —— **不是 root shell pid 跟踪丢失**；
- 结论停在现象层：管理器 libsu 侧 `Shell check timeout` / `Unable to create a shell!`，
  内核侧看不出差异；下一步需在「好 boot / 坏 boot」之间对环与 logcat 做逐行 diff。

### 11.7 Zygisk 为何总是「需要重启」或失败（2026-12-12 查证）

ksud 开 zygisk 走 `builtin_zygisk::switch_to(BUILTIN_TARGET)`，源码注释写明
“turning it on also hands the running system over”——即开启时会额外跑一次
`/data/adb/modules/zygisksu/post-fs-data.sh` 把正在运行的系统交接过去。
历史日志（2026-12-06 14:31）就有这一步：

```
ksud::builtin_zygisk: Starting /data/adb/modules/zygisksu/post-fs-data.sh to hand Zygisk over
ksud::module: exec /data/adb/modules/zygisksu/post-fs-data.sh
```

late-load LKM 从来不会有 `post-fs-data`，所以：

- 没做过交接 → UI 显示 `NyaZygisk v2.5（需要重启）`；
- 交接跑过一次 → UI 显示 `NyaZygisk v2.5`（正常）。

两张历史截图对应这两种状态（一个是 v3.0.0-5ceb2b83@HEAD + 需要重启，
另一个是 v3.0.0-1439545f@HEAD + 正常），所以**不是 commit 版本被改坏**，
而是“加载后有没有触发一次 zygisk 开关”。

待验证：加载后在管理器里把 zygisk 开一次（或 `ksud zygisk on`），
看 UI 是否从“需要重启”变成正常。

> 用户观察（2026-12-13）：**每次提权后基本都显示「需要重启」**，只有一次似乎正常；
> 后来自己装了某个 zygisk 实现模块（名字已记不清），至今一直显示需要重启，**相关性未明**。
> 因此本节机理只记为推断（baseline B-11b，C4/低）。

### 11.8 root 子树标记（替代环形 pid 登记，2026-12-12）

旧判据有两个死穴（已读码确认）：

1. 登记表是**纯环形数组**（`c05_root_sh_pids[next % C05_RS_MAX]`），满了直接覆盖最旧、
   **不判活、不复用空槽**。开机后 ksud 的 feature/模块脚本、MT 的 su、
   管理器轮询都会产生 uid 0 的 `sh` exec，长命 root shell 很快被挤出表，
   它的子树不再被改写 → ColorOS 把 stdio 换成 `/dev/null` → libsu
   `Shell check timeout` → UI「获取 Root 失败」。实测：同一 boot 内前 7 次 true，
   环里 `track sh` 到 30 次后开始失败（上限 32）。
2. 登记只在“看到 uid 0 且 basename==sh 的 execve”时发生。zygisk 的
   `post-fs-data.sh` 是**脚本被直接 exec**，解释器由内核 bprm 拉起，钩子看不到
   这次 `sh` exec → 该 shell 从不登记 → 交接必然因 stdio 被锁而失败。

**现实现**（`kernel/hook/syscall_event_bridge.c`）：

- 标记表 `c05_rootsub_tasks[64]`，摆 `struct task_struct *` 并用
  `get_task_struct/put_task_struct` 持引用；登记时先复用空槽与
  `pid_alive()==false` 的死槽，全满才环状覆盖；比对用**指针相等**（免疫 pid 复用
  导致的误改写）。
- 在三个“刚授予 root”的入口标记 `current`：
  `feature/sucompat.c` 的 `escape_with_root_profile()` 成功后、
  `supercall/dispatch.c` 的 `do_grant_root()` 成功后、
  `policy/app_profile.c` 的 `escape_to_root_for_init()`（显式排除 pid 1）。
- exec 判定改为“沿 `real_parent` 上溯 ≤16 层命中标记表”，旧的环形登记保留作兜底。
- 开关 `c05_rootsub=1|0`（默认 1）；置 0 完全回到旧行为，便于现场回退。
- 诊断：`/proc/c05ksu` 增加 `rootsub: marked=N`，环里首次改写打
  `root-subtree rewrite active (marked=N)`。

**验收标准**（用户指定）：一次开机内连续 12 次重启管理器，
**每一次都不出现「获取 Root 失败」**（判据 `install result: true`）。
**验收结果（2026-12-12 15:0x–15:23，一次开机内设备端跑完）**：

  iter1..iter12: install result: true   (147–173ms)   12/12

- 旧版在同样条件下第 8 次就变 `Shell check timeout`；新版 12/12 全过；
- 环里 `track sh` 仍是 30 次（旧失效点）却不再影响；同时出现 30 条
  `rootsub: mark pid=…slot=N`、240 条 `rewrite copy`、`id` 改写 30 次，
  说明命中走的是新判据；
- 默认 4 域同一 boot 验证：开火后环里 `perm: list -> bits=4 nodes=2`。
- 未验：zygisk 交接是否也因此恢复（需在管理器里开一次看 UI）。

> **判据已作废（2026-12-13 21:5x 用户判定）**：`install result: true` 是代理判据，不能代表
> 管理器界面不再显示「获取 Root 失败」；当日实测 logcat true 而界面仍失败。该文案是实现问题，
> 与"反复重启管理器"无关。因此 12/12 只能作过程记录，**不能作为通过结论**；相关 KO 也没记 sha。
> 新判据见 [verification.md](verification.md) §5.2（UI 文本不含失败字样）；`scripts/c05-root-accept.sh`
> 的 12 次判据同时作废，勿再使用。


## 12. 2026-12-06 05:0x 清理后的接口与状态（P1）

### 12.1 已删除的调试遗留

| 遗留 | 处理 |
|---|---|
| `c05_auto_allow("bin.mt.plus")` 后门 | 删除；授权只走管理器 ioctl |
| `ksu_hook_c05_{read,write,close,openat,dup3,dup,fcntl}` | 删除（从未注册进表） |
| `c05_save_stdio/c05_restore_stdio` + 高位 fd 1500 | 删除（恢复依赖死钩子，实际只存不还） |
| `/data/local/tmp/{applets.txt,links.txt,ksud,sh,sysbin/id}` | 删除依赖；applet 列表编译期内置，helper 从系统/管理器路径取 |
| `/data/local/tmp/c05ksu.txt` 必建 | 改为模块参数 `c05_ring_dump=1` 才落盘 |

### 12.2 当前接口

- `/proc/c05ksu`（0444）：状态 + 事件环，关键事件：`track sh`、`rewrite root sh`、`rewrite copy`、
  `no copy for`、`bin: ok/fail`、`allowlist file`；
- `/sys/module/kernelsu/parameters/c05_ring_dump`（0644，默认 0）：置 1 后按 1s 限流落盘；
- `/data/adb/sh`：root shell 本体；`/data/adb/ksud`：sucompat 目标；
- `/data/adb/bin/`：root shell 子树里系统二进制改写的目标（app_process64/app_process/sh/toybox/toolbox/
  `cmd/dumpsys/logcat/am/pm/settings` + toybox applet 相对软链；getprop→toolbox）；
- 表钩固定 6 站，无读/写/close/dup 等热路径钩子。

### 12.3 已知边界

- 若 root shell 里 exec 的系统二进制在 `/data/adb/bin/` 没有副本，`c05_rewrite_to_copy()` 会返回 false 并
  记 `no copy for <path>`，该次 exec 仍走系统路径（可能被 ColorOS 锁 stdio）；补副本即可，
  兜底方案见 HANDOFF §41 与计划（exec 后 stdio 恢复）。
- 软链方案（旧 `/data/adb/*` 农场）已放弃：结论未取，统一真实副本，避免版本漂移判断分歧。
