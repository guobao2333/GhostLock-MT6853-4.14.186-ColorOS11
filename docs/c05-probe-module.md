# C.05 只读探针模块 glprobe（数据符号读取）——实测

状态：**参考**（方法有效；产物大小/sha 已与磁盘核对）

产物：`build/c05/modules/probe/probe.ko`（62135 B，sha256 `0530aac4…`）
源码：`ports/c05/probe/`；说明：`ports/c05/probe/README.md`

## 1. 技巧：模块自己算 KASLR slide

C.05 的 `CONFIG_KALLSYMS_ALL=n`，`/proc/kallsyms` 只有函数符号，数据符号
（`selinux_state` / `builtin_trusted_keys` / `init_cred` …）拿不到；写死 static 地址又受 slide 影响。
本模块用**导入符号的运行时地址**反推：

```c
slide = (unsigned long)&printk - 0xffffff800813fed4UL;   /* printk 的 static 地址 */
v     = *(volatile unsigned long *)(target_static + slide);
```

好处：只导入 `printk`（设备 CRC 已有），**不需要**为更多符号提取 `__kcrctab`；
地址运行时算出，**不用在加载前改 .ko 字节**，模块签名保持有效。

## 2. 真机实测（2026-12-04 21:44，boot #7）

同一段内核日志里还能看到换锚前后的对照：换 BTK 之前的 3 次探针每次都打印
`PKCS#7 signature not signed with a trusted key`（内核自己确认 ENOKEY 来源），
换锚之后同一个模块直接加载成功并跑出 `glprobe:` 输出：

```
<3>[...] (1)[9164:hold]PKCS#7 signature not signed with a trusted key   ×3（换锚前探针）
<4>[...] (1)[9164:hold]glprobe: printk=... slide=...
glprobe: printk=ffffff889053fed4 slide=0000000888400000
glprobe: [0] ffffff88926d76a0 = ffffffdb186f6d00      # builtin_trusted_keys
glprobe: [1] ffffff88927c7fe0 = ffffffdb51662000      # selinux_state->ss（指针值）
glprobe: [2] ffffff88926d2648 = 0000000000000000      # modules_disabled = 0
glprobe: [3] ffffff889236a820 = 0000000000000004      # init_cred: usage=4, uid=0
glprobe: [4] ffffff889235d7d0 = ffffff889236a820      # init_task.real_cred == &init_cred
glprobe: [5] ffffff889234f17c = 00000204ffffffff      # perf_event_paranoid = -1
glprobe: [6] ffffff889236a600 = 0000012d00008000      # pid_max = 32768
glprobe: [7] ffffff88927c3330 = 0000010101010000      # selinux_state 前 8 字节
```

### 读到的结论

1. **BTK 写落地得到旁证**：`builtin_trusted_keys` 的值
   `ffffffdb186f6d00` 与同 boot 轮 5 日志 `[ml] BTK … <- keyring ffffffdb186f6d00`
   **完全一致** —— 不再是“只能靠加载成功反推”。
2. `modules_disabled = 0`，坐实了 §模块闸门里 EPERM 不可能来自它。
3. `init_task.real_cred == &init_cred`（static 地址），而 **PID 1 用的是另一份 slab cred**
   （`leak_init_cred` 拿到的 physmap 指针就是这个），解释了为什么 `init_cred` 的
   usage/uid 没被我们的指针写附带写破坏，而 PID1 的 cred 会。
4. `perf_event_paranoid = -1`、`pid_max = 32768`、`selinux_state` 前 8 字节
   （`enforcing/initialized` 等标志位）全部可读——**数据符号读取能力解锁**。

## 3. 稳定性与取证

- 链路本身仍是 6 轮（cred → permissive ×4 → BTK）+ 加载探针模块；`load ret=0`。
- helper 加载后会做一次内核日志导出：本次 `kmsg=524248 dump_err=0 wrote=524248`，
  并用“只挑 `glprobe`/`c05_hello`/`PKCS` 行”的小摘录文件（`/data/local/tmp/ml-hits.txt`）
  降低失败面；open 失败时回退写到 shell 预先打开的 fd。
- **注意**：一次实验后 ~85s 内出现过 `hang_detect: init set reboot command`（parked 链累积，
  见 HANDOFF §15.2 / §19.1）。所以：加载后**几十秒内取完证据，立刻 reboot**。

## 4. 下一步

1. 把探针升级成**任意读接口**（`/proc/glread`：写地址→读 8 字节）。需要额外导入
   `probe_kernel_read`（安全缺页处理）及其设备 CRC，或继续用“静态地址表 + 多次加载”的笨办法；
2. 或者用已有能力（BTK + 任意写）加载 KSU 风格 ko，走 [archive/ksu-v095/ko](../archive/ksu-v095/ko) 移植。
