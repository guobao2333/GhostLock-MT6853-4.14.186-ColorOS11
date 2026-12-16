# C.05 hello.ko 验证探针

无害的 `module_init/module_exit` 模块，仅用于验证 C.05 的“强制签名 + 符号版本”双闸门。
**构建产物统一放在 `build/c05/`，源码目录不留二进制。**

## 源码树配对

内核树只带 `../vendor` 悬空链接，必须把兄弟仓库放到同一父目录：

```text
/tmp/kernel_src/            # oppo-source/android_kernel_4.14_oppo_mtk5g
/tmp/vendor/                # oppo-source/android_kernel_modules_oppo_mtk5g 的 vendor/
```

`/tmp/vendor` 就位后 23/23 悬空链接可解析，`olddefconfig` 不再报缺 Kconfig。

## 构建

```sh
make -C /tmp/kernel_src O=/tmp/c05mod ARCH=arm64 \
  CROSS_COMPILE=aarch64-linux-gnu- CC=clang \
  CLANG_TRIPLE=aarch64-linux-gnu- \
  KCFLAGS='-Wno-strict-prototypes -Wno-error=strict-prototypes \
           -Wno-int-conversion -Wno-implicit-function-declaration \
           -Wno-incompatible-pointer-types' \
  KBUILD_EXTRA_SYMBOLS=/tmp/c05-symvers/Module.symvers \
  M=/tmp/c05-hello-src modules
```

## 设备 CRC（关键）

C.05：`CONFIG_MODVERSIONS=y` 且 `# CONFIG_MODULE_FORCE_LOAD is not set`；没有 `__versions`
的模块会在 `check_version()` 里被 `try_to_force_load()` 拒绝（`-ENOEXEC`）。cannon 的模块没有
版本段，不能照搬。

本轮从 `/tmp/vmlinux-c05.elf` 的 `__ksymtab` + `__kcrctab` 提取并用源码头重复算交叉验证：

| 符号 | CRC |
|---|---|
| `module_layout` | `0xb5869efc` |
| `printk` | `0x985558a1` |

验证方法：`printk`、`printk_emit`、`print_hex_dump`、`kallsyms_lookup_name`、`sprint_symbol`、
`__print_symbol` 的源码 CRC 与按 ksymtab 相对位置预测出的镜像 CRC 全部一致；`module_*`
三个符号与源码不同，说明内核 `struct module` 布局与 A12 源有差异，必须用镜像值。

对应 `Module.symvers`：`build/c05/symvers/Module.symvers.hello`。

## 签名与产物

```sh
openssl req -new -x509 -newkey rsa:2048 -nodes \
  -keyout /tmp/c05-test.key -out /tmp/c05-test.crt \
  -days 3650 -subj /CN=C05-hello-test/

# 1) 取未签名内容（ELF 本体，签名覆盖整段）
head -c 59304 hello.ko.unsigned > /tmp/content.bin
# 2) detached CMS：必须内嵌签名者证书、必须 -noattr（内核模块验签拒绝 authattrs）
openssl cms -sign -binary -noattr -nosmimecap -md sha512 \
  -in /tmp/content.bin -outform DER -out /tmp/sig.der \
  -signer /tmp/c05-test.crt -inkey /tmp/c05-test.key
# 3) 拼 [sig][module_signature 12B][MODULE_SIG_STRING]
#    顺序固定：module_sig_check 先截掉末尾 28 字节 marker，再读 12 字节 trailer
python3 - <<'EOF'
import struct
c=open('/tmp/content.bin','rb').read(); s=open('/tmp/sig.der','rb').read()
marker=b'~Module signature appended~\n'
ms=bytes([0,0,2,0,0,0,0,0])+struct.pack('>I',len(s))
open('hello.ko','wb').write(c+s+ms+marker)
EOF
```

- vermagic：`4.14.186+ SMP preempt mod_unload modversions aarch64`
- `__versions`：128 字节，含 `module_layout` / `printk` 两条
- 签名：detached PKCS#7（sha512/RSA-2048、**no-attr**），**内嵌签名者证书**；
  trailer `module_signature{id_type=2, sig_len=1199}`，文件末尾**必须**是
  `~Module signature appended~\n`（`MODULE_SIG_STRING`，内核先截掉它再读 trailer）
- 产物：[hello.ko](../../../build/c05/modules/hello/hello.ko) 与 `.sha256`
- 细节与踩坑见 [docs/hello-ko-verify.md](../../../docs/hello-ko-verify.md)

测试证书不在设备 `builtin_trusted_keys` 中；必须先完成隔离的 keyring 替换。
**注意**：`finit_module` 在 C.05 上还会被 SELinux 按**文件标签**拦
（`system:module_load`），所以真机加载走 `init_module` 且需要 init 域 permissive，
见 [docs/c05-module-gate.md](../../../docs/c05-module-gate.md)。
BTK 不做恢复轮：`[7]` 指针写的附带写会把 keyring 的 usage 写坏（永不释放），
不会留下悬垂指针；干净收尾是 reboot。
