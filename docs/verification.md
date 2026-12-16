# 验收与测试方法（verification）

状态：初版，经用户粗略审阅并简要修正
最后更新：2026-12-13 20:46
适用范围：`README.md` / `HANDOFF.md` / `docs/**` 中所有"已验证 / 已打通 / 已实测"结论。

一句话：**没有判据、命令、期望输出和证据归属的结论，一律按"未验证"处理。**
本文件是判定口径的唯一入口；各文档只描述"发现了什么"，怎么证明归这里管。
> 2026-12-13 21:5x 修正：root 可用性判据改为**界面不出现「获取 Root 失败」**（§5.2）；
> 「12 次重启管理器 + logcat install result」判据作废，12-13 数据不可采用（baseline B-14/B-15）。

---

## 0. 怎么用

| 场景 | 动作 |
|---|---|
| 接手 / 想知道某事到底验证到哪一步 | 查 §4 能力矩阵，按 ID 找状态与判据 |
| 要复跑某个能力 | 按矩阵"执行"列跳到 §5 对应流程 |
| 任何新结论/新数据 | 先在 [baseline.md](baseline.md) 登记分类与置信度，再写进文档 |
| 改了内核侧代码或补丁 | 必须重跑 §5.1 与 §5.2，并更新 §3 产物谱系与矩阵状态 |
| 改了任何文档 | `python3 scripts/check-docs.py`，退出码必须 0 |
| 设备实验失败 | 失败也要登记进 §4/§6，写清做了什么和卡在哪步（这是验收与改进的核心数据） |

---

## 1. 通用纪律（设备侧）

> [!WARNING]
> 工作区存在任何未知变动时，首先验证造成的损坏情况，并确认操作方并明确告知用户，如果发现其他会话的双线程操作需立即停止己方操作并立即说明情况，要求用户进行决策或操作，以避免造成进一步损失。

| # | 纪律 | 依据 |
|---|---|---|
| D0 | 对任何数据有疑问必须先查阅文档及已验证数据，若未找到相关信息或文档与数据正确性存疑，应**向用户简要说明并问询求证** | 现有文档及相关数据因**双线推进**事件造成不同程度损坏，此事件前的文档与数据置信度较高，以 `commit` 与文档时间线为准 |
| D1 | **一次 boot 只跑一条链**；同 boot 第二条链必 panic | HANDOFF §34.1、§36.3 |
| D2 | 干净 boot：`sys.boot_completed=1`、`grep -c kernelsu /proc/modules`=0、电量充足、`low_power=0` | HANDOFF §27、§35.4 |
| D3 | 开火窗口：uptime ≥468s（脚本默认 470）；"550s 上限"只对已跑过链的脏 boot 有意义 | HANDOFF §34.1、§44.4 |
| D4 | `adb push` 后用 `chmod 755 /data/local/tmp/hold`；否则进程起不来且**没有日志**（易误判为构造崩） | stability-report 运行纪律 2 |
| D5 | 每轮先清 `gl-load.log` / `ml-kmsg.txt`，避免拿上一轮证据 | c05-sukisu-load.sh |
| D6 | 加载后几十秒内取完证据，向用户报告后询问是否以 `adb reboot` 收尾（BTK 仍指向我们的 keyring，无干净卸载） | HANDOFF §21、§30 |
| D7 | shell 读不到 `dmesg`/`/proc/kmsg`/`/proc/c05ksu`（域不同）；证据走 `/data/local/tmp/ml-kmsg.txt`、`/data/adb` 或模块落盘 | c05-sukisu-lkm §6.1 |
| D8 | `cat /dev/kmsg` 无 EOF 会挂死进程，必须 `toybox timeout 2 ...` | c05-hotreload-archive §3 |
| D9 | **UI 判据要轮询、不要写死等待**：每 ~10s dump 一次界面文本取最新；成功时无需等 90s（"必须 90s"来自不可采用的数据） | 2026-12-13 22:4x 实测 |
| D10 | 复位后先确认 adbd/无线调试（`init.svc.adbd` 常为 stopped）、端口用 `scripts/adbfind.py` 重找 | HANDOFF §44.4 |

---

## 2. 判据速查

### 2.1 errno / 返回码

| 值 | 含义 | 下一步 |
|---|---|---|
| 1 EPERM | `capable(CAP_SYS_MODULE)` 失败或 `modules_disabled!=0` | 查 helper 自检（euid/caps/域）与 md |
| 13 EACCES | SELinux 拒（文件标签 / self） | 确认 init permissive 是否落地（`dump_err=0`），不要换标签 |
| 8 ENOEXEC | vermagic / `__versions` / 未知符号 | 重核设备 CRC |
| 126 ENOKEY | 已过结构检查，只差受信证书 | BTK 没换成功或 keyring 无证书 |
| 129 EKEYREJECTED | 证书与签名不配对 | 签名必须 no-attr + 内嵌证书 |
| 74/65 | `module_signature` trailer 坏 | 查 28 字节 marker 与 12 字节 trailer |

完整表见 [c05-module-gate.md](c05-module-gate.md) §2。

### 2.2 关键日志行（必须逐字出现在证据里）

| 能力 | 判据行（期望值） | 反例 |
|---|---|---|
| 链武装 | `[w] lock chain ret=0`、`CMP_REQUEUE_PI ret=1` | `ret=-1 errno=22` → futex 复用；`errno=35` → 双链冲突 |
| 写落地 | `pcap 1 1 1` → `0 0 0`；或 `perf_event_paranoid` -1→0 | 只看到 `[c] returned` 不能证明写过 |
| 模块加载 | `[ml] load done=1 stage=4 ret=0 err=0`；`/proc/modules` 含 `kernelsu` | `errno=126` → 信任锚；`ret=256` → UMH/insmod |
| 表钩 | `hooked nr` 6 行 = 221/281/48/79/147/142 | <6 → 后端没挂全；出现 63/64 → 调试钩子残留 |
| 管理器识别 | `Crowning manager: uid=`、`Found manager base.apk`、`is_manager: 1` | 无 → driver fd / reboot magic（142）不对 |
| root 握手 | logcat `install result: true, cost: <300ms` | `false, cost: ~40050ms` + `ksu failed`/`su failed` |
| permissive | ring `perm: ... bits=N nodes=M`；`dump_err=0` | `dump_err=13` → 没落地 |
| OPPO 摘除 | 无 `oplus_root_check_succ`、无「安全警告」弹窗 | 出现即补丁点/时机不对 |

---

## 3. 产物谱系（KO ↔ 补丁 ↔ 上机结果）

**这是本仓库最容易出错的地方**：同一个"版本"有多份字节不同的 KO，结论必须绑定到具体 sha。

| KO 大小 / sha256 前 8 | 来源 | 上机结果 |
|---|---|---|
| 5,312,975 / `d9849d33…` | 12-04/05 期产物（docs/c05-sukisu-lkm §0 旧值） | 已加载、11 嵌 5 槽 hook（boot #9）；**文件已丢失** |
| 5,351,031 / `f00f5ebf…` | 含热重载 exit 恢复的失败分支 | **加载阶段 panic**（热重载线，已归档） |
| 5,357,383 / `59b0e1fc…` | 12-12「我的版本」（多 §11.6 代码） | A/B 中 false 40s（当时归因已被 §11.8 推翻） |
| 5,359,127 / `fdfe9561…` | 12-06 14:3x 文档称"当前产物" | 管理器 `工作中`；文件不在仓库 |
| ? / ? | **12-12 12/12 验收所用 KO** | 12/12 `install result: true`；**判据已作废（B-14），且无 sha，不可复核** |
| 5,335,103 / `aba1e192…` | 12-13 由 `3758aa8`（12-06 快照补丁）重编；**当前 `build/` 里就是这份** | 12-13 18:08/18:19 两次 `false, ~40055ms`（[c05-hist-build-report.md](c05-hist-build-report.md)） |
| （未构建） | 12-12 `4aba1f6` 之后的 HEAD 补丁 | **未上机** |

规则：

1. 任何验收记录必须写：**KO sha256 前 8 + 大小 + 补丁 commit/快照 + 上机时间/uptime**，缺一项即降级为"未验证"。
2. 仓库里的 `build/` 产物**不代表 HEAD 源码**（当前就是 12-06 快照的重编）。引用前用 `sha256sum` 核对。
3. 复算命令（写文档/做报告都贴这三条，不许手抄数字）：

```sh
sha256sum build/c05/modules/sukisu/kernelsu.ko
stat -c '%s %y' build/c05/modules/sukisu/kernelsu.ko
grep -c '^+++ b/' ports/c05/sukisu/c05-lkm.patch && wc -l ports/c05/sukisu/c05-lkm.patch
```

补丁口径：`grep -c '^+++ b/'` 计条目（当前 49，其中 1 个是误入的 `.probe-data-syms.txt`），`wc -l` 计行数（当前 4174）。旧文档里的 19/45/47/48/50 文件、3621/3888/3922/3965/4104 行都是各次快照，不再代表当前值。

---

## 4. 能力验收矩阵

字段：**判据**（机器可判）/ **执行**（命令或 §5 流程）/ **证据**（原始输出在哪）/ **归因**（失败时先看什么）。

### 4.1 L0 离线（不需要设备）

| ID | 能力 | 判据 | 执行 | 证据 | 归因 |
|---|---|---|---|---|---|
| CAP-01 | 构建 PoC `.so` | `built <path>` + `readelf` 显示 `ELF64`/`AArch64`/`DYN` | `DEFS=... OUTNAME=gl-sc2 bash build.sh exploit.c a64` | `build/exploit/<name>-a64.so`（gitignored） | 缺 clang/sysroot → [toolchain.md](toolchain.md) |
| CAP-02 | 构建并签名 ko | `EXIT=0`；末尾 28B = `~Module signature appended~`；`__versions` 含 `module_layout` | `SUKISU_WORK=/tmp/sukisu-mine bash ports/c05/sukisu/build.sh build` | `build/c05/modules/sukisu/*.sha256` | 签名规则见 [hello-ko-verify.md](hello-ko-verify.md) |
| CAP-03 | 设备 CRC 提取 | 输出 `self-check OK`、`printk=0x985558a1`、`module_layout=0xb5869efc` | `python3 tools/extract-c05-symvers.py /tmp/vmlinux-c05.elf /tmp/c05-device.symvers` | stdout | 无 `/tmp/vmlinux-c05.elf` → 从 `boot.img` 重建 |
| CAP-04 | 补丁可应用 | `patch -p1 --dry-run` 无 fuzz/无 skip | 干净树导出后 dry-run | 终端输出 | 补丁与上游 commit 不匹配 |
| CAP-05 | 文档一致性 | `check-docs` 退出 0、FAIL=0 | `python3 scripts/check-docs.py` | stdout | 按输出条目改文档 |

### 4.2 L1 设备链

| ID | 能力 | 判据 | 执行 | 证据 | 归因 |
|---|---|---|---|---|---|
| CAP-10 | 链武装（`ld`） | `[w] lock chain ret=0`、`CMP_REQUEUE_PI ret=1` | §5.1 | `/data/local/tmp/gl-load.log` | `errno=22` futex 复用；`errno=35` 双链 |
| CAP-11 | 零写/指针写落地 | `pcap 1 1 1 → 0 0 0` 或 `perf_event_paranoid` -1→0 | §5.1（`buildprof.sh p1`；paranoid 版用 next-steps §成功配置） | 同上 | 只有 `[c] returned` 不算 |
| CAP-12 | 模块加载 | `[ml] load done=1 stage=4 ret=0 err=0` + `/proc/modules` 有模块 | §5.1 | `ml-kmsg.txt` | 126 锚；8 CRC；13 permissive |
| CAP-13 | 表钩 6 站 | `hooked nr` = 221/281/48/79/147/142 | §5.1 + `bash scripts/c05-status.sh` | `ml-kmsg.txt` | 看 `ksu_hook(table)` 行与 sanity check |

### 4.3 L2 用户态闭环

| ID | 能力 | 判据 | 执行 | 证据 | 归因 |
|---|---|---|---|---|---|
| CAP-20 | 管理器识别 | `Crowning manager: uid=` + UI `Built-in / 工作中 / Syscall Table Hook (tamper)` | 开管理器，kmsg + 截图 | `ml-kmsg.txt`、截图 | driver fd（142）/ manager 包名 |
| CAP-21 | root 可用性 | 启动管理器后**数秒内进主界面**且 UI 无「获取 Root 失败」；失败时卡启动图标 + logcat 反复 warn | §5.2 | UI 文本 + logcat `Displayed` | 失败是实现问题，不是重启管理器能解决 |
| CAP-22 | app 级 su | 授权后 `su -c id` → `uid=0`；或 errno 从 127→126→0 | 管理器授权 MT 管理器后执行 | 终端 + logcat | 126 = ksud 无执行位 |
| CAP-23 | 超级用户列表 | UI 显示 `已授权 N / N' 个应用`；无 `FAILED BINDER TRANSACTION` | 打开「超级用户」页 | 截图 + logcat | binder 源域是否 permissive |
| CAP-24 | 永久授权跨 boot | ring `allowlist file: present size=2360`、`allowlist version: 4`；重启后授权仍在 | 授权 → reboot → 重新加载 → 查 UI | ring | `/data/adb/ksu` 是否存在、override_creds |
| CAP-25 | 刷模块 | `/data/adb/modules/<id>/module.prop` 存在 + `Metamodule mount script executed successfully` | §5.4 | logcat + 设备目录 | xargs 空 → MODID 空 |
| CAP-26 | permissive 运行时可切 | 写 `init` → ring `perm: init=721`、`bits=1 nodes=1`；写 `all` → `bits=16384 nodes=43` | §5.3 | ring | 线程未启动 / 文件权限 |
| CAP-27 | 默认 4 域 | ring `perm: list -> bits=4 nodes=2` 且管理器 root 仍 true | §5.3 | ring | 域集合少了 binder 链路 |
| CAP-28 | OPPO 检测摘除 | 无 `OPLUS_KEVENT_RECORD`、无「安全警告」、ksud `exec ret=0 comm=sh` | §5.1 后开管理器 root | kmsg + 截图 | 补丁点 `+0xe0→+0x78` |

### 4.4 L3 稳定性

| ID | 能力 | 判据 | 执行 | 证据 | 归因 |
|---|---|---|---|---|---|
| CAP-30 | 加载后看护 | `vwatch.sh` 退出 0；uptime 单调；system_server pid 不变；无新增 hang_detect | `SECS=300 bash scripts/vwatch.sh` | stdout | parked PI 链累积 / permissive 放宽副作用 |

### 4.5 L4 未验证台账（禁止在正文用完成时态）

| ID | 事项 | 现状 | 需要什么才能判 |
|---|---|---|---|
| U-01 | 12-12 12/12 验收对应的 KO sha | **缺**，且判据已作废 | 旧数据不可用；按 §5.2 的 UI 判据重测并记录 sha |
| U-02 | 当前 `build/` 产物（`aba1e192`）为何 false：是快照太旧还是 boot 随机性 | 12-13 两次 false；12-12 的 true 无 sha | 同一 KO 连续多次 + ring/logcat 逐行 diff |
| U-03 | `4aba1f6` 修正 `c05_perm_applied` 后，全量/4 域 A/B 的复测 | 未复测 | 成功 boot 上跑 §5.3 A/B |
| U-04 | zygisk 交接（「需要重启」→ 正常） | 未验证 | 加载后 `ksud zygisk on` + UI |
| U-05 | 软重启 `stop` 生效 | 判为不可用 | waitsys 信号源 |
| U-06 | permissive 最小集合（<4 域） | 未定 | 用 §5.3 二分 |
| U-07 | 热重载 `rmmod→insmod` | 失败（UMH exit 1） | 内核域 permissive / 换通道 |
| U-08 | `/data/local/tmp` 依赖固化 | 未做 | 模块自带 busybox/xargs/ksud |
| U-09 | sepolicy 注入 / late-load 完整初始化 | 未做（长期项） | init.rc 时机 |
| U-10 | kernel-port 内置内核路线 | 未构建未刷写 | 解 BL |

---

## 5. 复现实验手册

### 5.1 单链加载 + 取证（标准流程）

```sh
# 前置：D2 三项检查；KO 必须是本次要验的那份（记录 sha256）
bash scripts/c05-sukisu-load.sh            # 加载 + 基础取证
bash scripts/c05-sukisu-load.sh --verify   # 追加 R1/R2 检查（模块在载、hooks=6、无调试钩子）
```

期望：`[4/5] evidence` 段落里出现 `/proc/modules` 的 `kernelsu` 行与 6 条 `hooked nr`。
失败分流：

1. 没有 `load done` → 链的问题（CAP-10），只 reboot 重试，不要归因代码；
2. `load done=1 ret=-1 errno=X` → 模块闸门（CAP-12）：126 锚 / 8 版本 / 13 SELinux；
3. 加载成功但 hooks<6 → 后端（CAP-13）。

收尾：`adb reboot`（D6）。

### 5.2 root 可用性验收（原"12 次重启管理器"判据已作废）

> **作废（2026-12-13 用户判定）**：`12 次反复重启管理器` 和 `logcat install result: true` 都不能证明
> "管理器不再显示获取 Root 失败"。该文案是**实现问题**，与重启管理器无关；当日实测出现过
> logcat true 而界面仍失败。相关数据不可采用（baseline B-14/B-15）。

新判据（2026-12-13 22:4x 实测可用）：

```sh
# 1) 加载后不要强退管理器；清 logcat 再启动
adb shell 'logcat -c; monkey -p com.sukisu.nova -c android.intent.category.LAUNCHER 1'
# 2) 每 1s 轮询，≤20s 内应看到进入主界面（成功表征）
adb shell 'logcat -d -v brief | grep -q "Displayed com.sukisu.nova" && echo "opened"'
# 3) 取界面文本，确认无失败字样
adb shell 'uiautomator dump /sdcard/ui.xml >/dev/null 2>&1'
adb shell 'cat /sdcard/ui.xml' | grep -q '获取 Root 失败' && echo "FAIL: 获取 Root 失败" || echo "PASS: 无失败字样"
```

通过条件：2 在 ≤20s 内 `opened`，且 3 无命中。
失败表征：卡启动界面只显示图标（Splash Screen）、logcat 反复 warn，随后出现「获取 Root 失败！」。
不需要固定等 90s（"必须 90s"来自不可采用的数据，见 baseline §0.5）。
`scripts/c05-root-accept.sh` 的 12 次判据**已作废**，只保留作反面案例。
回归定位（permissive=all / `c05_rootsub=0` / 12-06 补丁 A/B）见 [root-known-good.md](root-known-good.md) §4。

### 5.3 permissive 切换与收窄

```sh
adb shell 'echo init > /data/local/tmp/c05-perm'                 # 收窄到 init
adb shell 'echo all  > /data/local/tmp/c05-perm'                 # 全量
adb shell 'echo init,servicemanager,system_server,untrusted_app > /data/local/tmp/c05-perm'
adb shell 'cat /data/local/tmp/c05ksu.txt | tail -5'             # 读 perm: 行（需 c05_ring_dump=1）
```

期望：`perm: <集合> -> bits=N nodes=M highbit=...`；写 `all` 后 shell 域立刻能读 `/proc/c05ksu`（证明收窄生效）。
注意：列表模式自动补 `init`；`ksu` 类型不存在，写它会整条指令不生效（安全兜底）。

### 5.4 刷模块

```sh
# 管理器里选 zip，或 root shell: ksud module install <zip>
adb shell 'ls /data/adb/modules/ ; cat /data/adb/modules/<id>/module.prop'
adb shell 'logcat -d | grep -iE "install|metamodule|ENOENT"' | tail
```

期望：`/data/adb/modules/<id>` 出现；`Metamodule mount script executed successfully`。
失败：`os error 2` → `MODID` 空 → 查 `/data/adb/bin/xargs` 与 busybox 兜底。

### 5.5 离线三件套

```sh
python3 scripts/check-docs.py          # 文档一致性（CAP-05）
python3 tools/extract-c05-symvers.py /tmp/vmlinux-c05.elf /tmp/c05-device.symvers   # CAP-03
git show HEAD:gl-sukisu-r1-kmsg.txt | head -5    # 历史证据（现已归档到 archive/evidence/）
```

---

## 6. 证据策略

| 类别 | 是否入 git | 说明 |
|---|---|---|
| 原始日志 `*.log`、`*.ctx` | 否（`.gitignore`） | 统一落 `logs/<线>/<日期>/`；设备侧 `/data/local/tmp/*.log` 复位后先 pull |
| 证据摘录 `*.txt` / 截图 | 是 | 放 `archive/evidence/` 下按日期分类，只留判据相关行；历史文件用 `git show HEAD:<file>` |
| 截图 | 是（少量） | 只作辅助，不作唯一判据 |
| 构建产物 `*.ko/*.so` | 否 | `build/` 下分类存放；留档副本进 `archive/artifacts/`（本地，不入 git）；用 sha256 + 构建命令代替 |

证据来源分级 **E0–E4** 与降权规则见 [baseline.md](baseline.md) §0。

每条验收记录的最小字段（写进报告/文档都必须有）：

```
时间: 2026-12-12 15:0x  boot uptime: 468s
KO:   <sha256 前 8> / <size> B     补丁: <commit 或快照名>
链:   <chain sha 前 8>             设备: PECM30 C.05 / 4.14.186+
判据: 原文粘贴（grep 到的行）
结果: PASS / FAIL（失败写卡在哪一步）
```

---

## 7. 常见验收方法错误（反模式，全部在本仓库真实发生过）

| # | 反模式 | 实例 | 正确做法 |
|---|---|---|---|
| P1 | 判据测的不是被测属性 | 壳域(1177)探针判 permissive（本来就该 EACCES）；`sched_setattr ret=0` 判"链走过"；`uid==0` 判 cred（附带写会把 uid 写坏）；kmsg dump 失败判"模块加载失败" | 选 DAC 放行、只被 SELinux 拒的靶子；判据要能区分"没发生"与"发生了但无效" |
| P2 | 单 boot 内重复当跨 boot 结论 | 12/12 只在同一 boot；另一 boot 结果不同（该例数据亦已降级） | 先确认属性粒度：per-boot 属性至少跨 2–3 个 boot |
| P3 | 采样窗口不足 | UI 22s 没横幅判"正常"，实际 ~80s 才进界面 | 先读 logcat 且每 10 秒采样一次 |
| P4 | 对照变量没真正生效 | `c05_perm=all` 因 applied 初值静默失效，"全量"对照作废 | 对照前读回生效值（ring 的 `perm: ... bits=`） |
| P5 | 结论没绑定产物 | 12/12 没记 KO sha，事后无法复核 | §6 最小字段；谱系见 §3 |
| P6 | 用"成功"反推机制 | 早期只能靠"加载成功"推断 BTK 写落地 | 补直接读回（glprobe 读 `builtin_trusted_keys`） |
| P7 | 流程走完当功能有效 | 软重启 emu 全流程走完但 `stop` 无感 | 判据取用户可感知结果，不取日志顺序（避免日志过时或非同窗口执行结果影响判断） |
| P8 | 一次放宽到底 | 宽窗口 permissive（0..383 / 0..10751）必挂 | 单 bit / 小窗口，先收窄再放宽 |
| P9 | 把相关性当因果 | "新版体积更大所以失败"，同 KO 换 boot 结果不同 | 先固定 boot 变量，再做 A/B |
| P10 | **把表象当原因** | "开机时间过长所以失败"（uptime 是协变量，不是原因） | 先归入 [baseline.md](baseline.md) §5 表象清单，只当观测；因果需对照或干预 |
| P11 | **用代理日志冒充 UI 结论** | 12-13：logcat `install result: true`，管理器界面仍「获取 Root 失败」 | 判据必须取界面文本；logcat 只作辅助 |

> 写结论前先过一遍这张表：**每条"已验证"都要能回答"反例长什么样"**。

## 8. 维护规则

1. 内核侧代码、补丁、构建脚本有改动 → 重跑 §5.1 + §5.2；同步更新 §3 谱系与 CAP-21 状态。
2. 新增/失败一次上机 → 都要登记（失败不是"没发生"）。
3. 文档里出现新的"已验证/已打通" → 必须有对应 CAP 或 U 条目，否则先记为 U。
4. 任何"当前产物 X B"必须带 sha256 前 8 与日期，否则删掉数字只留复算命令。
5. 改完文档跑 `python3 scripts/check-docs.py`；它会对失效链接、失效路径、过期 size/sha、`/tmp` 引用告警。
