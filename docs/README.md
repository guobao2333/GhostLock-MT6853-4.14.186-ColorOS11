# docs/ 文档索引（2026-12-13 整理）

当前状态以 [HANDOFF.md](../HANDOFF.md) 和 [c05-sukisu-lkm.md](c05-sukisu-lkm.md) 为准；
产物/日志/留档规则见 [README.md](../README.md)「目录与产物规则」与 [logs/README.md](../logs/README.md)。
**怎么判定"已验证"** 只看 [verification.md](verification.md)；标注「历史/归档」的文档仅作过程记录，
**其中的数字（补丁行数、模块体积、boot 号）都是当时快照，不代表当前值**。

| 文档 | 用途 | 状态 |
|---|---|---|
| [baseline.md](baseline.md) | **基准数据登记**：分类/置信度/表象清单/问答记录/数据批次（12-13 数据不可采用） | **当前** |
| [verification.md](verification.md) | **验收/测试方法总表**：判据、命令、证据、失败归因、未验证台账 | **当前** |
| [c05-sukisu-lkm.md](c05-sukisu-lkm.md) | SukiSU LKM 移植细节（**历史快照**：判据/当前产物已作废） | **历史** |
| [root-known-good.md](root-known-good.md) | root 已知可用配置（12-06）、修好的三类改动与回归候选 R1/R2 | **当前** |
| [c05-hist-build-report.md](c05-hist-build-report.md) | 12-13 历史版重编与 logcat 判据时期记录（**结论不可采用**） | 历史 |
| [review-2026-12-13.md](review-2026-12-13.md) | 2026-12-13 文档全量审查（含验收方法错误清单与修正记录） | **当前** |
| [c05-module-gate.md](c05-module-gate.md) | 模块加载闸门定性 + errno 判读表 | 参考 |
| [c05-probe-module.md](c05-probe-module.md) | 只读探针模块（slide 反推 + 数据符号读取） | 参考 |
| [hello-ko-verify.md](hello-ko-verify.md) | 模块签名格式与可复现签名配方 | 参考 |
| [kernel-c05.md](kernel-c05.md) | C.05 内核反汇编台账（符号/偏移，prio 三元组已修正） | 参考 |
| [c05-static-syms.md](c05-static-syms.md) | 4.14 静态符号/偏移实验记录 | 参考 |
| [toolchain.md](toolchain.md) | 交叉编译工具链（真机已长期验证） | 参考 |
| [kernel-port/README.md](kernel-port/README.md) | 内核移植产物/目录说明（解 BL 后路线） | 参考 |
| [target-pcm30.md](target-pcm30.md) | Jul-2025 内核的目标机逆向台账（代码地址与 C.05 不同） | 参考 |
| [c05-modvars.md](c05-modvars.md) | v0.9.5 线的符号 CRC 提取与模块构建记录 | 历史 |
| [c05-ksu-load.md](c05-ksu-load.md) | 旧 KernelSU v0.9.5 加载记录（已被 SukiSU 取代） | 历史 |
| [stability-report.md](stability-report.md) | 早期稳定性/崩溃分析（判据修正仍有参考价值） | 历史 |
| [next-steps.md](next-steps.md) | 早期探索时间线、失败路径与结论 | 历史 |
| [target-test.md](target-test.md) | 降级前设备（A12 / Jul-2025 内核）的测试记录 | 历史 |
| [c05-hotreload-archive.md](c05-hotreload-archive.md) | 热重载方案归档（已放弃，脚本在 `archive/hotreload/`） | 归档 |

## 主要入口

- **验收/回归**：`python3 scripts/check-docs.py`（文档一致性）、`bash scripts/c05-root-accept.sh`（root 握手）、
  `bash scripts/c05-sukisu-load.sh --verify`（加载 + hooks 复核）；
- 复现加载：`scripts/c05-sukisu-load.sh`（一次 boot 一条链，uptime ≥470s）；
- 状态检查：`scripts/c05-status.sh`（实时拉 kmsg 统计 hooks / 管理器进程）；
- 找 adb：`scripts/adbfind.py 192.168.1.3`（每次重启端口会变）。
