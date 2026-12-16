# HANDOFF — CVE-2026-43499 (GhostLock) / OPPO PECM30

这份文档是交接入口：**先读它，再看 `docs/next-steps.md` 的时间线**。
目标是把“内核任意零写 + 任意 cred 指针替换”推进到可用的 root（关 SELinux / 拿 init 域）。

---

## 0. TL;DR（当前状态，2026-12-13）

**主线 = SukiSU-Ultra LKM**（细节见 [docs/c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md)）：

- 自签模块链已通：`init cred + init permissive + BTK 替换 → init_module`，`load ret=0`；
- 管理器接管、root shell、超级用户列表、永久授权、刷模块均已实测通过（2026-12-05–12-10）；
- **2026-12-13 判据修正**：成功 = **管理器界面不出现「获取 Root 失败」**（UI 文本），logcat
  `install result` 只是代理（实测 logcat true 而界面失败）；"12 次重启管理器"判据作废。
  12-13 当日结论**全部不可采用**（用户判定），12-12 的 12/12 仅作过程记录。见
  [docs/baseline.md](docs/baseline.md) B-14/B-15；root 管理器一直用 **SukiSU**。
- 未决：zygisk 交接、软重启 `stop`、热重载（已归档）。**root 回归定位**：先按
  [docs/root-known-good.md](docs/root-known-good.md) §4 验 `c05-perm=all` / `c05_rootsub=0`。

**利用原语（2026-11/12，仍有效）**：任意零写 / 指针写、任意 task 的 `cred` 指针替换、PMI 泄漏、
full caps + 指定域。判据、命令与失败归因统一在 [docs/verification.md](docs/verification.md)。

- **稳定 uid=0**：`cred+4` 清零后 uid/euid/gid=0，**无 oplus 检测、设备不重启**。
- **任意 task 的 cred 指针替换**：PMI 泄漏 `real_cred`，链写槽把 helper 的
  `task->real_cred/cred` 换成任意 cred。
- **full caps + 指定 SELinux 域**：fake cred（页面内）→ `CapEff=0x3fffffffff`，
  `ctx=u:r:shell:s0`，euid 0，可写 `/data/local/tmp/sc-proof.txt`。
- **PMI 泄漏**：内核栈顶 / current task / cred / `cred->security`（shell blob）/ 任意
  task 的 `real_cred` / sid→context 查询（只对有效 sid）。
- **capget 验证 caps**：特殊域下 `/proc/.../status` 不可读或读不全，必须用 `capget()`。

> 基准数据的分类/置信度/复测计划见 [docs/baseline.md](docs/baseline.md)；
> 本文件是时间线：各节写的补丁文件数、模块体积、boot 号都是**当时的快照**，不代表当前值；
> 要引用"当前产物/补丁"，用 verification §3 的三条复算命令现场生成。

> 2026-12-01 时的卡点（历史）：SELinux 策略 —— full caps 在 shell 域仍被拒（`/proc/kallsyms`、
> `/data/system/*`、selinuxfs `enforce` 写）。该卡点已由 §14（permissive 位写成功）与
> §21–§28（模块加载 + root）解决，保留作背景。

---

## 1. 目标设备

| 项 | 值 |
|---|---|
| 型号 | OPPO PECM30（ColorOS / Android 11） |
| 内核 | `4.14.186+ #1 SMP PREEMPT Thu Dec 30 12:45:11 CST 2021`（C.05） |
| 启动 | bootloader 锁定（`ro.boot.verifiedbootstate=green`, `flash.locked=1`） |
| 连接 | 无线调试 `192.168.1.3`，**端口每次重启都变**（见 §6） |
| 内核镜像 | 仓库根 `boot.img`（32 MiB），反汇编用 `/tmp/vmlinux-c05.elf`（可从 boot.img 重新提取） |

`docs/kernel-c05.md` 是 C.05 的符号/偏移台账；`targets/` 是 mkoffsets 生成的
profile（注意：`task_normal_prio` 在 json 里是 144，**实际是 0x94=148**，已实测）。

---

## 2. 漏洞与触发

`kernel/locking/rtmutex.c` 的 `remove_waiter()` 用 `current->pi_blocked_on = NULL`
而不是 `waiter->task->pi_blocked_on`。`FUTEX_CMP_REQUEUE_PI` 让
`rt_mutex_start_proxy_lock()` 失败回滚时，真正的 waiter 所属 task 留下悬垂
`pi_blocked_on`；之后对该 task 调 `sched_setattr()` 会走 `rt_mutex_adjust_pi()`
→ `rt_mutex_adjust_prio_chain()`，链按我们喷在**悬垂 waiter 原栈位置**上的假数据走。

- 参考源码：`rtmutex.c`、`futex.c`（用户提供的 4.14 OPPO 源；`rtmutex.new.c` 已删）。
- 内核 rbtree 颜色：`RB_RED=0`、`RB_BLACK=1`，`__rb_is_black(pc)=pc&1`。
- 链的两个擦除点：`[7] rt_mutex_dequeue(lock,waiter)`（lock 的 waiters 树）与
  `[11] rt_mutex_dequeue_pi(owner,top_waiter)`（owner 的 pi_waiters 树）。

---

## 3. 已验证的利用原语

### 3.1 零写（`[7]`，owner=0，链在 `[9]` 返回）
- `W->tree.pc = target-8`（bit0=0，红）、children 全 0、`fake_lock.owner=0`。
- `__rb_change_child` 把 NULL 写到 `parent->rb_right = target`；rebalance=NULL。
- 用于：清 `cred+4`、清 selinux_state、写 snapshot（无效，见 §7）。

### 3.2 零写（`[11]`，owner=fake_task）
- `fake_lock.owner = fake_task`（PMI 求出的 physmap 页 +0x400）。
- `W->pi_tree.pc = target2-8`、children 0。
- `fake_task` 字段（C.05）：`usage(0x48)=0x100`、`prio(0x8c)=static_prio(0x90)=normal_prio(0x94)=120`、
  `pi_lock(0x8a4)=0`、`pi_waiters(0x8b0/0x8b8)=0`、`pi_top_task(0x8c0)=0`、`pi_blocked_on(0x8c8)=0`。
  这样 `rt_mutex_setprio(fake,NULL)` 走 `pi_top_task==NULL` + `prio==p->prio` 早退。
- `W->task` 置 0（`nm+0x18`），跳过硬 sched 路径。

### 3.3 指针写（同 `[7]`/`[11]`，child 非 0）
- `rb_right = V`（V 必须是**可写的内核地址**，因为附带写 `child->__rb_parent_color = pc`
  会写 `V+0`），目标 `= parent+8`。
- 实测：把 `init_cred` 或页面 fake cred 写进 `helper_task->real_cred(0x7d0)` /
  `cred(0x7d8)`。附带写的副作用：把 pc 写进目标 cred 的 usage/uid（uid 变 0xffffffxx，
  euid/fsuid 不变；不影响 caps）。

### 3.4 PMI 泄漏（全部两次一致才用）
| 泄漏 | 采样 IP（static+slide） | 寄存器 | 说明 |
|---|---|---|---|
| slide / 栈顶 | `0xffffff8008083fd4+slide` 等 anchor | sp | `leak_stack_top*()` |
| current task | `0xffffff80080d0798+slide` | x8 | `sys_getuid+4` |
| cred | `0xffffff80080d079c+slide` | x8 | `sys_getuid+8` |
| cred->security (blob) | `0xffffff8008468818+slide` | x8 | `selinux_inode_permission+0xa4`，前置 `ldr x8,[x8,#120]` |
| sid | `0xffffff8008468824+slide` | x23 | 同函数 `+0xb0` 的 `ldr w23,[x8,#4]` |
| 任意 pid 的 real_cred | `0xffffff80080cf30c+slide` | x8 | `SyS_setpriority` 内联 `ldr x8,[x21,#2000]`；循环调 `setpriority(0,pid,0)` |
| policy 指针（未验证） | `0xffffff800847d534+slide` | x8 | `security_sid_to_context_core+0x44`，循环读 `/proc/self/attr/current` |

泄漏循环用 `PERF_TYPE_SOFTWARE/CPU_CLOCK, period=2000, IP|REGS_INTR, exclude_user=1`，
ring 解析要处理回绕（见 `leak_secblob()`/`leak_init_cred()`）。

### 3.5 页 oracle（physmap VA）
`fpo_*`（exploit.c）与 `tools/pmi.c`：mlock 的 memfd 页 + 硬件 CPU_CYCLES 采样，
两次 run 的 `virt_to_page(候选)` 计数一致（>=20）才用。C.05：
`PAGE_OFFSET=0xffffffc000000000`、`VMEMMAP_START=0xffffffbf00000000`、
`struct page` 步长 0x40、`page = VMEMMAP + ((va-PAGE_OFFSET)>>12)*0x40`。

### 3.6 fake cred（页面 +0x200）
```
usage=0x100; uid/euid/suid=0; gid/egid=0; fsuid=fsgid=2000(便于写 /data/local/tmp)
cap_inheritable=0; cap_permitted=cap_effective=cap_bset=0x3fffffffff
security = 泄漏到的 shell blob，或页面内自建 blob（+0x3a0，osid/sid 可运行时改）
user = 0x9f692b0+slide; user_ns = 0x9f690f8+slide; group_info = 0x9f6a818+slide
```
页面内 blob 改 sid 后读 `/proc/self/attr/current` 可做 sid→context 查询：
**sid 1 = u:r:init:s0**；**不要扫无效 sid**（printk 风暴 → watchdog，已两次重启）。

---

## 4. 关键地址 / 偏移（C.05，static，运行时加 slide）

```
init_cred            0xffffff8009f6a820   (prepare_kernel_cred 的 adrp/add)
init_task            0xffffff8009f5d000   (可写段里 "swapper")
root_user            0xffffff8009f692b0   (init_cred+0x80 的 rela.dyn addend)
init_user_ns         0xffffff8009f690f8   (init_cred+0x88)
init_groups          0xffffff8009f6a818   (init_cred+0x90，正好 init_cred-8)
sysctl_perf_event_paranoid 0xffffff8009f4f17c
pid_max              0xffffff8009f6a600
selinux_state        0xffffff800a3c3330   (struct base；+0x10 avc、+0x18 policy、+0x2 initialized)
task: prio 0x8c, static_prio 0x90, normal_prio 0x94, usage 0x48,
      real_cred 0x7d0, cred 0x7d8, pi_lock 0x8a4, pi_waiters 0x8b0/0x8b8,
      pi_top_task 0x8c0, pi_blocked_on 0x8c8
cred: uid 0x04, gid 0x08, euid 0x14, egid 0x18, fsuid 0x1c, fsgid 0x20,
      securebits 0x24, cap_inh 0x28, cap_prm 0x30, cap_eff 0x38, cap_bset 0x40,
      security 0x78, user 0x80, user_ns 0x88, group_info 0x90
```
`task_normal_prio` 的 json 值（144）是错的，正确 148（`rt_mutex_setprio`/`sched_fork`
两处反汇编确认）；`cred/real_cred` 用 `commit_creds`（2000/2008）确认。

---

## 5. 代码结构

```
exploit.c      主 PoC（LD_PRELOAD constructor）。3661 行，宏控制各阶段：
  GHOSTLOCK_SMSG         sendmsg 栈喷（iovstack/msg_name 覆盖 W）
  GHOSTLOCK_PPOLL_HOLD   喷完无限 ppoll（waiter 永不返回）
  GHOSTLOCK_MAIN_FIRE    主线程 sched_setattr 开火
  GHOSTLOCK_CREDWRITE    目标写分支（target/target2）
  GHOSTLOCK_PAGE_OWNER   PMI 页 + fake_task（owner）
  GHOSTLOCK_ROOTPTR      写 helper 的 cred 指针
  GHOSTLOCK_SHELLCAPS    fake cred（full caps + shell 域）
  GHOSTLOCK_FAKECRED     GLPID 指定的 cred 泄漏（否则默认 init cred）
  GHOSTLOCK_ESCALATE     主线程写 sysctl/ksyms 的旧测试（cap 0，多半 EACCES）
  GHOSTLOCK_DRY / PROBE_* 调试用
tools/pmi.c   独立 PMI 页 oracle（OUTNAME=pmi bash build.sh tools/pmi.c a64）
tools/mkoffsets.py, targets/*.json/profile
scripts/devexp.sh  连接/推送/运行/回收日志（默认参数可能过时，见 §6）
scripts/adbfind.py 快速找无线调试端口（新）
archive/      参考实现：cannon（physmap 伪页面/fake_fops 路线）、rmx1991（旧台账）
docs/next-steps.md  按时间线的实验记录（含失败结论，必读）
docs/kernel-c05.md  符号/偏移台账
```

### 当前最佳可复现命令
```sh
DEFS='-DGHOSTLOCK_SMSG -DGHOSTLOCK_CREDWRITE -DGHOSTLOCK_MAIN_FIRE \
 -DGHOSTLOCK_PPOLL_HOLD -DGHOSTLOCK_PAGE_OWNER -DGHOSTLOCK_ROOTPTR \
 -DGHOSTLOCK_SHELLCAPS -DGHOSTLOCK_TARGET=0x1 -DTIMEOUT_SEC=1 \
 -DGHOSTLOCK_LOG_FILE="/data/local/tmp/gl-sc2.log"' \
 OUTNAME=gl-sc2 bash build.sh exploit.c a64
```
结果（已验证）：`sc-proof.txt` 里 `uid=-18 euid=0 caps=0000003fffffffff ctx=u:r:shell:s0`。

接管的 cred 来源：`GLPID=2`（kthreadd，安全，full caps / kernel 域）、
`GLPID=1`（init，理论 full caps + init 域，**验证仍未完成**，见 §8）。
**不要 GLPID=571(vold)/740(zygote64)**，实测接管后内核 panic。

---

## 6. 设备连接 / 运行

```sh
export ANDROID_ADB_SERVER_PORT=5039     # 默认 5037 在这台机器上坏了
python3 scripts/adbfind.py 192.168.1.3  # 输出端口，写 /tmp/adb_last_port
adb -P 5039 connect 192.168.1.3:<port>
```
- 端口每次重启都变；无线调试起得慢，`adbfind.py` 会反复扫（不靠长 sleep）。
- `hold` 是 LD_PRELOAD 宿主（源码 `tools/hold.c`，`_start` 里 `pause()` 循环），
  不能用 toybox 的 sleep 当宿主（constructor 会撞坏 stdio）。仓库里 `tools/hold`
  是预编译产物，直接 `adb push tools/hold /data/local/tmp/hold`（chmod 755）。
- 运行：`adb shell 'nohup env LD_PRELOAD=/data/local/tmp/xxx.so /data/local/tmp/hold >/dev/null 2>&1 &'`
- 日志：`/data/local/tmp/<GHOSTLOCK_LOG_FILE>`；崩溃后日志仍在，重启后用 `adb pull` 取。
- 内核挂死时 `adb shell` 会 hang：`adb pull` 仍可用（走 sync 服务，不 exec sh）。

---

## 7. 已知的坑（血泪）

1. **oplus 检测**（`oplus_root_check`，0x80a1508）：uid/euid/fsuid 快照在
   **寄存器 x19/x20/x29**，不是栈上 `top-0x148`（之前 [7] 写快照槽无效）。
   wrapper 在 syscall 退出时比对；变化 → kevent + `msleep(5000)` + `do_group_exit(9)`。
   豁免 syscall：`143-147,149`(set*id)、`203,204,208,210,213,214`。
   **开火时不能让任何线程带着旧 cred 从非豁免 syscall 返回**：
   - helper 不能用 `usleep` 循环（`nanosleep` 退出就被抓）→ 用户态忙等/无限 ppoll；
   - waiter 无限 ppoll（永不返回）；owner 阻塞在 futex。
2. **栈喷载体**：`sendmsg` 的 iovstack 在 `W-0x68..W+0x18`，`msg_name`(128B) 在
   `W+0x18..W+0x97`；`vmsplice` 的 iov_iter 会踩坏树字段，别用。
   `W = kstack_top - 0x2D0`，`FL = W+0x70`。
3. **rbtree 颜色**：父节点非空零写必须 `pc=P` 且 bit0=0；`P|1` 会进 erase_color 崩溃。
4. **fake_task 的 prio 三元组**：`0x8c/0x90/0x94` 都要 120；`pi_top_task` 必须 0
   （配合 `W->task=0`），否则 `rt_mutex_setprio` 走真 rq 路径会崩。
5. **PMI 采样的 ring 回绕**：解析要处理跨页记录；`sample_period=2000` 下命中率低，
   循环次数要够（`leak_*` 都是 400~1500 chunk）。
6. **SELinux**：
   - `selinux_state+2 = initialized`：清零 → `security_compute_av` allow-all，但
     **exec 全系统 EACCES**（`security_transition_sid` 失败）→ 黑屏/重启。禁用此路。
   - AVC 决策按 `(ssid,tsid,tclass)` 缓存；改 permissive 只影响未缓存的 pair。
   - selinuxfs 不是纯 stub：`enforce` 可 open（写在不同域/缓存下见过 EINVAL 和 EACCES）、
     `disable/load/policy` 存在；shell 域读 `policy`、写 `kptr_restrict`、读 `kallsyms` 全 EACCES。
   - 无效 sid 会触发 sidtab 报错 printk 风暴 → watchdog 重启（别扫 sid）。
7. **接管活进程的 cred 有风险**：vold(571)、zygote64(740) 接管后内核 panic；
   kthreadd(2) 安全（init_cred 的 fork 副本，full caps，kernel 域）；
   init(1) 未观察到 panic。
8. **/proc/self/task/TID/status 只读 512 字节会漏掉 CapEff 行**（Cap 行在 Vm* 之后），
   之前因此误判“caps=0”。**用 capget() 验证 caps**。

---

## 8. 当前卡点与建议的下一步

### 卡点
shell 域 + full caps 仍被 SELinux 拦（见 §7.6）。要可用 root，需要：
init 域、permissive、或一个策略更宽的域。

### 建议顺序
1. **验证/利用 init cred（GLPID=1）**
   - `gl-v2`（capget 版）在 `GLPID=1` 时连日志都没生成（进程在打开日志前消失）。
     先修这个：把日志 `fopen` 提前到 constructor 最前，或缩短 pid1 的泄漏循环；
     再用 capget 读 eff/prm（`/proc/1/status` 显示 init `CapEff=0x3fffffffff`）。
   - 若 init+full caps 成立：试 `open("/sys/fs/selinux/policy")`、
     `write("/sys/fs/selinux/load")`、`disable`（`selinux_state.initialized=1` 时
     `selinux_disable()` 返回 EINVAL，别抱太大希望）。
2. **permissive_map 伪 ebitmap 节点**（最接近“关 SELinux”）
   - `policy = *(state+0x18)`（可用 `security_sid_to_context_core+0x44` 采样泄漏）。
   - `permissive_map` 在 `policy+0x1c8`：`{node@+0, highbit@+8}`。
   - `ebitmap_get_bit`：`highbit < bit → 0`；再查 node 的 `maps`（node+0x18，3×u64，
     `startbit` 在 node+0x30）。
   - 需要 **两笔写**（node 和 highbit）＋ cred，共 3 笔；单链只有 2 槽。
     可选：设计“一次 syscall 两链”（waiter ppoll 超时后重新喷；它的 cred 没变，
     退出 ppoll 不会触发 oplus），或用 8 字节窗口技巧同时覆盖 node/highbit（见 docs）。
3. **找策略更宽的 full-caps 进程**：ueventd/installd 待测（先只泄漏、不接管，
   或用 capget 验证；接管活进程有 panic 风险）。
4. **fake_fops / physrw（cannon 路线）**：`archive/cannon` 有完整参考；
   任意写→改 `ashmem_misc.fops`→物理读写→直接改 cred。适合愿意投入更大的人。

---

## 9. 参考资料

- `docs/next-steps.md` — 2026-11-30 时间线，含每个失败结论和实测日志摘要。
- `docs/verification.md` — **验收/测试方法总表**（判据、命令、证据、失败归因、未验证台账）。
- `docs/review-2026-12-13.md` — 2026-12-13 文档全量审查（含验收方法错误清单）。
- `docs/kernel-c05.md` — C.05 反汇编台账（符号、偏移、oplus 函数）。
- `docs/target-pcm30.md` / `target-test.md` — 早期设备/工具链记录。
- `archive/cannon` — physmap 伪页面、PMI oracle、fake_fops、多级链参考实现。
- `archive/rmx1991` — 上一台设备的完整台账（栈偏移不可套用，但方法可参考）。
- `targets/` — mkoffsets 生成的 offsets/profile（normal_prio 需修正）。

---

## 10. 最新实测：PID 1 cred 指针切换成功（设备日志 23:54）

使用 `GHOSTLOCK_FAKECRED`（不启用 `GHOSTLOCK_SHELLCAPS`）的一次性配置，先以
`GHOSTLOCK_DRY` 验证 helper/fake_task/ready，再执行一次真实 cred 指针切换。
设备未重启，`bootreason` 仍为 `Watchdog`（上一次启动原因），SELinux 仍显示
`Enforcing`。

真实运行日志：

- PID 1 `real_cred` 连续两次为 `ffffffdc733d6240`；
- fake_task 页 oracle 成功，`g_fake_task=ffffffdc0f6f6400`；
- helper task 为 `ffffffdc15ab0000`，`ready=1`；
- helper 线程（TID 11422）实测：
  - `Uid: 4294967260 0 0 0`（real uid 受指针写副作用影响，euid=0）；
  - `CapPrm/CapEff=0000003fffffffff`；
  - `ctx=u:r:init:s0`；
- `/proc/kallsyms` 与 `/data/system/packages.xml` 探测均成功；
- helper 所在线程必须保持 parked，当前宿主 PID 为 11415，**不要主动 kill**，否则可能触发已知退出崩溃。

注意：主线程仍是 shell cred；`execve()` 子进程发生 Android 域转换，不能用子进程
的 `oppo_shell`/零 CapEff 结果否定 helper 线程本身的 init 域结果。后续应优先从
parked helper 线程继续做只读验证或建立安全命令通道，不要先尝试清零
`selinux_state`。

复核（设备运行约 21 分钟）：TID 11422 仍为 `u:r:init:s0`、
`CapEff=0000003fffffffff`、sleeping；主线程 11415 仍为 shell 域。设备未发生新重启。

---

## 11. SELinux permissive 尝试（2026-12-01 00:2x–00:4x，未成功）

### 静态结论（重要，已用 ELF 反汇编确认）

- 本内核 `CONFIG_SECURITY_SELINUX_DEVELOP` 未启用：`avc_denied`
  （0xffffff80084639c0）只检查 `avd->flags & AVD_FLAGS_PERMISSIVE`，
  **完全不读 `enforcing`**。所以 `selinux_state.enforcing` / `setenforce 0` 这条路
  在内核里不存在（`/sys/fs/selinux/enforce` 写入返回 EINVAL 与此一致）。
- 唯一开关是 `security_compute_av`（0xffffff800847c9c4）里的：
  `ebitmap_get_bit(ss + 0x1c8, ctx->type)` → 置 `avd->flags |= 1`。
  注意位索引是 **context->type**（`context_struct_compute_av` 用同一 `[x1,#8]`
  去 `type_val_to_struct[type-1]` 验证过），**不是 sid**。策略写法就是
  `permissive <type>;`。
- `ebitmap_get_bit`（0xffffff8008473874）语义：`next@+0`、`maps[3]@+8`、
  `startbit(u32)@+0x38`，单节点覆盖 0x180 个位；`highbit` 在 `ebitmap+8`。

### 已实现的补丁原语（exploit.c 的 `GHOSTLOCK_SELPERM`）

- `leak_ss()`：PMI 采样 `security_sid_to_context_core+0x44` 的 x8 = `selinux_state->ss`
  （实测稳定，例如 `ffffff96767c7fe0`）。
- `leak_oursid()`：`selinux_inode_permission+0xb0` 的 x23 = 本进程 sid（实测 0x7b9~0x7bc）。
- 伪 ebitmap 节点建在 physmap 伪页面（`+0xCD0` 起，12×0x40，覆盖 0..4607），
  两轮链写：
  1. `[7]` 零写 `ss+0x1d0`（highbit 先清 0，保证不会遍历未就绪的 next），
     `[11]` 指针写 `ss+0x1c8` = 伪节点；
  2. 用户态把节点 `next` 链接好；`[11]` 指针写 `ss+0x1d0` = 大值 highbit。

### 实测结果

- `gl-sp6` / `gl-sp8`：两轮都执行完（`round 0/1 finished`），设备未立即重启，
  但验证仍是 `EACCES`（kallsyms / packages / enforce），`RESULT permissive=0`。
- 判决实验（把 `[7]` 指向可读的 `perf_event_paranoid`，-1→0）**没能拿到数据**：
  日志文件都没生成，设备随即 `Watchdog` 重启，`perf_event_paranoid` 仍是 -1。

### 血泪

- 第一次尝试把节点指针写在 highbit 清零之前 → 其它进程权限检查遍历垃圾 next
  → `kernel_panic`（重启 1 次）。
- 每轮都会留下永久 parked 的 waiter（ppoll）和卡在 `FUTEX_LOCK_PI` 的 owner，
  连跑几次后设备容易 `Watchdog`。**每次实验前最好干净重启，跑完别再叠加。**
- `pthread_join(waiter/owner)` 在 PPOLL_HOLD 模式下必然死锁，SELPERM 两轮实现里已跳过。

### 下一步建议

1. 先单独确认"链写是否落地"：干净重启后只跑单轮、`[7]`→`perf_event_paranoid`，
   用 adb 读回；确认后再碰 `permissive_map`。
2. 若写能落地但仍无效，优先怀疑：AVC 已有缓存项、`ss` 泄漏拿到的是旧 pointer、
   或 `avd->flags` 另有一道判断。

### 2026-12-01 00:43 恢复记录（permissive 暂停后）

干净重启后用**仓库里已验证的产物** `build/gl-init-real-a64.so` 重跑一次
（`GHOSTLOCK_SMSG + CREDWRITE + MAIN_FIRE + PPOLL_HOLD + PAGE_OWNER + ROOTPTR
+ FAKECRED`，`GLPID` 默认 1），init 域立即恢复：

```
[m] caps: ruid=-26 reuid=0 eff=0000003fffffffff prm=0000003fffffffff ctx=u:r:init:s0
```

- parked 宿主：PID 8631（`ps -A -o PID,NAME | grep ' nohup'`）
- init 域线程：TID 8642（`CapEff=0000003fffffffff`、`ctx=u:r:init:s0`）
- 设备未重启；**不要 kill 8631**

注意：`ps` 里进程名显示成 `nohup`（devexp.sh 用 nohup 启动），按 `hold` 找不到。

### 验证靶子的重要纠正（之前一直判错）

`/proc/kallsyms`（0400 root）、`/data/system/packages.xml`（0600/0660）对 uid 2000 是
**DAC 先拒**，所以 shell 进程读它们必然 EACCES，**根本不能用来判断 SELinux 是否 permissive**。

正确的纯 SELinux 靶子（DAC 放行、只被 SELinux 拒）：

| 文件 | 模式 | shell 读 |
|---|---|---|
| `/sys/fs/selinux/policy` | `-r--r--r--` | **DENY（纯 SELinux）** |
| `/sys/fs/selinux/booleans` | `dr-xr-xr-x` | DENY |
| `/sys/fs/selinux/mls` | `-r--r--r--` | OK（对照组） |

用 policy 重新验证 `gl-sp9`（12 节点、覆盖 type 0..4607）：两轮都执行完，
`verify policy open_err=13` 仍然被拒 → **permissive 未生效**。

结合"同一套链写在前面的 cred 替换里确实落地"这一事实，当前最大嫌疑是
**SELPERM 配置下链根本没走到写**（栈喷时序不同，`sched_setattr ret=0` 不能证明链走过），
而不是 ebitmap 语义或 offsets 错误。

下一步若还要继续：先用**可读且与 SELinux 无关**的靶子（`/proc/sys/kernel/perf_event_paranoid`，-1→0）
在干净启动下证明该配置的链写落地，再去动 `permissive_map`。

### 链写落地：已证明 ✅

`gl-spm2`（单轮，`[7]` 零写 `sysctl_perf_event_paranoid`，`[11]` 零写全零 .data）：
`perf_event_paranoid` 由 **-1 → 0**，设备存活。⇒ SELPERM 这套链写**确实落地**，
问题不在写原语。

### 新的纯 SELinux 判定靶子

- `socket(AF_NETLINK, SOCK_RAW, 15 /*KOBJECT_UEVENT*/)`：shell 下 `errno=13`
  （套接字判定与 DAC 无关，纯 SELinux），可作为 permissive 的判定探针。
- `/sys/fs/selinux/policy` 虽然 0444，但 **init 域 + 全 caps 也读不了**，
  不像普通 AVC 检查，不适合当判定靶子。

### permissive 仍然失败的线索

- `gl-sp9`（12 节点，覆盖 type 0..4607）与 `gl-sp7`（28 节点，0..10751）
  两轮都执行完，policy/booleans 仍被拒。
- 但**最早的 `gl-sp1`**（先设 node、后清 highbit）直接 kernel_panic，
  说明写进去的 node **确实被 ebitmap 遍历到了**，且当时 `highbit != 0`
  ⇒ 策略里**本来就存在 permissive 域**。
- 也就是说：我们的做法把已有 permissive 集合"清掉再重建"，既没覆盖到 shell 的 type，
  又可能破坏原本依赖 permissive 的厂商域 → 间歇性 Watchdog。

### 若继续，建议换思路

1. 不要覆盖整个 `permissive_map`：找出**策略里已有的 permissive 域**，
   用 fake cred 把 helper 的 sid 换成它（sid 可在页面 blob 里运行时改），
   再用 netlink uevent 探针验证是否真的宽松；风险远小于改策略结构。
2. 或者暂时放弃 permissive，直接用已拿到的 init 域做实际能力（读 kallsyms、
   写 selinuxfs 之外的受限资源）。

### cannon 对照带来的两个真 bug（2026-12-01 01:0x）

读 `archive/cannon/assets/ko/src/selinux/rules.c`（`ksu_ebitmap_set_bit_probe`）与
`archive/cannon/docs/resukisu-bringup-notes.md`，发现我们自己的实现有两处硬错：

1. **伪节点只填了 3 个 maps**。该内核 `EBITMAP_SIZE = 384 = 6*64`
   （`ebitmap_get_bit` 里 `add x10,x9,#0x180`、maps 索引 `delta>>6` 最大到 5，
   `startbit` 落在 node+0x38 也印证 6 个 u64）。节点布局：
   `next@0x00`、`maps[0..5]@0x08..0x37`、`startbit@0x38`。
   只写 maps[0..2] ⇒ 每个节点只有**前 192 位**生效，命中率只有一半。
   已修（`selperm_setup` 现在写满 6 个）。
2. **两轮共用同一组 futex**。第一轮的 owner 永久卡在 `FUTEX_LOCK_PI(f_pi_target)`，
   第二轮 `[w] lock chain ret=-1 errno=22` 直接失败 ⇒ **第二轮根本没武装**，
   也就是说之前所有两轮实验里 **highbit 可能从来没写进去**。
   已改成每轮独立 futex（`struct gl_fut fut[2]`，按 `g_rnd` 选槽）。

cannon 的其它可借鉴点：
- 它实测 `policydb base = ss+0x10`（MTK 魔改），`nprim=3553`；我们直接用了
  `security_compute_av` 里现成的 `ss+0x1c8`，不依赖 policydb base，这点没问题。
- cannon 只对**目标 type 的单个 bit** 置位（`ebitmap_set_bit` 语义），
  不像我们整链替换；它那边 `permissive_map 位写生效` 已验证。

### 设备进入反复 Watchdog（01:05–01:08）

修好上面两个 bug 后（`build/gl-sp12-a64.so`）连续两次运行都**没产生日志**，
设备在 1–3 分钟内自行 `Watchdog` 重启，`uptime` 反复回到 1 min。

判断：
- 进程在建日志之前就死了，说明不是新补丁逻辑的问题，而是设备本身已不稳定；
- 多次 panic 后负载异常（刚开机 load 20+），建议**彻底关机再开机**让它静置，
  不要连续跑实验。

下次实验纪律：
1. 一次开机只跑 **一个** 实验；
2. 先跑 `gl-sp12`（6 maps + 每轮独立 futex），成功后立刻用
   `socket(AF_NETLINK,SOCK_RAW,15)` 与 `/sys/fs/selinux/policy` 双确认；
3. 失败也先等设备静置，不要连跑。

### 01:23–01:27：两处修复后仍不生效

干净开机（用户手动开关机，`bootreason=PowerKey`）后：

- `gl-sp12`（12 节点）与 `gl-sp13`（28 节点，覆盖 type 0..10751）：
  **两轮都成功武装**（`[w] lock chain ret=0`，futex 修复生效），
  `chain linked` 正常，但
  `verify policy open_err=13`、`oracle netlink-uevent errno=13` 依旧被拒。
- 说明：写原语 OK（perf_event_paranoid -1→0 已证）、覆盖范围够（0..10751）、
  两轮都武装 —— **但 permissive 仍未生效**。
- 剩余唯一可疑点：`ss+0x1c8` 这个地址上的写**没落在活对象上**
  （`selinux_ss` 是否在启动后被 remap 成只读 / 是否被策略重载替换 / ss 泄漏值偏差）。

### 下一步（决定性但破坏性）实验

把 `[11]` 写成 **非法节点指针**（如 `0xdead000000000000`）到 `ss+0x1c8`：

- 若设备在几秒内 panic ⇒ 该字段确实是活的 `permissive_map`，问题在位的语义；
- 若设备毫无反应 ⇒ 说明 `ss+0x1c8` 不是活对象，`ss` 泄漏或偏移要重查。

代价是一次必然重启，但能一次性定性。

### 更正：非法指针定性实验不可行

指针写原语带附带写 `child->__rb_parent_color = parent`：
把 node 写成 `0xdead...` 时，这个附带写会先缺页，链内就 panic，
与 `ss+0x1c8` 是否活对象无关 ⇒ 无法区分，实验作废。

### 目前最可信的失败原因排序

1. `ss+0x1c8` 的写没落到活对象（`selinux_ss` 可能启动后 remap/被替换，或 ss 泄漏偏差）；
2. 写 `highbit` 时那 8 字节会顺带覆盖 `ebitmap` 后面的 4 字节 padding/相邻字段，
   可能污染 policydb —— 也解释了几次运行后的随机 Watchdog；
3. 位语义（type）本身没问题：已用 `context_struct_compute_av` 的
   `type_val_to_struct[type-1]` 反证。

### 若继续的可选方向（都不便宜）

- 用 PMI 在 `ebitmap_get_bit`（0xffffff8008473884，`ldr x8,[x0]` 之后）采 `x8`，
  直接读回 live 的 `e->node` 看是不是我们的页面地址 —— 但该路径只在 AVC miss 时走，
  命中率极低（此前同思路 0 命中）。
- 抄 cannon：在 ko 里做 `ebitmap_set_bit`（只置目标 type 的单个 bit），
  但前提是能读 `ss`/`policydb` 内存，我们没有任意读。

### 01:30–01:40：又挖出两个 bug，并定位到崩溃点

1. **第二轮从未开火**：`armed`/`g_cred_ready` 是第一轮残留值，主线程提前往下走，
   `g_owner` 还是 0 → `[m] main fire skipped`。已修：每轮清零这些标志，
   主线程改为等 `g_cred_ready`。修完后两轮都真实开火。
2. **fake_task 跨轮复用**：`pi_waiters` 残留。已修：每轮开始清零
   `pi_waiters.rb_node/rb_leftmost/pi_top_task/pi_blocked_on`。

实测（`gl-sp15`，第二轮 `[7]` 指向 `perf_event_paranoid` 作探针）：
`perf_event_paranoid` **-1 → 0** ⇒ 第二轮链写确实落地。

### 关键定位：崩的是“写 highbit”

- `gl-sp17`（**只做第一轮**：`[7]` 零写 `ss+0x1d0`，`[11]` 写节点指针到 `ss+0x1c8`）：
  开火成功、**设备稳定不重启**，但 permissive 仍不生效
  （`policy open_err=13`、`netlink-uevent errno=13`）。
- 只要第二轮执行（`[11]` 指针写 `ss+0x1d0` = 大 highbit），设备必 Watchdog。

推测：写 `highbit` 那 8 字节会顺带覆盖 `ebitmap` 后面的 4 字节相邻字段，
污染 policydb → 崩。而只设节点时，原有 `highbit` 又太小，位根本不被查。

### 下次可试（按代价排序）

1. 找一个 4 字节安全的 highbit 写法（例如先确认 `ebitmap` 之后 4 字节到底是什么；
   若只是 padding，则崩溃另有原因，需要看 pstore/console-ramoops）。
2. 用 `[7]`+`[11]` 在同一轮里分别写 highbit 的低/高 4 字节（但两槽只能写 0 或指针）。
3. 回到“找现成 permissive 域”的思路：fake cred 换 sid + netlink 探针，不动策略结构。

### 01:45–01:50：隔离实验定性（关键）

`gl-sp18`（`-DGHOSTLOCK_SELPGUARD`：节点 `startbit=0x7fff0000`，
`ebitmap_get_bit` 立刻返回 0、**永不遍历节点链**，其余与正常版完全一致）：

```
两轮都开火 → 设备不重启（uptime 7→8 min）
paranoid: -1 → 0（第二轮 [7] 落地，证明写没问题）
RESULT permissive=0（预期，遍历被故意关掉）
```

正常版（startbit 从 0 起、覆盖 0..10751）：**只要遍历真的发生，设备必 Watchdog**。

pstore（`/sys/fs/pstore/console-ramoops-0`，已用 init 域 dump 到
`/data/local/tmp/pstore.log`）里**没有 panic 现场**，只有正常 dmesg
（末段还能看到我们的 `nohup`）。

⇒ 结论：不是写坏内存导致的 panic，而是**权限一旦放宽，系统里某些域开始做
原本被拒的操作，把内核拖挂**（硬件看门狗复位，无 panic 记录）。

⇒ 也就是说：**`permissive_map` 的写入是生效的**；我们自己验证失败，
是因为 shell 的 type 不在覆盖范围内，而别的域先被放宽了、系统先挂。

### 下一步

1. 把覆盖收窄成**只含目标 type 的小窗口**（例如只 1 个节点、startbit 由小到大扫），
   用 netlink uevent 探针判定，避免一次性放宽全系统；
2. 或先把 `highbit` 设成**刚好覆盖一小段**（但只能写指针低位，值不可控），
   所以更现实的还是逐个窗口试。

### 01:50–01:56：cannon 的关键约束 + 窗口扫描结果

cannon 的 shape gate 写得很明确：`ebitmap = {node@0, u32 highbit@8}`，
**期望 `{NULL, 0}`（策略里没有 permissive 域）**，`highbit <= 65536`；
它只做 `ebitmap_set_bit(pm, tv)`——**只给 su 的 type 置一个 bit**。
`tv` 是它用 ko 读内核 symtab、按名字 "su" 查出来的（需要任意读，我们没有）。

窗口扫描实测（单/多节点，startbit 从窗口起点，写满 maps）：

| 覆盖 type | 设备 | shell permissive |
|---|---|---|
| 0..383 | **挂死** | — |
| 1920..2303 | **稳定** | 否 |
| 2304..3840 | **挂死** | — |
| 0..10751 | **挂死** | — |

⇒ 系统里**多处**存在"一放宽就出事"的核心域；一次性放宽或大窗口都会挂。
⇒ 必须像 cannon 那样**只置一个 bit**，但我们没有任意读，也就拿不到 shell 的 type 值。

### 结论

permissive 这条路已到硬约束：
**没有"读内核"能力就无法把爆炸半径压到单 bit**，而任何宽窗口都会拖挂系统。

后续两条可行方向：
1. 先补任意读（需要再造一个读原语，成本高）；
2. 放弃改策略，改用已拿到的 init 域做实际事情。

## 12. 实用能力：用 init 域导出受保护文件（2026-12-01 02:0x，已验证）

思路：**helper（init 域）只把文件读进进程内存**（纯 `read`+memcpy，不写文件、
不碰 SELinux 判定），**主线程（shell 域）再落盘**。这样绕开两个限制：
init 域写不了 `/data/local/tmp`、shell 域读不了受保护文件。

实现：`GHOSTLOCK_ROOTPTR + GHOSTLOCK_FAKECRED` 构建里的 `root_work()`，
新增两段读入（`g_k_buf` 4MB / `g_x_buf` 2MB），主线程负责写盘。

前置：先 `open("/proc/sys/kernel/kptr_restrict",O_WRONLY)` 写 `"0"`，
否则 kallsyms 地址全是 0（shell 域做不到，init 域可以）。

实测（`build/gl-ex3-a64.so`）：

```
[m] caps: ... ctx=u:r:init:s0
[m] kallsyms len=2508838 err=0  packages len=2005163 err=0
[m] out /data/local/tmp/kallsyms.txt bytes=2508838
[m] out /data/local/tmp/packages.xml bytes=2005163
```

- `kallsyms-full.txt`：60649 行、**完整**内核符号表，带真实地址；
  `_stext = 0xffffff9282080800` ⇒ 该次启动 slide = `0x127a000000`。
- 注意 `CONFIG_KALLSYMS_ALL` 未开：只有函数符号，**没有数据符号**
  （`selinux_ss` / `init_cred` / `anon_pipe_buf_ops` 都查不到），
  数据符号仍需用 ELF 静态地址 + slide 推算。
- `packages.xml`：完整已安装包清单，可用于选目标进程。

用法：
```sh
DEFS='-DGHOSTLOCK_SMSG -DGHOSTLOCK_CREDWRITE -DGHOSTLOCK_MAIN_FIRE \
 -DGHOSTLOCK_PPOLL_HOLD -DGHOSTLOCK_PAGE_OWNER -DGHOSTLOCK_ROOTPTR \
 -DGHOSTLOCK_FAKECRED -DGHOSTLOCK_TARGET=0x1 -DTIMEOUT_SEC=1 \
 -DGHOSTLOCK_LOG_FILE="/data/local/tmp/gl-ex3.log"' OUTNAME=gl-ex3 bash build.sh exploit.c a64
```

## 13. init 域能力矩阵 + 决定性阻塞（2026-12-01 02:1x）

`gl-cap`（init 域，`ctx=u:r:init:s0`，`CapEff=0x3fffffffff`）实测：

| 目标 | 结果 |
|---|---|
| `/data/local/tmp` 写 | `-13 EACCES` |
| `/data/adb` 写 | **0 成功** |
| `/data/system` 写 | **0 成功** |
| `/system` 写 | `-30 EROFS` |
| `/sys/fs/selinux/enforce` 写 | `-22 EINVAL`（DEVELOP 关，实锤） |
| `/proc/sys/kernel/randomize_va_space` 写 | 0 成功 |
| `/sys/fs/selinux/policy` 读 | `-13 EACCES` |
| `/proc/kcore` `/dev/mem` `/dev/kmem` | **全部打不开**（`kcore_code=999`） |

⇒ 任意内核读的三条捷径（policy / kcore / devmem）全部被 SELinux 挡住。

### permissive 的死结（已彻底确认）

- 位索引 = `context->type`（静态已证）；`permissive_map` 写入生效（窗口实验已证）；
- 但**宽窗口必挂**：0..383 挂、2304..2687 挂、2304..3840 挂、0..10751 挂；
  只有 1920..2303 稳定但没命中；
- cannon 的单 bit 方案需要 `tv`（它的 ko 读 symtab 得到），我们**没有内核读**。

⇒ 在没有任意读的前提下，SELinux permissive 这条路到此为止。
要么投入做任意读（fops 劫持 / physrw，需要新的原语设计），要么接受 init 域的现状。

## 14. 【突破】permissive 位写入成功（2026-12-01 夜）

### 14.1 关键 bug：ebitmap 的位是「相对 startbit」的
`ebitmap_get_bit` 反汇编（0xffffff8008473874）：
```
ldr  w9,[x8,#56]     ; startbit
add  x10,x9,#0x180   ; startbit+384
cmp  x10,x1 ; b.hi   → 进入取位
sub  w9,w1,w9        ; w9 = bit - startbit      ← 相对！
lsr  w10,w9,#6       ; maps[(bit-startbit)/64]
ldr  x8,[x8,w10<<3+#8]
lsr  x8,x8,x9        ; >> (bit-startbit)
and  w0,w8,#1
```
所以伪节点 `startbit = bit` 时位恒为 **maps[0] bit 0 = 1**。
之前写成 `1<<(bit%64)`（=1<<17）→ 一直不生效，白烧了十几次重启。

### 14.2 已验证的布局与常量
- `permissive_map = ss+0x1c8`（`{node@0, u32 highbit@8}`），`highbit` 在 `ss+0x1d0`；
  `policycaps` 在 `ss+0x1b8`，`policycaps.highbit` 在 `ss+0x1c0`。
  后者是**完美的外部 oracle**：清零后 `/sys/fs/selinux/policy_capabilities/*`
  里 4 个 1（extended_socket_class / open_perms / network_peer_controls /
  nnp_nosuid_transition）会变 0，shell 域可读，无需任何权限。
- **`ss = 0xffffff800a3c7fe0 + slide`（静态常量！）**：ss 是 .bss 里的
  `selinux_ss`，`selinux_state(0xffffff800a3c3330)+0x4cb0`。多轮实测成立
  （slide 均为 2MB 对齐），不再依赖会 `hits=0` 的 perf 泄漏。
- 加载的策略 type 值 = 预编译文件的 type 值：**init = 721**（实测生效）。

### 14.3 生效的写方案（只用 [7] 槽，4 轮）
第 3 轮后伪节点为：`next=ss+0x1c0`、`maps[0]=1`、`startbit=721`、
`highbit=低32位(节点地址)`。读回验证（用常驻映射 `g_page_m`，**不要**
再用 `mmap(g_fake_page_fd)`：spray 会关掉/复用该 fd，读到的是别的东西）：
```
after r0: pcap=1 1 1 node.next=deadbeef...
after r1: pcap=1 1 1 node.next=ss+0x1c8     ← [7] pointer-write 落地
after r2: pcap=0 0 0                        ← 零写落地
after r3: pcap=0 0 0 node.next=ss+0x1c0     ← 节点安装落地
```
- 轮序：0=cred 接管，1=highbit(ss+0x1d0)，2=policycaps 清零(ss+0x1c0)，
  3=装节点(ss+0x1c8)。`[11]` 一律零写无害地址 `0xffffff8009f6a5a0+slide`。
- 每轮用**独立 futex**（`fut[4]` + `g_rnd=delta&3`），复用会导致
  `lock chain ret=-1 errno=22`、`CMP_REQUEUE_PI ret=1`，写不落地。
- 高负载时 `bw_spin` 被放大，轮内等待要压到 15*100ms / 1200 次。

### 14.4 成果（gl-pm7 / gl-rs2）
- 探针（init 域）：`tmp=0 policy=0 nl15=0 nl16=0`，`/sys/fs/selinux/policy`
  读出 **1023573 字节**（live 策略）。
- `exec /system/bin/sh` 会域转换到 **u:r:oppo_shell:s0**（不是 721 ⇒ 不 permissive，
  写文件失败）。**修法**：先把自己复制成 `/data/local/tmp/rsh`（标签
  `shell_data_file`，没有 init→shell 的转换规则）再 exec ⇒ 进程保持
  `u:r:init:s0` ✓。实测拿到：`pid 8801 u:r:init:s0 root rsh`（uid 0 + permissive）。
- 常驻不退出（父进程和主线程都 `ppoll` 永久 park）可避免
  teardown 时 parked 锁导致的 kernel_panic。

### 14.5 坑与下一步
- **绝对不要**用 libsepol 重新编码的策略去 `write(/sys/fs/selinux/load)`：
  实测 `kernel_panic`（原始预编译文件或 live dump 也许可以，待验）。
- 命令通道：脚本里别用固定 `rc.cmd/rc.out`：多实例会互相清空输出。
  下次用唯一名字（如 `rc_<pid>.cmd`/`rc_<pid>.out`）。
- 下一步（只差最后一次跑）：
  1. 手机重新打开「无线调试」，扫描端口连接。
  2. 用 gl-rs2 同款但命令文件改唯一名 → 下发
     `id; cat /proc/self/attr/current; wc -c </sys/fs/selinux/policy` 验证 root。
  3. 若要 shell 域也 permissive：链两个节点（721 + 1177，多 2 轮修 next）。

### 14.6 最终验证（2026-12-01 23:34，同一 boot 内）
`build/gl-rs5-a64.so`（`-DGHOSTLOCK_PMAP -DPOLLOAD -DPMQUICK -DPMEXEC`）跑完后：
```
ps: 7497 u:r:init:s0 root zzsh        ← fork 出的 root shell（init 域 + permissive）
zz_started / zz_beat 均为 root:root   ← init 域写 shell_data_file 成功
rc2.cmd 内建命令执行结果:
  ctx=u:r:init:s0
  pkg1=<?xml version='1.0' ...?>      ← 读到了 /data/system/packages.xml
  /data/system/zz_proof  root:root 11B ← 在 0700 root 目录里建文件
```
⇒ **uid=0 + u:r:init:s0 + SELinux 对该域全放行**，即"真 root"。

### 14.7 命令通道的两个坑（重要）
1. 复制 sh 到 `/data/local/tmp/zzsh` 时 **argv[0] 必须是 `sh`**：toybox 按 argv[0]
   选 applet，叫 `rsh` 会去跑 remote-shell applet 然后立刻退出（僵尸）。
2. 循环里不要再 exec `/system/bin/sh`（会转到 `u:r:oppo_shell:s0`），
   用 `. /data/local/tmp/rc2.cmd > out 2>&1` 在当前 shell 内 source。
3. **子进程的 stdout 写不进 /data/local/tmp**：exec 出的 toybox/id/ls 会转到
   `u:r:toolbox:s0`（非 permissive），写 shell_data_file 被拒且错误也一起丢。
   所以命令文件里只能用**内建命令**（echo/read/`>`/`<`），需要外部命令输出时
   只能先把它也设成 permissive（要再加一个节点覆盖 toolbox/oppo_shell 的 type）。

## 15. 路径 B（加载策略）进展与真正的拦路虎

### 15.1 已完成
- **拿到合法 live dump**：把伪节点 `next` 清零后（轮4 = 零写 `g_ebit_node`），
  内核导出的策略通过 libsepol 校验（`vers=30 types=3471 avtab=51854`）。
- **手工拼接位图**（避开 libsepol 重编码）：
  ebitmap 序列化格式 = `u32 mapunit(必64) + u32 highbit + u32 count(条目数)`，
  每条目 `u32 startbit(64 对齐) + u64 map`；highbit 读入时按 384 上取整。
  据此只替换 `policycaps`（offset 32）与 `permissive_map`（offset 44）两个位图，
  其余字节保持内核自己写的原样 → `/tmp/pc-kernel2.policy`（1023537 B），
  声明 `init(721)+toolbox(1196)+oppo_shell(1616)` permissive，pcaps 恢复 0,1,2,5。
- **安全加载的两步法**（关键）：
  1) `pwrite(/sys/fs/selinux/load, 1 字节, offset=1)`：`sel_write_load` 先做
     `avc_has_perm`（此时 init 已 permissive ⇒ 授权并**缓存进 AVC**），
     随后因 `*ppos != 0` 返回 EINVAL，不真的加载；
  2) 把 `permissive_map.node` 零写摘成 NULL（否则 `policydb_destroy` 会把伪页
     当 slab 节点 `kmem_cache_free` → 破坏/panic），再写真正镜像 —— 凭 AVC 缓存放行。

### 15.2 拦路虎：加载后系统 hang，被 watchdog 复位
`bootreason` 常为 `kernel_panic`，但 `/sys/fs/pstore/console-ramoops-0`
（**adb shell 可读！目录不可读、文件可读**）显示：
```
[ 121.8] hang_detect: hang_detect thread counts down 10:10, status 1.
[ 121.8] hang_detect: system_server found pid:1418.
（日志在 ~139s 处直接截断，随后 watchdog 复位）
```
即**不是**内核 oops，而是 system_server 被挂住 → Hang_Detect → 复位。
最可能的原因：我们那条 parked 的 PI 链（waiter 停在 ppoll、owner 卡在
`FUTEX_LOCK_PI`、owner 是伪页面里的假 task）在系统高负载下把 futex/pi 路径
拖死；也可能与 permissive 后 `avc_update_node(GRANT)` 的路径有关。
⇒ 下一步要么降低这条链的驻留时间/影响，要么换一种不长期 parked 的加载方式。

### 15.3 诊断通道（以后很有用）
`adb shell cat /sys/fs/pstore/console-ramoops-0` 直接可读，无需 root。

## 16. 收尾方案：把工具放进 /data/local/tmp（子进程不换域）

子进程拿不到 permissive 的根因是**系统的 domain_auto_trans 规则**（不是我们的方案）：
```
type_transition init shell_exec:process   -> oppo_shell
type_transition init toolbox_exec:process -> toolbox
（shell_data_file 无规则 ⇒ 保持 init）
```
于是把要用的二进制复制到 `/data/local/tmp`（标签变成 `shell_data_file`），
exec 后不换域 ⇒ 留在 `u:r:init:s0`（permissive）⇒ 子进程 stdout 也能写出来了。

实测（`build/gl-sh1-a64.so`，宏 `PMAP+PMQUICK+PMSHELL`）：
```
/data/local/tmp/toybox id
  uid=0(root) gid=0(root) groups=0(root),3009(readproc) context=u:r:init:s0
/data/local/tmp/toybox ls /data/system | head -3
  active_trigger.xml  appfrozen_config.xml  appops
/data/local/tmp/toybox cat /sys/fs/selinux/policy | wc -c
  1023501
```
注意：
- 副本名**必须叫 `toybox`**（toybox 按 `basename(argv[0])` 选 applet；叫 `tb` 会报
  `Unknown command /data/local/tmp/tb`）。
- 命令通道：`zzsh -c` 里用 `. /data/local/tmp/rc3.cmd > rc3.out 2>&1; : > rc3.cmd`
  轮询；**rc 文件用唯一名字**，多实例会互相清空。
- 到这里 SELinux 侧的目标闭环：init 域 permissive + root shell + 可用外部命令。

## 17. 路径 B / KSU 移交的最终结论
- 路径 B（`write(/sys/fs/selinux/load)`）：镜像本身没问题（我们用内核自己的 dump
  只改两个 ebitmap），加载路径也解决了（0 长度写预授权 AVC + 摘节点避免
  `policydb_destroy` free 伪页）；但**加载会让 system_server 挂住**（
  `console-ramoops` 里 `hang_detect: system_server found pid:1418`）→ watchdog 复位。
- 存档 `archive/cannon` 的结论一致：该内核族 `policydb_write` 被拒（-EINVAL），
  **策略注入在真机不可用**，他们最终也是 permissive-only。
- 把 root 交给 KSU 管理器需要 cannon（Redmi Note 9 5G，同 MT6853 但内核
  `4.14.186-perf-00243-...`）那份 ko；本机是 `4.14.186+`（OPPO C.05），
  vermagic 与结构偏移都不同（他们 `selinux_ss` policydb=ss+0x10，本机 ss+8），
  且无 C.05 内核源码可重建 ⇒ 不移交，保持 permissive-only。

## 18. 稳定化（2026-12-02）：审计洪泛 + 忙等 + 节点自洽

### 18.1 三个已证实的缺陷与修法
| # | 现象（证据） | 根因 | 修法 |
|---|---|---|---|
| A | `audit_lost=54158+`、`rate limit exceeded` 50+ 次 | 命令通道每秒 exec `sleep`（toolbox 域）对继承的 shell 域 fd 触发 `avc denied {use} tclass=fd` | 通道改 **FIFO + 内建 `read`/`eval`**，循环内零子进程 |
| B | `hold` 出现在无关驱动日志；`PM: suspend entry (s2idle)` 后 `hang_detect: system_server found pid:1419` → `wdk` 复位 | 4 处 `for(;;) bw_spin(1e8)` 常驻忙等，干扰挂起/hang_detect | 全部改纯 `ppoll(NULL,0,NULL,NULL)` 永久阻塞 |
| C | `permissive_map.node` 指向本进程页；进程死则悬垂 | 伪节点在用户页 | 轮4 改 **`node->next=0`**（链完全留在自己的页里）；"摘节点"改为 `GHOSTLOCK_PMAP_DETACH`，只给 load 实验 |

### 18.2 FIFO 命令协议（替代 rc.cmd 轮询）

> **SUPERSEDED（2026-12-13 注）**：FIFO 方案随后被 §19.2 推翻——`init` 建的 FIFO shell 打不开、
> shell 又没有 `mkfifo` 权限，两头堵；现在用的是 shell 预建的 `rc.cmd`/`rc.out` **普通文件**轮询。
> 本节只作历史记录，**不要照抄**。

```
启动: rm -f rc.fifo; mkfifo rc.fifo; : > rc.out; chmod 666 rc.fifo rc.out
循环: while :; do read -r c < rc.fifo; [ -z "$c" ] && continue; \
        eval "$c" >> rc.out 2>&1; echo __DONE__ >> rc.out; done
```
- 下发：`adb shell 'echo "id" > /data/local/tmp/rc.fifo'`（FIFO 0666，shell 可写）
- 取值：`adb shell 'cat /data/local/tmp/rc.out'`，以 `__DONE__` 结尾判定完成
- 无子进程 ⇒ 不再产生 toolbox 域的 fd 审计

### 18.3 看护信息落盘
helper（init 域）把关键状态写到 `/data/adb/gl/status.txt`（init 可写、shell 可读不到），
再由 root shell 通道 `cat` 转存到 `/data/local/tmp`。

### 18.4 退出安全（必须记住）
- 杀进程 ≠ 恢复：伪页一释放，`permissive_map.node` 变成悬垂指针。
- 唯一干净退出是**重启**；收尾请用 root 通道执行 `reboot`（或手动重启）。

## 19. 2026-12-03：复位归因 + 稳定化协议 + cred/域判定修正（Phase 2）

### 19.1 12-02 13:55 那次复位的真相
- 4 轮全部跑完、`ALL DONE` 后约 1s：`hang_detect: system_server found pid:1417` → wdk 复位；
  ramoops 里**没有** oops/BUG。与 §15.2 同型，说明 §18 只修掉了审计洪泛/忙等，
  **parked PI 链本身没修**（§18.4 也写着"唯一干净退出是重启"）。
- 那次运行本身是失败的：helper `ctx` 空、`uid=-34`、`rc.fifo` 是普通文件（78B）。
  普通文件上的 `read` 立刻 EOF ⇒ init 域热自旋；PMSHELL 段的拷贝/建 FIFO 全被拒。
- `RESULT permissive=0` 是壳域（1177）探针的结果，本来就该 EACCES，**不能当判据**。

### 19.2 代码改动（本轮）
| 项 | 内容 |
|---|---|
| 通道改轮询 | FIFO 两头堵（init 建的 FIFO shell 打不开、shell 又没 mkfifo 权限）⇒ 改 shell 预建 `rc.cmd`/`rc.out` 普通文件 + root 循环 `. rc.cmd > rc.out`，每 0.5s 一次；`chan_ok` 只看 `open(rc.cmd)` 是否成功 |
| 常驻默认 | `#if defined(PMAP) && !defined(NO_HOLD)` 末尾 `ppoll`；`GHOSTLOCK_PMEXEC` 退休 |
| 探针开关 | `[sp]` 系列 → `-DGHOSTLOCK_PROBES`，默认关（壳域探针没有判据意义） |
| helper 角色 | 由 `g_cur_delta`（轮号）决定，不再用 `geteuid()==0`（与 cred 交换竞争） |
| cred 校验 | 见 19.3：不能要求 uid==0；改用 `euid==0 && uid!=2000 && 能写 /data/adb` |
| 轮数可配 | `-DGHOSTLOCK_PMMAX=<n>`；p0=0 轮，p1 默认 4 |
| 构建 | `scripts/buildprof.sh p0|p1|p2|p3|p0s|o7`（DEFS 固化，避免漏宏） |
| 看护 | `scripts/vwatch.sh`：uptime/load/system_server pid/新增 hang_detect/高 CPU |

### 19.3 【重要】cred 接管成功，但 uid 不能用 ==0 判
- §3.3 的附带写 `child->__rb_parent_color = pc` 会把 **pc（= target-8）写进 cred+0**，
  覆盖 `usage` 和 `uid` 两个字段 ⇒ 读 `uid` 得到 `0xffffffxx`（本次 -51/-52）。
  **euid/fsuid（+20 起）不受影响，caps 也不受影响。**
- 所以之前"uid=-34 ⇒ cred 失败"的结论是错的：实测 helper `euid=0`、`caps=0x3fffffffff`。
- 域不能用 `/proc/self/attr/current` 判（init 读自己也可能 EACCES，且读数有竞争）；
  用 **`/data/adb` 写权限**判：`adb_err=0` ⇒ init 域（shell 必 EACCES）。
- `-DGHOSTLOCK_INITCRED_STATIC`（静态 `init_cred`）给到的是 **kernel 域**
  （`adb_err=13`）；要 init 域必须用 **PID1 的 real_cred 泄漏值**（`leak_init_cred`）。
- 判定证据（2026-12-03 00:15）：
  ```
  [i] initcred result=ffffffcd7ad92f00
  [pm] root helper: uid=-51 euid=0 ctx='' attr_err=0/0 n=13 caps=1 adb_err=0 cred_ok=1 ctx_ok=1
  [pm] policy dump from init: len=1023573      ← 全量 live policy，permissive 真的生效
  [pm] policycaps pre =0 0 0  post=0 0 0
  ```

### 19.4 o7 判据实验的教训（已重启一次）
把**标量**（0x1234）放进 `rb_right` 会 kernel panic：
```
Unable to handle kernel paging request at virtual address 00001244
pc : rb_erase_cached+0x11c/0x3dc   lr : rt_mutex_adjust_prio_chain+0x174/0x694
```
`rb_erase_cached` 把 `rb_right` 当节点指针去读 `+0x10`。⇒ **指针写的 V 必须是可读内核地址**，
别拿普通整数做判据。

### 19.5 验证记录
| 步骤 | profile | 结果 |
|---|---|---|
| V1 | p0（1 轮 cred） | `cred_ok=1 ctx_ok=1`（init+root）；5 分钟看护全绿 |
| V2 | p1（4 轮 PMAP，不 fork） | pcap `1 1 1 → 0 0 0`；helper 读到 1023573B 策略；5 分钟看护见 docs/stability-report.md |
| V3 | p2（4 轮 + 轮询通道） | `chan_ok=1`；通道回 `uid=0 … context=u:r:init:s0`；`ls /data/system` 正常；`wc -c </sys/fs/selinux/policy` = **1023501** |

看护细节与判据见 `docs/stability-report.md`。

### 19.6 复现手册（2026-12-03 起）
```sh
# 1) 通道文件必须先由 adb shell 建（0666 普通文件）
bash scripts/chan.sh prep
# 2) 构建 + 跑（p2 = 4 轮 + 通道；p1 = 只 4 轮；p0 = 只 cred）
bash scripts/buildprof.sh p2
SO=build/exploit/gl-p2-a64.so LOGNAME=gl-p2 bash scripts/devexp.sh run
# 3) 验证：应看到 cred_ok=1 ctx_ok=1 chan_ok=1，policy dump len=1023501
bash scripts/chan.sh check          # 期望 uid=0(root) … context=u:r:init:s0
bash scripts/chan.sh send '/data/local/tmp/toybox ls /data/system | /data/local/tmp/toybox head -3'
# 4) 看护 5 分钟；确认没复位再继续
SECS=300 bash scripts/vwatch.sh
```
坑：
- 通道里的外部命令**必须用 `/data/local/tmp/toybox <applet>`**；`/system/bin/*` 会转到
  toolbox/oppo_shell 域（非 permissive），输出写不出来。
- `/data/local/tmp/rc.fifo` 是早期 init 建的 FIFO，shell 连 unlink 都不行，**忽略它**，
  现在的通道是 `rc.cmd`/`rc.out` 普通文件。
- 每次运行都会留下常驻 parked 线程（伪页面保活），**不要 kill 进程**；清理只能重启。

## 20. 2026-12-03：管理器接管的最终结论 + 收口

### 20.1 漏洞成功判据（不要和管理器混为一谈）
已成功：任意内核写（`rb_erase` 8 字节、值可控）、任意内核读（策略全量 1023501B）、
cred 接管（euid=0 + `CapEff=0x3fffffffff` + init 域）。判据是**目标读回**（`perf_event_paranoid`
-1→0、init 侧能读全量 policy），**不是管理器是否加冕**——官方 KSU 在 4.14 上必然拒绝（§29）。

## 21. 2026-12-04：模块加载闸门定性 + 确定性 gl-load 链

- `finit_module` 的 EPERM 只有两个来源：`capable(CAP_SYS_MODULE)` 与 `modules_disabled`；
  验签信任锚是 `builtin_trusted_keys`；SELinux 另有两道门（file 标签 / self sid 的
  `module_load`）。⇒ 加载链 = init cred + init permissive + 替换 BTK。
- 确定性链：`ld` profile 六轮（PID1 real_cred 双槽 → highbit → policycaps → PMAP 节点 →
  BTK → helper），一次 boot 一条链。详见 [docs/c05-module-gate.md](docs/c05-module-gate.md)、
  [docs/stability-report.md](docs/stability-report.md)。
- 纪律：helper 加载后几十秒内取完证据，然后立刻 `reboot`（~85s 会触发 hang_detect）。

## 22. 2026-12-04 21:44：只读探针模块 glprobe（数据符号读取）

- 技巧：`slide = &printk - 0xffffff800813fed4`（只新增导入 `printk`），再加 static 地址
  读数据；不需要更多 `__kcrctab`，也不用改 .ko 字节，签名保持有效。
- 实测读到 8 个数据符号：`builtin_trusted_keys` 的值与同 boot 轮 5 日志里的 keyring 指针
  一致（BTK 替换落地的旁证）；`init_task.real_cred == &init_cred`、`modules_disabled=0`、
  `perf_event_paranoid=-1`、`pid_max=32768`。
- 详见 [docs/c05-probe-module.md](docs/c05-probe-module.md)；产物
  `build/c05/modules/probe/probe.ko`（62,135 B）。

## 23. 2026-12-04：设备符号 CRC 提取器

- `tools/extract-c05-symvers.py /tmp/vmlinux-c05.elf /tmp/c05-device.symvers`：
  修正 `.rela.dyn` 里被清零的未重定位指针，定位 `struct symsearch{start,stop,crcs}`，
  按索引配对 `__ksymtab*` 与 `__kcrctab*`。
- 产出 **11,367** 条导出（`__ksymtab` 6,525 + `__ksymtab_gpl` 4,842）；自检
  `printk=0x985558a1`、`module_layout=0xb5869efc` 与设备一致。
- 用途：任何第三方模块（v0.9.5 KSU、SukiSU）都按它重建 `__versions`。构建侧见
  [docs/c05-modvars.md](docs/c05-modvars.md)。

## 24. 2026-12-04 22:0x：KernelSU 内核侧在 C.05 加载成功

- 用 `ld` 六轮链（cred → init permissive → BTK 替换）加载 `kernelsu.ko`（3.1MB，内嵌 ksud，
  94 导入全是设备 CRC）→ `load ret=0`，`/proc/modules` 可见，设备未 panic。
- 内核日志确认：`sys_call_table @ 0xffffff8975b12000 (delta=0x96ca00000)`、
  `CFI absent; F1 disabled`、`hook-set mask 0x1` → `hooked nr 221 (sys_execve)`。
- 告警：`ksu_selinux: triple check failed`（只影响 sepolicy 注入，且本就延后到首次 GRANT_ROOT）；
  allowlist 首次 `-2`（目录已建，无白名单文件，预期）。
- 未验证：ksud/管理器联动、supercall（本轮只挂了 execve）。
- 结论：**自签模块 → KSU 内核侧**这条路在 C.05 上打通；但 v0.9.5 已停维护，
  下一步转向维护中的 KSU 分支适配（见 docs/c05-ksu-load.md §4）。

## 25. 2026-12-04 22:4x–23:1x：SukiSU 分支适配（符号层已收口，待上机）

- 上游 SukiSU-Ultra @ `1439545f`（维护中），替换停维护的 v0.9.5 端口。
- 产物：`ports/c05/sukisu/{build.sh,sign.py,c05-lkm.patch}`（补丁 34 文件 / 988 行，
  对 pristine HEAD 干跑 34/34 干净）+ 签名材料 `ports/c05/keys/`。
- 状态：**能编、能链、能签名、0 undefined**：`build/c05/modules/sukisu/kernelsu.ko`
  4,181,375 B，sha `a4984a3f…`，sig=1199；`__versions` 139 条 = 138 导入 + module_layout，
  全部设备 CRC；vermagic `4.14.186+ … modversions aarch64` 与设备一致。
- 符号层怎么收口的：新增 `kernel/compat/`（`lkm_shim.c` 20 个符号的 4.14 shim +
  kallsyms 转发、`c05_syscalls.c` 直接传参 syscall ABI、`c05_static_data.c` 数据符号
  static+slide、`c05_manager_stub.c`），并把 `hook/arm64/patch_memory.c` 重写成
  vmap 别名写（去掉 6 个拿不到的符号）；`__tracepoint_sys_enter` 按 FTRACE_SYSCALLS 门控。
- 两个关键结论仍成立（4.14 直接传参 ABI、数据符号只能 static+slide），
  另修掉 `sucompat.c`/`preinit.c` 直调 `ksu_syscall_table[nr]` 在表直挂下的自递归。
- 已知缺口（不阻塞）：`mntns_operations` 未定位（su global mount ns 降级）、
  `path_umount` 无 4.14 等价物（kernel_umount 降级）、manager/supercall 留阶段二。
- **真机已通过（2026-12-04 23:11，boot #9）**：`ld` 六轮链 + `init_module` →
  `load ret=0`，`/proc/modules` 见 `kernelsu 364544 0 - Live (O)`；
  `sys_call_table @ ffffff9ba4f12000`（delta 0x1b9be00000）sanity 通过，
  **221 execve / 281 execveat / 48 faccessat / 79 newfstatat / 147 setresuid 五个槽全部 hook**，
  hook 后 shell 命令照常（透传正常），无 panic。证据：`gl-sukisu-r1-kmsg.txt`（内核关键行摘录，
  已在历史 commit 里；当前工作区已移除，用 `git show HEAD:gl-sukisu-r1-kmsg.txt`），设备侧原始日志
  `/data/local/tmp/gl-load.log`），细节见 [docs/c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md) §6。
- 数据符号地址台账：[docs/c05-static-syms.md](docs/c05-static-syms.md)；
  符号层分组与缺口：[docs/c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md) §4。

## 26. 2026-12-05 00:0x：管理器识别/接管打通（boot #10–#14）

- 管理器（`com.sukisu.nova` v3.0.0 / 35000-6）已能识别并接管本 LKM：
  `Crowning manager: uid=10263`、`Found manager base.apk … is_manager: 1`；
  UI 显示 `Built-in / 工作中 / 4.14.186+ / Syscall Table Hook (tamper)`。
  钩子共 6 槽（221/281/48/79/147/142），其中 142 复刻 reboot magic 通道。
- 修掉两个被跳过环节引发的真问题：
  1. **seccomp**：4.14 无 action_cache，`libksud.so` 继承不到 `O_CLOEXEC` 的 driver fd，
     fallback 的 reboot magic 被 App seccomp 挡下（`blocked by seccomp`）。
     改法：execve/execveat 桥接里对 manager uid 在 **exec 前**装非 CLOEXEC fd。
  2. **SELinux**：策略无 `u:r:ksu` 域，`transive_to_domain()` 必失败、uid=0 但域停在
     `untrusted_app`。改法：`CONFIG_KSU_TABLE_HOOK` 下回退 `cached_init_sid`
     （加载链 PMAP 已把 init type 721 设 permissive）。
- 仍卡在 OPPO 侧：`grant_root` 一发生就触发 `OPLUS_KEVENT_RECORD: KEVENT_ROOT_EVENT`
  （uid 10263），`com.coloros.exsystemservice` 弹「安全警告」打断管理器，UI 仍报
  「获取 Root 失败」；且 late load 没走 init.rc，`/data/adb/ksu` 不存在 → ksud `Install`
  报 `/data/adb/ is not a regular directory`。
- 诊断设施：C.05 上 shell 读不了 dmesg，模块自带事件环 + `/proc/c05ksu` + 内核侧
  落盘 `/data/local/tmp/c05ksu.txt`（init 凭据写，shell 可读）。细节见
  [docs/c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md) §6.1。
- 补丁已重生成：`ports/c05/sukisu/c05-lkm.patch` 45 文件 / 1892 增，对 pristine HEAD 干净；
  产物 5,160,983 B（sha `a1ab200f…`）。

## 27. 2026-12-05 02:1x–03:1x：OPPO 内核 root 检测定位并摘除（boot #18–#22）

- C.05 内核里 ColorOS 给 sys_call_table 包了 `oplus_root_check`：比较 syscall 前后
  uid/gid，发现 uid→0 就 (a) `oplus_root_check_succ` 组 payload + kevent 给用户态
  （exsystemservice 弹「安全警告」），(b) `oplus_root_reboot` → `do_group_exit(9)`
  **SIGKILL 整个进程组**。内核日志实测 payload 里 `sys_call_number@@29` 就是我们
  GRANT_ROOT 的 ioctl。
- 摘除：`oplus_root_check_succ` 入口改 `mov w0,wzr; ret`；`oplus_root_reboot` 不能直接
  改 ret（它的调用点后面没有 epilogue，返回会掉进下一个函数、内核满核乱跑），要 patch
  调用点 `oplus_root_check+0xe0` → `b oplus_root_check+0x78`（`0x17ffffe6`）。
  新文件 `kernel/compat/c05_oplus.c`，仅 TABLE_HOOK 编译。
- 效果：弹窗消失、内核乱跑消失，ksud 能真正 `exec sh`（`exec ret=0 comm=sh`）。
- 剩余：libsu shell 握手仍 ~5ms 内失败（`Created process is not a shell`），root shell
  进程被 libsu release() 杀掉；exec 时 `fds=111`（0/1/2 都在）。下一步见
  [docs/c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md) §7 第 1 条。
- 补丁重生成：`ports/c05/sukisu/c05-lkm.patch` 47 文件，pritine HEAD 干跑干净。
- 另外：设备曾开「超级省电模式」+ 电量 8% 放电，导致加载链（时序敏感）连续失败；
  测试前需确认 `low_power=0` 且在充电。

## 28. 2026-12-05 13:0x–14:00：root shell 最后卡点定位（boot #23–#26）

- root `sh` 的 stdin 被换成 `/dev/null`：`sh read fd=0 ino=23 mode=020666`（char dev）
  立即 EOF；libsu 握手写的是管道 `ino=88878 mode=010600`（16B = `echo SHELL_TEST`）。
- exec 前（libksud 启动时）fd0/1/2 还是管道，说明是 ksud 自己（reset_std，
  arm64 上走 dup3）在 grant_root 之后、exec sh 之前替换的。
- 已在内核加 `dup3(24)` 钩子：uid==0 且字符设备→0/1/2 时直接吞掉（保持管道），
  另加 read/write/close/fcntl 埋点；该版本**未上机验证**（用户要求暂停）。
- 调试钩子都只在 CONFIG_KSU_TABLE_HOOK 下编译，定位完应移除 read/write/close
  这类热路径钩子。

## 29. 2026-12-05 21:4x：官方 KSU 管理器直接接管验证（结论：GKI-only，不行）

- 用 `ld` 六轮链把 v0.9.5 LKM 再加载一次（mask `0x11` = execve+prctl，让管理器 prctl 握手能到内核）：
  `load done=1 stage=4 ret=0`、`/proc/modules: kernelsu 86016 0 - Live (O)`、BTK 已换。
- 拉起官方管理器 `me.weishu.kernelsu` v0.9.5（11872）→ 界面直接 **「不支持 · KernelSU 现在只支持 GKI 内核」**，
  没有加冕、没有 allow root。
- 判读：官方 KSU 自 v0.9.x 起 GKI-only（apk 里有 `KernelVersion: `/` <GKI>` 判定），4.14 上不可能接管；
  不是内核侧的问题，是上游定位。**KSU 官方线到此为止**，`archive/ksu-v095/ko` 只留作 ABI 参考。
- 运维坑：本次 `ml-kmsg.txt` 导出失败（`dump_err=13 wrote=-1`，boot #8 是好的）→ 没有内核日志，只能看 UI；
  以后跑 KSU 线要先修 dump。证据 `gl-ksu-r1-load.txt`、`ksu-mgr-unsupported.png`；测完已 reboot。
- 详见 [docs/c05-ksu-load.md](docs/c05-ksu-load.md) §5。

## 30. 2026-12-05 21:4x：常驻 root 通道（glrd）+ 免重启重载调研

动机：每轮实验都要重跑漏洞链 + 重启，迭代太慢。目标是一个 boot 内保留 root 命令通道，
模块可以 rmmod/insmod 迭代。

### 30.1 已做（未上机验证）

- `exploit.c` 的 ld/MODLOAD helper 在加载 + 取证后，fork 一个 **init 域的普通用户态守护进程**
  轮询 `/data/local/tmp/glrd.cmd`，输出追加 `glrd.out`（文件 0666，shell 可写可读）；
  helper 自己继续 `ppoll` 保活 session keyring。`build/gl-load-a64.so` 已重编。
- `scripts/c05-rootd.sh`：把命令 base64 写进 `glrd.cmd`、等 `__DONE__`、回显 `glrd.out`；
  之后所有 root 操作（读 `/dev/kmsg`、insmod/rmmod、写受保护文件）都走它，**不必重跑漏洞链**。
- KSU 变体加载脚本（自动探测设备，跑完提示用 rootd 验证）——**从未入仓**，需要时按 `scripts/c05-sukisu-load.sh` 改。

### 30.2 免重启重载的可行性

| 依赖 | 现状 |
|---|---|
| 表项恢复 | KSU 端口 `ksu_syscall_hook_exit()` 已把 5 个 legacy + 2 个 supercall 表项写回，
  rmmod 不会留悬空表项 ⇒ 可 rmmod→insmod（未实测） |
| 同上（SukiSU） | SukiSU 的 `ksu_syscall_table_backend_exit()` 还是空实现 ⇒ rmmod 会悬空，需要在那边补 restore |
| 签名锚 | BTK 指向常驻进程持有的 keyring ⇒ 本 boot 内 insmod 新模块持续可用，不必重启 |
| permissive / PMAP | 不可逆，但**保留即可**（对加载有利），不用清 |
| keyring | 常驻 helper 持引用；rmmod 不影响 |

### 30.3 现场观察与事故

- boot #29（21:49 启动）：另一边 SukiSU 模块在 204s 加载，到 388s 仍存活（>180s 未触发
  之前记录的 ~85s `hang_detect`）⇒ **“加载必复位”不是必然**，之前多半是多次链累积。
- 事故：本轮我们的 `ld` 链撞在已加载 SukiSU 的 boot 上：`insmod` 返回 `-1/EEXIST(17)`，
  但链仍完成了 BTK 替换（同一把 c05-test 证书，暂不破）。
  ⇒ **一个 boot 只跑一条链；两个会话不要同时动这台设备。**
- 未验证：glrd 通道、rmmod→insmod 重载、加载后长时间存活。

### 30.4 实测（2026-12-05 22:0x，boot #30，hello.ko）

结论：**通道可用**，但踩了三个坑，已固化到脚本。

| 现象 | 说明 / 处置 |
|---|---|
| 通道子进程 | `glrd` 循环进程 uid=0、init 域，父进程是 `hold`；命令走 `glrd.cmd` → `glrd.out` |
| init 域**不能新建**文件 | helper 里 `open(..., O_CREAT)` 在 `/data/local/tmp` 返回 EACCES(13)，和 ml-kmsg dump 失败同一原因；**必须由 adb shell 预建** `glrd.cmd`/`glrd.out`（0666）与 `zzsh`/`toybox` 副本 |
| `/system/bin/*` 在 init 域执行是哑的 | `/system/bin/toybox echo` 无输出且 rc=0、`cat` rc=1；**只能用 `/data/local/tmp/toybox` 副本** |
| `cat /dev/kmsg` 卡死 | 该文件无 EOF，会把守护进程永久卡在管道里；必须 `toybox timeout 2 cat /dev/kmsg` 或 `head` |
| `rmmod hello` | ✅ 成功：`/proc/modules` 与 `/sys/module/hello` 都消失 |
| rmmod 后 `insmod hello.ko` | ❌ `File exists`（EEXIST）；内核侧原因待查（下次带 `timeout + dmesg` 看 `load_module` 打印） |

下一步：查 EEXIST（4.14 `find_module` 名字残留 / 模块状态 / 加载参数），通过后即可验证「本 boot 内 rmmod→insmod」
以及 KSU 的 mask 0x11 加载 + 加冕。

## 31. 2026-12-06 00:2x–00:4x：常驻 root 通道验证（结论：卡在 init permissive 失效）

### 31.1 做了什么

- `ld` 链加载**真实 hello.ko**（独立文件名 `c05hello.ko` + `stat` 大小校验后再 `cp` 成 `hello.ko`）：
  `[ml] img=60543`、`load done=1 stage=4 ret=0 err=0`；避免再被别的镜像覆盖。
- 预建 `glrd.cmd/glrd.out`（shell 0666）并 truncate，清理上一轮遗留命令（之前就是被遗留的
  `cat /dev/kmsg` 卡死通道）。
- 结果：`VERDICT ... chan_ok=1 shell_pid=8547` —— **fork 发生了**，但 pid 8547 是僵尸
  （`State: Z`，`u:r:init:s0`），即 `execve /data/local/tmp/zzsh` 失败；`glrd` 分支也没有起来。

### 31.2 根因证据（init permissive 没生效）

| 证据 | 含义 |
|---|---|
| `[ml] kmsg=524225 dump_err=13 wrote=-1` | helper 在 `/data/local/tmp` **新建**文件 EACCES(13) |
| `[pm] policy dump from init: len=-1` / `probe[3] policy=-13` | init 域读 `/sys/fs/selinux/policy` 被拒 |
| 子进程 exec 变僵尸 + 文件建不出来 | shell_data_file 的 create/execute 都被拒 ⇒ init 不是 permissive |

对比：12-04 boot #8 的 probe 链同类操作（写 `ml-kmsg.txt`、读数据符号）是成功的；
**这是 12-05 之后 `exploit.c` 多次修改引入的回归**，不是通道设计问题。

### 31.3 结论与下一步

- 常驻 root 通道的机制已验证到「fork 成功」这一步；要让 daemon 真正跑起来，必须先恢复
  init permissive。
- 最小修复顺序：（1）在链里加 permissive 自检（写测试文件 + 读 policy，失败直接报错）；
  （2）核对 `permissive_map` 的两处写（`ss+0x1c0` policycaps / `ss+0x1c8` 高 32 位，type 721）；
  （3）若仍不行，退路：通道文件改放 `/data/adb/gl`（helper 已在里面写过 `modself.txt`，证明 init
  可写），daemon 改 exec `/system/bin/sh`（system_file）。
- 旧版 KSU 线按用户要求停止，只保留 `archive/ksu-v095/ko` 作 ABI 参考。
- 产物：`gl-fin.log`（本次链日志）。

## 32. 2026-12-06：KSU 线归档，主线只留 SukiSU

- 按决定，旧版 KSU（v0.9.5 表直挂）整条线归档：源码/脚本/证据移到
  [archive/ksu-v095/](archive/ksu-v095/)，`docs/c05-ksu-load.md` 只保留历史记录。
- 归档原因：官方 KSU 自 v0.9.x 起 GKI-only，4.14 上管理器拒绝加冕；内核侧端口只作
  ABI/机制参考（4.14 直接传参 syscall、table hook、prctl supercall 通道）。
- 主线：SukiSU-Ultra（docs/c05-sukisu-lkm.md）。**本会话暂停设备实验**，
  等另一边完成 SukiSU 可用性检查，避免线程冲突。

## 33. 2026-12-06 01:0x–02:1x：SukiSU 主线打通 root（ColorOS stdio 锁定位 + app 级 su 可用）

### 33.1 关键发现：ColorOS 锁的是「root 进程 exec 系统分区二进制」

- 管理器 libsu 起 `debug su` → ksud `grant_root ret=0` → exec `/system/bin/sh`；
  **execve 返回的瞬间（仍在内核）** fd0/1/2 以及进程内其它 fd 全变成同一个 `/dev/null`
  （app 命名空间 ino 23，即 ksud 启动时 linker 打开的那个 file），fd3 被关：
  `post ret=0 fd0=23/20666 s=23/20666,...`，而 exec 前 `save chk` 三个 fd 都是管道（三个不同 struct file）。
- 用**字节完全相同的副本**（`/data/adb/sh`）exec → `post fd0=<pipe>/10600`，stdio 保留；
  `/system/bin/id`、`/system/bin/cat` 同样被锁，换 `/data/adb/<name>` 副本即恢复。
- 排除：ksud `reset_std()`、OPPO rootguard（只做 kevent+杀进程组）、内核自开 `/dev/null`
  （设备 vmlinux 无 `/dev/null` 字符串，exec 路径无 vendor `fd_install`）。

### 33.2 落地实现（内核侧，已上机）

- `kernel/compat/c05_debug.c`：init 把 `/data/local/tmp/{ksud,sh,sysbin/id}` 复制到
  **root-only `/data/adb/`**（`ksud`/`sh`/`id`）；复制前后 `override_creds(ksu_cred)`（否则 shell 域
  SELinux 拒，`err -13`）；每次强制重拷保证 0755（修 sucompat exec `EACCES`）。
  另建 `/data/adb/ksu`、`/data/adb/ksu/bin`（allowlist 落盘前提）与 `/data/adb` 软链农场（`links.txt`）。
- `kernel/hook/syscall_event_bridge.c`：uid==0 的 `sh` exec 改写为 `/data/adb/sh` 并记录 root shell pid；
  **只在该 root shell 及其子孙**里把 `/system|/vendor|/system_ext|/product|/apex|/odm` 路径改写成
  `/data/adb/<basename>`。全局改写会带崩系统服务（`IPackageManager DeadObjectException`），已收敛。
- 结果：libsu 握手通过（`Created process is not a shell` 消失）；管理器 `Built-in / 工作中 / Syscall Table Hook (tamper)`，
  `install result: true`；`Syscall Table Hook` 6 站（execve/execveat/faccessat/newfstatat/setresuid/reboot）。

### 33.3 app 级 root

- sucompat 拦 `/system/bin/su` → exec `/data/adb/ksud`；错误从 `127`（not found）变成 `126`（EACCES）
  证明拦截生效，EACCES 源于 ksud 无可执行位（已修）。
- **用户侧确认 MT 管理器（uid 10250）已拿到 root**。

### 33.4 未决 / 下一步

- 软链是否也被锁：`/data/adb/shl -> /system/bin/sh` 已建，等 root shell 里执行后看 `post fd0` 定论；
  可行则后续全部用软链（零复制、无版本漂移）。
- allowlist 跨 boot 落盘：`/data/adb/ksu/.allowlist`（目录已补建；`allowlist save` 已加打点）。
- 管理器「超级用户」列表加载不出来：与 allowlist/sulogd/命令改写相关，待用 ring + logcat 定位。
- 热重载（rmmod+insmod，免重启换模块）由另一边跟进，本线不做。
- 未提交前产物：`build/c05/modules/sukisu/kernelsu.ko`（5,349,479 B / 见提交）、
  `ports/c05/sukisu/c05-lkm.patch`、`docs/c05-sukisu-lkm.md §6.3`。

## 34. 2026-12-06 02:1x：热重载线（暂停）——代码就绪未上机；重启归因

### 34.1 上机纪律（重要，来自另一边的经验）

- **uptime 下限 470s**：低于它链不稳定（实测 287/302s fire 后 panic）。
- 上限 550s **只对“已经跑过链、设备有残留状态”的 boot 有意义**；干净 boot（本 boot 没操作过设备）
  没有上限，只要 ≥470s 且空闲即可 fire，不要为了卡窗口白白重启。
- 一次 boot 只跑一条链；**两条线不能同时在同一台设备上跑**（同 boot 双链会互相打崩，见 34.2）。

### 34.2 本轮重启归因（`ro.boot.bootreason` 可查）

| 时间 | 性质 | 归因 |
|---|---|---|
| 00:38 | 手动 | 我：清掉误加载的 SukiSU 状态 + 卡死通道 |
| ~00:57 | 手动 | 我：hello 加载测试后收尾 |
| ~02:01 | 被动 | 不是我方（另一边收尾窗口，他们 02:04 提交） |
| ~02:08–02:09 | **被动 kernel_panic** | v1 fire 链后 30–60s |
| ~02:14 | **被动 kernel_panic** | v2 fire 链后 ~30s |

- 判读：两次 panic 都紧跟 fire；v1 日志里 `CMP_REQUEUE_PI errno=35(EDEADLK)`、
  `WAIT_REQUEUE_PI errno=110(ETIMEDOUT)`，回合没武装好。
- 同时段另一边仍在活动（02:01 复位 + 02:04 提交），**同 boot 双链冲突**是最可能的放大器；
  另外两次 fire 都在 uptime 287/302s，没按 470–550s 窗口。

### 34.3 热重载（代码进度，未上机验证）

定义：同一 boot 内 `rmmod kernelsu` → `insmod 新 ko`，内核不重启（**不是热重启**）。
两个前置：① 模块 exit 恢复 `sys_call_table`；② 链留下的 keyring/BTK 常驻（新模块签名继续有效）。

- `kernel/hook/arm64/syscall_hook.c`：新增 `ksu_syscall_table_restore_all()`（tracked 表项全部 unhook）；
- `kernel/hook/arm64/table_backend.c`：`ksu_syscall_table_backend_exit()` 从空实现改为调用 restore；
- `kernel/core/init.c`：`kernelsu_exit()` 开头先 restore，再 `synchronize_rcu()`；
- 重编：`build/c05/modules/sukisu/kernelsu.ko` 5,351,031 B / sha `f00f5ebf…`（未上机）；
- 补丁重生成：`ports/c05/sukisu/c05-lkm.patch`（49 文件 / 3922 行，含上述恢复逻辑）。
- root 通道侧：`exploit.c` 的 glrd fork 增加逐步 rc/errno 落盘
  （`/data/local/tmp/glrd-diag.txt`，由 shell 预建 0666），用于定位之前 exec 变僵尸的原因；
  `build/gl-load-a64.so` 已重编（未验证）。

### 34.4 当前状态

- **所有设备实验已停止**，后台无脚本在跑；本节与补丁一起提交。
- 恢复条件：另一边确认停止 + 设备 uptime 落在 470–550s 窗口。

## 35. 2026-12-06 02:3x：SukiSU 进度存档，交接给热重载线

### 35.1 已提交

- `849d35a` feat(c05/sukisu)：root shell 打通——ColorOS stdio 锁定位 + `/data/adb` helpers +
  exec 路径改写（补丁 48 文件 / 3888 行，文档 §6.3、本文 §33）。
- `0dd9999` chore(c05)（对方）：热重载代码存档 + 上机纪律 + 重启归因（补丁 49 文件 / 3922 行）。
- 共享 worktree `/tmp/sukisu-c05-lkm`（HEAD 仍是上游 `5ceb2b83`）当前 49 文件改动 = 两条线合并后的状态；
  `build/c05/modules/sukisu/kernelsu.ko` 会被任一方 `build.sh build` 覆盖（**注意别拿错产物**）。

### 35.2 已验证（可在真机复现，详见 docs/c05-sukisu-lkm.md §6.3）

1. 管理器：`Built-in / 工作中 / Syscall Table Hook (tamper)`，6 站表钩
   （execve/execveat/faccessat/newfstatat/setresuid/reboot），`install result: true`。
2. libsu root shell 握手通过（`Created process is not a shell` 消失）——
   因为 root sh exec 的是 `/data/adb/sh`；证据：`post ret=0 fd0=<pipe>/10600`。
3. app 级 root：sucompat 拦 `/system/bin/su` → `/data/adb/ksud`；用户侧确认 MT 管理器拿到 root。
   （EACCES 期的原因是 ksud 无可执行位，已改为每次强制重拷 0755。）
4. ColorOS 规则：root 进程 exec **系统分区**二进制时，execve 返回前 0/1/2 及进程内其它 fd
   被换成同一个 `/dev/null`（app 命名空间 ino 23）；**换成 `/data` 下副本即恢复管道**。
   设备 vmlinux 无 `/dev/null` 字符串、exec 路径无 vendor `fd_install`（不是内核自开）。

### 35.3 待验证清单（谁接手就按这个跑，一次加载可拿 1–3 项）

1. 软链规则：`/data/adb/shl -> /system/bin/sh` 已由模块 init 创建；root shell 里 exec 后看
   ring `exec uid=0 path=/data/adb/shl` 的 `post ret=0 fd0=`：
   管道 ⇒ 可全用软链；`23/020666` ⇒ 只能真实副本。
2. allowlist 落盘：授权后 root shell `ls -l /data/adb/ksu/.allowlist`；ring 里看
   `allowlist save: ok off=`；再重启加载确认授权仍存。
3. 超级用户列表加载：开页面 dump UI + 同时抓 ring 里 root shell exec 的系统命令
   （缺 `/data/adb/<cmd>` 的命令会退回系统路径被锁 stdio → 输出丢失，需补副本/软链）。
4. 收尾：删内核 `c05_auto_allow("bin.mt.plus")` 后门；最终版确认表钩仍 6 站、无热路径调试钩子。

> **状态（2026-12-13）**：第 2 项 allowlist 跨 boot 已于 2026-12-10 实测通过（ring
> `allowlist file: present size=2360`、`allowlist version: 4`）；第 3 项用户列表已于 2026-12-06
> 打通；第 4 项后门已删（§41.1）。第 1 项"软链结论"随清理回退，统一用真实副本（主文档 §12.3）。
> 取证判据见 [docs/verification.md](docs/verification.md) CAP-23/CAP-24。

### 35.4 上机纪律（血泪）

- **同一台设备不能两边同时跑链**：症状是链日志 `CMP_REQUEUE_PI ret=-1 errno=35` 连续 6 轮 +
  设备被 `hang_detect` 复位；2026-12-06 01:55–02:25 连挂 3 次即此因。
- 加载前确认 `grep -c kernelsu /proc/modules` = 0、`sys.boot_completed`=1、uptime 470–550s、
  电量充足；加载后尽快取证（BTK 指向我们的 keyring）。
- adb 无线端口每次重启都会变：`scripts/adbfind.py <host>`；`adb disconnect` 清掉 offline 旧条目。
- 热重载就绪后：一次成功加载即可完成本节 1–3 项，改模块用热重载，不必再"重启 + 等 470s"。

### 35.5 停手声明

2026-12-06 02:25 起本线**不再操作设备 / 构建 / 共享 worktree**，等用户发话再接手。

## 36. 2026-12-06 03:0x：热重载阶段交接（通道诊断 + 模块加载 panic 归因）

### 36.1 目标与定义

热重载 = **同一 boot 内 `rmmod kernelsu` → `insmod 新 ko`**，内核不重启（不是热重启）。
前置：① 模块 exit 恢复 `sys_call_table`；② 链留下的 keyring/BTK 常驻让新模块签名继续有效；
③ 有一个能在 boot 内执行 rmmod/insmod 的 root 通道。

### 36.2 已实现（代码）

- SukiSU：`ksu_syscall_table_restore_all()`（tracked 表项全部 unhook）
  + `ksu_syscall_table_backend_exit()` 实现 + `kernelsu_exit()` 开头调用（带 `synchronize_rcu()`）。
  补丁：`ports/c05/sukisu/c05-lkm.patch`（49 文件 / 3922 行，dry-run 干净）；
  模块：`build/c05/modules/sukisu/kernelsu.ko` 5,351,031 B / sha `f00f5ebf…`（未上机验证恢复逻辑）。
- exploit：glrd 通道诊断版——每条 fork/exec 的 rc/errno 落 `/data/local/tmp/glrd-diag.txt`；
  daemon 首行 `echo BOOT >> glrd-diag.txt`、stdio 重定向到 `/data/local/tmp/glrd-sh.log`；
  链的 hold 进程 stderr 落 `/data/local/tmp/hold.out`。构建：`build/gl-load-a64.so`（49,808 B）。

### 36.3 实测结论

| 项 | 结果 |
|---|---|
| 干净 boot + uptime 470s 单链 hello | ✅ `load done=1 stage=4 ret=0 err=0` |
| 通道 fork/exec | ✅ fork=pid、exec 无 errno |
| 通道 daemon | ❌ 启动即 `exit 0`（zombie `[zzsh]`、`/proc/<pid>/stat` exit_code=0）；已加 BOOT/stderr 诊断待看 |
| 链加载 5.35MB SukiSU 模块 | ❌ 6 轮全过、BTK 换好、`[m] set root flag` 后 kernel panic（`init_module` 阶段） |
| 同 boot 第二条链 | ❌ 必 panic（纪律再次确认：一 boot 一链） |
| panic 重启后 adb | adbd 常为 `stopped`，需解锁屏幕 / 重开无线调试 |

判读：
- 链本身没问题（hello 可稳定加载）；**panic 出在加载 SukiSU 模块这一步**；
- 另一边 5,349,479 B 的模块能加载，我们的 5,351,031 B 版本（含 exit 恢复改动）在 load 阶段崩，
  需要 A/B：用 `849d35a` 的补丁重建“原版”模块对比，必要时 bisect 三处 exit 修改；
- 通道 daemon 退出属于用户态问题，与模块无关，已有 BOOT/stderr 诊断。

### 36.4 恢复后的执行顺序

1. 单链 hello（`archive/hotreload/c05-hotreload-diag.sh`）→ 读 `glrd-diag.txt` / `glrd-sh.log` / `hold.out`，
   定位 daemon 为什么立刻 exit；
2. 通道内 `rmmod hello` → `insmod /data/local/tmp/hello.ko`，验证热重载机制本身（hello 有 module_exit）；
3. 通道内 `insmod /data/local/tmp/c05sukisu.ko`，把「模块加载 panic」与链/通道彻底分开；
4. 若模块 panic：用 `849d35a` 的补丁重建原版模块 A/B；再 bisect 三处 exit 修改。

### 36.5 纪律（更新）

- uptime 下限 470s；上限只对“本 boot 已经跑过链”的脏状态有意义；
- 一 boot 一链；两条线不能同时跑；
- panic 重启后先确认 `init.svc.adbd`/无线调试，再继续。

### 36.6 现场

- 本轮 `archive/hotreload/c05-hotreload-diag.sh` 在跑（等 470s 单链 hello + 诊断；结果另记）。
- 未提交前产物：`build/c05/modules/sukisu/kernelsu.ko`、`build/gl-load-a64.so`（gitignore）。

### 36.7 2026-12-06 03:0x 补测：通道成败取决于 init permissive 是否落地

同一套 `.so`（含 BOOT/stderr 诊断）在两个干净 boot 上的对照：

| boot | 链 | dump_err | 通道 | 判读 |
|---|---|---|---|---|
| 02:53（uptime 470） | hello `load done ret=0` | `dump_err=0` | fork/exec 成功，diag 有 `open_zzsh=10` 等 | **permissive 落地**；通道文件写入正常，但 daemon 仍 exit 0（待查） |
| 03:03（uptime 471） | hello `load done ret=0` | `dump_err=13` | diag/sh.log/out 全 0 字节 | **permissive 未落地**：init 域写 `/data/local/tmp` 被拒，通道文件/BOOT 全失败 |

结论：

1. 链 + hello 模块加载本身在两个 boot 都成功（`ret=0`），加载阶段 panic 只发生在 **5.35MB SukiSU 模块**；
2. 通道能否工作取决于链的 PMAP permissive 是否真的落地（表现为 `dump_err=0` vs `13`）——这是时序敏感的，
   需要**在链末尾加自检**（写测试文件），失败就别往下走；
3. 即使 permissive 未落地，init 仍能写 `/data/adb/gl`（`prep=... adb=0` 一直成立）——通道可以改放
   `/data/adb/gl`（cmd/out/sh.log/zzsh 都放那里，chmod 0666/0755），绕开 `/data/local/tmp` 的 SELinux 拒绝；
4. daemon exit 0 的原因还没定位（permissive 落地那轮里 BOOT/stderr 也没来得及看/已加诊断）。

下一步（按优先级）：

1. 把通道文件与 zzsh/toybox 改放 `/data/adb/gl`，daemon 也在那里 exec；
2. 链末尾加 permissive 自检（`open(/data/adb/gl/probe, O_CREAT)` + 写一行），失败则 `g_ml_done=-2` 不加载模块；
3. 用 `/data/adb/gl` 通道验证 hello `rmmod→insmod`；
4. 单独测 SukiSU 模块加载：通道 `insmod /data/local/tmp/c05sukisu.ko`（不经链），定位 panic；
5. 若 SukiSU 模块崩：用 `849d35a` 补丁重建原版模块 A/B。

## 37. 2026-12-06 03:3x：内核域模块通道 glrd（/proc 方案失败 → 文件轮询）

背景：helper 线程内的 cmd loop 在两次测试中都没跑到（日志无 `[glrd]`、线程全在 ppoll/futex），
且 shell 通道依赖 permissive。于是改成**模块自己当通道**。

### 37.1 v1：/proc/glrd + call_usermodehelper（不可用）

- `glrd.ko` 建 `/proc/glrd`（0666），写 `insmod <path>` / `rmmod <name>`，workqueue 里
  调 `call_usermodehelper(/system/bin/toybox insmod ...)`，读回 `last/ret/done`。
- 产物 178,335 B / sha `e04741b9…`；链加载成功（`/proc/modules: glrd`），
  但 adb shell 访问 `/proc/glrd` 被 **SELinux 拒**（`ls/cat: Permission denied`），客户端无法用。

### 37.2 v2：内核线程轮询文件（当前方案）

- 去掉 proc；`INIT_DELAYED_WORK` 每 200ms `filp_open/kernel_read` `/data/local/tmp/glrd.cmd`，
  执行后用 `kernel_write` 追加 `/data/local/tmp/glrd.out`，再 `O_TRUNC` 清空 cmd；
  启动时写 `/data/local/tmp/glrd-ready` 证明内核域可写（供 shell 检查）。
- 产物 170,183 B / sha `a9ed9ac7…`；依赖的 `filp_open/kernel_read/kernel_write/vfs_truncate/
  call_usermodehelper` 全部在设备导出表里。
- 客户端：shell 用「写 `.tmp` 再 `mv` 成 `glrd.cmd`」保证原子；等 `--END--` 计数增长。
- 脚本：`archive/hotreload/c05-glrd-test.sh`（链加载 glrd → ready 标记 → UMH touch → hello insmod/rmmod/insmod → 可选 SukiSU）。

### 37.3 注意

- **`adb pull` 必须带 `-s`**：之前测试脚本漏了导致误报 CHAIN-FAILED（实际 `load done ret=0`）。
  已修 `archive/hotreload/c05-glrd-test.sh` / `archive/hotreload/c05-hotreload.sh`（2026-12-13 更正路径）。
- 当前测试：glrd v2 已在后台跑（重启后等 470s 单链）。

### 37.4 v2 实测（2026-12-06 03:44，uptime 472）

- 链加载 glrd v2 成功（`load done ret=0`，模块名 `glrd` 在 /proc/modules）。
- 但 `/data/local/tmp/glrd-ready` **没有被创建**，`glrd.out` 也不存在 ⇒ **内核域（kworker）写
  /data/local/tmp 被 SELinux 拒**；`/proc/glrd` 在 v2 里已移除（v1 时 shell 也读不了）。
- 结论：内核线程直接读写普通文件这条路不通，需要换一种「客户端可触发、结果可回传」的接口。

### 37.5 下一方案：prctl syscall 通道（像 KernelSU 那样）

- 模块 patch `sys_call_table[167]`（prctl），MAGIC 调用：
  `prctl(MAGIC, 1, path)` = insmod、`prctl(MAGIC, 2, name)` = rmmod、`prctl(MAGIC, 3)` = probe；
  返回值直接回传结果；执行仍用 `call_usermodehelper(toybox ...)`。
- 客户端：编译一个极小的 aarch64 二进制 `glc`（只调 prctl），shell 可直接执行（shell 域 exec
  shell_data_file 允许），**不需要任何文件写权限**。
- 需要：模块算 slide（`&printk - 0xffffff800813fed4`）、`sys_call_table` 用静态 0xffffff8009112000 + slide、
  vmap 别名写表项（KSU 端口同法）；客户端用 clang bionic sysroot 编译。
- 这是目前最稳的通道形态（KernelSU 自身就用 prctl 与管理器通信）。

## 38. 2026-12-06 03:5x：glrd v3（prctl syscall 通道）实测

### 38.1 结果

| 步骤 | 结果 |
|---|---|
| 链加载 glrd v3（prctl patch） | ✅ `load done ret=0`，模块 `glrd` 在 /proc/modules |
| `glc probe` | ✅ `ret=196609`（0x00030001）⇒ prctl 通道生效 |
| `glc insmod /data/local/tmp/c05hello.ko` | ❌ `ret=256`（UMH 子进程 exit 1），hello 未加载 |
| `glc rmmod hello` | ❌ `ret=256` |
| 热重载 | ❌ 未发生（insmod 未成功） |

产物：`build/c05/modules/glrd/glrd.ko` 175,943 B / sha `26b98a5a…`；
`build/c05/glc/glc` 2,320 B / sha `37b1708f…`（静态 freestanding，设备上可执行）。

### 38.2 判读

- prctl 通道本身通了（probe 返回版本号），说明 patch/客户端/返回值都正确；
- `call_usermodehelper` 也执行了（拿到子进程退出码 256=exit 1），但 toybox insmod 失败；
- 失败点候选：① UMH 进程在 **kernel 域**，`finit_module` 的 SELinux 检查/读 `/data/local/tmp`
  （shell_data_file）被拒；② toybox insmod 参数/路径问题（可能性低）。

### 38.3 另一条线索（待补测）

- 03:49 那次 boot 的链日志 `dump_err=0`（permissive 生效），但 `[glrd] cmd loop ready` 依旧没出现；
  `.so` 确认包含该字符串（sha `8342f90…` 本地/设备一致）。说明 helper 的 cmd loop 调用点仍有问题，
  需要下一步在 `ml_cmd_loop` 开头加「不依赖日志」的标记（例如先建 `/data/local/tmp` 文件）来定位。

### 38.4 下一步（优先级）

1. 让 UMH 失败可观测：`call_usermodehelper` 改用 `toybox sh -c '... 2>/data/adb/gl/umh.err'`，
   或让模块把 UMH 退出码/errno 通过 prctl 返回值分档（现只有 wait status）；
2. 给 kernel 域也设 permissive（PMAP 需要 kernel type 值；可从 policy dump 取），
   或把 UMH 目标换成 init 域可执行、且 SELinux 允许的路径；
3. 回到 helper cmd loop 线：在 `ml_cmd_loop` 入口写 `/data/local/tmp/glrd-cmdloop` 标记，
   确认它是否真的被执行；若被优化/提前返回，调整调用点。

## 39. 2026-12-06 04:0x：热重载线暂停存档

- 完整交接（状态/已验证/未解决/坑/产物/恢复步骤）见
  [docs/c05-hotreload-archive.md](docs/c05-hotreload-archive.md)。
- 一句话：链加载 ✅、prctl 通道 ✅（`glc probe` 返回版本）、**UMH insmod ❌（ret=256）**，热重载尚未成功。
- 最后一次设备状态：glrd v3 已加载 + 链 parked，存档时已重启清理。

## 40. 2026-12-06 04:5x：应用列表专项一轮（上机失败，暂停待重试）

### 40.1 本轮改了什么（我方线，不含热重载代码）

管理器源码（`/tmp/sukisu-mine/manager`）确认：「应用列表」与「超级用户」同源 ——
`SuperUserRepositoryImpl.getAppList()` → `scanAppList()` → libsu `RootService.bindOrTask` →
`IKsuInterface.getPackages()`；「超级用户」页 `SuperUserViewModel` 也调 `getAppList()`。
libsu 6.0.0 起 root 进程的命令是 root shell 里
`(CLASSPATH=<cache>/main.jar /system/bin/app_process64 -Xnoimage-dex2oat --nice-name=… /system/bin RootServerMain …)&`
⇒ **root shell exec 的是系统分区二进制 `/system/bin/app_process64`**，被 ColorOS 锁 stdio 后
root 服务的 binder 回传起不来，列表为空。

改动（`/tmp/sukisu-mine`）：
1. `kernel/hook/syscall_event_bridge.c`：root shell 追踪由「单个 `c05_root_sh_pid`」改为
   `c05_root_sh_pids[8]` 环形登记 + `c05_in_root_shell()` 上溯 16 层；理由：管理器 libsu shell
   会被 MT 后开的 su shell 顶掉，旧代码会让先开的 shell 子树失去改写能力。
2. `kernel/compat/c05_debug.c`：新增 `/data/adb/bin/` helper —— toybox 副本
   + applet 相对软链（读 `/data/local/tmp/applets.txt`）+ 静态副本
   `app_process64/app_process/sh/toolbox/cmd/dumpsys/logcat/am/pm/settings`（+ `getprop`→toolbox）；
   `c05_copy_file()` 改返回 errno；新增 `c05_unlink_call`（kallsyms 有 `sys_unlinkat`）、`c05_link_to`。
3. `c05_rewrite_to_copy()`：优先 `/data/adb/bin/<basename>`，再回退旧 `/data/adb/<basename>`，未命中打 `no copy for %s`。
4. 打点：`track sh pid=`、`bin: ok/fail`、`allowlist file: present size=`，`post ret=` 行加 pid。

构建：`SUKISU_WORK=/tmp/sukisu-mine bash ports/c05/sukisu/build.sh build` →
`build/c05/modules/sukisu/kernelsu.ko` **5,364,111 B / sha `3b1271c9…` / sig=1199**（产物 gitignored，不入库）。
补丁重生成：`ports/c05/sukisu/c05-lkm.patch` **47 文件 / 4104 行**，干净树 `patch -p1 --dry-run` 全绿；
**不含** `restore_all/backend_exit` 热重载实现（对方线见 `a4ad464` 与 `docs/c05-hotreload-archive.md`）。

### 40.2 上机结果：链失败，无证据

- 04:54 暂存：停管理器、`/data/local/tmp/c05ksu.txt` 预建 0666、`applets.txt` 171 行、确认 `ksud`。
- 04:55 单链 fire（`CHAIN=/tmp/chainbuild/gl-good-a64.so`）。
- 04:55:17 `persist.sys.boot.reason.history` 新增 `kernel_panic`（上一条 04:33），设备复位。
- 复位后：`hello.ko` 仍 5,351,031 B/02:08、设备侧 `gl-load.log` 仍 04:16、`c05ksu.txt` 0 字节
  ⇒ push 的 ko 与链日志被 ext4 日志回滚吃掉，**本轮没有任何可用证据**；`/proc/modules` 无 kernelsu。
- 判读：与之前多次一致的链自身失败（~50%）；这次连"卡在哪一轮"都没有，不能归因到新代码。
  用户指示先停，不再跑链。

### 40.3 现场与恢复步骤

- 设备：无线 adb 端口变了（boot 后 `192.168.1.3:35425`，server 5039；旧的 46888 是 offline 残留，
  用 `adb disconnect` 清掉），`scripts/adbfind.py 192.168.1.3` 可重新发现。
- 恢复：uptime ≥470s、`sys.boot_completed=1`、`kernelsu`=0 →
  `CHAIN=/tmp/chainbuild/gl-good-a64.so ADB_PORT=5039 bash scripts/c05-sukisu-load.sh`（一次 boot 一条链）。
- 待办不变：docs §7 的 1–4 项（应用列表取证、软链结论、allowlist 持久化、删 `c05_auto_allow` 后门）。
- 本轮新增的取证前提（记住）：**必须先由 shell 预建 `/data/local/tmp/c05ksu.txt` 0666**，
  否则内核用 init cred 落盘的文件 adb shell 拉不动（`Permission denied`）；`gl-load.log` 同理由 shell 侧生成。

## 41. 2026-12-06 05:0x：收尾清理（P1）完成——删后门/死钩子/stdio hack/临时依赖

### 41.1 内核侧清理（在 `/tmp/sukisu-mine`，重生成补丁）

- 删验证后门：`c05_auto_allow("bin.mt.plus")` + `c05_uid_of_pkg()`（授权只走管理器 ioctl）；
- 删死调试钩子：`ksu_hook_c05_{read,write,close,openat,dup3,dup,fcntl}` 及 `syscall_event_bridge.h` 声明
  （这些钩子从未注册进表，纯遗留；顺带删硬编码 uid `10263` 的判断）；
- 删 stdio save/restore hack：`c05_save_stdio/c05_restore_stdio/c05_raw_dup3/C05_STDIO_SAVE_BASE`
  （恢复只由死掉的 read 钩子触发 ⇒ 每次 root sh exec 泄漏 3 个高位 fd）；
- 删 `/data/local/tmp` 运行时依赖：
  `applets.txt` → 编译期 `kernel/compat/c05_applets.h`（209 applet，`gen-applets.sh` 可复现）；
  `links.txt` 软链农场与 `c05_link_one` 全部删除（软链路线不再采用）；
  helper 源改为 `/system/bin/sh`、`/data/adb/ksu/bin/ksud`（开发机才回退 `/data/local/tmp/ksud`），`id` 副本删除；
  `c05ksu.txt` 落盘改为模块参数 `c05_ring_dump=1`（默认关，无需 shell 预建文件）；
- root shell 追踪 8→32 槽；表钩仍是 6 站（execve/execveat/faccessat/newfstatat/setresuid/reboot）。

### 41.2 构建/补丁卫生

- 权威工作区 `/tmp/sukisu-mine`；旧 `/tmp/sukisu-c05-lkm` → `/tmp/archive-sukisu-hotreload`（只存档）；
- `build.sh` 默认 `WORK=/tmp/sukisu-mine`；
- 补丁重生成：50 文件 / 3526 行，干净树 `patch -p1` 应用全绿；
- 产物（gitignored）：
  - mine 直接构建：5,332,495 B / sha `53310386c69186a7…`（签名后）；
  - 补丁树 `/tmp/kfs-verify` 构建：5,332,143 B / sha `0e2b63eefc11790f…`；
  - 两者 `.text` 差 16 字节（路径字符串/链接顺序的非确定性），符号与功能一致；
- 暂停线脚本 `git mv` 到 `archive/hotreload/`；`scripts/c05-sukisu-load.sh` 加固：
  uptime/已有模块检查、push 大小校验、`--clean` 清 `/data/local/tmp`、`--verify` 内核侧 R1/R2 检查、
  所有 pull 带 `-s`。

### 41.3 待办（P2 起，需要设备）

- 需要用户重开无线调试（设备已 reboot 过）；
- P2：`scripts/c05-sukisu-load.sh --clean --verify` 单链加载；
- P3：管理器回归（root shell / app su / allowlist 落盘）；
- P4：超级用户列表验证（主方案：root shell 把 `/system/bin/app_process64` 改写到 `/data/adb/bin/`，
  起 libsu RootService 时 stdio 不再被 ColorOS 锁）；失败则切 exec 后 stdio 恢复兜底；
- P5：跨 boot 持久化 + 系统健康；P6：文档收尾。

## 42. 2026-12-06 06:2x–07:0x：清理后重新打通加载 + 管理器；列表根因收窄

### 42.1 清理/加载期间发现并修掉的 4.14 回归（均已提交 bd7b231）

1. `kernel/compat/c05_debug.c` 缺 `#include "infra/symbol_resolver.h"`：隐式 `int` 返回把 64 位内核
   地址截成 32 位 → `c05_mkdir_p+0x140` / `c05_link_one+0x1b0` 必崩（pstore 实证 `pc=0x3a29e6f4`）。
2. `kernel/infra/symbol_resolver.c` 引用未导出的 `kallsyms_lookup(addr)` → 模块加载 `ret=-1 err=2(ENOENT)`
   （kmsg：`kernelsu: Unknown symbol kallsyms_lookup`）。去掉该检查（kallsyms_lookup_name 本就只查内核符号）。
3. `/data/adb/ksud` 已存在就跳过复制 → 旧文件无执行位，su 报 126；改为**每次强制从 `/data/local/tmp/ksud` 重拷**。
4. helper 缺 `id` / `which`：libsu 握手与探测要执行它们，缺副本会被 ColorOS 锁 stdio。已加入 `/data/adb/bin` 副本列表。

修复后实测：`[ml] load done=1 stage=4 ret=0 err=0`；`kernelsu` 在 `/proc/modules`；
管理器 `Built-in / 越狱模式 / 工作中 / Syscall Table Hook`；`KsuCli: install result: true, cost: 98ms`。

### 42.2 git 归因：什么时候/怎么改坏的

- 自 `0dd9999` 起仓库补丁就同时带着两个 4.14 雷：`c05_debug.c` 无 `symbol_resolver.h`（各版本 include 计数=0）、
  `symbol_resolver.c` 有 `kallsyms_lookup(addr)`（各版本=1）。
- 12-04/05 成功那批模块来自**临时工作区的手工热修**（`/tmp/archive-sukisu-hotreload` 里保留了“kallsyms_lookup 未导出”的手改），
  这些修复从未进仓库补丁。
- `a5f498d` 从 `/tmp/sukisu-mine` 重生成补丁（没有热修），并把 resolver 调用从 2 处加到 3 处（新增 `c05_link_to`），
  崩溃从偶发变必现；同次还引入 “ksud 已存在就跳过复制”（记录已证会导致 126）。
- 结论：不是某一次单点改坏，而是 **补丁与可用工作区长期不同步** + a5f498d 把更多 resolver 调用带进 init 路径。

### 42.3 超级用户列表：RootServerMain 起了，但 binder 事务失败

- logcat 实证（pid 12952，进程名 `com.sukisu.nova:root:0`）：
  `FAILED BINDER TRANSACTION (parcel size = 92)` → `ServiceManager.checkService("package")` DeadObjectException
  → `IPackageManager` null → NPE → `System.exit(1)`。
- 即：RootService 进程确实被拉起（我们的 `/system/bin/app_process64 -> /data/adb/bin/app_process64` 改写命中），
  但 root 进程对 servicemanager 的 binder 调用被拒；最可能是**域没切到 init**（仍是 untrusted_app 之类），
  或 init-permissive 没覆盖到该进程。
- 已加两条 ring 日志用于下一轮判定：`transive final <domain> -> sid=...` 与 `cached_init_sid: ...`。

### 42.4 下一步（P4）

1. 新模块加载后读 ring 的 `transive final`/`cached_init_sid`，确认 root 进程实际 sid；
2. 若 sid 不是 init：修 fallback（用 ksu_cred/init_cred 的 sid 兜底，或直接不切域）；
3. 再开超级用户页，看 logcat 是否还有 FAILED BINDER TRANSACTION，UI 是否出现应用列表；
4. 列表出现后：删 `bin: ok/fail` 之外的临时日志、跑 allowlist 落盘与跨 boot 持久化。

## 43. （空号：2026-12-06 08:0x 的小节未成稿）

> 2026-12-13 审查补记：原编号从 42 直接跳到 44，此处保留空号以免后续 §44/§45 的引用全部错位。

## 44. 2026-12-06 09:1x–10:4x：刷模块打通；软重启不可用；收窄数据回退

### 44.1 刷模块失败根因（已修）

现象：任何模块（含最小 gltest）安装都在脚本成功后报 `- Error: No such file or directory (os error 2)`。

定位过程（诊断模块 glprobe/probe2 直接让 customize.sh 打印环境）：
- 安装脚本 `grep_prop` 末尾是 `... | head -n1 | xargs`；本环境里 **`xargs` 输出为空**（探针 `E_XARGS=` 空，而 cat/dos2unix/sed/head 全部正常）。
- 于是 `MODID=[]`、`MODPATH=/data/adb/modules_update/`（探针实测），安装脚本 `rm -rf $MODPATH` 把 staging 目录清掉，ksud 收尾 `copy(modules_update/<id>/module.prop, modules/<id>/...)` 时 ENOENT。
- 副作用证据：`/data/adb/modules/update`、`/data/adb/modules/module.prop` 被写成文件（`$MODID` 为空时落到 modules 根）。

修复：`/data/local/tmp/xargs` → `/data/adb/bin/xargs`（shell 脚本，用内建实现 xargs 去空行/拼接语义）；
execve 桥会把 root-shell 子树里的 `/system/bin/xargs` 改写到这个副本。另加 `/data/local/tmp/busybox` → `/data/adb/ksu/bin/busybox` 兜底。

验证：gltest 安装成功；用户安装真实模块（metamodule `hybrid_mount`）成功，日志可见
`ksud::metamodule: Metamodule mount script executed successfully` / `post-mount.sh executed successfully`。

### 44.2 软重启（soft reboot）不可用

管理器软重启 = `ksud soft-reboot`（`KsuCli.kt:647` → `execKsud("soft-reboot")`）。
ksud 实现（`userspace/ksud/src/soft_reboot.rs`）：resetprop 把 `sys.boot_completed` 置 0 → `stop` → post-fs-data → `start` → 等 boot_completed 恢复 1。

本机日志：`stop` 后 `waitsys failed while waiting for services to stop: timed out waiting for signal 2`，
随后继续 post-fs-data/start，但 **`sys.boot_completed` 停在 0**（实测 `getprop sys.boot_completed` = 0），
系统处于半停状态 → 用户感觉“软重启没反应”。

> 结论：软重启在当前 4.14 移植上**不可用**；先真重启恢复。后续需适配 waitsys/initctl（让 waitsys 能收到服务停止信号），
> 或给 `/data/adb/bin/stop|start` 提供可用实现。

### 44.3 收窄 permissive：得到准确数据，但当前回退全量

- 探针/ring 实测：init=721、shell/priv_app≈779/784、servicemanager=**1172**、untrusted_app≈1177、system_server≈1190；
  这解释了为什么覆盖 0–1151 不够（servicemanager 在 1172）。
- 仅 {init,servicemanager,system_server} permissive 时：RootServerMain 能起，但管理器连接时报
  `FAILED BINDER TRANSACTION (parcel 152)` —— **app→init 的 binder call** 也需要 permissive。
- 加入 app 域（按名字查 7 个类型）后仍失败（untrusted_app 的 avc 仍 permissive=0，索引映射不可靠）；
  改为“扫描 p_types 中名字含 app 的类型”后 **管理器获取 root 失败**，回退全量。
- 当前版本：`permissive: all types (43 nodes)`（已验证列表/授权/刷模块可用）。
> 收窄后续方案：做成模块参数 `c05_perm=all|narrow`，换模式只改 init_module 参数，不用每次重建。

### 44.4 纪律与事故

- **严格 uptime 468–470 开火**：一次 642s 晚加载**伴随** `hold` 在 `oplus_root_check+0xc` 空指针 Oops（pstore）——
  因果未证实，按 [baseline.md](docs/baseline.md) B-08b 记为"相关"；
  对比历史（HANDOFF §27）确认补丁常量（+0xe0→+0x78、`0x17ffffe6`）没改错，崩溃点在补丁点之前，与晚加载相关。
- 硬重启后 `init.svc.adbd` 有时是 stopped，需要手动开无线调试；端口用 `scripts/adbfind.py` 每次重找。

### 44.5 当前产物

- 模块：5,311,271 B / sha `9982e18a…`（全量 permissive + xargs/busybox 兜底 + tp_marker/id/which 修复）；
- 补丁：`ports/c05/sukisu/c05-lkm.patch` 50 文件 / 3621 行，干净树 apply 全绿；
- 校验：`[ml] load done=1 ret=0`、kernelsu 在载、管理器 `工作中`、gltest/真实模块安装成功。

## 45. 2026-12-06 14:3x：文档整理 + 当前最终状态

### 45.1 今日成果（按用户目标）

- **超级用户授权应用列表**：已修复并实测（`已授权 N / 39 个应用`），永久授权不再崩溃；
- **刷模块**：已修复并实测（gltest + 真实模块 `hybrid_mount` 安装成功）；
- **root 管理**：管理器 `built-in / 工作中`，app 级 root shell（libsu/ksud）正常；
- **软重启**：emu 流程能走完、`boot_completed` 能恢复 1，但 `stop` 无感 → 判为“不可用”，真重启代替。

### 45.2 关键根因（一句话版）

1. installer 的 `grep_prop` 末尾 `| xargs` 在 ksud 环境输出空 → `MODID` 空 → staging 被清 → ENOENT；
   用 `/data/adb/bin/xargs` 脚本兜底。
2. RootService 的 binder 检查源是 servicemanager（type 1172），且 app→init 调用也需放行 →
   当前用全类型 permissive（43 节点）；收窄数据已留档（见 docs/c05-sukisu-lkm.md §11.2）。
3. 永久授权崩溃 = `tp_marker.c` 缺 `c05_static_data.h` 隐式 int 截断（已修）。
4. 模块加载的三个老雷（symbol_resolver.h 缺失、kallsyms_lookup 未导出、ksud 跳过重拷）已在 12-06 上午修掉。

### 45.3 纪律

- 一 boot 只开一次火；严格 **uptime 468–470** 手动开火（晚加载曾触发 oplus_root_check Oops）；
- 开火前清 `gl-load.log`/`ml-kmsg.txt`、预建 `/data/local/tmp/c05ksu.txt` 0666；
- 设备重启后 `adbd` 常为 stopped，需要手动开无线调试；端口每次变，用 `scripts/adbfind.py`。

### 45.4 文档整理

- 更新：README 当前进度、`docs/c05-sukisu-lkm.md` §0/§11、本 HANDOFF §45；
- 标记为历史（顶部加注）：`docs/next-steps.md`（探索时间线）、`docs/c05-hotreload-archive.md`（热重载已放弃）；
- 删除（内容已被后续文档覆盖且无引用）：`progress-sel3`、`keyring-experiment`、
  `ghostlock-manager-feasibility` 三份旧文档（均在 `docs/` 下，2026-12-06 删除）。

### 45.5 剩余（按优先级）

1. ~~allowlist 跨 boot 持久化实测~~ —— **已完成（2026-12-10）**：重启后 ring 显示
   `allowlist file: present size=2360`、`allowlist version: 4`，三条记录按预期重载。
2. ~~permissive 收窄~~ —— **机制已完成（2026-12-12）**：module 参数 `c05_perm=all|off|类型名…` +
   运行时通道 `/data/local/tmp/c05-perm`，一次开机内可反复二分；实测类型编号与切换/回退证据见
   docs/c05-sukisu-lkm.md §11.6。**待办**：继续用它在一次开机内找出最小可行集合（当前妨碍是下面第 5 条）。
3. 软重启 `stop` 真正生效 + waitsys 信号（低优先级；`start/stop` 改写实验已回退，勿再带进默认路径）。
4. 收尾：把 `/data/local/tmp` 依赖（busybox/xargs/start/ksud）改为模块自带或文档化清单。
5. **新增（2026-12-12）**：管理器 `libsu` 报 `Shell check timeout` / `Unable to create a shell!`
   → UI「获取 Root 失败」。内核侧 root 是通的（`grant_root ret=0`、`escape: uid=0`、
   root shell 反复 exec `id` 且 avc 为 `u:r:init:s0` permissive=1），且已排除代码回归
   （与 `18718b7` 相比只剩诊断改动，默认路径不起线程）与 uptime 窗口（468s 精确开火同样失败）。
   下一步查 RootServer/`app_process64` 一侧为何建立不了 shell。
