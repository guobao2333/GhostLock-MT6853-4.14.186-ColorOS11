> **已归档（2026-12-06 整理）**：热重载方案已放弃（结论见 HANDOFF §39），保留作历史记录。

# C.05 热重载线：暂停存档（2026-12-06 04:0x）

给下一次接手的人：先读 HANDOFF §30–38，再看本文的清单。

## 0. 一句话状态

**链加载模块是通的（hello 多次 `ret=0`）；模块内 prctl 命令通道也通了（probe 返回版本号），
但通过通道执行 `insmod` 失败（UMH 子进程 exit 1），所以「同 boot rmmod→insmod 热重载」还没有成功过一次。**

## 1. 已验证

| 能力 | 证据 |
|---|---|
| 干净 boot + uptime≥470s 单链加载 hello | `load done=1 stage=4 ret=0 err=0`（多次） |
| 链加载自定义模块（glrd.ko） | `/proc/modules: glrd`，可执行 `glc probe` |
| prctl 通道 | `glc probe` → `ret=196609`（0x00030001） |
| `glc` 客户端可执行 | 无 patch 时 `probe` 返回 `-22`；有 patch 返回版本号 |
| helper 侧文件通道（permissive 生效的 boot） | boot #30：`rmmod hello` 成功、通道能收命令 |

## 2. 未解决

1. **UMH insmod 失败**：`glc insmod /data/local/tmp/c05hello.ko` → `ret=256`（UMH 子进程 exit 1）。
   prctl/UMH 路径本身通，卡在 toybox insmod 的权限（最可能是 kernel 域 `finit_module`/读 shell_data_file 被 SELinux 拒）。
2. **helper 的 `ml_cmd_loop` 没被执行**：两个 `dump_err=0` 的 boot 里都没有 `[glrd] cmd loop ready`；
   `.so` 确认包含该字符串（本地/设备 sha 一致），调用点在 dump 之后、合法位置上。
3. `SukiSU 5.35MB 模块经链加载会在 init_module 阶段 kernel panic`（原版 5,349,479 B 可加载，需要 A/B 定位）。

## 3. 踩过的坑（重要）

- **一次 boot 只能跑一条链**；同 boot 第二条链必 panic。两条线不能同时操作设备。
- **uptime 下限 470s**；上限 550s 只对“本 boot 已跑过链”的脏状态有意义。
- 链的 PMAP permissive **有时不落地**：表现为日志 `dump_err=13`（init 写 /data/local/tmp 被拒）；
  落地时 `dump_err=0`。
- adb 无线端口每次重启会变（`scripts/adbfind.py`）；宿主机 IP 也可能变（曾从 .1.3 变 .1.5）；
  重启后 `init.svc.adbd` 可能为 stopped，需要在手机上解锁并重开无线调试。
- **`adb pull` 必须带 `-s <serial>`**（脚本里漏了会误报 CHAIN-FAILED）。
- `/proc/<自定义>` 对 shell 域被 SELinux 拒；**kernel 域写 `/data/local/tmp` 也被拒**；
  `/data/adb/gl` init 可写但 shell 不可达（/data/adb 0700）。
- `cat /dev/kmsg` 无 EOF，会卡死进程；必须 `toybox timeout 2 ...`。
- `/system/bin/*` 在 init 域执行可能“哑”（无输出/rc=0），用 `/data/local/tmp/toybox` 副本。

## 4. 代码与产物

- `ports/c05/glrd/`：`glrd.c`（v3 prctl 通道）、`glc.c`（freestanding 客户端）、`Makefile`。
- 产物（gitignore）：`build/c05/modules/glrd/glrd.ko` 175,943 B / sha `26b98a5a…`；
  `build/c05/glc/glc` 2,320 B / sha `37b1708f…`。
- 脚本：`archive/hotreload/c05-glrd-test.sh`（链→glc 全流程）、
  `archive/hotreload/c05-hotreload.sh`（helper 文件通道版）、
  `archive/hotreload/c05-hotreload-diag.sh`（通道诊断版）；`scripts/c05-rootd.sh`（旧 glrd 客户端，已过时）。
  这三个脚本 2026-12-06 05:0x 已随暂停线 `git mv` 到 `archive/hotreload/`，`scripts/` 下没有副本。
- exploit 侧：`exploit.c` 内含 `ml_cmd_loop()` 与诊断（BOOT/stdout 落盘），构建 `build/exploit/gl-load-a64.so`（2026-12-13 起产物统一在 build/exploit/）。
- SukiSU 热重载前置：`ports/c05/sukisu/c05-lkm.patch` 已含 `restore_all/backend_exit/kernelsu_exit` 接线
  （49 文件 / 3922 行）；模块 5,351,031 B / sha `f00f5ebf…`（**未上机验证恢复逻辑**）。

## 5. 相关 commit（2026-12-06）

`0dd9999` 热重载代码存档 → `328111f` 阶段交接 → `3e92eb7` permissive 补测 → `e45925d` 仓库版热重载脚本
→ `6fd13a1` glrd v1 → `211b39b` glrd v2 → `48e69d0`/`37.4` 文档 → `6d8c676` v2 实测 →
`83634dd` glrd v3 prctl+glc → `d42de2e` v3 实测。

## 6. 恢复步骤（下次）

1. 手机：解锁 → 开发者选项 → 无线调试打开；记端口（`python3 scripts/adbfind.py <手机IP>`）。
2. 确认设备干净：`grep -c kernelsu /proc/modules`=0、`hello`=0、`sys.boot_completed`=1、电量充足。
3. 跑 `sh archive/hotreload/c05-glrd-test.sh`：它会等 uptime≥470 后单链加载 glrd 并测 `glc probe/insmod/rmmod`。
4. 先把 UMH 失败定位：把 `glrd.c` 的 UMH 改成 `toybox sh -c 'toybox insmod ... 2>/data/adb/gl/umh.err'`，
   或让模块把 wait status 分档返回；同时考虑给 kernel 域设 permissive（需要 kernel type 值）。
5. UMH 通了以后：`glc insmod hello` → `rmmod` → `insmod` 验证热重载；再单独 `insmod SukiSU`（可能 panic，先备份）。

## 7. 设备状态（存档时）

- 最后一次 boot（03:49 起）上有 `glrd` v3 模块加载、链 parked、BTK 指向我们的 keyring。
- 存档后已 `adb reboot` 清状态；下次用前按第 6 步重开无线调试。

## 附：工作区存档位置（2026-12-06 05:0x）

- 热重载实验工作区：`/tmp/sukisu-c05-lkm` 已改名 `/tmp/archive-sukisu-hotreload`，**仅存档、不要用它构建**；
- 当前权威 SukiSU 工作区：`/tmp/sukisu-mine`（`build.sh` 默认）；
- 当前 `ports/c05/sukisu/c05-lkm.patch` 来自 `/tmp/sukisu-mine`，**不含**本文描述的 `restore_all/backend_exit`
  热重载实现；恢复热重载线时需要显式把该实现合回。
