# 基准数据登记与置信度（baseline）

状态：**当前**（基准事实的唯一入口）
最后更新：2026-12-13 22:0x（用户打断并纠正验收判据；12-13 数据作废，见 §0.5/§3）
配套：[verification.md](verification.md)（验收方法）、[review-2026-12-13.md](review-2026-12-13.md)（问题清单）

一句话：**先定"这是什么类别的数据、证据在哪、置信多少"，再谈结论。**
含糊允许缺失，但必须写"未知 + 复测方式"；**表象不得进入因果**。

---

## 0. 规则

### 0.1 分类

| 类 | 含义 | 例子 |
|---|---|---|
| C1 观测 | 可复现的读数/日志/命令输出 | `sha256sum`、`/proc/modules`、logcat 行 |
| C2 相关 | 两变量共现，未排除混杂 | "晚加载后 Oops"、"体积大后失败" |
| C3 因果 | 有干预/机制证据并排除主要混杂 | "补 fd 后 seccomp 报错消失" |
| C4 机制推断 | 源码/反汇编推得，未上机验证 | prio 三元组、`oplus_root_check` patch 点 |
| C5 纪律 | 人为约定，不是事实 | 开火窗口、一次 boot 一条链 |
| C6 未知 | 证据不足或互相冲突 | 12-12 用的 KO、软重启根因 |

### 0.2 置信度与来源

置信度：**高 / 中 / 低 / 未知**。
来源等级：**E0** 现在可复现 > **E1** 入库证据（git/代码）> **E2** 一次性设备日志 > **E3** 文档转述 > **E4** 用户记忆。

### 0.3 权重规则（含降权）

1. 用户答案含"可能/好像/好像记得/不清楚/似乎" → **降一级**。
2. 与可复现证据冲突 → 判 **C6 存疑**，冲突原文写进 §3，**不静默覆盖**。
3. 仅文档转述、原始证据不可得 → 上限 **中**。
4. 单次观察、无对照 → 上限 **中**；复现 ≥2 次一致 → 可给 **高**。
5. 多来源一致（E0/E1 + 用户确认）→ **高**。

### 0.4 问答协议

- 每批 3–5 问；每问先给我的候选判断与当前置信度，再请用户确认/否认/给权重。
- 回答后立即落表（§3）：时间 + 原话摘要 + 分类/置信度变化 + 理由。
- **打断规则**（任一触发即停手请示）：一条基准影响 ≥2 条结论却找不到证据；用户记忆与证据冲突；需要上机才能判定；发现新的数据损坏。
- **用户打断 = 最高优先级**：立即停设备操作 → 记录当时设备/产物状态 → 更新目标与计划 → 重新确认判据；不得继续跑原计划，也不得把已跑出的数据当结论。
- **判据先于验证**：判据本身被用户否决时，之前基于它的所有"通过/失败"一并作废（如 2026-12-13 的 12/12 与 1/1）。

---

## 0.5 数据批次置信度（用户 2026-12-13 判定）

| 批次 | 时段 | 可用性 |
|---|---|---|
| 双线程事件前 | ≤ 2026-12-05 | 相对较高；仍需逐条看判据 |
| 双线程事件后 | 2026-12-06 起 | **降一级引用**；只作线索 |
| 2026-12-13 | 当日全部 | **不可采用**（用户："结论更是错得离谱"） |

引用任何结论必须标批次；12-13 的数据只能当"过程记录 / 反例"。

## 1. 基准事实表

| ID | 事实 | 分类 | 置信度 | 来源/证据 | 复现或证伪 | 备注 |
|---|---|---|---|---|---|---|
| B-01 | 目标机 = PECM30 / 4.14.186+ / C.05（Android 11） | C1 | 高 | HANDOFF §1 + 用户确认（E4） | `adb shell uname -a` / `getprop ro.build.version.release` | — |
| B-02a | `build/c05/modules/sukisu/kernelsu.ko` 当前 = 6,814,879 B / `9d0f3ba3…`（2026-12-16 上游 9840903；12-13 旧值见 B-02c（无路径标注）） | C1 | 高 | `sha256sum` + `stat`（E0） | 复算命令见 verification §3 | 文件事实 |
| B-02b | 这份 KO 是不是"要继续用的那份" | C6 | 未知 | 用户答"不确定"（E4） | 由 §4 决定：重编 + 记录 sha | 来源存疑 |
| B-02c | 5,335,103/`aba1e192` 那份由 `3758aa8`（12-06 快照补丁）重编，与 HEAD 补丁不同源 | C1 | 高 | hist-build-report §3 + 本地文件 | 比对补丁 `grep '^+++ b/'` | **不代表 HEAD** |
| B-02d | 2026-12-13 21:4x 由 HEAD 补丁重编的 KO = 5,367,359 B / `f830f150…`（KSU_VERSION=35004） | C1 | 高 | `sha256sum` + 构建日志（E0/E1） | `bash ports/c05/sukisu/build.sh build` | 加载成功（11456s）；**可用性判定不可采用**（B-15） |
| B-03 | 12-12 的 12/12 验收所用 KO | C6 | 未知 | 用户："当时就没记"（E4，确认流程缺口） | 改用 UI 判据重测并记录 sha（§4） | 不能贴到任何产物 |
| B-04 | 12-13 18:08/18:19 两次 false 用的是 B-02a 那份 | C6 | 不可采用 | hist-build-report §4（E2）；用户判定 12-13 结论不可采用 | 仅作过程记录 | **结论作废** |
| B-05 | prio 三元组 `0x8c / 0x90 / 0x94` | C4 | 中 | `exploit.c:2854-2855` 写 +0x90/+0x94（E1）；用户："其他会话似乎验证过，我不清楚" | 按 §4 复算（反汇编 `__sched_setscheduler`） | 生成 profile 的 132/144 是错的 |
| B-06 | 默认 permissive = 4 域，`all` 可运行时切回 | C1/C4 | 高 | commit `289fb26` + 用户确认（E4） | ring `perm: ... bits=4 nodes=2` | 4 域以下未验证（U-06） |
| B-07a | 同一 boot 跑第二条链会崩 | C1 | 高 | 多次观察（E2/E3） | 复现会耗一次 boot，谨慎 | 现象 |
| B-07b | 机理 = parked PI 链累积 | C4 | 中 | 用户判"半机制"（E4） | 需一次 boot 内两条链的对照 | 半机制 |
| B-08a | `uptime ≥468s` 开火是**经验纪律** | C5 | 高 | 用户明确判定（E4） | — | 不是事实 |
| B-08b | "642s 晚加载导致 Oops" | C2 | 低 | 用户："Oops 只是相关"（E4）；文档单次记录（E3） | 需控制变量对照 | **不得写成因果** |
| B-09 | "KO 体积不影响成功率"（体积只是相关） | C2 | 高 | §11.6 A/B：同 KO 换 boot 结果不同（E2）+ 用户同意 | 复测见 U-03 | 真正变量疑为 boot |
| B-10a | 软重启现象：流程走完、`stop` 无感、`boot_completed` 回 1 | C1 | 高 | §11.3 日志（E2） | 复跑 `ksud soft-reboot` | 现象 |
| B-10b | 软重启根因 = `waitsys` 收不到 stop 信号 | C6 | 低 | 文档推断（E3）；用户"记混了"（E4） | 需 ksud/init 侧打点 | 与 stdio 锁**不是**一回事 |
| B-11a | 提权后 UI 基本都显示「需要重启」（zygisk） | C1 | 中高 | 用户多次观察（E4，原话见 §3） | 开关 zygisk 后看 UI | 装过某 zygisk 模块后一直如此 |
| B-11b | 「需要重启」的机理 = 没跑 `post-fs-data` 交接 | C4 | 低 | 源码注释 + 两张截图（E3） | 按 §4 做一次开关对照 | 用户："不知道相关性" |
| B-12 | allowlist 授权跨 boot 可用 | C1 | 中高 | 12-10 ring `size=2360`/`version: 4`（E2）+ 用户"一直都成功"（E4） | 重启后再查 UI + ring | 版本号只测过 1 次 |
| B-13a | "uptime 越长越容易失败" | C2 | 低 | 用户观察"最低 uptime 成功率最高"（E4），无对照表 | 按 boot 记录 uptime + 结果做表（§4） | **相关，非因果** |
| B-13b | uptime 是表象/协变量 | C5 | 高 | 用户同意（E4） | — | 禁止进因果 |
| B-14 | **成功判据 = 管理器界面不出现「获取 Root 失败」** | C5 | 高 | 用户指定（2026-12-13 21:5x） | `uiautomator dump` / 截图 OCR 取文本后 grep；logcat 仅辅助 | 12-13 实证：logcat true 而界面仍失败 |
| B-15 | **2026-12-13 22:00 前（logcat 判据时期）的结论不可采用** | C5 | 高 | 用户判定"错得离谱"（E4） | — | 仅作过程记录/反例；22:4x 起 UI 判据结果可用 |
| B-16 | root 管理器一直用 SukiSU（`com.sukisu.nova`） | C1 | 高 | 用户确认（E4）+ 历史日志 | `pm list packages \| grep sukisu` | 不是 KernelSU 官方管理器 |
| B-17 | 最近已知可用 root 配置 = 12-06 10:32 `18718b7`（全量 permissive + stdio 锁绕行 + 加载闭环 4 修复） | C2 | 中高 | 时间线文档（E3）+ commit（E1）；无 UI 存档 | [root-known-good.md](root-known-good.md) §2 | 产物 sha 两处记录不一致（C6） |
| B-18 | 回归候选 R1：12-12 `289fb26` 把默认 permissive 从 `all` 收到 4 域 | C3 | 中高 | commit diff + 12-06 "RootService 可用"记录 | 加载后写 `c05-perm=all` 只改这一项，看 UI | 依据是已作废的 logcat 判据 |
| B-19 | 回归候选 R2：12-12 `86b7655` root 子树任务标记 | C4 | 中 | commit + 机制 | 置 `c05_rootsub=0` 对照 | 有回退开关 |
| B-20 | `b006368`（12-06 08:18）重编 KO `62796cc5`：界面无获取 Root 失败 | C1 | 高 | **2/2 boots** UI 文本 + 用户确认（E1/E4） | 继续观察自然使用 | 已确认 |
| B-22 | 成功 = 管理器数秒内进主界面；失败 = 卡启动图标 + logcat 反复 warn | C1 | 高 | 用户观察 + 两次实测 | 启动后 1s 轮询、≤20s 判定 | 不需要固定 90s |
| B-21 | `18718b7` 全量（narrow + xargs/busybox 复制）UI 失败 2/2；单独任一处改动可通过 | C2 | 中 | 同设备同流程 A/B 对照（见 root-known-good §8） | 再测 B 的第 2 个 boot | 不能归因到单一改动 |
| B-23 | `/opt/android-sysroot` 已恢复，exploit.so 可重编 | C1 | 高 | 子代理用 clang 实编验证通过（临时产物已清理，E1） | 见 toolchain.md | deb 缓存 `/opt/cache/deb/` |
| B-24 | `c05-sukisu-load.sh` 曾把"模块已载"误报 fail | C1 | 高 | 两次实测（A/B 轮） | 已加 /proc/modules 兜底 | 假阴性，非链失败 |
| B-25 | 失败时管理器卡 Splash 与 adb 短暂 offline 同时出现（用户观察） | C2 | 中 | 用户现场观察；两次失败/离线同窗 | 同 boot 记录 `dumpsys window` 与 adb 状态 | 相关，不推断因果 |
| B-30 | `adb reboot` 可能不生效；必须用 uptime 回落验证 | C1 | 高 | 02:49 返回 0 但 uptime 未回落（1128） | `echo $(cut -d. -f1 /proc/uptime)` 前后对比 | 之后每次 reboot 都先验 uptime |
| B-26 | 变体 P（b006368 + 运行时 perm，默认 all）UI 通过 | C1 | 中高 | 2/2 boots（含干净 boot）；UI 1s 进主界面 | 自然使用观察 | 5,355,359/`3f99e8ca` |
| B-27 | 软重启第一步失败：`stop` 写 `ctl.stop` 被拒（errno 13） | C1 | 高 | Q2 logcat；Q3 改写后该错误消失 | 已修（Q3，`742ab0b6`） | 改为 /data 副本后生效 |
| B-29 | Q3 后 stop 生效但 zygote/system_server 不退出（stopping 卡住） | C1 | 高 | Q3 实测 4 分钟采样 | 关 zygisk/只停 zygote 再测 | 不是超时问题 |
| B-31 | kill system_server 会触发整机重启（不能做软重启） | C1 | 高 | Q4 实测：zygote restarting → 整机 reboot，uptime 142/ko=0 | — | 该方案否决 |
| B-32 | 只停 zygote 仍卡：**init 没有给 zygote64 发 SIGTERM**（状态只置 stopping） | C1 | 高 | 03:53 三份 dump：741 在 runSelectLoop、SigCgt 无 bit14、无 pending | 停 zygote_secondary 对照 | 之前"SIGTERM 已捕获"用了错 pid（740=netd），作废 |
| B-34 | pid 映射：740=netd、741=zygote64、742=zygote(32位) | C1 | 高 | `pidof`/`ps` 实测 | — | 修正旧分析 |
| B-35 | 该 ROM 的 init 对 `ctl.stop` 只置 stopping、不发终止信号 | C1 | 高 | stop zygote_secondary 后 pid 742 仍活、state=S | — | stop 路线的软重启不可行 |
| B-36 | `reboot userspace` 在干净 boot 上也是 no-op | C1 | 高 | 04:3x 干净 boot 实测：Success 但 ss pid/uptime 不变 | — | 与 A12 以下不支持一致 |
| B-37 | 本 ROM 无可行软重启（stop/userspace/kill 全否决） | C1 | 高 | 见 root-known-good §11.7 汇总表 | 管理器应隐藏入口 | 结论定稿 |
| B-38 | Zygisk「需要重启」根因：内置与 Zygisk Next **都未启用**；`ksud zygisk on` 可即时修好 | C1 | 高 | zygisk status before/after（fully_active true，zygote injected） | 已由 chain 自动执行 | 重启后不自动 arm 的问题已解决 |
| B-39 | chain 加载成功后自动 `ksud zygisk on` 生效 | C1 | 中高 | 16 日实测：late.out=true、monitor/daemon 进程、runtime prop tracing/injected/running、zygisk-sui 已加载 | — | 1/1 boot；待跨 boot 复测 |
| B-40 | 管理器 r1（35175-6）首页仍显示「需要重启」而实际运行中 | C1 | 高 | 根因：新 ksud 读 /data/system_de/nyazygisk，旧监控写 /data/system/nyazygisk | 软链后 status fully_active、UI 正常 | 已定位并修（chain 自动建链） |
| B-41 | c05 补丁已同步到新上游 9840903，新 KO e6f83aa4 (6,814,063 B, KSU_VERSION 35192) | C1 | 中高 | 构建成功、49 文件补丁 apply 全绿；19:02 boot 管理器 35192-7 root 成功 | 当前基线 | 1/1 |
| B-42 | 根因隔离：root 失败与 auto-arm/zygisk 无关 | C1 | 高 | auto-arm 开/关均 root 失败；19:02 未改 c05_copy 时 root 成功 | 已查清为 B-43 | — |
| B-43 | 根因：c05_copy_file 目的路径是软链时（/data/adb/bin/xargs -> toybox），O_TRUNC 穿透把 toybox 本体写成 534B xargs 脚本；toybox applet 全坏 → `id` 空输出 → libsu isRoot=false → 获取 Root 失败 | C1 | 高 | diag-files: /data/adb/bin/{id,toybox,cat,ls} 534B + hdr "#!/data/"；/data/adb/sh 与 ksud 正常 ELF | 修 c05_copy_file：同 inode 跳过、否则先 unlink 目的再拷贝 | 已修 |
| B-44 | 新源码 9840903 + 自动 arm + root 同时验证通过（KO 9d0f3ba3，chain 3a5b0e7c） | C1 | 高 | UI：工作中/35192-7/4 超级用户/3 模块；Zygisk=NyaZygisk v2.6 无需要重启；late.out rearm: Injecting；zygisk 进程 4 个 | — | 1/1 boot（20:53） |
| B-45 | Zygisk Next 主页「无需要重启」是误报；热切换需 `ksud zygisk switch <provider>`；chain auto-arm 已改为尊重 `/data/adb/ksu/.builtin_zygisk` flag | C1 | 高 | ksud `provider_info()`/`is_provider_running("zygisksu")` 按 comm 含 zygisk 匹配到残留内置进程；ps 只有内置进程无 zn-daemon（root-known-good §14.4）；chain `08d9c6ef7c2f` | 切到 Next 后再重启验证 | 待 Next 实机验证 |
| B-33 | zygisk 在更早测试中已全部关掉，时间不详 | E4 | 低 | 用户说明 | 复现时记录 zygisk 状态 | 不作主因佐证 |
| B-28 | `u:r:ksu:s0` 为主线 KSU 授权的预期域；root/刷模块此前可用 | C1 | 高 | 用户确认（E4） | — | 旧文档"无 ksu 域"已过时 |

---

## 2. 因果主张筛选（文档里"导致/因为/原因"逐条过）

| 主张 | 出处 | 判定 | 依据 |
|---|---|---|---|
| 64x s 晚加载导致 Oops | HANDOFF §44.4、主文档 §11.4 | **C2 相关** | 用户判定"只是相关"；无对照 |
| KO 体积导致成败 | 主文档 §11.6 | **C2 相关** | 同 KO 换 boot 结果不同 |
| 同 boot 第二条链必崩 | HANDOFF §34.1 | C1 现象 + C4 机理 | 多次观察；机理为推断 |
| pid 槽满导致 shell 超时 | 主文档 §11.6 | **C2 相关**（原判 C3，因 12/12 判据作废而降级） | 换任务标记后表面改善，但判据无效 |
| 宽窗口 permissive 导致挂死 | HANDOFF §13 | C1 现象 + C4 机理 | 多次窗口实验；机理未证 |
| `xargs` 空导致 MODID 空/ENOENT | HANDOFF §44.1 | **C3 因果** | 补 xargs 后安装成功 |
| `tp_marker` 缺 include 导致 32 位截断 | 主文档 §11.2 | **C3 因果** | 修复后不再崩 |
| seccomp 导致 `blocked` | 主文档 §6.1 | **C3 因果** | exec 前补 fd 后报错消失 |
| ColorOS 按"系统分区路径"锁 stdio | 主文档 §6.3 | **C3 因果** | 同字节副本恢复管道（对照） |
| 软重启因 `waitsys` 收不到信号 | 主文档 §11.3 | **C6 未证实** | 只有现象与推断 |
| zygisk 因缺 `post-fs-data` 交接 | 主文档 §11.7 | **C4 推断** | 源码注释 + 截图，未做开关对照 |

处置：C2 的表述在文档里改为"相关/疑似"，禁止写"导致"；C6/C4 一律带"未证实/未验证"。

---

## 3. 本轮问答记录（2026-12-13 21:0x–21:2x）

| 轮 | 问 | 回答摘要（原话/选项） | 判定变化 |
|---|---|---|---|
| 1 | 目标机是否 PECM30/C.05 | 是 | B-01 → C1/高 |
| 1 | 继续用哪份 KO | **不确定** | B-02b → C6/未知 |
| 1 | 12/12 用哪份 KO | **当时就没记** | B-03 → C6，确认流程缺口 |
| 1 | 12-13 两次 false 是否同一份 | 记不清 | B-04 保持中（以报告为准） |
| 1 | uptime 窗口/642s Oops | "纯经验纪律，Oops 只是相关" | B-08 → C5 + C2（**因果降级**） |
| 2 | 0x94 是否亲自复算 | "其他会话似乎验证过，我不清楚" | B-05 → C4/中（非本人 E0） |
| 2 | 默认 permissive | 默认 4 域 | B-06 → 高 |
| 2 | 一次 boot 一条链 | **半机制：parked 链会累积** | B-07 → 现象 C1/高 + 机理 C4/中 |
| 2 | 体积是否只是相关 | 同意 | B-09 → C2/高 |
| 2 | 软重启根因 | "记混了…应该是记错了"（把 stdio 锁混进来） | B-10 → 现象 C1 + 根因 C6（**记忆混淆，已分开**） |
| 3 | stdio 锁 vs 软重启是否同一件 | 我记混了 | 两个问题分离登记 |
| 3 | zygisk 是否实测 | "每一次提权后都观察过，基本都需要重启；有一次似乎正常；装过某 zygisk 模块后一直需要重启" | B-11 → 现象 C1/中高、机理 C4/低 |
| 3 | allowlist 复现次数 | "一直都成功，mt 授权后一直是可用状态" | B-12 → 中高，版本号仅 1 次 |
| 4 | 12 次重启管理器这条判据 | "错的…获取 Root 失败与管理器无关，是实现问题" | **判据作废**；新增 B-14 UI 判据 |
| 4 | 今日（12-13）数据 | "所有数据置信度都降低了，今天结论更是错得离谱，不可采用" | **B-15：12-13 全部不可采用** |
| 4 | root 管理器 | "一直用的 sukisu" | B-16 登记 |
| 4 | 设备处置 | "停下，这份已经失败了" | 停止设备操作；只改文档 |
| 3 | uptime 是否表象 | "最低开机时间成功率最高…过长按理不应影响稳定性…可能有别的决定性因素" | B-13 → 相关 C2/低，**因果 C6** |
| 3 | 下一轮是否重编再验收 | 重编一份并记录 sha，再验收 | 进入 §4 计划 |

---

## 4. 未决与复测计划

| 项 | 现状 | 下一步（按此执行） |
|---|---|---|
| 12 次重启判据已作废 | 用户判定 | 不再跑该判据；先实现"界面不出现获取 Root 失败"，再谈其他验证 |
| 12/12 无 KO 归属 | C6 | 旧数据作废；重测改用 UI 判据并记录 KO sha |
| 用哪份 KO | C6 | 用户已定：**重编 + 记录 sha**，不再复用来源不明的产物 |
| 软重启根因 | C6 | 在 ksud `soft_reboot.rs` / init `waitsys` 侧打点后再判，不在文档里写因果 |
| root 回归定位 | R1/R2 待验 | 按 [root-known-good.md](root-known-good.md) §4：先只改 permissive=all，再试 `c05_rootsub=0`，最后用 `18718b7` 补丁重建 A/B；全部用 UI 判据 |
| zygisk 相关性 | C2/C4 | 做一次"加载后开关 zygisk"的对照，看 UI 是否从「需要重启」变正常 |
| uptime 与成败 | C2 | 每 boot 记录：uptime、KO sha、结果（true/false），攒 3–5 条后看是否真相关 |
| 0x94 是否自算 | C4 | 反汇编 `__sched_setscheduler`/`rt_mutex_setprio` 两处确认 |
| allowlist 版本 | 中高 | 重启后记录 ring 的 `version` 与 UI 授权状态 |

---

## 5. 表象清单（只能当观测/协变量，禁止推因果）

- 开机时长 / uptime；
- KO 体积、构建时间、文件 mtime；
- boot 号、重启次数；
- 日志顺序、"流程走完"；
- UI 截图的时间点；
- 提交顺序与文档更新时间。

> 判据：出现上表任一项作为"原因"的句子，先改成"相关/伴随"，再谈机制。
