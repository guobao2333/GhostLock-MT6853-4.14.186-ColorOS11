# PECM30 目标参数（从本机 boot.img 反汇编得到）

状态：**参考**——Jul-2025 内核的台账；降级到 C.05 后代码地址与栈几何以
[kernel-c05.md](kernel-c05.md) 为准（`task_struct` 布局与本节一致）。

内核：`4.14.186+`，OPPO PECM30，构建 `Mon Jul 21 11:28:57 CST 2025`。
源码：`/tmp/vmlinux.elf`（vmlinux-to-elf 从 `boot.img` 恢复，基址 `0xffffff8008080000`）。

## rt_mutex_waiter（4.14 布局，与 aresin 相同）

| 字段 | 偏移 | 依据 |
|---|---|---|
| tree_entry | 0x00 | `rt_mutex_init_waiter`：`str x0,[x0]` |
| pi_tree_entry | 0x18 | `str x8,[x0,#24]`，x8=x0+0x18 |
| task | 0x30 | `str xzr,[x0,#48]` |
| lock | 0x38 | `task_blocks_on_rt_mutex`：`stp x20,x19,[x22,#48]` |
| prio | 0x40 | `str w9,[x22,#64]` |
| deadline | 0x48 | `str x10,[x22,#72]` |

结构大小 0x50（10 个 word）。

## task_struct（**与 aresin 不同**）

| 字段 | PECM30 | aresin |
|---|---|---|
| prio | 0x8c | 0x84 |
| deadline | 0x3d0 | 0x388 |
| real_cred | 0x7d0 | 0x788 |
| cred | 0x7d8 | 0x790 |
| pi_lock | 0x8a4 | 0x85c |
| pi_waiters | 0x8b0 | 0x868 |
| pi_top_task | 0x8c0 | 0x870 |
| pi_blocked_on | 0x8c8 | 0x880 |

依据：`remove_waiter`（`current+0x8a4`、`[x20,#2248]`）、
`task_blocks_on_rt_mutex`（`task+0x8a4`、`[x20,#140]`、`[x20,#976]`）、
`rt_mutex_adjust_prio_chain`（`[x19,#2224]/[#2232]/[#2248]`）、
`commit_creds`（`[x20,#2000]/[#2008]`）。

## 栈帧与 pselect 几何（关键）

| 函数 | 帧 | 关键局部 |
|---|---|---|
| `SyS_futex` | 0x70 | — |
| `do_futex` | 0x60 + 0x1b0 | waiter = `x29-0xc0` = 调用者 SP **−0x120** |
| `SyS_pselect6` | 0xa0 | — |
| `core_sys_select` | 0x1c0 | `stack_fds = sp+0x50` |

从 syscall 入口同一个 SP 算深度：

```
waiter    = 0x140 + 0x70 + 0x120 = 0x2D0
vmsplice  = 0x140 + 0x1f0 - 0x80 = 0x2B0   (iovstack = sp+0x80)
iter      = 0x140 + 0x1f0 - 0x58 = 0x2D8   (iov_iter = sp+0x58, 0x28 字节)
pselect6  = 0x140 + 0xa0 + 0x1c0 - 0x50 = 0x350
```

### 实测验证（2026-11-13）

逐字排除法：vmsplice 缓冲区全填 120（`adjust_pi` 早退），只把第 k 个 8 字节字
改成 0x5a。k=5..13 全部安全返回，**k=4 触发 panic** ⇒ `waiter->prio` 在缓冲
偏移 0x20 ⇒ `waiter = 缓冲起点 − 0x20 = top−0x2D0`，与帧推算一致。

| 缓冲 | 地址范围 | 覆盖的 waiter 字段 |
|---|---|---|
| vmsplice | top−0x2B0 .. top−0x230 | task(0x2A0)、lock(0x298)、prio(0x290)、deadline(0x288) |
| iov_iter | top−0x2D8 .. top−0x2B0 | tree.pc(0x2D0)=iov_offset 恒 0、tree.right(0x2C8)=count、tree.left(0x2C0)=iov 指针、pi_tree.pc(0x2B8)=nr_segs |
| pselect6 | top−0x350 .. top−0x2D8 | 差 **8 字节**够不到 tree.pc |

pselect6 栈喷上限：`nfds+63 < 0x180` ⇒ **nfds ≤ 320**（每 set 5 word，共 120 字节）；
`nfds≥336` 起走 kvmalloc，不在栈上。
arm64 **没有 select 系统调用**：实测 `syscall(23)` 返回 3（dup）。

⇒ 结论：vmsplice 只能控制 waiter 的后半段；tree/pi_tree 落在 iov_iter 里，
`tree.pc` 恒 0，`rb_erase` 走 `parent=NULL` 分支，**写不到任意地址**。

## 链走状态（2026-11-13）

- 全填 120 → `adjust_pi` 在 prio 比较处早退，`[c] returned`，设备不重启；
- 对 consumer 自己改 nice 安全，对 waiter 改才进链走；
- `GHOSTLOCK_SAFE_CHAIN`（Σiov_len=0 ⇒ count=0、task=0、假节点设黑）：
  链走完整跑通 `[c] returned ret=0 took=3.86s`，设备不重启
  ⇒ lock/prio/leftmost 与 `[7]` 的 BUG 断言全部正确；
- 仍缺：`tree.pc = target|1`（需要覆盖 top−0x2D0 的拷贝点）。

## SELinux 目标

- `CONFIG_SECURITY_SELINUX_DEVELOP` **未开** ⇒ `sel_read_enforce` 直接返回常量 1，
  **没有 `enforcing` 变量**，aresin 的 `SELINUX_ENFORCING` 在这台机器上不存在。
- `selinux_is_enabled()` 读 `0xffffff800ac9ea28`（adrp `0xffffff800ac9e000` + `ldr w,[#0xa28]`）。
  **扫描确认：全内核没有任何一处调用 `selinux_is_enabled`（0 个 caller），
  `avc_has_perm` 也不读这个变量** ⇒ 写 0 到它不会关闭 SELinux。❌
- 唯一可行的「关 SELinux」是改代码：所有 hook 的拒绝路径都调用 `avc_denied`
  （0xffffff80086aa98c），把它改成 `mov w0,#0; ret` 即可全部放行。
  但该入口**不是 8 字节对齐**，而写原语是 8 字节对齐写；且 text 是 RO，
  必须走 physmap 别名 ⇒ 需要物理地址与 KASLR，成本远高于 root 路线。

## KASLR slide（已解决，2026-11-12 本次启动）

perf 采样（`perf_event_paranoid=-1`，shell 可用）+ 符号锚定：

```
slide = 0x0ba4a00000   （2MB 对齐）
base  = 0xffffff8baca80000 = 0xffffff8008080000 + slide
```

映射验证（4095 个样本，同一 boot）：

| 次数 | 原始 IP | 映射 |
|---|---|---|
| 3278 | ffffff8baca847d4 | el0_svc_naked +0x8 |
| 166 | ffffff8bacc7f704 | __task_pid_nr_ns +0x40 |
| 63 | ffffff8baca84c94 | oplus_root_check +0x10 |

三条都是真实路径（syscall 入口 / getpid / OPPO root 钩子），不是巧合。
**slide 每次开机变**，所以必须在运行时现算（`sampler.c` 那套采样即可）。
注意这不是主线 1 GB 的 KASLR —— 这类 MTK 内核 slide 是几十 GB 量级
（aresin 实测也有 ~29 GB），不要再按 1 GB 假设去推。

## 写原语的验证目标

`/proc/sys/vm/overcommit_memory`（全局可读、改 1 无害）：

```
sysctl_overcommit_memory = 0xffffff800ac54788   (link)
```

来源：在 `.rodata` 里找到字符串 `overcommit_memory`，反查 `vm_table` 的
`ctl_table` 条目，`entry+8` 就是 data 指针（另一个候选 `0xffffff8009ce4570`
落在只读区，是误命中）。

运行时地址 = 上面的 link 地址 + `slide`。写 1 之后 `cat /proc/sys/vm/overcommit_memory`
应变成 1 —— 这就是「洞真的能写内核内存」的判据。

## 未解决

- root 路线还需要：`current` 的 task_struct 地址（无读取原语）、`init_cred` 等数据符号
  （`CONFIG_KALLSYMS_ALL` 未开，kallsyms 里没有数据符号，要反汇编定位）。

## rb_erase 复杂分支的写能力（2026-11-13 静态分析）

`count = tree.right = Σ iov_len` 是**完全可控的 64 位值**；`tree.left = iter.iov = A`（iovstack 指针）。
`parent = tree.pc & ~3 = 0`。

设 `count = target`、`A = iovstack`，`rb_erase`（0xffffff8009696014）走：

```
x9=count=target, x11=tmp=A
x10=[target+0x10]; 若 ==0 → 0x60b4
x10=[target+0x08]
str A,[target+0x10]        ← 任意写：把栈指针 A 写到 target+0x10
str (target|color),[A]
root->rb_node = target
若 [target+0x08]==0:
  x10=[target]; str 0,[target]   ← 任意写：把 target 清 0
  按 [target]&1 决定是否进 ____rb_erase_color
```

条件：`*(u64*)(target+0x10)==0`、`*(u64*)(target+0x08)==0`、target 可读可写。
⇒ 得到「写 0」和「写栈指针 A」两种原语（值仍不是任意值）。

后续 enqueue 会把 `root->rb_node = target` 当节点再走：需要精心布置
`target->rb_left/right` 与 A 的字段，让 walk 终止且 `leftmost` 不变，
否则 `[9]` 会因 `leftmost`/颜色检查崩溃。这是下一步要解决的设计问题。

## count=target 写路径（2026-11-13 实测跑通）

布局（`GHOSTLOCK_COUNT_WRITE`）：

```
iov[1].base=0            waiter->task=0（A 的左子，走左时终止）
iov[1].len =fake_lock    waiter->lock
iov[2].base=0x5a         waiter->prio
iov[4].base=200          A 的 prio（让 enqueue 在 A 处走左）
iov[5].base=0            wait_lock
iov[6].base=W            leftmost
iov[6].len =0            owner
iov[7].len =T-fake_lock  配平 Σiov_len=T ⇒ iter.count=T
```

链走（实测返回 0、不重启）：

1. rb_next(W) 读 *(T+0x10)==0 → 返回 T，leftmost=T
2. rb_erase：*(T+0x10)=A、*(A)=T|1、root->rb_node=T、*(T)=0（旧值 bit0=0 → 直接 ret）
3. enqueue：T 的 prio(*(int*)(T+0x40)) > 120 ⇒ 走左到 A；A 的 prio=200 > 120 ⇒ 再走左到
   iov[1].base=0 终止；A 为黑（T|1 的 bit0）⇒ 插入成功
4. [9] leftmost=W、prerequeue=W ⇒ 不唤醒，返回 0

**未完成**：可观测目标。约束是 `*(int*)(T+0x40) > 120`、`*(T+8)==0`、`*(T+0x10)==0`。
sysctl 的 ctl_table 解析出的 data 看起来不对（邻居是 0x1a400000004 这类值，
可能 vendor 的 struct ctl_table 布局或所在段不同），需要重新核对。
候选：T = nr_threads-0x40（walk 安全但写的是邻居）、或 `*(T+8)!=0` 时的二级写
（把 T|1 写到 *(T+8) 指向的地址）。

## SELinux 可直接写死吗？（2026-11-13 静态核实：不能）

`avc_denied`（0xffffff80086aa98c）反汇编只有：

```
tbnz w7,#0 → -EACCES            ; AVC_STRICT
x11=[x29,#16]                   ; avd
w12=[x11,#0x10]                 ; avd->flags
tbnz w12,#0 → avc_update_node   ; PERMISSIVE 位
→ -EACCES
```

**没有全局 enforcing 的读取**。结合 `sel_read_enforce` 返回常量、
`CONFIG_SECURITY_SELINUX_DEVELOP` 未开 ⇒ `enforcing_enabled()` 被编译成常量 1，
内核里**不存在可写的 enforcing 变量**。所以「写 0 到 enforcing」在这台机器上无效；
唯一路线是改 `avc_denied` 代码，而 text 是 RO + 非 8 字节对齐，数据写原语做不到。

⇒ 转向 root：需要「找 cred」，而我们目前只有写、没有读。
可能的读原语：把 waiter->lock 指向 X，链走的 `raw_spin_trylock(&X->wait_lock)`
失败(非0)会无限重试、成功(为0)会继续 → 「挂起 vs 返回」可作 1-bit oracle，
但要保证成功路径不崩，设计难度高。

## panic_on_oops 地址与写目标约束（2026-11-13）

`do_oops_enter_exit`（0xffffff800824fa84）里读到：
- `ldr w8,[x20,#3304]` → **0xffffff800af40ce8**（.bss，panic_on_oops 候选）
- `ldrb w8,[x23,#3288]` → 0xffffff800af40cd8（bool）
- `ldr w8,[x21,#3308]` → 0xffffff800af40cec

但写原语有个硬约束：enqueue 在 T 处要「走左」，需要 `*(int*)(T+0x40) > 120`。
panic_on_oops 的值是 1，不满足 ⇒ 不能直接写它。

⇒ 可行的目标必须是「值 >120 的变量 V」，写点 T = V-0x40。
可观测性要求 T 本身可读，所以理想目标是「可读变量 V1，其 +0x40 恰好是一个 >120 的变量 V2」。
例如 V2 = nr_threads（~4000），T = nr_threads-0x40（写邻居，不可观测）；
或找 sysctl 结构里相邻的两个变量。

下一步：在 .bss/.data 里找「V1 可读 + V1+0x40 值>120」的组合，或接受写邻居，
先用 nr_threads-0x40 验证 erase 的写确实发生（写前后跑一次可以观察 nr_threads 相关行为？）。

## selinux_state 候选（2026-11-13）

`selinux_inode_permission` 里：

```
adrp x9, 0xffffff800b240000
ldrb w9, [x9, #0x86a]      ; 若为 0 → 走 allow 分支
```

⇒ `selinux_state` 很可能在 **0xffffff800b240000**（.bss），`+0x86a` 是
`initialized`（清零后 `security_compute_av` 走 `avd->allowed=0xffffffff` ⇒ 全放行）。
同页还用到偏移：0x860、0x868、0x8a0、0x8b0、0x8c8、0x8d0、0xcd4、0xce0、0xdea。

卡点仍是 enqueue 约束：写目标 T 需要 `*(int*)(T+0x40) > prio(~120)`，
而 T+0x40 = 0xb2418aa 是未知/为 0 的字段。

下一步：把 0x8a0..0x8d0 的字段用途反出来，看是否有「字节清零即可放行」且
+0x40 处恰为大值的写法；或利用两级写（`*(T+8)` 指向 A）绕开该约束。

## selinux_state 页字段实测（0xffffff800b240000）

ADRP 扫描（只看 `adrp 0xb240000` + 紧随的访存）得到：

| 偏移 | 宽度 | 使用者 | 推断 |
|---|---|---|---|
| 0x838/0x840/0x848/0x850/0x858 | q | avc_* | avc 缓存指针 |
| 0x869 | byte | selinux_mmap_file / file_mprotect | checkreqprot 类 |
| **0x86a** | byte | inode_permission / bprm_set_creds / many hooks | **initialized** |
| 0x86b/0x86c/0x86e/0x86f/0x870 | byte | socket/ip/sb hooks | policycap[] 数组 |
| 0x878 | q | avc_disable/selinux_capable | 指针 |
| 0x880/0x888/0x88c/0x890/0x898 | q/w | selinux_init 等 | 指针/计数 |
| 0x8a0 | w | socket_sock_rcv_skb/ip_postroute | 计数 |
| 0x8c0 | q | selnl_notify/selnl_init | 指针 |

`inode_permission` 的 `ldrb [state,#0x86a]; cbz → allow` 就是 `selinux_initialized()`，
清零它 = 所有检查走 allow（等效关闭 SELinux）。

**卡点**：写 T=0xb24086a 需要 `*(int*)(T+0x40)=*(0xb2408aa)>~120`，
而 0x8aa 无任何代码引用、大概率是 0。需要两级写或其它绕过方式。

## C.05 可信 keyring 校验地址（2026-12-04 更正）

上面的 SELinux 候选属于早期反汇编记录，不能覆盖当前 C.05 台账。当前直接反汇编
`verify_pkcs7_signature()` / `restrict_link_by_builtin_trusted()` 得到：

- `builtin_trusted_keys` 链接地址：`0xffffff800a2d76a0`，运行时为该地址加 KASLR slide；
- 旧 archive/rmx1991 的 `0xffffff800a78bdc8`（`_text+0x270bdc8`）不属于本机 C.05，禁止复用；
- C.05 `CONFIG_MODULE_SIG_FORCE=y`、`CONFIG_MODULE_SIG_SHA512=y`，因此只有匹配的 SHA-512
  PKCS#7 模块签名和临时信任源替换，才有资格进行 hello.ko 闸门测试。
