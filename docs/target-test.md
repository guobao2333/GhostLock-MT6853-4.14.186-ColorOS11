# 真机测试记录（OPPO PECM30）

状态：**历史**（降级前的设备记录；目标机后已降到 C.05，见 HANDOFF §1）
最后更新：2026-12-14（加版本归属说明；判据已改为 UI，见 verification §5.2）

> 本文混有两段不同内核的记录，读时先看内核版本：
> - 上半部分（2026-11-13 之前）设备是 **Jul 2025 构建的 4.14.186 / Android 12**；
> - 后半部分与当前工作区（C.05）对应的是 **Dec 2021 构建 / Android 11**，符号与代码地址
>   以 [kernel-c05.md](kernel-c05.md) 为准。下文"未决"里的地址问题早已由 C.05 台账替代。

## 设备

```
型号    PECM30 (OPPO, OP4E49)
系统    Android 12, ColorOS, user build
内核    Linux 4.14.186+ #1 SMP PREEMPT 2025-07-21
SELinux Enforcing，ro.debuggable=0，shell 域读不到 kallsyms / cmdline
接入    无线调试 adb connect 192.168.1.3:5555
```

## 已验证

### 1. 工具链产物能被加载（探针）

`probe-a64.so`（同编译参数，constructor 只写一个文件）→ `LD_PRELOAD` 进
`/system/bin/sh`，constructor 正常执行（pid=12027）。

⇒ clang18 + bionic sysroot 的产物在这台 Android 12 上**可用**。

### 2. 演练版整条链路跑通（`-DGHOSTLOCK_DRY`）

演练版跳过 `FUTEX_CMP_REQUEUE_PI`（不触发 UAF、不写内核），只跑线程编排与 syscall：

```
[o] lock target ret=0 ; [w] lock chain ret=0
[w] WAIT_REQUEUE_PI ret=-1 errno=110      ← 无 requeue，5s 超时，符合预期
[w] pselect ret=112 errno=110
[w] done ; [*] route_done=1 ; [*] ALL DONE
```

⇒ pthread / futex PI / pselect(320 fd) / sched_setattr 在这台机器上都正常。
**没有验证** UAF 与写原语的几何（演练版刻意不触发）。

## 踩到的坑

1. **宿主不能用 toybox**：`LD_PRELOAD=xxx /system/bin/sleep 60` →
   constructor 里 `dup2(hw, 0..63)` 换掉 stdio，toybox 启动时 `setvbuf`
   撞坏 `FILE`，`free()` 里 abort（`Pointer tag ... truncated`）。
   ⇒ 用 `hold`（自编最小宿主，`_start` 里只 `pause()`）当载体。
2. **日志 fd 会被 spray 抢走**：`out[0] = target|1` 会让 `FD_ISSET(3)` 成立，
   `dup2(hw,3)` 把日志文件换成管道，之后日志全丢。
   ⇒ 演练版把日志 `F_DUPFD` 到 `NFDS+64` 再 `fdopen`。
3. `sh -c "sleep 90"` 会 exec 成 `sleep`，线程随进程映像一起没 ⇒ 直接 preload 到宿主本体。

## 未决

- `fixing.c` 写死的 `0xffffff800b44dcc0`（= `0xffffff800b0362f0 + 0x4179d0`）
  与这台 PECM30 当前启动是否一致，**未知**，设备上也无法核对（无 root）。
- 真跑一旦地址错，就是内核写错位置 ⇒ panic / 重启。

---

# 2026-11-13 通宵实验记录（PECM30）

## 结论速览

| 实验 | 结果 |
|---|---|
| 镜像核对 | boot.img 内嵌 config 与设备 /proc/config.gz **逐字节相同**，版本串一致 ⇒ 镜像没错 |
| 全填 120 喷撒 | `adjust_pi` 在 prio 比较处早退，`[c] returned`，设备不重启 |
| 逐字排除 k=4 | 改第 4 个字才 panic ⇒ waiter->prio 在缓冲偏移 0x20 ⇒ waiter = top−0x2D0 |
| 对 consumer 自己改 nice | 正常返回 64µs ⇒ 改 nice 安全 |
| 对 waiter 改 nice | 进链走（之前崩） |
| SKIP_REQUEUE 对照 | 不触发 UAF 时一切正常 ⇒ 崩/链走依赖 UAF |
| 解锁 f_pi_chain 清 pi_top_task | 仍崩 ⇒ 不是 pi_top_task 路径 |
| SAFE_CHAIN（count=0/task=0/黑节点） | **链走完整返回 0、不崩**（3.86s） |
| arm64 syscall 23 | `dup`（返回 3）⇒ 没有 select |

## 关键几何

- waiter = `top-0x2D0`；vmsplice iovstack 在 `sp+0x80` ⇒ 缓冲 `top-0x2B0..0x230`
- iov_iter 在 `sp+0x58` ⇒ `top-0x2D8..0x2B0`，其中 tree.pc(0x2D0)=iov_offset 恒 0
- pselect6 上限 nfds≤320（120 字节），到 `top-0x2D8`，差 8 字节够不到 tree

## 观察手段

- 日志：文件 + `logcat`（dlopen liblog，tag=ghostlock），可实时流；
- panic 后 `ro.boot.bootreason=kernel_panic`，屏幕黑屏无文本，pstore/last_kmsg 均拒绝。

## 未决

- 需要让 `top-0x2D0` 落进用户拷贝区（或把 waiter 移到 pselect6 覆盖范围内）。
- 备选：把 `rb_link_node` 的 `*link` 布置成目标地址，先验证「值为 waiter 指针」的任意写。

## 2026-11-13 深夜续：写入 selinux_state 与可观测目标

- 以 T = `selinux_state+0x86a`（initialized 候选，0xffffff800b24086a+slide）跑 count-write：
  链走返回 0、设备不重启（2.65s），说明 erase 执行了；但 shell 侧无干净手段确认 SELinux 是否放行。
- 目标设备上可读的 sysctl：`kernel/perf_event_paranoid=-1`、`kernel/pid_max=32768`；
  panic_on_oops/kptr_restrict/dmesg_restrict/randomize_va_space 均 Permission denied。
- pid_max(data) 的镜像邻居 *(T+8)=0x1a400000004 ⇒ erase 会把它当指针解引用，不能直接写。
- 待办：找一个「邻居干净、可读」的变量，或先解决 `*(T+8)!=0` 的二级写路径安全性。

## 教训

- proot 是主机，目标设备只能经 adb；不要拿主机路径验证目标 SELinux。
- getenforce/sys/fs/selinux/enforce 在 DEVELOP=n 下恒为 1，不能用来判断。
