# C.05：KernelSU（v0.9.5 table-hook 变体）内核侧加载成功

> **已归档（2026-12-06）**：源码/脚本/证据已移到 [archive/ksu-v095/](../archive/ksu-v095/)。
> 本页的加载成功记录基于旧判据，按 [baseline](baseline.md) §0.5 降级，不作当前事实。
> 本文只保留历史记录，不再更新；主线见 [docs/c05-sukisu-lkm.md](c05-sukisu-lkm.md)。

产物：`build/c05/modules/kernelsu/kernelsu.ko`（3,131,823 B，sha256 `1745baae…`，内嵌 ksud）
源码：[archive/ksu-v095/ko](../archive/ksu-v095/ko)（KernelSU v0.9.5，`KSU_SYSCALL_HOOK=1`，无 kprobes 变体）
构建/签名步骤见 [docs/c05-modvars.md](c05-modvars.md)。

## 1. 运行（boot #8，2026-12-04 22:0x）

链：`ld` profile 六轮（cred → init permissive ×4 → 替换 `builtin_trusted_keys`），
由 init 域 helper 用 `init_module` 加载 `kernelsu.ko`（当作 `/data/local/tmp/hello.ko`）。

关键日志：

```
[16] (1)[17708:hold]KernelSU: allowlist: /data/adb/ksu ensured
[16] (1)[17708:hold]KernelSU: load_allow_list open file failed: -2
[16] (1)[17708:hold]ksu_selinux: triple check failed (addr ffffff8976dc2b30, slide 96c9ff800)
[16] (1)[17708:hold]KernelSU: ksu_hook: sys_call_table @ ffffff8975b12000 (delta=0x96ca00000)
[16] (1)[17708:hold]KernelSU: ksu_hook: CFI absent; F1 text takeover disabled
[16] (1)[17708:hold]KernelSU: ksu_hook: hook-set mask 0x1 from file
[16] (1)[17708:hold]KernelSU: ksu_hook: hook-set mask skips nr 281 (sys_execveat)
[16] (1)[17708:hold]KernelSU: ksu_hook: hook-set mask skips nr 48 (sys_faccessat)
[16] (1)[17708:hold]KernelSU: ksu_hook: hook-set mask skips nr 79 (sys_newfstatat)
[16] (1)[17708:hold]KernelSU: ksu_hook: hook-set mask skips nr 167 (sys_prctl)
[16] (1)[17708:hold]KernelSU: ksu_hook: hooked nr 221 (sys_execve)
```

- `/proc/modules`：`kernelsu 86016 0 - Live (O)`；`/sys/module/kernelsu` 被模块自己
  `kobject_del` 隐藏（预期）。
- 设备全程存活（uptime 1538s → 1562s，无 panic），随后主动 `reboot`。

## 2. 判读

| 项 | 结果 |
|---|---|
| 模块加载（签名+CRC+vermagic） | ✅ `load ret=0` |
| sys_call_table 定位 | ✅ `0xffffff8975b12000` = 静态 `0xffffff8009112000` + delta `0x96ca00000` |
| 表项 sanity check | ✅ 通过（否则会 EINVAL 拒绝打补丁） |
| CFI | ✅ 本内核无 CFI，F1 text takeover 自动禁用 |
| 打补丁 | ✅ 通过可写 vmap 别名改 `.rodata` 表项，`hooked nr 221 (sys_execve)`，未 panic |
| selinux shim | ⚠️ `triple check failed`（只影响 sepolicy 注入；`apply_kernelsu_rules` 本就延后到首次 GRANT_ROOT） |
| allowlist | ⚠️ 首次运行 `-2`（还没有 `/data/adb/ksu/allowlist`），属预期 |
| 用户态联动 | ❌ 未验证（无 ksud 二进制 / 管理器；本轮只用 `hook-set mask 0x1` 挂 execve） |

## 3. 风险与开关

- `/data/local/tmp/ksu-hook-set` 是模块自带的位掩码开关（bit0 execve / bit1 execveat /
  bit2 faccessat / bit3 newfstatat / bit4 prctl），首轮用 `0x1` 降低风险；后续可逐步放开。
- 本链一次 boot 只跑一次；KSU 挂上后尽快取证并 reboot，避免 parked 链 + hang_detect。

## 4. 结论与下一步

**GhostLock 已经可以加载 KernelSU 内核侧模块并在 C.05 上完成 sys_call_table hook。**
但 v0.9.5 已停止维护，且本端口存在已知/未知隐患（selinux triple check、CFI 相关代码路径、
sepolicy 注入时机等）。下一步按计划转向**维护中的 KSU 分支适配**：

1. 调研候选分支（KernelSU-Next / ReSukiSU / backslashxx 等）对 4.14 + 无 GKI 的支持情况；
2. 选一个分支，复用现有基础设施（设备 CRC 提取器 + 签名流水线 + `ld` 链）复刻移植；
3. 目标：放行 allowlist + manager、ksud 正常、supercall 可用。

## 5. 2026-12-05 21:4x：官方 KernelSU 管理器直接接管验证（结论：不行）

背景：设备上已装官方管理器 `me.weishu.kernelsu` v0.9.5（11872），想确认「内核侧已能加载 hook」的
v0.9.5 LKM 能否被官方管理器**直接接管**，从而不必再等 SukiSU 分支适配。

做法（boot #27，21:36 启动，设备空闲）：

1. `/data/local/tmp/ksu-hook-set` 写 `11`（bit0 execve + bit4 prctl，让管理器的 prctl 握手能进内核）；
2. `ld` 六轮链加载 `build/c05/modules/kernelsu/kernelsu.ko`（sha `1745baae…`，3,131,823 B）：

```
[ml] prep=1 self=1 euid=0 caps=0000003fffffffff adb=0 ... stage=4
[ml] BTK ffffff91b06d76a0 <- keyring ffffffcd99528c00 owner=ffffffcd6874d400 ready=1
[ml] load done=1 stage=4 ret=0 err=0
/proc/modules: kernelsu 86016 0 - Live (O)
```

3. `monkey` 拉起官方管理器（`me.weishu.kernelsu/.ui.MainActivity`）→ 界面直接显示：

> **不支持** —— KernelSU 现在只支持 GKI 内核
> 内核版本 `4.14.186+` / 管理器版本 `v0.9.5 (11872)` / SELinux 强制执行

没有出现加冕（`Crowning manager`）、也没有 `allow root`，管理器根本没进入绑定流程。

判读：

- 官方 KernelSU 从 v0.9.x 起就是 **GKI-only**；管理器按内核版本字符串里的 GKI 标识做门槛
  （apk 的 `classes.dex` 里有 `KernelVersion: ` 和 ` <GKI>` 两个字符串，就是这条判定和展示）。
  4.14 上无论内核侧 hook 多完整，管理器都不会接管。
  ⇒ 这不是“我们内核侧没做好”，而是**上游产品定位**；非 GKI（4.14）只能靠支持非 GKI 的分支
  （SukiSU 这一边已经在本机完成管理器接管，见 docs/c05-sukisu-lkm.md）。
- 因此 **KSU 官方线到此为止**：`archive/ksu-v095/ko` 保留作可工作的 ABI/机制参考（table hook、supercall 通道、
  sucompat），不再投入管理器适配。若一定要 KernelSU 品牌，只能换支持非 GKI 的 fork（KernelSU-Next /
  SukiSU 同源），与当前主线重复。

运维发现（重要）：

- 本次 helper 的 kmsg 导出失败：`kmsg=524283 dump_err=13 wrote=-1 hits_err=13`，`/data/local/tmp/ml-kmsg.txt`
  没生成（boot #8 时是成功的）。所以**没有内核日志**，只能靠 UI 判读。若以后还要跑 KSU 线，先修 dump
  （预建可写文件 / 换路径 / 让模块自己落盘），否则拿不到 `ksu_hook`、握手等关键行。
- 证据：`gl-ksu-r1-load.txt`（链日志）、`ksu-mgr-unsupported.png`（管理器界面）。
- 测试后已立刻 `adb reboot` 收尾（BTK 仍指向我们的 keyring，模块挂 2 个槽）。
