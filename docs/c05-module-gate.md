# C.05 模块加载闸门（离线反汇编 + 真机实测）

目标：判定「init 域 + 全 caps 下 `finit_module` 返回 EPERM(1)」到底卡在哪，
并给出 C.05 上可行的加载路线。数值都是 static 地址，运行时加 slide。

## 0. TL;DR

1. **EPERM 只有两个来源**：`SyS_finit_module` 开头的 `capable(CAP_SYS_MODULE)` 与
   `modules_disabled != 0`；`load_module` 整段**没有** -EPERM 出口。所以 EPERM
   既不是验签失败，也不是黑名单/lockdown。
2. **验签信任锚 = `builtin_trusted_keys`**：`verify_pkcs7_signature` 在
   `trusted_keys==NULL || ==(void*)1` 时读全局 `0xffffff800a2d76a0`；该内核
   `CONFIG_SECONDARY_TRUSTED_KEYRING` 未开，不存在第二个锚。把该指针换成我们的
   session keyring 是正确方向。
3. **SELinux 还给加载加了两道门**（enforcing 下两条系统调用都过不去）：
   - `finit_module` → `security_kernel_read_file(file, READING_MODULE)` →
     `selinux_kernel_read_file`：`file != NULL` 时按**文件标签**查
     `system:module_load`。策略里只有 `(allow init rootfs|system_file|vendor_file
     (system (module_load)))`，`shell_data_file`（/data/local/tmp）没有；且 init
     对 `shell_data_file` 只有 `relabelto`、没有 `relabelfrom`，对 `system_file`
     没有 `relabelto` ⇒ 不能靠换标签绕过。
   - `init_module` → 同一钩子，但 `file == NULL`，改为对 **current sid 自己**
     做一次 `avc_has_perm`。策略里没有 init→self 的该权限。
   ⇒ 必须让 init 域 permissive（PMAP 机制，类型 721）才能加载模块。
   实测佐证：init+permissive 后 probe 不再 EACCES，而是 ENOKEY(126)。
4. 因此 C.05 的模块加载链是：**init cred + init permissive + 替换 builtin_trusted_keys**。

## 1. 地址台账（static）

| 符号 / 位置 | 地址 | 说明 |
|---|---|---|
| `SyS_finit_module` | `0xffffff800817f8ec` | |
| `capable(CAP_SYS_MODULE)` 调用点 | `0xffffff800817f93c` (bl) | 失败 → `mov x0,#-1`|
| `modules_disabled` | `0xffffff800a2d2648` | `adrp 0xffffff800a2d2000` + `ldr w8,[x8,#1608]`|
| `kernel_read_file_from_fd` 调用点 | `0xffffff800817f9b0` | 参数 id=3 (READING_MODULE)|
| `load_module` | `0xffffff8008181388` .. `0xffffff80081858e4` | 全段唯一 `mov w0,#-1` 在 `0xffffff8008182be8`，是 `cpumask_next(-1)` 的入参 |
| `SyS_init_module` | `0xffffff800817f6b8` | 同样的 capable/modules_disabled 门；len<0x40 → -ENOEXEC |
| `security_kernel_read_file` 调用点（init_module） | `0xffffff800817f754` | `x0=NULL, w1=3` |
| `selinux_kernel_read_file` | `0xffffff800846a270` | id==3：file==NULL → avc_has_perm(self)；否则按 file sid |
| `mod_verify_sig` | `0xffffff80081858e4` | 传 trusted_keys=NULL |
| `verify_pkcs7_signature` | `0xffffff8008209cf0` | `0x8209d90: ldr x22,[x8,#1696]` 读 BTK |
| `builtin_trusted_keys` | `0xffffff800a2d76a0` | `0xffffff800a2d7000+0x6a0` |
| `pkcs7_validate_trust` | `0xffffff80084ae404` | 内部调 `find_asymmetric_key(0xffffff80084ab20c)` |
| `task->real_cred / cred` | `+0x7d0 / +0x7d8` | 既有实测与 commit_creds 反汇编一致 |

配置核对（`/tmp/kconfig.txt`）：`CONFIG_MODULES=y`、`CONFIG_MODVERSIONS=y`、
`CONFIG_MODULE_SIG=y`、`CONFIG_MODULE_SIG_FORCE=y`、`CONFIG_MODULE_SIG_SHA512=y`、
`CONFIG_MODULE_FORCE_LOAD` 未开、`CONFIG_SECONDARY_TRUSTED_KEYRING` 未开、
`CONFIG_SYSTEM_TRUSTED_KEYS=""`（BTK 启动时为空）。

## 2. errno 判读表

| errno | 含义 | 处置 |
|---|---|---|
| 1 EPERM | `capable(CAP_SYS_MODULE)` 失败（域/caps 不对）或 `modules_disabled!=0` | 先看 helper 自检（euid/caps/域）与 md |
| 13 EACCES | SELinux 拒：finit_module 的文件标签没有 module_load，或 init_module 的 self 检查 | 需要 permissive；不要试图换文件标签 |
| 22 EINVAL | finit_module 的 flags 非法 | 不是模块问题 |
| 8 ENOEXEC | vermagic 不符 / `__versions` CRC 不符 / 未知符号 | 重核 hello.ko 与设备 CRC |
| 126 ENOKEY | 已过 capable+modules_disabled+ELF/CRC/签名结构，只差**受信证书** | BTK 没换成功，或换的 keyring 里没有该证书 |
| 129 EKEYREJECTED | 找到证书但签名验不过 | 证书与签名不配对 |
| 74 EBADMSG / 65 ENOPKG | 尾部 `module_signature` 结构坏（见 docs/hello-ko-verify.md 的 28 字节尾巴事故） | 修文件 |

## 3. 真机实测记录

### 2026-12-04 21:05 `gl-load` 第 1 次（boot #1）
- `[ml] self euid=0 caps=0000003fffffffff adb=0 img=59720 self=1` ⇒ init 域 + 全 caps；
- 3 次 probe `init_module` 全部 `ret=-1 errno=126` ⇒ capable/模块结构/符号版本/签名结构都过，
  只差信任锚（permissive 显然已生效，否则会是 13）；
- keyring：`cert_key=354259872/0`（自签 DER 成功加入 session keyring），
  perf 采样 x23（`key_create_or_update` 的 keyring_ref，入口 `mov x23,x0` 已反汇编确认）
  得 `keyring=ffffffe013b1f700`；
- **轮 5 链未武装**：`[w] lock chain ret=-1 errno=22` + `CMP_REQUEUE_PI ret=1`，
  原因是 `g_rnd = delta % 5` 让第 6 轮复用了第 0 轮的 futex（HANDOFF §14.3 已记录此坑）；
- 结果 `[ml] load done=1 ret=-1 errno=126`，即 BTK 写没有落地，不是验签链本身的问题。

修复：futex 池 `fut[5]→fut[8]`、`g_rnd = delta % 8`，重新构建 `gl-load` 后重跑。

## 4. 复现

```sh
bash scripts/buildprof.sh ld      # -DGHOSTLOCK_MODLOAD + PMAP/PMQUICK + cred 接管
```

轮序：`0=cred 接管 / 1=highbit / 2=policycaps 清零 / 3=伪节点安装 / 4=node->next=0 / 5=BTK 交换`；
helper（轮0 那个）在轮4 开火后建 keyring → probe → 等 BTK → `init_module` 加载 → 常驻。

## 3.1 真机实测（2026-12-04 21:25，boot #5）—— **成功**

```
[ml] prep=1 self=1 euid=0 caps=0000003fffffffff adb=0 probe_n=3 probe=-1/126 cert=842283548/0 stage=4
[ml] BTK ffffff854d0d76a0 <- keyring ffffffecb2019d00 (cnt=78) ready=1
[ml] load done=1 stage=4 ret=0 err=0
```

- `/sys/module/hello` 完整出现（coresize/initsize/initstate/refcnt/sections/taint…）；
- 内核日志：`<6>[419.803207] (1)[10440:hold] c05_hello: loaded` ⇒ 模块 init 真的执行；
- **SELinux 审计直接印证 §0.3 的静态结论**：
  ```
  avc: denied { module_load } for comm="hold" scontext=u:r:init:s0 tcontext=u:r:init:s0
                tclass=system permissive=1
  ```
  即 class=system、target=**自己**、因 init permissive 而放行 —— 与 `selinux_kernel_read_file`
  的 NULL-file 分支完全一致；
- `probe=-1/126` 说明在换 BTK 之前，除信任锚以外全部通过（capable/modules_disabled/ELF/CRC/签名结构）。

⇒ C.05 上「加载自签内核模块」这条链闭环：**init cred + init permissive + builtin_trusted_keys 替换 + init_module**。
