# targets/ — 由 `tools/mkoffsets.py` 生成

## 生成方式

```sh
# 从已恢复的 vmlinux ELF（推荐，数据符号可校验）
python3 tools/mkoffsets.py --elf /tmp/vmlinux.elf --release "4.14.186+" --name pcm30-4.14.186 --out targets

# 从 boot.img（需要 vmlinux-to-elf，pip install vmlinux-to-elf）
python3 tools/mkoffsets.py --boot boot.img --elf /tmp/vmlinux.elf --release "4.14.186+" --out targets
```

## 产物

> **必读（2026-12-13）**：`task_normal_prio` / `task_static_prio` 的生成值在本机是**错的**
> （144 / 132）。实测应为 `normal_prio=0x94(148)`、`static_prio=0x90(144)`——
> 依据 `exploit.c:2854–2855` 与 HANDOFF §3.2/§4。导入 profile 前先手工修正这两项，
> 否则 fake_task 的 prio 三元组会让 `rt_mutex_setprio` 走真 rq 路径崩溃。
> 其余字段仍按生成值使用；`null` 表示"无法从反汇编推导"，不要用 0 占位。

- `<name>-offsets.json`：GhostLock(gl) **v1 legacy `offsets.json`** 形状（`release` / `pselect_waiter_shift` /
  `compact_waiter` / `mm_struct_sz` / `symbols.off_*` / `struct_fields.task_*`），可直接走 App 的
  `LegacyProfileConverter` 导入流程。
- `<name>-profile.conf`：v2 profile（HOCON，JSON 是其子集），`schema_version = 1`。

## 推导内容（全部来自反汇编，不依赖 kallsyms 数据符号）

| 字段 | 方法 |
|---|---|
| `task_comm` | `__set_task_comm` 里 strlcpy/memcpy 的目标 `add x, x, #imm` |
| `task_pi_lock` | `rt_mutex_adjust_prio_chain` 里紧邻 `_raw_spin_lock_irq` 的 `add` |
| `task_pi_waiters/top_task/blocked_on` | 链走里对 task 的 `ldr` 偏移簇（+0/+8/+0x10/+0x18） |
| `task_prio` | `task_blocks_on_rt_mutex` 中 `ldr w,[task,#prio]` → `str w,[waiter,#64]` |
| `task_normal_prio/static_prio` | `__sched_setscheduler` 同 base 上 `{prio, prio+4, prio-8}` 的访问簇 |
| `task_cred/real_cred` | `override_creds` 读 `current->cred` 的偏移（real = cred−8） |
| `task_seccomp` | `__secure_computing` 里 `mrs x,sp_el0` 后第一个 `ldr w,[x,#imm]` |
| `init_task` | 可写段里 `swapper` comm 串，反推 `addr − comm`，并用 `prio==120` 校验 |
| `init_cred` | 优先 `init_task.real_cred` 指向 + cred 签名校验；否则 `prepare_kernel_cred` 的 adrp/add |
| `root_task_group` | `sched_init` 中 `bl init_tg_cfs_entry` 前 `x0` 的 adrp/add |

无法推导的字段写 `null`（schema 要求显式 null，不要用 0 占位）。

## 与 GhostLock App 的兼容性

- App 的 v1 导入缺 `kernel_major` 时**默认按 6.x 处理**（`LegacyProfileConverter`），
  本机是 4.14 ⇒ 会按 6.x 几何校验，`invalidPaths` 里会出现字段不匹配、并在执行前被拦截。
  这属于正常现象：**4.x 不在 App 的 `kernel_major ∈ {5,6}` 支持范围内**。
- `off_selinux_enforcing`（本机 `CONFIG_SECURITY_SELINUX_DEVELOP` 未开）、
  `off_security_hook_heads` / `off_selinux_blob_sizes` / `off_slide_*`（KernelSnitch，5.x/6.x GKI）
  在 4.14 上不存在，保持 null。
- App 的 `extract_rs` 解析本机 `boot.img` 报错，是因为它按 GKI/vendor_boot 布局解析；
  本机是 MTK 传统 boot.img，需要先 `vmlinux-to-elf` 再喂给本脚本。
