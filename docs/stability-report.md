# 稳定性验证记录（Phase 2）

状态：**历史**（早期 PMAP 线的看护记录）
最后更新：2026-12-14（判据修正一节仍有效；**现行判据与看护基线见 [verification.md](verification.md)**；本页"已验证"结论按 baseline §0.5 降级）

采样：`SECS=300 bash scripts/vwatch.sh`（每 30s：uptime / load / system_server pid /
ramoops 里 hang_detect 计数 / 高 CPU 进程）。
**绿** = uptime 不倒退、无新增 hang_detect、system_server pid 不变、无 >50% CPU 的残留进程。

构建：`bash scripts/buildprof.sh <p0|p1|p2|p3|p0s|o7>`；日志 `/data/local/tmp/gl-<p>.log`。

## 运行记录

| # | 时间 | profile | 轮数 | 功能结果 | 5 分钟看护 | 结论 |
|---|---|---|---|---|---|---|
| V1 | 12-03 00:02 | p0 | 1（cred） | cred/init 判定当时代码过严 → 记为失败 | **绿**（360s，ss pid 1424 不变） | 1 轮链本身 5 分钟不挂 |
| V1b | 12-03 00:14 | p0 | 1（cred） | `cred_ok=1 ctx_ok=1`：euid=0、caps=0x3fffffffff、`adb_err=0` ⇒ **init 域 + root** | 待填 | cred 接管可用 |
| V2 | 12-03 00:16 | p1 | 4（PMAP） | pcap `1 1 1 → 0 0 0`；helper 读出 1023573B live policy ⇒ permissive 生效 | **绿**（300s） | 4 轮链 5 分钟不挂 |
| V3 | 12-03 00:25 | p2 | 4 + 通道 | `chan_ok=1`；root 通道回 `uid=0 … context=u:r:init:s0`，`ls /data/system` 可读，`wc -c < /sys/fs/selinux/policy` = 1023501 | **绿**（300s，ss pid 1418 不变） | 端到端 root 成立 |

## 判据修正（本轮）

1. **`uid` 不能用来判 cred**：指针写的附带写会把 `pc` 写进 `cred+0`（覆盖 usage/uid），
   `uid` 必然变成 `0xffffffxx`。正确判据：`euid==0` + caps=0x3fffffffff + `/data/adb` 可写。
2. **域不能用 `/proc/self/attr/current` 判**：init 读自己也可能 EACCES，还可能读到交换前的值。
   `/data/adb` 写权限是干净判据（shell 必被拒）。
3. `RESULT permissive` 只作参考（壳域 1177 本来就 EACCES）；真判据是 init 侧能读
   `/sys/fs/selinux/policy` 全量。
4. **通道从 FIFO 改成轮询普通文件**：init 建的 FIFO 标签 shell 连 stat/unlink 都不行，
   shell 又没有 mkfifo 权限 ⇒ 两头堵。现在用 shell 预建的 `rc.cmd`/`rc.out`（0666 普通文件），
   root 循环每 0.5s 检查；`toybox` 副本留在 init 域，不会再有 toolbox 域审计洪泛。

## 已知失败模式

- 12-02 13:55：4 轮跑完后 ~1s `hang_detect: system_server found pid:1417` → wdk 复位，
  ramoops 无 oops。§15.2 同型；parked PI 链仍是长期风险。
- 12-03 00:08：o7 判据实验把标量 0x1234 放进 `rb_right` → `rb_erase_cached+0x11c`
  读 0x1244 → kernel panic。**指针写的值必须是可读内核地址。**

## 权限受控实验（2026-12-03 00:5x–01:0x）

| 实验 | 做法 | 结果 |
|---|---|---|
| 管理器自证 | `am start com.sukisu.nova` 截图 | 显示 **未安装**（v3.0.0 35000-6，内核 4.14.186+，SELinux 强制执行）⇒ 没有内核 supercall，接管无从谈起 |
| permissive 是否受控 | `-DGHOSTLOCK_PMAP_TYPE=1177`（shell）跑 4 轮 | 跑前 `cat /sys/fs/selinux/policy` = 47B（拒绝）；跑后 = **1023501B** ⇒ ebitmap 真按 type 生效、可切换 |
| 反向校验 | 同一轮里 init 域 helper 读 policy | `len=-13`（被拒）⇒ permissive 从 init 移到了 shell，不是 init 天然权限 |
| 稳定性 | 上述实验后 | `hang_detect` 首次 3009s（≈ 打开管理器后 1s 内）→ 3074s `panic`（init pid 528 收到致命信号）；累计约 10 条 parked 链 |

结论：**permissive 可控但只能用"类型"做粒度、不可撤销、不持久，且 parked 链会累积到挂死**。

## gl-load（C.05 模块加载链）设备运行记录

| boot | 时间 | 结果 | 归因/结论 |
|---|---|---|---|
| #1 | 12-04 21:05 | probe 3/3 = `-ENOKEY`、self=1、cert_key 成功；轮 5 `lock chain ret=-1 errno=22` | `g_rnd=delta%5` 让第 6 轮复用第 0 轮 futex，链未武装 → load 126 |
| #2 | 12-04 21:2x | 6 轮全部武装、keyring 采样 cnt=45；load 126 | 旧签名无内嵌证书 ⇒ validate_trust 找不到受信证书 |
| #3 | 12-04 21:3x | 6 轮全部武装；load 126；诊断显示证书 key 在 session keyring 里 | 我误删了 `~Module signature appended~` ⇒ `module_sig_check` 根本没验签 |
| #4 | 12-04 21:4x | 启动后 3s 内启动进程，进程在 `leak_task_main` 死亡（ring 回绕越界读 SIGSEGV） | 已修：4 处采样函数加回绕保护；不是内核问题 |
| #5 | 12-04 21:25 | **6 轮全部武装、`load ret=0 err=0`、/sys/module/hello 出现、c05_hello: loaded** | **成功**；启动后 394s、CPU 空闲时跑的 |
| #6 | 12-04 21:39 | probe 模块加载成功（`/sys/module/probe`），但 kmsg 整包落盘 open 失败（未取到输出） | 已加“小摘录 + 预开 fd 兜底 + errno 记录”；该 boot 后被 hang_detect 复位 |
| #7 | 12-04 21:44 | **probe 模块加载 + 8 个数据符号读回**（BTK==keyring、modules_disabled=0、pid_max=32768…） | **成功**；加载后立即重启，避免 hang_detect |

### 运行纪律（补充）

1. **等设备稳定再跑**：`uptime > 300s` 且 CPU 实际空闲（`top -b -n1` 里 idle 高、1-min load 高但多数是 D 状态内核线程时不足以判定）。
2. **每次 push 后必须 `chmod 755 /data/local/tmp/hold`**：`adb push` 会把已有文件覆盖成 0666，丢掉执行位；
   没有执行位时进程根本起不来，日志也不会生成（容易误判成“构造函数崩了”）。
3. 一次 boot 只跑一条链；跑完 `adb reboot`，不要 kill 进程。
4. 复位后先 `adb pull /data/local/tmp/gl-load.log`（/data 持久），看死在哪一轮再决定。

### boot #5 证据文件

- `gl-load-r5-ok.log`：完整 PoC 日志（6 轮 + 加载 + 诊断）；
- `gl-load-r5-kmsg.txt`：加载前后的内核日志（含 `avc: denied { module_load } … permissive=1`
  与 `c05_hello: loaded`）；**2026-12-13 注**：该文件已从工作区移除，用
  `git show HEAD:gl-load-r5-kmsg.txt` 读取。

### boot #5 看护结果（成功路径）

采样 10 次，间隔 25s：

| 指标 | 结果 |
|---|---|
| uptime | 564 → 791s **单调递增**（无复位、无 watchdog） |
| system_server pid | 1418 **全程不变** |
| loadavg(1/5/15) | 26.0–26.4 / 23–25 / 13–15（1-min 高值是 D 状态内核线程噪声，`top` 显示 CPU 空闲） |
| 内核日志 | 无 oops/BUG/WARN；仅有预期内的 avc 审计 |

⇒ 加载自签模块后设备 5 分钟内稳定；收尾用 `adb reboot`（BTK 常驻指向我们保活的 keyring，
唯一干净退出的做法仍是重启）。
