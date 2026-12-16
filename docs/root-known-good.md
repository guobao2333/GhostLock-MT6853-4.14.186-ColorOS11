# root 已知可用状态与回归时间线（root-known-good）

状态：**当前**（用于定位"管理器获取 Root 失败"回归）
最后更新：2026-12-13 22:2x（用户提示"4 号或 6 号修好过"后重查时间线）

一句话：**最近一次"管理器 root 可用"的记录是 2026-12-06 10:32（commit `18718b7`），
当时是"全量 permissive"；12-12 把默认收到 4 域，依据的却是 12-13 被判定无效的 logcat 判据。**

---

## 1. 时间线（按 commit）

| 时间 | commit | 做了什么 | 当时结果 |
|---|---|---|---|
| 12-04 22:47 | `4d3cacf` | SukiSU 移植交接 | — |
| 12-04 23:09–23:12 | `aa35a5e`/`067204c` | 符号层收口、LKM 真机加载 + 5 槽 hook | **加载成功**；管理器尚未接管 |
| 12-04 23:23 | `d193941` | 修已知问题、启用管理器、reboot magic 通道 | 可编可载 |
| 12-05 00:21 | `4c8cfb7` | 管理器识别/接管（Crowning manager） | 识别成功；root 仍失败 |
| 12-05 03:11 | `f2e8248` | 摘除 `oplus_root_check` | 弹窗消失 |
| 12-05 13:58 | `35de6b4` | root shell 握手埋点 + dup3 拦截 | 定位 stdio 锁 |
| **12-06 02:04** | **`849d35a`** | **root shell 打通**：ColorOS stdio 锁定位、`/data/adb/{sh,ksud,id}` 副本、exec 路径改写 | libsu 握手通过 |
| **12-06 06:59** | **`bd7b231`** | **4.14 加载闭环 4 修复**：`symbol_resolver.h` 缺失（64 位地址被截 32 位）、去掉 `kallsyms_lookup`、ksud 每次重拷 0755、补 `id`/`which` 副本 | `install result: true, 98ms` |
| **12-06 08:18** | **`b006368`** | 超级用户列表打通 + 永久授权不崩（`tp_marker` 缺 include） | 列表/授权可用 |
| **12-06 10:32** | **`18718b7`** | `xargs`/`busybox` 兜底修刷模块；**permissive 回退全量（RootService 可用）** | **root/列表/授权/刷模块全通** |
| 12-06 14:33 | `3758aa8` | 文档整理（补丁 50 文件/3621 行） | 同上 |
| 12-10 | — | allowlist 跨 boot 实测（ring `size=2360`/`version:4`） | 授权持久化可用 |
| 12-12 | `ecae074` | permissive 运行时可切换（默认仍是 `all`） | — |
| **12-12** | **`289fb26`** | **默认 permissive 从 `all` 收到 4 域**（`init,servicemanager,system_server,untrusted_app`）；槽 32→256 | 依据是 12/12 logcat 判据 |
| **12-12** | **`86b7655`** | root 子树改为任务标记（替代 pid 环），开关 `c05_rootsub=1/0` | 同上 |
| 12-13 | `4aba1f6` | `build.sh` 修"写 all 静默失效"与构建失败被吞 | 只改构建脚本 |

> 4 号只到"内核侧加载 / hook"；**管理器和 root 是 6 号才打通**。

## 2. 12-06 修好靠的三类改动

1. **ColorOS stdio 锁绕行**（`849d35a`）：root shell 与 root 子树内 exec 系统分区二进制时，
   fd0/1/2 会被换成 `/dev/null`；改为 exec `/data/adb/` 下的真实副本（`sh`/`ksud`/`id`/`app_process64` 等）。
2. **4.14 加载闭环 4 个 bug**（`bd7b231`）：`c05_debug.c` 缺原型导致地址截断、未导出
   `kallsyms_lookup`、ksud 已存在则跳过复制（旧文件无执行位 → 126）、缺 `id`/`which` 副本。
3. **permissive 全量**（`18718b7`）：RootService 的 binder 链路需要**全量** permissive；
   当时的 commit 标题就是"permissive 回退全量（RootService 可用）"，另加 `xargs`/`busybox` 修刷模块。

## 3. 之后引入的差异（候选回归，按置信度）

| ID | 候选回归 | 置信度 | 依据 | 最小验证 |
|---|---|---|---|---|
| R1 | **默认 permissive `all` → 4 域**（`289fb26`） | **中高（C3）** | 12-06 明确记录"全量才让 RootService 可用"；收窄依据的 12/12 判据已被判无效 | 加载后写 `/data/local/tmp/c05-perm = all`，只改这一项看 UI |
| R2 | root 子树任务标记（`86b7655`） | 中（C4） | 若标记失败，exec 改写不生效 → 又撞 stdio 锁 → shell 超时 | 置 `c05_rootsub=0` 回旧 pid 环对照 |
| R3 | 12-13 重编（HEAD 补丁 + 新构建脚本） | 低（C4） | `4aba1f6` 只改 `build.sh`；但重编后尚未用有效判据验证 | 与 `18718b7` 补丁重建的 KO 做 A/B |

> 三个候选都必须用 **UI 判据**（界面无「获取 Root 失败」）验证，logcat 只作辅助。

## 4. 下次开机的实验顺序（一次 boot 一条链）

1. 加载当前 KO（记录 sha / uptime）；
2. **只改 R1**：`echo all > /data/local/tmp/c05-perm`，等 ≥90s，`uiautomator dump` 取文本 grep「获取 Root 失败」；
3. 若仍失败，**只改 R2**：下次开机加载时带 `c05_rootsub=0`（或运行时置 0），同判据；
4. 若仍失败，用 `18718b7` 的补丁（50 文件/3621 行）重建一份 KO 作 A/B；
5. 每一步都记：KO sha、uptime、permissive 生效值（ring `perm: ... bits=`）、UI 文本摘录。

## 5. 已知不确定

- 12-06 的产物有两处记录：`5,311,271 / 9982e18a…`（文档 §44.5）与 `5,312,975 / d9849d33…`（§0），
  **文件都已不在**，无法判定哪份对应 10:32 的可用状态（C6）。
- 12-06 的"可用"同样只有 logcat 与用户观察，没有 UI 文本存档；按新判据需重测（B-14）。

---

## 6. 本轮实测（2026-12-13 22:2x–22:3x）：12-06 已提交补丁**复现不出**成功

配置：干净 worktree（`/tmp/ksu-good`，上游 `1439545f`）+ `18718b7` 补丁（sha256 前缀 `baeade4a`，
**与 `3758aa8` 同一份**），重编签名后 **5,335,103 B / `7ca78b60…`**。

| 步骤 | 观察 |
|---|---|
| 干净 boot，uptime 578s 加载 | `load done=1 stage=4 ret=0 err=0`，`/proc/modules` 有 kernelsu |
| ring（`/data/local/tmp/c05ksu.txt`） | `permissive: all types (43 nodes)`、`type721_permissive=YES`、`allowlist file: present size=2360`、`bin: ok=223 fail=0`、`/data/adb/{sh,ksud}` 已复制 |
| 管理器 | 35000-6（v3.0.0）；`Built-in / 越狱模式 / 工作中` |
| **界面文本**（uiautomator dump） | **含「获取 Root 失败！」** → 按 B-14 判据 = 失败 |
| `ksud debug su`（shell 身份） | `ksuctl failed: Operation not permitted (os error 1)`（非 manager 身份，仅供参考） |
| 版本 | manager 35000 / ksud 3.0.0 (uapi 6) / kernel KSU_VERSION=35004 |

结论（C2）：**12-06 的"可用"不能由已提交的补丁复现**。最可能的原因是当时工作区有未入补丁的手改
（HANDOFF §42.2 已记录同类现象："12-04/05 成功那批来自临时工作区的手工热修"）。
因此"按 commit 重编 = 历史版本"这个假设不成立，必须换版本/换基线继续测。

下一步：测 **`b006368`（12-06 08:18，patch `f98e27af`）**，重编产物 **5,334,047 B / `62796cc5…`**。

---

## 7. b006368 复现成功（2026-12-13 22:4x）

干净 worktree（上游 `1439545f`）+ `b006368` 补丁，重编 **5,334,047 B / `62796cc5…`**；
干净 boot（加载后约 470s 开火）→ 加载成功 → 打开管理器。

**UI 文本（uiautomator dump，2026-12-13 22:44，未出现失败字样）**：

```
Built-in / 越狱模式 / 工作中 / 版本：35004-6
1 超级用户 / 2 模块
管理器版本 v3.0.0 (35000-6)
内核 4.14.186+ / 钩子类型 Syscall Table Hook (tamper)
```

- 与 18718b7 那次的差异：**没有「获取 Root 失败！」**（按 B-14 判据 = 通过）；用户现场确认成功。
- 证据截图：`archive/evidence/2026-12-13/ui-b006368-ok.png`、`ui-b006368-boot2.png`（入 git）。
- 两个补丁的实质差异（`diff`）：18718b7 把 `c05_selinux_all_permissive()` 改成
  `c05_selinux_set_permissive_bits()`（按 type 置位）、并新增 `xargs`/`busybox` 复制。
  ⇒ **12-06 10:32 的那次"全量回退"提交反而引入了回归**（C2/中高），与文档原叙述相反。

**第二个 boot 复现（2026-12-13 22:5x）**：同一 KO `62796cc5`，`adb reboot` 后干净 boot → 加载 →
打开管理器 **1s 内进入主界面**（`logcat: Displayed com.sukisu.nova`）、焦点在管理器 Activity，
UI 文本无「获取 Root 失败」（grep 计数 0），显示 `Built-in / 工作中 / 1 超级用户 / 2 模块`。
⇒ **2/2 boots 通过**（判据 B-14），结论升为 **C1/高**。

**成功/失败的可观察表征**（用户 2026-12-13 补充，已实测）：

| 状态 | 表征 |
|---|---|
| 成功 | 启动管理器后**数秒内**进入主界面（`ActivityTaskManager: Displayed`），UI 无失败字样 |
| 失败 | 卡在启动界面**只显示图标**（Splash Screen），logcat 反复出现 warn；随后 UI 出现「获取 Root 失败！」 |

> 因此检查 UI 不需要固定等 90s：启动后每 1s 轮询一次，≤20s 即可判定。
> 仍未做：`18718b7` 的哪一处改动导致失败（bisect permissive 实现 vs xargs/busybox 复制）。
>
> 产物留档：`archive/artifacts/2026-12-13-working-62796cc5/`（另有 `/sdcard/Download/DSH-Go/` 副本）。

---

## 8. bisect `18718b7`（2026-12-14 00:3x–01:2x，部分结论）

只差 `c05_debug.c` 一个文件；`18718b7` 相对 `b006368` 有两处：**permissive 默认变窄**（`narrow`：init/servicemanager/system_server）
与 **新增 `xargs`/`busybox` 复制**。拆开测：

| 变体 | 内容 | KO 大小/sha | boot 结果 |
|---|---|---|---|
| 基线 `b006368` | all permissive，无复制 | 5,334,047 / `62796cc5` | **PASS 2/2** |
| A | `18718b7` 去掉 xargs/busybox 复制（narrow 保留） | 5,332,719 / `a85a0020` | **PASS 2/2** |
| B | `b006368` 加上 xargs/busybox 复制（all 保留） | 5,334,311 / `1e7636ba` | PASS 1/1（第 2 次 boot 链未武装，未取到） |
| 全量 `18718b7` | narrow + 复制 | 5,335,103 / `7ca78b60` | **FAIL 2/2**（卡 Splash、`Shell check timeout`） |

判读（C2/低）：**单独任一处改动都能通过**，两处叠加的全量失败；可能是二者交互，也可能是 boot 随机性
（B 只有 1 次成功样本）。因此：
- 可用基线仍是 `b006368`（全量 permissive，无复制）；
- **不要**直接把 `18718b7` 当"更好的已知可用"（旧文档就是这么写的，已被 2/2 反证）；
- 移植新功能时，`xargs`/`busybox` 复制与 permissive 收窄都当作**待复测项**，各自单独开关。

> 复测方法：每次 reboot 后 `KO=<变体> bash scripts/c05-sukisu-load.sh`（脚本已在 2026-12-14 修掉
> "模块已载但报 fail"的假阴性），再用 UI 判据。

---

## 9. 移植：运行时 permissive 开关（2026-12-14 01:4x）

**变体 P**：`b006368` 基线 + `ecae074` 的运行时切换（`c05_perm` + `/data/local/tmp/c05-perm`），
**默认保持 `all`**，并去掉 `xargs`/`busybox` 复制（与基线一致）。
KO：**5,355,359 B / `3f99e8ca…`**（留档 `archive/artifacts/2026-12-14-runtimeperm-3f99e8ca/`）。

结果（1 个 boot，uptime ~1500s 开火）：加载成功、管理器 **1s 进主界面**、UI 无「获取 Root 失败」、
显示 `Built-in / 工作中 / 3 超级用户 / 2 模块`。

判据口径（C1/中高）：**2/2 boots 通过**——第二次是干净 boot（uptime 580 开火），管理器 1s 进主界面、
UI 无「获取 Root 失败」、3 超级用户。仍建议自然使用中观察。
下一步：移植 root 子树标记。

---

## 10. 移植：root 子树 + 4 域收窄（2026-12-14 02:0x）

**变体 Q2**：`86b7655`（12-12 root 子树 + 4 域默认）去掉 xargs/busybox 复制（保留子树与收窄）。
KO：**5,365,343 B / `51f86ef4…`**（留档 `archive/artifacts/2026-12-14-subtree-4dom-51f86ef4/`）。

| 项 | 结果 |
|---|---|
| boot 1（uptime 496 开火） | 管理器 1s 进主界面、UI 无失败、3 超级用户 |
| boot 2（链超时→复位一次后重试，uptime 495） | 同上，1s 进主界面、无失败 |
| ring 证据 | `grant_root uid=10263 ret=0`、`escape: profile uid=0 domain=u:r:ksu:s0`、`rootsub: mark pid=… slot=N`（6 条）、`perm: init=721`、`servicemanager=1172`、`permissive_map highbit=1536` |

结论（C1/中高）：**root 子树 + 4 域收窄可以共存，2/2 boots UI 通过**。
boot 2 第一次 fire 把设备复位（无 pstore panic，`bootreason=reboot`），重试后成功 —— 与已知链不稳定一致，不归因模块。

新观察（待查，C1）：`escape` 后的域是 **`u:r:ksu:s0`**（历史文档写"策略里没有 ksu 类型"）——
说明当前管理器/策略路径和旧文档不一致，后续需要确认这个域的来源与权限面。

---

## 11. 软重启定位（2026-12-14 02:3x，Q2 上实测）

触发：管理器 → 重启 → 软重启。logcat（pid 12997）关键行：

```
I/ksud::soft_reboot: emulating soft_reboot!
I/ksud::soft_reboot: reset boot complete prop to 0
I/ksud::soft_reboot: stop
W/libc(13005): Unable to set property "ctl.stop" to "zygote_secondary": connection failed; errno=13 (Permission denied)
W/ksud::soft_reboot: stop exited with status: exit status: 1
W/ksud::soft_reboot: waitsys failed while waiting for services to stop: timed out waiting for signal 2
I/ksud::soft_reboot: post-fs-data / start / services / waiting for boot complete
```

结果：`sys.boot_completed` 回到 1，但 **system_server pid 不变（1418）、zygote 仍 running、uptime 连续** —— 等于没停，用户无感。

**根因（C2/中高）**：`stop`（`/system/bin/stop` → toolbox）**写 `ctl.stop` 被拒（errno=13）**，
所以服务根本没停；`waitsys` 等的是 "services 从 servicemanager 全部移除"（strings 可见），自然超时。
历史文档说"`stop`/`start` 是 toolbox 符号链接、waitsys 收不到信号"方向一致，但真正的失败点是
**属性写入权限**，不是简单"信号源"问题。

**修复方向（待实施，按代价排序）**

1. **不改 ksud**：利用 execve 桥把 root 子树里的 `stop`/`start` 改写到 `/data/adb/bin/{stop,start}`
   （toolbox 副本，标签不再是 system_file，避免 toolbox 域），确认 daemonize 后仍能命中改写；
   若 `ctl.stop` 在 init/ksu 域被允许，即可生效。需要先验证"daemonize 后是否还在 root 子树"。
2. **改 ksud**（需要 Rust 工具链，当前环境没有）：`stop` 失败或 waitsys 超时时回退到
   `kill -9 $(pidof zygote64)`，让 init 重启 zygote（≈软重启），再等 `sys.boot_completed`。
3. **策略层**：给 init/ksu 域补 `ctl.stop` 的 property_service 权限（当前无 setenforce/策略注入能力，代价最高）。

**其他确认（用户 2026-12-14）**：`escape` 后的 `u:r:ksu:s0` 是主线 KSU 授权软件的预期域（不是异常）；
root 实际可用；刷模块此前可用（`xargs`/`busybox` 复制的必要性仍未单独定论）。

### 11.1 第一版修复：把 `stop`/`start` 改写到 /data 副本（2026-12-14 02:4x）

变体 Q3 = Q2 + 把 `/system/bin/stop`、`start` 加入 `/data/adb/bin` 副本，并让 exec 桥对
uid0 的 `stop`/`start` 也做改写（不再只依赖 root 子树标记）。
KO：**5,366,423 B / `742ab0b6…`**（留档 `archive/artifacts/2026-12-14-softreboot-742ab0b6/`）。

结果：
- **`ctl.stop` 的 errno=13 消失、`stop exited status 1` 消失**（说明改写生效，属性写入被允许）；
- 但 `init.svc.zygote = stopping`、`init.svc.surfaceflinger = stopping`，
  **zygote(740)/system_server(1420) 进程一直不退出**，waitsys 仍 `timed out waiting for signal 2`；
- system_server pid 不变（1420），`sys.boot_completed` 仍为 1 → 软重启仍"无感"。

日志线索：
```
I/zygisk-core64: rearm: zygote (pid 740) is already injected, skipping
I/zygisk-core64: rearm: zygote was already injected, leaving system_server (pid 1420) alone
```
⇒ 下一步优先怀疑 **Zygisk（内置 + Zygisk Next 模块）在 stop 过程中保持 system_server 不退出**；
验证方法：先关掉 zygisk（内置与模块）再触发软重启，对比进程是否真的退出。
若确认，则软重启的修复要么在 ksud 里先停 zygisk，要么在 UI/文档里注明"软重启需先关 zygisk"。

### 11.2 过程纠正（2026-12-14 03:1x）

- 02:49 那次 `adb reboot` **没有生效**（回查 uptime=1128 证明设备没重启），我误以为已重启；
  随后在同一 boot 上又加载了一次链并触发软重启（违反"一 boot 一链"），所以"管理器仍工作中"是正常的：
  **系统从未重启**。
- 但 §11.1 的软重启观测本身仍有效（用户确认与本事故无关）：`stop` 已下发成功（ctl.stop 报错消失），
  zygote 在 4 分钟采样内一直是 `stopping`、system_server pid 不变 → 软重启确实未完成。
- 纪律补充：**每次 reboot 必须用 uptime 回落确认**（只看 `adb reboot` 返回码不算）；发现未生效时先恢复，
  不要把后续操作继续叠加在同一 boot 上。这不是数据作废的理由，但必须记录。

### 11.3 第二版尝试：自定义 stop 直接 kill system_server（2026-12-14 03:0x）

变体 Q4 = Q3 + `/data/adb/bin/stop` 改为脚本（纯内建循环按 `comm` 找 system_server 并 `kill -9`），
KO **5,368,223 B / `8eb42b21…`**（留档 `archive/artifacts/2026-12-14-killstop-8eb42b21/`）。

实测（干净 boot，单链加载后触发软重启）：

| t | 观察 |
|---|---|
| 10s | `system_server` 消失（ss 空）、zygote running |
| 30s | `init.svc.zygote = restarting` |
| 40s+ | adb offline |
| 之后 | **uptime=142、`bootreason=reboot`、ko=0 → 整机重启了**，不是软重启 |

结论（C1）：**kill system_server 会触发整机重启**（OPPO/ColorOS 的看护或 init 策略），
不能作为软重启实现。Q3（toolbox stop）方向正确但 system_server 优雅停止卡住（4 分钟不退）。

下一步候选：
1. 软重启前**先关 zygisk**（内置 + Zygisk Next 模块）再做 Q3 的 stop，排除 zygisk 注入导致的 shutdown 卡死；
2. 只停/重启 **zygote**（而不是 all），观察是否仍卡；
3. 查 system_server shutdown 卡在哪（需要 root 侧 stack/打点，代价高）。

### 11.4 第三版尝试：只停 zygote（2026-12-14 03:1x）

变体 Q5 = Q4 + 自定义 stop 只做 `toolbox setprop ctl.stop zygote64/zygote`（不 kill、不停 all）。
KO **5,368,159 B / `9af32715…`**（留档 `archive/artifacts/2026-12-14-stozygote-9af32715/`）。

结果：与 Q3 相同——`zygote = stopping`，**system_server pid 90 秒不变**，软重启仍不生效。

补充观测：`/proc/740/status` 里 `SigCgt` 的 bit15（SIGTERM）**是被捕获的**，
说明 init 的停止信号送到了、退出处理也进来了，只是**优雅退出流程卡住不完成**；
不是"信号没到"或"超时太短"。

结论（C1）：只停 zygote 同样卡；下一步需要 system_server 的线程栈来定位卡点，
但 `debuggerd` 需要 root（adb shell 拿不到），要么在模块侧加"导出阻塞任务"的诊断，
要么在管理器 root shell 里跑 `debuggerd -b <system_server>`。

> 用户说明：zygisk 在更早的测试里已经全部关掉过，具体时间记不清，无法佐证；不把 zygisk 当主因。

### 11.5 卡点定位：zygote64 根本没收到 SIGTERM（2026-12-14 03:53 栈）

证据：`archive/evidence/2026-12-14/0353-softreboot-stuck-dumps.txt`（三份 dump：1419/741/742）。

- **pid 纠正**：本 boot `740=netd`，`741=zygote64`（system_server 1419 的父），`742=zygote`(32 位)。
  之前把 740 当 zygote 的结论作废。
- system_server 1419：主线程 `Looper.pollOnce` 空闲，**没有 ShutdownThread** → 它从未被告知要停。
- zygote64 741：主线程在 `ZygoteServer.runSelectLoop → Os.poll`（正常 accept 循环），
  `SigCgt` 低位不含 bit14（**SIGTERM 是默认动作，未被捕获**），`SigPnd/ShdPnd=0`
  ⇒ **init 只把 `init.svc.zygote` 标成 `stopping`，没有真的给 741 发 SIGTERM**。
- 同时 `init.svc.zygote_secondary = running`（我们只 stop 了 zygote64/zygote 两个名字）。
- dmesg 里另有 `critical svc <pid>:system_server exit with 0` / `critical svc ...:main exit with 0`
  的近期记录（pid 25741/25742/25763），来源未明，待查。

结论（C1）：**"stop 不停"不是信号被忽略，而是 init 没有发终止信号**（或该服务被 ROM 特殊保护）。
下一步决策实验（一条命令即可）：
在 root shell 执行 `/data/adb/bin/toolbox setprop ctl.stop zygote_secondary`，
看 32 位 zygote(742) 是否真的退出：
- 若退出 ⇒ init 的 stop 对普通服务有效，zygote64 被 ROM 特殊处理，stop 路线基本走不通；
- 若不退出 ⇒ 该 ROM 的 init stop 根本不杀进程，软重启只能换实现（kill 又会整机重启，见 Q4）。

### 11.6 决定性对照：init 的 stop 根本不杀进程（2026-12-14 04:0x）

在同一个卡住的 boot 上，root shell 执行 `toolbox setprop ctl.stop zygote_secondary`：

- `init.svc.zygote_secondary` 变成 **stopping**；
- 但 zygote(742) **仍然存活**（pid=742，state=S，与 zygote64 完全同型）。

⇒ **该 ROM 的 init 对 `ctl.stop` 只改状态、不向进程发终止信号**（至少对 zygote 系列如此）。
所以 Q3/Q5 "用 stop 做软重启"这条路**从根本上不成立**，不是权限/超时问题。

另测 `adb reboot userspace`（Android 10+ 的 userspace reboot）：返回 Success，但 30–90 秒后
`system_server` pid 不变、uptime 连续 ⇒ **在当前（已卡 stopping 的）boot 上无效**。
该测试不干净：init 已处于 stopping 状态，可能自己就屏蔽了后续控制。

结论（C1）：**当前 ROM 不支持 ksud 的软重启路径**。剩余唯一未验的是"干净 boot 下 `reboot userspace`"。
若干净 boot 也无效，则软重启应判定为"本 ROM 不可用"，管理器里应隐藏/禁用该入口，不再投入。

### 11.7 干净 boot 下 userspace reboot 也无效 → 判定本 ROM 不支持软重启（2026-12-14 04:3x）

干净 boot（uptime 876、`ko=0`、zygote running）直接执行 `adb reboot userspace`：

- `reboot: Success`；
- 15/30/45/60 秒采样：`system_server` pid **1413 不变**、uptime 连续、`zygote=running`、`boot=1`
  ⇒ **userspace reboot 实际是 no-op**（不是"卡在 stopping 才无效"）。

**最终结论（C1）**：这台 OPPO / Android 11（ColorOS）**不支持任何可行的软重启**：

| 方案 | 结果 |
|---|---|
| init `ctl.stop`（Q3/Q5） | 只置 `stopping`，不向进程发信号（B-35） |
| `adb reboot userspace` | 返回 Success 但无任何重启动作 |
| kill system_server（Q4） | 被 ROM 当 critical 服务，**整机重启** |

⇒ 管理器里的"软重启"入口应**隐藏/禁用**并注明本 ROM 不支持；不要再投入。
（用户补充：Android 12 以下大概率都不支持 userspace reboot，与实测一致。）

---

## 12. Zygisk 修复（2026-12-14 04:4x）

**诊断**（`ksud zygisk status`，模块已载）：
```json
{"enabled":false,"monitor_running":false,"daemon_running":false,
 "zygote_injected":false,"zygotes":[{"abi":"64","status":"unknown"}]}
```
并且 `Zygisk Next` 模块本身也是 **disabled**、`/data/adb/zygisk`/`nyazygisk` 都不存在
⇒ **两个实现都没启用**，所以 UI 一直显示「需要重启」。

**修复**（root shell，一条命令）：
```sh
/data/adb/ksud zygisk on
```
结果：
```json
{"enabled":true,"monitor_running":true,"monitor":{"name":"zygisk-ptrace64","pid":19293},
 "daemon_running":true,"daemons":[{"name":"zygiskd64","pid":19295}],
 "zygote_injected":true,"fully_active":true,"version":"v2.5","version_code":383,
 "zygotes":[{"abi":"64","status":"injected"}]}
```
日志：`zygisk library injected, version v2.5-383 [mode: 2]`、`successfully detached from 741 (via SEIZE), NyaZygisk active`。

**遗留**
1. 本次是 late-load LKM：重启后没有 post-fs-data，zygisk 不会自动 arm，
   需要在每次加载后执行 `ksud zygisk on`（或管理器里开关一次）。
2. 日志里有 `remote call to dlopen failed (SEGV)`、`connecting to zygiskd failed: EACCES`，
   但注入最终成功；模块实际加载能力未验证（当前没有启用中的 Zygisk 模块）。
3. 需要验证：装一个 zygisk 模块，看模块是否真的加载（`ksud zygisk status` 的 module 列表/日志）。

---

## 13. Zygisk 自动 arm 成功（2026-12-16）

**做法**（`exploit.c` 加载线程内，`init_module` 成功且返回 0 后）：
fork 子进程 → 写 `/proc/self/attr/exec = u:r:init:s0`（否则 exec 被拒 EACCES）→
`setresgid/setresuid(0,0,0)`（指针写的附带写把 cred+0 的 uid 变成 0xfffffffe）→
`execve(/data/adb/ksud zygisk on)`。输出重定向到 `/data/local/tmp/late.out`，失败写 `ll.err`。

**用 `zygisk on` 而不是 `late-load`**：`late-load` 只在 builtin 已启用（flag）时才会 arm；
而 flag 可能被关掉（曾切到 Next）。`zygisk on` 会先写 flag 再 `switch_to_builtin()`，
即时 bootstrap + rearm——这正是手动执行成功的那条命令。

**实测**（2026-12-16 15:53，Q5 KO 9af32715，uptime 4832）：
- `late.out` 末尾 `true`；
- 进程：`zygisk-ptrace64`(6865) + `zygiskd64`(6872)；
- `/data/system/nyazygisk/module.prop`：`monitor_status=tracing`、`zygote_64_status=injected`、
  `daemon_64_status=running`、`modules_list=[{"name":"zygisk-sui",...}]`；
- logcat：`Switched to the built-in Zygisk without restarting the zygote`、`zygiskd: Module snapshot refreshed: 1 module(s) ["zygisk-sui"]`。

**遗留（待查）**：管理器首页仍显示 `NyaZygisk v2.5 (需要重启)` —— 实际状态是 running。
差异点：管理器已升级到 v3.0.0-r1（35175-6），自带更新的 ksud；其 `zygisk info` 状态判断
与旧 ksud（3.0.0 / uapi 6）可能不一致（新版字符串里出现 `/data/system_de/nyazygisk` 路径），
且 `/data/system_de/nyazygisk` 在本机存在。需在管理器的「内置 Zygisk」页面或 root shell 里
用 `/data/adb/ksud zygisk status` 对照确认。功能本身已生效（zygisk-sui 模块已加载）。

### 13.1 UI 仍显示「需要重启」的根因与修法（2026-12-16 16:1x）

1.log / 2.log 显示：新版 ksud（manager r1 自带，带 `monitor_detached` 字段）能扫到进程
（`monitor.pid=6865`、`daemons=[zygiskd64 6872]`）但 `monitor_running=false`、`zygotes=[]`、`state="reboot"`；
而 `/data/system/nyazygisk/module.prop` 明明写着 tracing/injected/running。

**根因**：新版 ksud 读的 runtime 路径是 **`/data/system_de/nyazygisk`**（二进制里出现该路径），
而内置 zygisk 监控（v2.5 old asset）写的是 `/data/system/nyazygisk` ⇒ 读不到状态。

**验证**（root shell）：
```sh
ln -sfn /data/system/nyazygisk /data/system_de/nyazygisk
/data/adb/ksud zygisk status   # -> fully_active true, monitor_running true, zygotes=[{64,injected}]
/data/adb/ksud zygisk info     # -> state "running"
```
管理器首页随即显示 `NyaZygisk v2.5`（不再有「需要重启」）。

**已写入 chain**（`exploit.c` 自动 arm 子进程里、exec ksud 前）：
`symlink("/data/system/nyazygisk", "/data/system_de/nyazygisk")`（已存在则忽略）。
这样启动时自动建链，status/UI 正常。

注：根因是新旧组件版本混用——manager r1（35175-6）及其 ksud 与模块里旧 NyaZygisk 资产路径不一致；
彻底解法是把模块/补丁同步到新版源码。软链是当前最小可靠修法。

---

## 14. 换到新上游源码（2026-12-16）

新仓库（原 GitHub 上游已封）：
- https://git.shirkneko.top/shirkneko/SukiSU （偶发 522）
- https://codeberg.org/ShirkNeko/SukiSU （可用，本次以它为准）

**同步结果**（`ports/c05/sukisu/c05-lkm.patch` 已按新源码重生成，49 文件/4217 行，对 pristine 乾净 apply）：
- 上游基点：`984090319df41ee8bb8246cca8fd7af4e5405158`（codeberg HEAD，2026-12-13）
- 旧补丁对新源码：仅 `kernel/core/init.c`（2 hunk）和 `kernel/manager/pkg_observer.c`（1 hunk）冲突
- 适配修正：
  1. `init.c`：late-load 分支的 `ksu_syscall_hook_manager_init()` 加 `#ifndef CONFIG_KSU_TABLE_HOOK`；
     `MODULE_IMPORT_NS` 的 `#else` 改 `#elif LINUX_VERSION_CODE >= KERNEL_VERSION(5, 4, 0)`。
  2. `pkg_observer.c`：`watch_one_dir` 的返回值不赋值；`ksu_observer_exit` 保留上游 `fsnotify_destroy_group`→
     4.14 没有导出它，改回 `fsnotify_put_group` + `g = NULL` + `IS_ERR_OR_NULL` 保护。
  3. `policy/uid_policy.c`（上游新文件）：补 `<linux/eventpoll.h>`、`<linux/version.h>` 与
     4.14 `typedef unsigned int __poll_t`。
  4. `util.h` + `compat/lkm_shim.c`：新上游 `supercall/perm.c` 走 `ksu_avc_has_perm_compat()` →
     4.14 的 `avc_has_perm` 未导出且带 `selinux_state*`，改由 shim 经 kallsyms 转发 + static+slide 取 state。
- 构建：`SukiSU version: 35192 [v3.0.0-98409031@main]`（`LOCAL_COUNT=4196` 显式传给 make；
  build.sh 已更新默认 REPO/COMMIT 并传 `LOCAL_COUNT`，因为 shallow clone 下 rev-list 只有 53 条）。
- 产物：**6,814,063 B / `e6f83aa4…`**（当时放入 build 的中间版，已被 §14.3 的 9d0f3ba3 取代；
  留档 `archive/artifacts/2026-12-16-newsrc-35192/`）。

### 14.1 隔离结果：root 失败与 auto-arm 无关（2026-12-16 19:xx）

| boot | 内核 | auto-arm | 结果 |
|---|---|---|---|
| 19:02 | e6f83aa4（c05_copy 未改） | 没跑（marker/late.out 停在 17:55，无 zygisk 进程） | **root 成功**：工作中/4 超级用户/3 模块 |
| 19:30 | 1c378f69（c05_copy 加了 EACCES 重试 + 同 inode 跳过） | 跑了（late.out true；zygisk-ptrace64/zygiskd64 起来） | root 失败：获取 Root 失败 |
| 19:47 | 1c378f69 + chain 禁用 auto-arm + diag 子进程 | 没跑 | **仍 root 失败**（diag：uid0/ksu 域下 `id` 输出为空；`/data/adb/ksud debug info` 正常） |

结论：**root 失败与 auto-arm/zygisk 无关**，与 `c05_copy_file` 的修改（让 `/data/adb/ksud` 从 0 字节变成有效）强相关；
本次先回退 c05_copy 修改、恢复 e6f83aa4，并把 chain 的 auto-arm 调用处注释（代码保留），优先让 app 端可用。

**待查**（下次开启 auto-arm 前）：为何 /data/adb/ksud 变有效后，管理器 root shell 的 `id` 握手拿不到 `uid=0`
（`diag` 显示 `/data/adb/bin/id` 执行异常：mksh 报 `/data/adb/ksud[1]: syntax error: unexpected '('`）。

### 14.2 根因找到：c05_copy_file 跟随目的软链把 toybox 写坏（2026-12-16 20:3x）

诊断（diag-files）：
```
/data/adb/bin/id     size=534 hdr=23212f646174612f  ("#!/data/..."，是 /data/local/tmp/xargs 脚本)
/data/adb/bin/toybox size=534 hdr=23212f646174612f
/data/adb/bin/cat    size=534 ...
/data/adb/sh         size=314328 hdr=7f454c46 (正常 ELF)
/data/adb/ksud       size=7308096 hdr=7f454c46 (正常 ELF)
```
原因：`c05_install_bin_dir` 用 205 个软链（`id/cat/ls/... -> toybox`），之后
`c05_copy_file("/data/local/tmp/xargs", "/data/adb/bin/xargs")` 里 `xargs` 是软链 → `xargs -> toybox`；
`filp_open(dst, O_TRUNC)` 跟随软链，**把 toybox 本体截断并写成 534 字节的 xargs 脚本**
（`/data/local/tmp/start` 同理）。之前 `/data/local/tmp` 的 copy 因 EACCES 失败，所以 toybox 没被写坏；
一旦 EACCES 重试生效（19:30 之后），toybox 立刻被覆盖 → root shell 的 `id` 命令输出为空 →
libsu `SHELL.isRoot=false` → 管理器「获取 Root 失败」。**与 auto-arm/zygisk、与 /data/adb/ksud 都无关。**

修复：`c05_copy_file` 开目的前先 `kern_path(dst,0)`：同 inode（自引用）跳过；否则先 `unlink(dst)` 再
`O_CREAT|O_TRUNC`，避免穿透软链。
- 产物 **9d0f3ba3… / 6,814,879 B**（`build/c05/modules/sukisu/kernelsu.ko`，已留档）
- 补丁 49 文件/4245 行（对 HEAD 9840903，干净 apply）
- chain `c773f79771a5`（auto-arm 仍按用户要求停用，调用处 `if(0 && !autoload_fired)`）
- 下次 boot 验证：toybox 恢复 489512 字节 ELF、root shell 的 `id` 正常；确认后即可重新打开 auto-arm。

### 14.3 最终验证：新源码 + 自动 arm + root 全部通过（2026-12-16 20:53）

- KO `9d0f3ba35b5e`（6,814,879 B，35192-7/uapi7），chain `3a5b0e7c9bc7`（auto-arm 重新启用，symlink 修复版）。
- 启动到 uptime≈493s 加载；`ll.marker` mtime 更新（attr_errno=0）；`late.out`：`rearm: Injecting`。
- 进程：`ksud`、`zygisk-ptrace64`、`zygiskd64`、另一 `zygisk-ptrace64`（挂接 zygote）。
- 管理器 UI（35192-7）：**工作中 / 版本 35192-7 / 4 超级用户 / 3 模块 / Zygisk 实现：NyaZygisk v2.6（无「需要重启」）**。
- 即：新上游同步、自动 arm zygisk、root 用户列表三个目标同时成立。留档 `archive/evidence/2026-12-16/final-verify-arm-ok.txt`。
- 遗留仅剩早前的独立事项：软重启本 ROM 不支持、`18718b7` bisect、管理器 r1/35192 版本行为差异已由匹配源解决。

### 14.4 切到 Zygisk Next 时的两个注意点（2026-12-16 21:1x）

1. **主页「Zygisk Next 1.5.3」无「需要重启」是误报**：`ksud zygisk info` 的 `provider_info()` 用
   `is_provider_running("zygisksu")`，它按进程 `comm` 里是否含 `zygisk*` 判断；内置 NyaZygisk 的
   `zygisk-ptrace64`/`zygiskd64` 进程刚好匹配，于是把残留内置进程当成 Next 在跑。实测 ps 只有
   `/data/adb/ksu/zygisk/bin/{zygisk-ptrace64,zygiskd64}` 两个内置进程，无 `zn-daemon*`/模块目录进程。
2. **`zygisk switch <provider>` 才是真·热切换**（manager `switchToZygisk` 调它，上游注释：
   userspace only、立即生效）。它会停内置→清 staged→跑 provider 的 `zygisk-init.sh`/`post-fs-data.sh`/`service.sh`
   →等 daemon→失败回滚。只点「关闭内置」（`zygisk off`）不会启动 Next 的脚本。
3. chain 的 auto-arm 已改为**尊重内置 flag**：`/data/adb/ksu/.builtin_zygisk` 不存在（用户切到 Next）时
   跳过 `ksud zygisk on`，避免每次加载把内置又强行打开（chain `08d9c6ef7c2f`）。
