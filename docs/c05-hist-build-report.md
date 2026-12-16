# C.05 历史可用版重编 + 本机验收报告（2026-12-13）

> 本文只记录**做过的操作**与**观察到的输出**；"结论"一节只写由输出直接支持的部分，
> 未经证实的猜测统一列在"未证实"里，不得当作结论使用。

> **不可采用（2026-12-13 21:5x 用户判定）**：本文的通过/失败结论建立在 logcat `install result`
> 上，而该判据不能代表管理器界面状态（同日实测 logcat true 时界面仍显示「获取 Root 失败」）。
> 用户明确：12-13 当日结论"错得离谱"，**一律不可采用**；本报告只作过程记录与反例。

## 1. 目标

拿到"管理器能正常接管（不显示『获取 Root 失败』）"的历史产物，按本机偏移重编后交付。

## 2. 历史产物与本机搜索

| 项 | 值 |
|---|---|
| 文档记录的历史产物 | 5,312,975 B / sha `d9849d33…`（docs/c05-sukisu-lkm.md **§0**；2026-12-13 审查更正：原引"§11.5、HANDOFF §44.5"是错位，那两处分别是 5,359,127/`fdfe9561…` 与 5,311,271/`9982e18a…`） |
| 本机搜索结果 | `/tmp`、`/root`、`/sdcard` 按体积 5312975 与 sha 前缀 `d9849d33` 搜索：**均不存在**；设备 `/data/local/tmp` 也已被后续 push 覆盖 |
| 结论 | 原产物已丢失，只能从源码状态重编 |

## 3. 重编（12-06 态）

- 源码：SukiSU-Ultra `1439545f`（`/tmp/sukisu-mine` 的 git worktree → `/tmp/ksu-hist`，保留 `.git` 以便版本号正确）
- 补丁：cve 仓库 `3758aa8:ports/c05/sukisu/c05-lkm.patch`（内容 sha 前缀 `baeade4a1e80`，50 文件 / 3621 行；
  与 `18718b7`/`ecd5343`/`03b2d09` 同一份）。已在 cve 仓库建分支 `hist-3758aa8` 指向它。
- 构建：`SUKISU_WORK=/tmp/ksu-hist bash ports/c05/sukisu/build.sh build`，设备符号表 `/tmp/c05-device.symvers`（本机偏移）
- 产物：**5,335,103 B / sha256 `aba1e192cf4bc3e6…`**，版本戳 `v3.0.0-1439545f@HEAD`（`[build] KSU_VERSION=35004`）

## 4. 本机验收（logcat 判据）

判据来源：历史文档一直用 logcat `KsuCli: install result: true` 表示"管理器 root shell 握手成功"
（HANDOFF §33.2 line 1158、§35.2 line 1232、docs §6.3 line 339）。

| 时间 | 开火 uptime | 加载 | logcat 结果 |
|---|---|---|---|
| 18:08 | 471 | `ko=1` | `install result: false, cost: 40055ms`；`W/KsuCli: ksu failed:`；`E/KsuCli: su failed:` ×2 |
| 18:19 | 469 | `ko=1` | `install result: false, cost: 40064ms`；`ksu failed`；`su failed` ×2 |
| 18:23 | 468 | `ko=1` | 判定未取到（设备掉线） |

**验收结果：未通过。**

失败链路（管理器源码 `KsuCli.kt:88 createRootShell()`）：
主路径 `builder.build(<nativeLibraryDir>/libksud.so, "debug", "su")` 抛异常 → 兜底 `build("su")` 抛异常
→ 兜底 `build("sh")`（非 root）→ `KsuCli.SHELL.isRoot == false` → `SuperUserRepositoryImpl.kt:60`
返回 `IllegalStateException("Root access is required")` → 界面「获取 Root 失败」。

## 5. 采样窗口的坑（已实测，必须写清）

同一次开机内，UI 横幅出现时间：

```
sample1  20s  banner=no
sample2  40s  banner=no
sample3  60s  banner=no
sample4  80s  banner=YES      ← 对应 logcat: install result: false, cost: 40056ms
```

即 **UI 采样必须 ≥90 秒**；此前按 22 秒采样得到的"无横幅"是假阴性，不能作为验收依据。

## 6. 12-04 的提交为什么复现不出来

`d193941`（2026-12-04 23:23，补丁 34 文件）在 4.14 上**编译失败**：

```
kernel/manager/pkg_observer.c:80:6: error: field designator 'handle_inode_event' does not refer
to any field in type 'const struct fsnotify_ops'; did you mean 'handle_event'?
```

说明 12-04 当天的成功依赖当时**未提交**的本地 4.14 适配（补丁里还是新 API）。因此该日的产物
无法仅凭提交复现。

## 7. 已排除（有实测支撑）

- **版本号假说**：无 `.git` 构建会退化 `KSU_VERSION=30000`；修好后界面显示 `35004-6`、
  内核完整版本 `v3.0.0-1439545f@HEAD` 均正常，但 `install result` 仍为 false ⇒ 版本号只影响显示。
- **permissive 集合**：4 域与全量都出现 false。注意：早前那次"全量也失败"的 A/B 因
  `c05_perm_applied` 初值不同步 bug（写 `all` 静默失效）而作废，该 bug 已修（commit `4aba1f6`），
  但**修正后的 A/B 尚未在成功 boot 上复测**。

## 8. 未证实（不得当结论）

1. "坏 boot / 好 boot"随机性：同一 KO 曾出现 `install result: true, 112ms` 与 `false, 40049ms` 两种结果；
   但样本极少，且当时的 UI 采样窗口不足，无法确认当时是否真的"接管成功"。
2. `ksu failed` 的确切原因：logcat 只给"ksu failed"，需要 ksud/`debug su` 侧打点才能定位。
3. 历史产物与本次重编产物的等价性：源码状态相同，但历史那份来自带脏构建产物的树，字节不同。

## 9. 复现步骤

```sh
# 构建
SUKISU_WORK=/tmp/ksu-hist bash ports/c05/sukisu/build.sh build
# 加载（一次开机一条链；uptime ≥468s 且 sys.boot_completed=1）
# 产物：build/c05/modules/sukisu/kernelsu.ko（5,335,103 B / sha `aba1e192…`）
adb push build/c05/modules/sukisu/kernelsu.ko /data/local/tmp/hello.ko
adb shell 'nohup env LD_PRELOAD=/data/local/tmp/gl-load-a64.so /data/local/tmp/hold >/dev/null 2>&1 &'
# 判定（logcat）
adb shell 'am force-stop com.sukisu.nova; logcat -c; am start -n com.sukisu.nova/.ui.jtrncdxzsyqActivityAliasDefaultStatic'
adb shell 'logcat -d -v brief | grep -i "install result"'    # 期望 true
```

产物副本：`/sdcard/Download/DSH-Go/kernelsu-c05-hist-3758aa8.ko`（供第三方使用，**本机尚未验收通过**）。
