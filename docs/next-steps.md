> **历史文档（2026-12-06 整理）**：这是探索时间线，保留作参考；当前状态以 [HANDOFF.md](../HANDOFF.md) 和 [docs/c05-sukisu-lkm.md](c05-sukisu-lkm.md) 为准。

> 注：2026-11-30 之后 `fixing.c` 已重命名为 `exploit.c`；本文历史命令里的文件名已同步替换。
> **产物/判据已更新（2026-12-14）**：产物统一在 `build/exploit/`，成功判据见 [verification.md](verification.md) §5.2；
> 本文的"成功配置"是 2026-11-30 的历史记录。
> **prio 三元组以 [HANDOFF](../HANDOFF.md) §4 为准**：`prio 0x8c / static_prio 0x90 / normal_prio 0x94`；
> 本文旧段落里写的 `normal_prio 0x90` 是 mkoffsets 的生成值偏 0x0C，已作废（详见 kernel-c05.md 注）。

# 下一步：拿到可观测的内核写（C.05 内核，链已跑通）

## 当前状态（2026-11-30 晚）

- 链走已验证干净：`[c] firing sched_setattr` → `ret=0`，设备不重启，多轮稳定。
- 假 waiter 在 `W = top-0x2D0`（内核栈），可控窗口：
  - vmsplice 的 iovec 数组落在 `A = top-0x2B0`，覆盖 `W+0x20 .. W+0x98`；
  - 即：`pi_tree.rb_right(W+0x20)`、`pi_tree.rb_left(W+0x28)`、`task(W+0x30)`、
    `lock(W+0x38)`、`prio(W+0x40)`、`deadline(W+0x48)`、`fake_lock` 全部可控；
  - `W+0x00..0x1F`（`tree`、`pi_tree.pc`）**碰不到**，保持 `rt_mutex_init_waiter`
    留下的 0。
- 踩过的坑：链退出路径 `wake_up_process(top_waiter->task)`，`task=0` → 空指针
  `brk #0x800` panic。必须给一个合法 task 指针（现用 `init_task+slide`）。

## 写原语的两条路线

### 路线 A（推荐，最少依赖）：`pi_tree` 的 rb_erase 零点写

`rt_mutex_dequeue_pi(task, waiter)` 会执行
`rb_erase_cached(&waiter->pi_tree_entry, &task->pi_waiters)`。
把 `pi_tree` 摆成「只有一个右孩子」的形状即可：

| 字段 | 位置 | 值 |
|---|---|---|
| `pi_tree.__rb_parent_color` | `W+0x18` | 0（**碰不到，天然是 0** ✓） |
| `pi_tree.rb_right` | `W+0x20` | `T`（目标地址，由 iov[0].base 控制） |
| `pi_tree.rb_left` | `W+0x28` | 0（iov[0].len） |

`rb_erase` 走单子分支：`child = T`、`tmp = 0`、`parent = 0`
⇒ `root->rb_node = T`（写进真实 task 的 pi_waiters，安全）
⇒ **`*(uint64_t *)T = 0`** —— 干净的任意地址「写 0」。

前置条件：链必须走到 `dequeue_pi`，即 `lock->owner` 必须是**一个真实 task**
（`FL+0x18 = owner`）。可用的真实 task 指针：perf 采样 `sys_getuid`，
`IP=base+0x50794+0x4` 时 `x8 = current`（见 `docs/kernel-c05.md`），
让**同一个线程**采自己即可拿到 `task_struct*`。

首选验证目标：`pid_max`（`/proc/sys/kernel/pid_max` 可读回）。
C.05 里由 `alloc_pid` 的 `ldrsw x8,[x26,#3880]` 定位，尚未复算，需按旧法重新找。

### 路线 B（参考 cannon-onekey-root，能力更强）：physmap 别名伪页面

用 PMI oracle 求出「用户 memfd 页」在**线性映射区**的内核虚拟地址（同物理页），
于是内核可以安全解引用这张我们完全可控的页（PAN 只挡用户地址，不挡 physmap VA）。
把整张 4K 页做成 fake_lock / fake_task / fake_waiter，就能复刻参考项目的
`[TARGET] = parent`（值也可控）写原语，进而伪造 `pipe_buffer` 做物理读写、
劫持 `ashmem_misc->fops`、最后改 cred + 加载 ko。

关键常量与算法见 `gl36_pseudo_page.h`（参考项目 `assets/probe/`），
其中 `gl36_virt_to_page()` 的 vmemmap 换算与本机 `VA_BITS=39` 一致。

## 推荐顺序

1. 路线 A：先做「写 0 到 `pid_max`」并读回验证 —— 证明任意写成立；
2. 路线 A：写 0 到 `selinux_state` 的正确标志位（旧内核上是 `+0x86a`，
   C.05 需重新定位 `selinux_state`：本机 kallsyms 不含数据符号，
   用 `selinux_inode_permission` 反汇编里的 `ldrb` 相对地址反推）；
3. 拿到 uid 0 后：直接 `dd` 出 boot 分区 / 或继续路线 B 做 ko 加载。

## 注意

- `CONFIG_SECURITY_SELINUX_DEVELOP` 未开 ⇒ 没有可写的 `enforcing` 变量，
  只能改 `selinux_state` 里被实际读取的标志位。
- ColorOS 在每个 syscall 入口有 `oplus_root_check`：会快照 `cred` 的
  uid/euid/suid 并在 syscall 后比对；`uid==0` 时直接放行。改 cred 时要么
  一次改干净（uid/euid/suid 全 0），要么先关 SELinux 再走别的路。

## 已定位的地址（C.05，需 + slide）

| 目标 | 链接地址 | 依据 |
|---|---|---|
| `pid_max` | `0xffffff8009f6a600` | `alloc_pid` 中 `adrp x26,0xffffff8009f6a000; ldrsw x8,[x26,#1536]`；镜像该处正是 `0x8000`=32768，与设备 `/proc/sys/kernel/pid_max` 一致 |
| `selinux_inode_permission` 的分支字节 | `0xffffff800a3c3332` | `adrp x9,0xffffff800a3c3000; ldrb w9,[x9,#818]; cbz w9,...`；同一函数 `+0xa4` 处 `add x0,x0,#0x330` 把 `&state+0x330` 传给 AVC 调用 |
| `init_task` | `0xffffff8009f5d000` | mkoffsets 反推（comm 串 + prio==120 校验） |
| `init_cred` | `0xffffff8009f6a820` | mkoffsets 反推 |

⚠️ `selinux_state` 这个字节的语义**尚未确认**（旧内核是 `+0x86a`，本内核偏移不同）：
清零后 `cbz` 会落到 `0x468854` 的 AVC 路径而不是直接放行，需要进一步确认
它到底是 `initialized` 还是别的标志；写之前先把 `+0x330` 附近的结构看清楚。

## 实测：路线 A 第一次尝试（2026-11-30 夜）

`gl-pi`（`-DGHOSTLOCK_SAFE_CHAIN -DGHOSTLOCK_PIWRITE`）：
- `lock->owner` 用 perf 采到的真实 `current`（`ffffffd3…`），`pi_tree.rb_right = pid_max+slide`
- 结果：**链走稳定，不 panic**；`sched_setattr` 返回 0（首轮）
- **但 `pid_max` 仍是 32768 ⇒ 零点写没有落下**

说明 `rt_mutex_adjust_prio_chain` 没有走到 `rb_erase_cached(&waiter->pi_tree, &task->pi_waiters)`
（0x8139048 那一处，`x1 = task+0x8b0`，被删节点是 `x27`）。要么走的是 `0x8139038`
的跳过分支（`cmp x8,x27` 相等 → `b.eq 0x9058`），要么在更早的分支就退出。
下一步：对 `0x8139034` 前后做单步式验证（把 `pi_tree.pc` 摆成「不等于自身」并观察
`rb_erase_cached` 是否被调用——可以在 `rb_erase_cached` 处下 perf 采样看 IP 是否被命中）。

## 采样结论（2026-11-30 23:3x，50ns perf）

| 配置 | 链函数命中 | rb_erase/rb_insert 命中 | pid_max |
|---|---|---|---|
| owner = 0（safe chain） | 172–219 | **0** | 32768 |
| owner = 真实 task（主线程/consumer） | 0–1 | **0** | 32768 |

⇒ 链函数确实在被调用（owner=0 时采样命中很多），但**从未走到 `rb_erase_cached` /
`rb_insert_color_cached`**。owner 为真实 task 时链要么更早退出、要么极快。

下一步要做的不是继续盲试，而是**确定链为何不进 `0x8139034`**：
- `0x8138d0c`：`task->prio` vs `waiter->prio` 的相等判断；
- `0x8138d50`：`raw_spin_trylock(lock->wait_lock)`（假锁 wait_lock 在 W+0x70，值 0）；
- `0x8138d88`：`lock->owner` 与 `top_task` 比较，相等则跳 `0x813926c`（我们塞真实
  task 时很可能命中的就是这条）；
- `0x8138f40`：`leftmost->lock == lock` 与 `waiter == leftmost` 判定，之后才到 `0x8139034`。

实操建议：在 `0x8138d0c / 0x8138d88 / 0x8138f50 / 0x8139034` 四个地址各做一次
perf 采样（同一次运行里用区间数组分桶），就能一次性看出链实际走了哪条分支。

## 2026-11-30 深夜：纠正两个关键误判（静态确认）

### 1. `vmsplice` 会写 `W+0x00..W+0x18`，不是"碰不到"

`SyS_vmsplice` 入口 `sp = top-0x140`，`sub sp,#0x1f0` 后：

- `iovstack = sp+0x80 = top-0x2B0 = W+0x20`（8×16B，可控）
- `struct iov_iter = sp+0x58 = top-0x2D8 = W-8`，字段落在
  `W+0x00 = iov_offset = 0`、`W+0x08 = count`、`W+0x10 = iov = W+0x20`、
  `W+0x18 = nr_segs = 8`。

所以链看到的是：`tree.pc=0`（会真正进 `rt_mutex_dequeue`）、
`tree.rb_left=W+0x20`（非空左孩子）、`pi_tree.pc=8`。
文档里"W+0x00..0x1F 天然为 0"是错的；`rt_mutex_init_waiter` 写的是
`RB_CLEAR_NODE` 自指针（`W+0x00=W`，`W+0x18=W+0x18`），见
`rt_mutex_init_waiter`（0x81392e4）：
`add x8,x0,#0x18; str x0,[x0]; str x8,[x0,#24]; str xzr,[x0,#48]`。

### 2. "链从未进 rb_erase" 的采样结论不可靠

`rt_mutex_adjust_prio_chain` 从 `[1] raw_spin_lock_irq(task->pi_lock)` 到
`[13] raw_spin_unlock_irq(lock->wait_lock)` 全程关中断，perf 的 hrtimer
采样根本落不进去。`rb_erase_cached` 命中数为 0 不能证明没执行；owner=0 时
那 172–219 个"链命中"只可能来自 trylock 失败后的 `retry`（短暂开中断）。
且 `rt_mutex_adjust_pi()` 的返回值被丢弃，`sched_setattr ret=0` 也不能证明链走。

### 3. 路线 A 的正确写法：父节点非空 + 红 + child=NULL

`rt_mutex_dequeue_pi` 的 `RB_EMPTY_NODE` 检查是 `pc == &pi_tree`；
只要 `W+0x18 != W+0x18` 就会进 `rb_erase_cached`。
若 `pi_tree.__rb_parent_color = P|1`（红色，父节点非空）、
`rb_right = 0`、`rb_left = 0`，则 `rb_erase` 走：

```
parent = P; child = NULL; tmp = NULL;
__rb_change_child(node, NULL, P, root)   // 读 P->rb_left，写 NULL 到 P->rb_right
rebalance = NULL                          // 红色 → 不做颜色修复
```

⇒ **`*(u64*)(P+8) = 0`**，且完全不碰 `root->rb_node`、不解引用 target。
令 `P = target-8`，就是干净的任意地址写 0；之后再 `enqueue_pi(task, W)`
时 root 仍是空树，不会出现旧路线"root=T → 误把 target 当节点遍历"的崩溃。

### 4. 能在 `W+0x18` 写任意 64 位值的喷法：`sendmsg`

`__sys_sendmsg`/`___sys_sendmsg`（0x8ec2480/0x8ec2574）栈布局：

- `___sys_sendmsg sp = top-0x370`
- `struct sockaddr_storage address = x29-0x88 = top-0x2B8 = W+0x18`
- `iovstack = sp+0x38 = top-0x338 .. top-0x2B8`（8×16B，正好止于 W+0x18）

`copy_msghdr_from_user` 把用户 `msg_name`（≤128B，超出按 128 截断）拷进
上面的 `address`，即 `W+0x18..W+0x97`；同时 `iov[6].len → W+0x00`、
`iov[7].base/len → W+0x08/0x10`。两段不重叠，可一次性铺完整 fake waiter +
fake lock，且没有 `iov_iter` 覆盖问题。

### 5. 实测：sendmsg 版把内核打崩了（待复现/定位）

（历史产物 gl-smsg-a64.so，已不在 build 中；`-DGHOSTLOCK_SMSG -DGHOSTLOCK_T_PERF`，
target=`sysctl_perf_event_paranoid` 0xa1c755c，owner/task=init_task）：
首次运行后目标机失联，应为 kernel panic 重启（bootreason 待确认）。
说明链这次确实走得更远（旧版从不崩），但崩点尚未定位，可能是：

- `perf_event_paranoid` 地址判断错，写到了邻近数据；
- `P+8` 写成功但 owner=init_task 的 `rt_mutex_setprio(init_task, init_task)`
  或 `init_task->pi_waiters` 被塞入 fake waiter 导致后续问题；
- `sendmsg` 布局假设有偏差（例如 `address` 不在 W+0x18）。

下一步：拿到重启后的 pstore/last_kmsg 或换更无害的 target（先不碰 init_task，
用真实 task 指针）逐项排查。

### 6. 另一条硬约束：ColorOS `oplus_root_check`

每个 syscall 入口快照 `cred->uid/euid/fsuid`，返回后比对；不一致就
`oplus_root_check_succ`（0x80a1240）→ `do_group_exit(9)`（杀整个进程组，
5 秒后执行）。白名单是 set*id 一类 syscall（0x8f–0x93、0x95、0xcb/0xcc、
0xd0/0xd2/0xd5/0xd6）。改 cred 时若不在同一个 syscall 里把
uid/euid/fsuid 全部清零，进程会被杀。后续要么在一次链走里做多次
`dequeue_pi`（多级 PI 链），要么找白名单 syscall 内的触发路径。

## 2026-12-01 凌晨：任意写 0 已在真机跑通（附 recipe）

### 成功配置（`gl-tree1`）

- 载体：`sendmsg` 栈喷（`msg_name` 128B → `W+0x18`，iov[6].len/iov[7] → `W+0x00/0x08/0x10`）
- 在 **`rt_mutex_dequeue`（[7]）** 的 `rb_erase_cached(&W->tree, &fake_lock->waiters)`
  做写：`tree.pc = target-8`（必须 **RB_RED=0**，即 bit0=0）、children 全 0
  ⇒ `parent->rb_right = NULL`，写 0 到 `target`；`fake_lock.owner = 0`，链在 [9] 安全返回
- waiter 的 `FUTEX_WAIT_REQUEUE_PI` 超时改 **1s**（`-DTIMEOUT_SEC=1`）
- 实测：`/proc/sys/kernel/perf_event_paranoid` 从 **-1 → 0**（首轮命中）

```sh
DEFS='-DGHOSTLOCK_SMSG -DGHOSTLOCK_T_PERF -DGHOSTLOCK_TARGET=0x1 -DTIMEOUT_SEC=1' \
  OUTNAME=gl-tree1 bash build.sh exploit.c a64
```

`sysctl_perf_event_paranoid` 的真实地址是 **`0xffffff8009f4f17c`**
（从 `kern_table` 的 `.rela.dyn` 项读出；`0xa1c755c` 是另一个 perf 全局，已排除）。

### 颜色位（血的教训）

MiCode 的 `rbtree_augmented.h`：**`RB_RED=0`，`RB_BLACK=1`，`__rb_is_black(pc)=pc&1`**。
写 `P|1` 会进入 `____rb_erase_color(P)`，把 target 附近当节点遍历 → panic。
父非空零写必须 `pc = P` 且 `P` 的 bit0=0。

### cred 方向：uid 清零 + 绕过 oplus_root_check

- `SyS_sched_setattr` 把入口 `x19`（`oplus_root_check` 的 uid/gid 快照）保存到
  `sp+104`，即 **`top-0x148`**（`sub sp,#0x70`；`stp x20,x19,[sp,#96]`）。
- 一次链可做两笔写：[7] 写 `cred+4`（uid/gid=0）、[11] 写 `top-0x148`
  （快照清零）⇒ 返回时 `x19==0`，检查直接放行。
- `[11]` 需要 `fake_lock.owner` 是**真实的、pi_waiters 为空的任务**。
  **不要用 `init_task`**：它的 `pi_waiters` 会被永久污染，后续轮次全乱。
  现在改为用 perf 在 `oplus_root_check+0x8`（`x16=current`）泄漏**主线程 task**，
  每轮都是新的、干净的 owner；开火也改到主线程（快照槽 `main_top-0x148`）。
- 实测：多次尝试里出现“进程被 oplus 杀掉”（说明 [7] 的 uid 写已经落地、
  但快照槽还没写对）；`gl-main3` 正在验证用主线程 task 作 owner 后能否存活并 uid=0。

### 当前设备状态

反复 panic/watchdog 重启，无线调试端口每次重启都变（扫 `30000-65535`
能扫到，但重启瞬间会 connection refused，需要等 20–40s 再扫）。
`/data/local/tmp/*.log` 在重启后仍保留，可事后取回。

## 2026-12-01 00:4x：task/cred 泄漏纠正 + [11] 尚未打通

- `0x50798` 采样得到的是 **task_struct**（`x8=current`），不是 cred；
  cred 要用 **`0x5079c`**（`ldr x8,[x8,#2008]` 之后）采 `x8`。已拆成
  `leak_current()` 与 `leak_cred()`。
- 链 owner 改用**主线程自己的 task**（每轮新进程、`pi_waiters` 干净），
  不再用 `init_task`（它的 `pi_waiters` 会被永久污染，后续轮次全乱）。
- cred 版：`[7]` 写 `cred+4`，`[11]` 写 `SyS_sched_setattr` 的
  `x19` 快照槽 `top-0x148`。实测多次出现 **KILLED**：说明 `[7]`
  的 uid/gid 清零已经落地（否则 oplus 不会杀进程），但 `[11]`
  的快照写没生效 → 返回时 `x19 != 0`，被 `oplus_root_check_succ` 杀掉。
- 安全双写测试 `gl-t11`（[7]→零区，[11]→`perf_event_paranoid`）跑了
  7+ 轮都还是 -1，尚未观察到 `[11]` 写出。两种可能：
  1. 链命中率低（此前 KILLED 轮次约 2/8），7 轮不够；
  2. `[11]` 分支没走到（owner/ top_waiter / dequeue_pi 条件）。
- 下一步：把 `[7]` 指向 `perf_event_paranoid`（可读）来统计真实命中率；
  命中轮次里若 `[11]` 的 target 是另一个可读 sysctl，就能一次分清
  “没命中” vs “[11] 没写”。

## 2026-12-01 01:0x：弹窗来源 + 真实 task owner 的死锁 + 转 cannon 路线

### 弹窗

`oplus_root_check_succ` 检测到 cred 变化后：
`kevent_send_to_user` → 用户态安全组件弹“系统遭到攻击，即将强制重启”。
可逆静音（已实测执行成功）：

```sh
am force-stop com.coloros.oppoguardelf
am force-stop com.coloros.safecenter
am force-stop com.oplus.crashbox
```

注意：这只是不弹窗；内核仍会在 5s 后 `do_group_exit(9)` 杀掉**触发检查的那个进程**。
真正的绕法只有：在返回到 `oplus_root_check` 之前把 `SyS_sched_setattr`
栈上的 `x19` 快照槽（`top-0x148`）清零，即 [7]+[11] 两笔写同一次完成。

### 真实 task 当 owner 的死锁

用“主线程自己的 task”当 owner 时，链在
`[10] raw_spin_lock(owner->pi_lock)` 会卡住（owner == current，
`__sched_setscheduler` 路径上该 pi_lock 并非空闲）。表现：日志停在
`[m] firing (main)`，`perf/pid_max` 都不变，`timeout` 也杀不掉内核态线程，
adb shell 被拖死、设备随后 watchdog。

用 helper 线程（活着、非开火线程、`pi_waiters` 为空）当 owner 是正确方向，
但当前栈喷仍有 **概率性 miss**：miss 时链走的是真实 rt_mutex，
`[5] raw_spin_trylock(real->wait_lock)` 可能永远失败 → 死循环；
每次 miss 都会留下一个杀不掉的线程，设备很快不可用。

### 结论：栈喷 + 真实 task owner 已到瓶颈，转 cannon 的 physmap 伪页面

cannon 的 `t37_dryrun.c` / `gl36_pseudo_page.h` 给的是完整答案：

- **fake_task 放在用户 memfd 页的线性映射别名上**（PMI oracle 求 VA），
  字段全可控：`usage=0x100`、`pi_lock=0`、`pi_waiters={0,0}` 空、
  `pi_top_task=init_task`、`pi_blocked_on=0`、`prio/normal_prio=120`、
  `ti.flags/on_rq/cpu/turbo/inherit=0`。
  ⇒ `[10]` 不会锁任何真实 task 的 pi_lock，`[11]` 的 `pi_waiters` 一定是空树。
- fake_lock / fake waiter 同页：`waiters.root=leftmost=&W0.tree`、`W0.lock=fake_lock`
  （否则 `rt_mutex_top_waiter` 的 `BUG_ON(w->lock != lock)`）。
- 多级链：fake_task 的 `pi_blocked_on` 指向 W2、W2->lock 指向 fake_lock2，
  下一轮 `again` 就能再做一次 `[7]` 擦除 ⇒ **一次 syscall 多笔零写**
  （cred+4 / cred+20 / cred+28 / 快照槽）。
- 颜色：`RB_RED=0`，父节点非空时 `pc=P`（bit0=0）且 children=0，
  `__rb_change_child` 写 0 到 `P+8`，rebalance=NULL。
- 地址/偏移：cannon 是 4.14.186、VA_BITS=39，`PAGE_OFFSET=0xffffffc000000000`、
  `VMEMMAP_START=0xffffffbf00000000` 大概率同构；但 **task_struct 偏移必须换成
  C.05 的**：`usage 0x48`、`pi_lock 0x8a4`、`pi_waiters 0x8b0`、
  `pi_top_task 0x8c0`、`pi_blocked_on 0x8c8`、`prio 0x8c`、`normal_prio 0x90`。
- 前置：把 cannon 的 PMI page oracle（`PERF_TYPE_HARDWARE`/CPU_CYCLES +
  full REGS_INTR，pread 循环里扫线性映射域的寄存器值）移植过来，
  求 marker page 的 physmap VA。C.05 的 perf_event_paranoid 目前是 0/‑1，
  硬件 PMI 是否可用要先测。

### 当前设备状态

连续的死循环线程把设备拖到 watchdog/offline；adb 端口又变了。
下次实验前先重启设备清掉 stuck 线程，再按上面的 cannon 路线做。

## 2026-12-01 01:1x：uid=0 成功（检测安全），但进程退出会 kernel_panic

### 两个决定性修正

1. **载体必须阻塞在内核**：`sendmsg` 返回后用户态自旋，EL0 的 IRQ 从栈顶压栈，
   会踩掉 `W+0x70` 的假锁/等待队列 ⇒ 喷层时灵时不灵。
   喷完立刻 `ppoll(NULL,0,5s)` 阻塞（深帧），IRQ 只往当前 sp 下面压，喷层稳定。
   这一步之后 `[11]` 第一次稳定写出（`perf_event_paranoid -1→0`）。
2. **两笔写顺序对调，结构上抑制检测**：
   - `[7]` tree 擦除 → **先清 `SyS_sched_setattr` 的 x19 快照槽**（`top-0x148`，不依赖 owner）
   - `[11]` pi_tree 擦除 → **再写 `cred+4`**
   若 `[11]` 没走到，cred 不变，oplus 检查看到 `x19==0` 直接放行 ⇒ 不杀进程、不弹窗。
   owner 用 `init_task`（不退出），每次重启只打一发，避免 pi_waiters 被污染。

### 实测（`gl-cred10`，干净重启第一发）

```
[me] main fire ret=0 errno=0 uid=0 euid=2000
[m] setresgid=0 setresuid=0 now uid=0 euid=0 gid=0 egid=0
[m] write dmesg_restrict/kptr_restrict  err=13 (EACCES)
[m] kallsyms  err=13 (EACCES)
[m] setenforce0 err=22
[m] CapEff: 0000000000000000
```

⇒ uid/euid/gid 全 0、进程存活、无 oplus 杀/弹窗；但 **CapEff=0**，
SELinux shell 域仍拒绝 sysctl/kallsyms/setenforce。

### 仍未解决：进程退出后 kernel_panic

`bootreason=kernel_panic`，发生在 exploit 进程退出后 ~几秒。
最可能是 waiter 线程带着悬垂 `pi_blocked_on` 走 do_exit，或 init_task 的
`pi_waiters` 里被塞了指向已释放内核栈的假 waiter。

短期绕过：**fork 一个子进程继续干活（子进程继承 uid=0，且只复制调用线程，
没有悬垂 pi_blocked_on），父进程（waiter/helper/main）永久 park 不退出**。
长期正解仍是 cannon 的 fake_task/fake_lock + 退出前把拓扑复原。

### 下一步

- 用 park + fork 子进程，先拿到稳定的 uid=0 进程（设备不重启）；
- 但要真正 root（caps/SELinux）仍需要**指针 / 任意值写**：转 cannon 的
  physmap 伪页面 fake_task/fake_fops（或同页多级链做多笔零写 + 拓扑清理）。

## 2026-12-01 01:2x：cannon PMI page oracle 在 C.05 跑通

`tools/pmi.c`（独立 LD_PRELOAD 工具）移植了 cannon 的 PMI 页 oracle：
硬件 `CPU_CYCLES` + full `REGS_INTR`，pread 循环 6 万次，直方图 +
`virt_to_page` 三重校验。

实测两次（同一次启动、不同 memfd 页）：

```
run1 samples=5044  candidate=fffffff1c4b8f000  pageptr=584  triple=3/3
run2 samples=6063  candidate=fffffff22624b000  pageptr=54   triple=3/3
```

⇒ **硬件 PMI 可用，页基址可稳定求出**。C.05 常量与 cannon 一致：

- `PAGE_OFFSET   = 0xffffffc000000000`
- `VMEMMAP_START = 0xffffffbf00000000`（`kfree` 里 `movk #0xffbf,lsl#32` 直接确认）
- `page = VMEMMAP_START + ((va - PAGE_OFFSET) >> 12) * 0x40`

### 下一步：伪页面 + fake_task owner

1. 用 oracle 求出 memfd 页 VA `page_base`，按 C.05 偏移填 fake_task：
   `usage(0x48)=0x100`、`prio(0x8c)=120`、`normal_prio(0x90)=120`、
   `pi_lock(0x8a4)=0`、`pi_waiters(0x8b0/0x8b8)=0`、`pi_top_task(0x8c0)=init_task`、
   `pi_blocked_on(0x8c8)=0`。
2. 把链 owner 从 init_task 换成 fake_task ⇒ 不再污染全局 task，
   进程退出也不会遍历假 waiter（解决 kernel_panic）。
3. fake_lock/fake waiter 也放同页，借助多级链做多笔零写/拓扑清理。
4. 之后才是 cannon 的 fake_fops/ashmem 物理读写 → caps/SELinux。

## 2026-11-30 22:xx：fake cred / init cred / full caps 打通（最新）

### oplus 检测的真正机制（已确认）
`oplus_root_check` 的 uid/euid/fsuid 快照在**寄存器**（x19/x20/x29）里，不是
`SyS_sched_setattr` 栈上的 `top-0x148`——之前对快照槽的 [7] 写其实一直无效。
真正被抓到的是：**同进程其它线程在 cred 改变时仍在非豁免 syscall 里**，
syscall 退出时 wrapper 比对 cred 发现变化 → `oplus_root_check_succ`
→ kevent + `msleep(5000)` + `do_group_exit(9)`。
- 豁免 syscall：143-147、149（set*id）、203/204/208/210/213/214。
- 修法：开火前 helper 不能用 `usleep`（退出时被抓），改成用户态忙等；
  waiter 用 **无限 ppoll**（永不返回）；owner 阻塞在 futex。之后一次检测都没有。

### 已验证的能力
1. **稳定 uid=0**：[7] 写快照槽 / [11] 写 `cred+4` 的顺序下，main 拿 uid/euid/gid=0，
   无 oplus 检测、设备不重启（`gl-fc`/`gl-cred10` 系列）。
2. **任意 task 的 real_cred 泄漏（PMI）**：
   `SyS_setpriority` 内联 set_one_prio：`0x80cf308: ldr x8,[x21,#2000]`，
   在 `IP=0x80cf30c+slide` 采样 x8 即目标 pid 的 `real_cred`（需两次一致）。
3. **任务 cred 指针替换**：链 [7]/[11] 可把 helper 的 `real_cred/cred` 指向任意 cred。
4. **fake cred（页面 +0x200）**：caps=0x3fffffffff、uid/euid=0、fsuid=fsgid=2000、
   `security` 指向**泄漏到的 shell blob** 或页面内自建 blob（可运行时改 sid）。
   实测 helper：`euid=0, CapEff=0x3fffffffff, ctx=u:r:shell:s0`，
   且能写 `/data/local/tmp/sc-proof.txt`（内容含 uid/caps/ctx）。
5. **cred->security 泄漏**：`selinux_inode_permission+0xa4` 处 `ldr x8,[x8,#120]`，
   采样 `IP=0x8468818+slide` 的 x8 = `cred->security`（shell blob）。
6. **sid 泄漏**：同函数 `+0xb0` 处 `ldr w23,[x8,#4]`，`IP=0x8468824` 的 x23 = sid。
7. **sid→context 查询**：把 fake cred 的 security 指向页面 blob、改其 sid，
   再读 `/proc/self/attr/current` 即可得到域名字（sid 1 = u:r:init:s0）。
   注意：**不要扫无效 sid**（会 printk 风暴/watchdog，实测两次重启）。

### SELinux 现状（目前的墙）
- helper full caps + shell 域下：`/proc/kallsyms`、`/data/system/packages.xml`、
  `/sys/fs/selinux/enforce` 写 都是 EACCES（SELinux shell 策略），不是 caps 问题。
- selinuxfs 没有被 stub：`enforce` 可 open（写返回 EINVAL）、`load`/`disable`/`policy`
  存在；但 `policy` 读对 shell 域 EACCES。
- 直接清零 `selinux_state`（0xffffff800a3c3330+slide，+0..+7）能让检查走
  “未初始化→allow-all”，但 **exec 全系统 EACCES**（security_transition_sid 失败），
  会黑屏/重启 —— 不要再用。
- 目标进程 cred 接管：vold(571)/zygote64(740) 接管后内核 panic；
  kthreadd(2) 安全（init_cred 副本，full caps，kernel 域，但 kernel 域不能写 shell_file）。
- 下一步候选：给 permissive_map 做伪节点（需 policy 指针 + highbit，两个写槽不够，
  可能要一次 syscall 两链）；或找既有 full caps 且域可用的进程（installd/ueventd 待测，
  注意别碰 vold/zygote）。

## 2026-12-04 22:4x：KSU 分支适配（SukiSU LKM，进行中）

- SukiSU-Ultra @ `1439545f` 已打平到 4.14 能编译链接：补丁 19 文件 / 503 行（`ports/c05/sukisu/`），
  构建 `EXIT=0`、签名通过（4,170,863 B，sha `26bc0712…`）。
- 但 MODPOST 仍报 **38 个 undefined** → 当前 .ko 不能加载（安全失败），组要补 shim：
  A 内部漏网 5 / B 4.14 无接口 12 / C 未导出函数 13 / D 数据符号 4 / E 5.x ABI 4。
- 关键结论：本内核 syscall ABI 是 4.14 直接传参（无 `__arm64_sys_*`，292 个 `SyS_*`），
  表后端必须换成 5-long 包装器；数据符号只能 static+slide。
- 详见 `docs/c05-sukisu-lkm.md`。

## 2026-12-05 21:4x：常驻 root 通道 + 免重启重载（代码就绪，未上机）

- `exploit.c` ld 链加载后 fork init 域守护进程，轮询 `/data/local/tmp/glrd.cmd` → `glrd.out`；
  helper 继续保活 keyring ⇒ 后续 root 操作走 `scripts/c05-rootd.sh`，不用重跑链。
- 重载：KSU 端口 exit 已恢复表项（可 rmmod→insmod）；SukiSU 表后端 exit 仍是空实现，需补。
- boot #29 观察：SukiSU 加载后 >180s 未触发 hang_detect ⇒ 不必每次重启（待验证 rootd）。

- 2026-12-05 22:0x（boot #30）：`glrd` 通道验证可用（uid0 init 域、能 rmmod hello）；
  坑：init 不能新建 `/data/local/tmp` 文件（要 shell 预建）、`/system/bin/*` 执行哑（用 toybox 副本）、
  `cat /dev/kmsg` 无 EOF 会卡死（用 timeout）；rmmod 后 `insmod` 报 EEXIST 待查。

## 2026-12-06 00:4x：glrd 通道验证结论（init permissive 回归）

- ld 链加载 hello（img 校验 60543、load ret=0）成功；通道 fork 成功但 exec 子进程变僵尸。
- 根因：当前链的 init permissive 没生效（helper 建文件 EACCES 13、读 policy -13），属 12-05 之后的回归。
- 下一步：链里加 permissive 自检 + 修 permissive_map 写，或通道改走 /data/adb/gl + /system/bin/sh。

## 2026-12-06 02:1x：热重载代码就绪（暂停，未上机）

- SukiSU：补 restore_all + backend_exit + kernelsu_exit 调用（rmmod 不再悬空），模块重编 5,351,031 B。
- exploit：glrd fork 加 rc/errno 诊断落盘；重编 gl-load（未验证）。
- 纪律更新：**uptime 470–550s 才 fire**；两条线不能同 boot 同时跑。
- 已全停，等另一边确认停止后再恢复设备实验。

## 2026-12-06 03:0x：热重载阶段交接（通道诊断 + 模块 panic 归因）

- 链 + hello 在 uptime 470s 稳定；通道 fork/exec 成功但 daemon 立刻 exit 0（已加 BOOT/stderr 诊断）。
- 5.35MB SukiSU 模块（含我们 exit 恢复改动）链加载阶段 panic；需用 849d35a 补丁重建原版模块 A/B。
- 同 boot 双链必 panic；panic 重启后 adbd 常停，需解锁/重开无线调试。
- 详见 HANDOFF §36。
