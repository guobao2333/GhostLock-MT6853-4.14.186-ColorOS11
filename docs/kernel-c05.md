# 降级后内核（PECM30_11_C.05 / Dec 2021）镜像与符号

状态：**参考**（地址台账）
最后更新：2026-12-13（修正 `task_struct` 的 prio 三元组；数字以实测代码为准，见文末注）

## 来源（全部公开、无需 root）

当前系统：`PECM30_11_C.05`，内核 `4.14.186+ #1 SMP PREEMPT Thu Dec 30 12:45:11 CST 2021`，
安全补丁 2022-01-05。

拿镜像的两条路：

1. **OTA 组件**（最新版，适合做通用管线）：`tools/../OPlus-Tracker/tomboy_pro.py PECM30_11.C cn`
   → `system_vendor` 组件 zip 里 `boot.img` 是**明文** 32MB（C.07，内核 May 2022）。
2. **官方降级包**（与当前系统**逐字节匹配**）：`OPlus-Tracker/downgrade_query.py
   PECM30_11.C 20041 <serial> <DUID>` → 第二条 `1efffbc8…ozip`（3.5GB，Android 11 /
   OTA `10501510` = C.05）。该 `.ozip` 就是普通 zip，**支持 Range 请求**，可直接只取
   `boot.img`（32MB），不用下整包：

```python
from remotezip import RemoteZip
u = "https://downgradefs.coloros.com/downgrade/22/03/12/1efffbc8fc224a8f93d0c98829beaaee.ozip"
with RemoteZip(u) as z: open("boot.img","wb").write(z.read("boot.img"))
```

注意：**整包 ROM（ozip 里其它条目 / 2021 版 A.08 降级包的 boot.img）是 `OPPOENCRYPT!`
加密容器**（AES-CBC，头 0x1050 字节，密钥未知）。只有上面的 boot.img 路径给出明文。

## 恢复 vmlinux

```sh
# boot.img: page_size=2048, kernel_size 在 header+8；内核为 gzip
python3 - <<'EOF'
import struct,gzip
d=open('boot.img','rb').read(); ks=struct.unpack('<I',d[8:12])[0]
open('Image','wb').write(gzip.decompress(d[2048:2048+ks]))
EOF
PATH=$PATH:/opt/python/bin vmlinux-to-elf Image vmlinux-c05.elf
# → base 0xffffff8008080000, 56392 符号, 195228 relocs
```

## 符号（C.05，链接地址，运行时 + slide）

| 符号 | 地址 |
|---|---|
| `base` | `0xffffff8008080000` |
| `init_task` | `0xffffff8009f5d000` |
| `init_cred` | `0xffffff8009f6a820` |
| `root_task_group` | `0xffffff800a1caa00` |
| `commit_creds` | `0xffffff80080e3608` |
| `prepare_kernel_cred` | `0xffffff80080e39a4` |
| `rt_mutex_adjust_prio_chain` | `0xffffff8008138c50` |
| `rt_mutex_adjust_pi` | `0xffffff8008138b9c` |
| `task_blocks_on_rt_mutex` | `0xffffff8008139718` |
| `rt_mutex_start_proxy_lock` | `0xffffff80081399e4` |
| `remove_waiter` | `0xffffff8008139a7c`（**漏洞路径仍在**：start_proxy_lock+0x3c 直调） |
| `rb_erase` | `0xffffff80090e7a14` |
| `rb_erase_cached` | `0xffffff80090e7ec4` |
| `__rb_insert_augmented` | `0xffffff80090e82a0` |
| `avc_denied` | `0xffffff80084639c0` |
| `selinux_inode_permission` | `0xffffff8008468770` |

`task_struct` 偏移与旧内核**完全一致**（mkoffsets 重新推导，见
`targets/pcm30-4.14.186-c05-offsets.json`）：prio `0x8c`、static_prio `0x90`、
normal_prio `0x94`、comm `0x7e0`、cred `0x7d8`、real_cred `0x7d0`、pi_lock `0x8a4`、
pi_waiters `0x8b0`、pi_top_task `0x8c0`、pi_blocked_on `0x8c8`、seccomp `0x880`。

> **注（2026-12-13 校正）**：上面 prio 三元组以**实测代码**为准——`exploit.c:2854–2855`
> 写 `static_prio(+0x90)` 与 `normal_prio(+0x94)`，HANDOFF §3.2/§4 同。
> 而 `targets/*.json|conf` 里是 mkoffsets 的**生成值**（`task_static_prio=132`、
> `task_normal_prio=144`），两者都偏 0x0C，使用前必须修正为 `0x90/0x94`
> （生成器把 `prio-8` 当 static_prio 的假设在这份内核上不成立）。

## 与旧内核（Jul 2025）的差异

代码地址整体平移（`rb_erase` `0x9696014`→`0x90e7a14`，链函数 `0x82eb680`→`0x8138c50`），
**数据符号地址全部重算**；`task_struct` 布局不变 → 旧文档里的结构结论仍可用，
但所有写死的代码地址、栈几何、`selinux_state` 页都要按 C.05 重做。

## 移植实测（2026-11-30，设备 PECM30 C.05）

- **栈几何与旧内核完全一致**（用 `tools/calib.c` 的 perf IP+SP 采样直接标定）：
  `iovstack = top-0x2B0`，`rt_mutex_waiter = top-0x2D0`（`do_futex` 内联了
  `futex_wait_requeue_pi`，waiter 在 `x29-0xC0`，而 `x29 = sp+0x1C0`）。
- **链代码逐指令相同**：`rt_mutex_adjust_prio_chain` 384 条指令与 Jul2025 版一致。
- 已更新的锚点：`el0_svc_naked+8 = base+0x3fd4`；`sys_getuid` 在 `base+0x50794`，
  `x8=current` 于 `+0x4`，`x8=cred` 于 `+0x8`。
- **关键坑**：`rt_mutex_adjust_prio_chain` 退出路径会
  `wake_up_process(top_waiter->task)`；假 waiter 的 `task` 若为 0 会解引用空指针 →
  `brk #0x800` panic。改用 `init_task + slide`（`0xffffff8009f5d000 + slide`）后
  链走正常返回，`sched_setattr ret=0`，设备不重启。
- 安全链实测：`[c] returned ret=0 errno=0`，整轮跑完无 panic。
