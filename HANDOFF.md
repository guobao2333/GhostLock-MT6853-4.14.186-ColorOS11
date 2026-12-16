# HANDOFF — CVE-2026-43499 (GhostLock) / OPPO PECM30

状态：**当前**（2026-12-14 重写；旧版全文归档在 [archive/history/HANDOFF-upto-2026-12-13.md](archive/history/HANDOFF-upto-2026-12-13.md)）
最后更新：2026-12-16
交接先读顺序：**本文 → [baseline.md](docs/baseline.md) → [verification.md](docs/verification.md) → [root-known-good.md](docs/root-known-good.md)**

> 2026-12-13 之前的大量"已验证"结论基于错误判据（logcat `install result`、反复重启管理器、
> 单 boot 外推），**已作废，不可引用**。当前事实以本文与 baseline 为准；旧文档只作时间线参考。

---

## 0. 当前状态

| 项 | 值 |
|---|---|
| 设备 | OPPO PECM30 / 4.14.186+ / C.05（Android 11），bootloader 锁死，只能 LKM |
| 管理器 | **SukiSU Nova v3.0.0-r1（35192-7，uapi 7）**；内核 KSU_VERSION=35192（上游 9840903），ksud 35192 (uapi 7) |
| **可用版本** | **新上游 9840903：6,814,879 B / `9d0f3ba35b5e`**（chain `3a5b0e7c9bc7` / `08d9c6ef7c2f`，自动 arm + root 同时通过，20:53 1/1 boot）；回退点 `b006368`（`62796cc5`） |
| 成功判据 | 启动管理器后**数秒内进主界面**，且界面**不出现「获取 Root 失败」** |
| 失败表征 | 卡在启动界面只显示图标（Splash Screen），logcat 反复 warn，随后出现「获取 Root 失败！」 |
| 失败候选（已实测） | `18718b7`（12-06 10:32）重编 `7ca78b60`、HEAD 补丁重编 `f830f150` —— 均 UI 失败 |
| 未决 | **新上游 9840903 已同步并验证**（root-known-good §14）：20:53 boot KO 9d0f3ba3 + chain 3a5b0e7c，UI 工作中/4 超级用户/3 模块 + Zygisk NyaZygisk v2.6 无「需要重启」，自动 arm 与 root 同时通过；根因修复=c05_copy_file 先 unlink 目的（软链穿透写坏 toybox）；**软重启本 ROM 不支持**；`18718b7` bisect 未定；热重载已归档 |
| 工具链 | `/opt/android-sysroot` **已恢复**（2026-12-14，子代理实编验证）；deb 缓存在 `/opt/cache/deb/`（持久，勿放 /tmp）；内核树 `/tmp/kernel_src`、`/tmp/c05mod`、`/tmp/c05-device.symvers`、`/tmp/sukisu-mine` 都在 |

**一句话**：内核侧 + 管理器 root 已经有一个可复现的可用版本（b006368），新功能必须**以它为基线逐项移植**，
每一步都用 UI 判据验证，禁止整包合回 12-12 的代码。

---

## 1. 目标与硬限制

- 目标：在 C.05 上稳定拿到 root（管理器可用、app 级 su 可用、超级用户列表/授权/刷模块可用）。
- 限制：bootloader 锁死不能刷内核；`CONFIG_MODULES=y + MODULE_SIG_FORCE`；`KALLSYMS_ALL=n`；
  `SECURITY_SELINUX_DEVELOP=n`（无 setenforce）；无 kprobes/frace-syscalls；ColorOS 有内核 root 检测与 stdio 锁。
- 只能走：自签模块 + `sys_call_table` 直挂（SukiSU table hook）。

---

## 2. 漏洞与利用原语（摘要）

`kernel/locking/rtmutex.c` 的 `remove_waiter()` 用 `current` 而不是 `waiter->task` 清 `pi_blocked_on`；
`FUTEX_CMP_REQUEUE_PI` 失败回滚后留下悬垂指针 → 对该 task `sched_setattr()` 走 PI 链，按喷在旧栈位置的假数据执行。

| 原语 | 判据 |
|---|---|
| 零写 / 指针写 | `pcap 1 1 1 → 0 0 0`；`perf_event_paranoid` -1→0；只有 `[c] returned` 不算 |
| PMI 泄漏 | 两次采样一致才用；ring 回绕要处理 |
| cred 接管 | `euid==0` + `CapEff=0x3fffffffff` + `/data/adb` 可写（**不要用 `uid==0`**） |
| 链武装 | `[w] lock chain ret=0`、`CMP_REQUEUE_PI ret=1`；`ret=-1 errno=22` = futex 复用 |

细节见 [c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md)（历史快照）与 [next-steps.md](docs/next-steps.md)（更早时间线）。

---

## 3. 已知可用配置与产物谱系

**可用基线**：上游 `1439545f` + `b006368` 补丁（`git show b006368:ports/c05/sukisu/c05-lkm.patch`）
在干净 worktree 重编。关键点：**permissive 全量**、stdio 锁绕行（`/data/adb` 副本）、加载闭环 4 修复。

| KO | 大小 / sha256 前 8 | 来源 | 结果 |
|---|---|---|---|
| `62796cc5` | 5,334,047 | `b006368`（12-06 08:18） | **UI 通过 2/2 boots**（留档 `archive/artifacts/2026-12-13-working-62796cc5/`） |
| `7ca78b60` | 5,335,103 | `18718b7`（12-06 10:32） | UI 失败（留档 `...-known-good-regression/`） |
| `f830f150` | 5,367,359 | HEAD 补丁（12-12） | UI 失败（留档 `...-head-f830f150/`） |
| `aba1e192` | 5,335,103 | `3758aa8` 快照重编 | UI 失败（与 18718b7 同一份补丁） |

补丁口径：`grep -c '^+++ b/'` + `wc -l`（当前 49 项 / 4174 行，含 1 个误入文件）。
产物口径：`sha256sum` + `stat -c%s`；**任何结论必须绑定 KO sha**。

---

## 4. 回归点与候选

| ID | 候选 | 置信度 | 验证方式 |
|---|---|---|---|
| R1 | 12-12 `289fb26` 默认 permissive `all`→4 域 | 中高 | 在可用基线上只改这一项，UI 判据 |
| R2 | 12-12 `86b7655` root 子树任务标记 | 中 | `c05_rootsub=0` 回退对照 |
| R3 | `18718b7` 的 permissive 重写 / xargs+busybox 复制 | 中高（已证该版 UI 失败） | bisect 两处改动 |

**已确认的反证**：旧文档说"12-06 10:32 修好"是错的；`18718b7` 重编后 UI 失败，而更早的 `b006368` 通过。

---

## 5. 仓库结构与产物规则（2026-12-13 起）

```
build/                构建产物（git 忽略）
  exploit/            exploit.c 编出的 .so（回归脚本默认找这里）
  c05/                设备模块线：modules/<name>/*.ko + .sha256、symvers/、certs/、glc/
logs/                 运行日志（整目录忽略，只保留 README）：c05/<日期>、exploit/<日期>、accept/
archive/              留档：artifacts/<日期>-<用途>-<sha8>/（KO/SO，本地）、
                      evidence/<日期>/（证据摘录+截图，入 git）、history/（旧文档）
```
根目录只放源码/脚本/文档/输入镜像（`boot.img`），**禁止**再往根目录写 `.log/.ctx/.ko/.so/.txt`。
完整规则见 [README.md](README.md) 与 [logs/README.md](logs/README.md)。

---

## 6. 标准流程

**加载（一次 boot 一条链）**

```sh
export ANDROID_ADB_SERVER_PORT=5039
python3 scripts/adbfind.py 192.168.1.3              # 端口每次重启都变
# 前置：boot_completed=1、grep -c kernelsu /proc/modules = 0、uptime≥470s、电量充足
bash scripts/c05-sukisu-load.sh                     # push/fire/等待 load done/取证
```

**验收（UI 判据，≤20s）**

```sh
adb shell 'logcat -c; monkey -p com.sukisu.nova -c android.intent.category.LAUNCHER 1'
# 每 1s 轮询：出现 "Displayed com.sukisu.nova" = 已进主界面
adb shell 'uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; cat /sdcard/ui.xml' | grep '获取 Root 失败'
# 无命中 = PASS；卡 Splash + logcat 反复 warn = FAIL
```

**收尾**：`adb reboot`（BTK 仍指向我们的 keyring，没有干净卸载）。
日志落 `logs/c05/<日期>/`；证据摘录入 `archive/evidence/<日期>/`；KO 留档进 `archive/artifacts/`。

---

## 7. 判据与数据置信度

- **有效判据**：UI 文本（见 §0）；logcat `install result` 只是代理；"12 次重启管理器"、"uid==0"、"单 boot 外推" 均已作废。
- **数据批次**：双线程事件（2026-12-06 01:55–02:25）之后数据降级引用；**2026-12-13 22:00 前**基于 logcat 的结论全部不可采用；22:4x 起用 UI 判据的结果可用（用户现场确认）。
- 详见 [baseline.md](docs/baseline.md)（B-14/B-15/B-20/B-22、C1–C6 分类、E0–E4 来源）。
- 表象清单（禁止当原因）：uptime、KO 体积、boot 号、构建时间、日志顺序、"流程走完"。

---

## 8. 已知坑（精简版）

1. **一次 boot 只跑一条链**；同 boot 第二条链会崩（半机制，机理为 parked 链累积）。
2. **uptime ≥470s 是经验纪律**，不是因果；长 uptime 实测也能加载成功。
3. `adb push` 后用 `chmod 755 /data/local/tmp/hold`，否则进程起不来且**没有日志**。
4. 每轮先清 `gl-load.log` / `ml-kmsg.txt`，避免拿上一轮证据。
5. shell 读不到 `dmesg`/`/proc/kmsg`/`/proc/c05ksu`；证据走 `/data/local/tmp/ml-kmsg.txt`、`/data/adb` 或模块落盘。
6. **ColorOS stdio 锁**：root 进程 exec 系统分区二进制时 fd0/1/2 被换 `/dev/null`；必须 exec `/data/adb/` 副本。
7. manager root 需要 **permissive 全量**（b006368 证据）；4 域未验证。
8. `ksud` 必须每次重拷 0755；`id`/`which`/`xargs`/`busybox` 副本缺一不可（刷模块）。
9. OPPO 内核 root 检测：`oplus_root_check_succ` 入口 patch + 调用点 `+0xe0→+0x78`（`0x17ffffe6`）。
10. 采信结论前先过 [verification.md](docs/verification.md) §7 的反模式（P1–P11）。

---

## 9. 文档地图（状态）

| 文档 | 状态 | 用途 |
|---|---|---|
| HANDOFF.md（本文） | **当前** | 当前事实、流程、下一步 |
| [baseline.md](docs/baseline.md) | **当前** | 基准数据/置信度/判据/表象清单 |
| [verification.md](docs/verification.md) | **当前** | 验收矩阵、反模式、证据策略 |
| [root-known-good.md](docs/root-known-good.md) | **当前** | 可用版本、回归时间线、实验顺序 |
| [review-2026-12-13.md](docs/review-2026-12-13.md) | **当前** | 12-13 文档审查与修正记录 |
| [c05-sukisu-lkm.md](docs/c05-sukisu-lkm.md) | **历史快照（≤12-13）** | 机制/移植细节；判据与"当前"状态以本文为准 |
| [c05-hist-build-report.md](docs/c05-hist-build-report.md) | 过程记录（结论不可采用） | logcat 判据时期的失败记录 |
| [kernel-c05.md](docs/kernel-c05.md) / [c05-static-syms.md](docs/c05-static-syms.md) | 参考 | 符号/偏移台账（prio 已更正） |
| [c05-module-gate.md](docs/c05-module-gate.md) / [hello-ko-verify.md](docs/hello-ko-verify.md) / [c05-probe-module.md](docs/c05-probe-module.md) | 参考 | 加载闸门/签名/探针方法 |
| [toolchain.md](docs/toolchain.md) | 参考 | 交叉编译（注意 sysroot 已缺失） |
| [next-steps.md](docs/next-steps.md) / [stability-report.md](docs/stability-report.md) / [target-test.md](docs/target-test.md) / [c05-modvars.md](docs/c05-modvars.md) / [c05-ksu-load.md](docs/c05-ksu-load.md) | 历史 | 时间线/旧线记录 |
| [c05-hotreload-archive.md](docs/c05-hotreload-archive.md) / `archive/history/` | 归档 | 已放弃/旧版全文 |

---

## 10. 下一步（按顺序，每步 UI 判据）

0. ~~软重启~~ —— **判定本 ROM 不支持**（stop 不发信号、`reboot userspace` 是 no-op、kill 会整机重启；
   见 root-known-good §11.7）。管理器入口应隐藏/禁用，不再投入。
1. **基线复建**：用 `b006368` 在 `/tmp/ksu-0806` 重编，确认 `62796cc5` 可复现（跨 boot 已 2/2，可再抽验）。
2. **移植运行时 permissive 切换**（12-12 `ecae074`），**保持默认 `all`**；验证 UI 通过 + 切换/回退可用。
3. ~~移植 root 子树标记 + 4 域收窄~~ —— **已完成**：变体 Q2（`51f86ef4`）2/2 boots UI 通过，
   ring 可见 `rootsub: mark` 与 4 域 perm（root-known-good §10）。下一步：自然使用观察 + 确认 `u:r:ksu:s0` 来源。
4. **最后再试 4 域默认**（`289fb26`），且必须跨 boot；任何一步 UI 失败就回退该项，不要叠加。
5. **bisect `18718b7`**：permissive 重写 vs `xargs`/`busybox` 复制，找出引入回归的那一处（修模块安装可能需要）。
6. 长期：zygisk 交接、软重启 `stop`、热重载、`/opt/android-sysroot` 重装。

---

## 11. 历史

- 旧版 HANDOFF 全文：[archive/history/HANDOFF-upto-2026-12-13.md](archive/history/HANDOFF-upto-2026-12-13.md)（含各次实验、失败路径、事故；其中的"已验证"按 §7 降级）。
- 探索时间线：[docs/next-steps.md](docs/next-steps.md)；稳定性旧记录：[docs/stability-report.md](docs/stability-report.md)。
