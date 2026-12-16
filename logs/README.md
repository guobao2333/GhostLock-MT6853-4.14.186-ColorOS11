# logs/ — 运行日志（不入 git）

规则（2026-12-13 起）：

- 所有运行日志/拉回的 kmsg/验收 csv 都放这里，按"线/日期"分类：
  - `c05/<YYYY-MM-DD>/`：`load.log`、`kmsg.log`
  - `exploit/<YYYY-MM-DD>/`：`gl-*.log`、`*.ctx`
  - `accept/`：`accept.csv`（每行：时间,uptime,ko_sha8,ko_size,iters,pass）
  - `c05/legacy/`：2026-12-13 之前散落在 `build/c05/logs/` 的旧日志（仅搬迁，未改内容）
- 目录整体被 `.gitignore` 忽略（只保留本 README）。
- 需要长期留档的证据摘录不在这里，放 `archive/evidence/<日期>/`（入 git）。
