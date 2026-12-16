# hello.ko 可加载性校验（C.05 / 4.14.186+）

状态：**参考**（签名配方/格式说明；产物 60543 B 与磁盘一致）

产物：`build/c05/modules/hello/hello.ko`（**60543 B**）
= 未签名 ELF（59304） + detached PKCS#7（1199） + `module_signature`（12） + `~Module signature appended~\n`（28）

证书：`build/c05/certs/c05-test.crt.der`（自签，CN=C05-hello-test，RSA-2048，791 B，与签名用 PEM 同一张，
fingerprint `16:12:3F:E6:…:81`）。sha256 见 `hello.ko.sha256`。

## 1. 元数据

| 项 | 值 | 结论 |
|---|---|---|
| `.modinfo` name / license | `hello` / `GPL` | ✓ |
| vermagic | `4.14.186+ SMP preempt mod_unload modversions aarch64` | ✓ 与设备 `uname -r` 一致 |
| 未定义 import | 只有 `printk` | ✓ |
| `__versions`（128 B） | `module_layout=0xb5869efc`、`printk=0x985558a1` | ✓ 覆盖全部 import |

配置：`MODVERSIONS=y`、`MODULE_SIG=y`、`MODULE_SIG_FORCE=y`、`MODULE_SIG_SHA512=y`、
`MODULE_FORCE_LOAD` 未开。

## 2. 内核的模块签名格式（源码口径）

`kernel/module.c: module_sig_check()`：

```c
	const unsigned long markerlen = sizeof(MODULE_SIG_STRING) - 1;
	if (flags == 0 && info->len > markerlen &&
	    memcmp(mod + info->len - markerlen, MODULE_SIG_STRING, markerlen) == 0) {
		info->len -= markerlen;          /* 先截掉 marker */
		err = mod_verify_sig(mod, &info->len);   /* 再看最后 12 字节 trailer */
	}
	if (!err) { info->sig_ok = true; return 0; }
	if (err == -ENOKEY && !sig_enforce) err = 0;
	return err;
```

- `MODULE_SIG_STRING` = `"~Module signature appended~\n"`（`include/linux/module.h:28`）——
  **文件必须以它结尾**，否则内核根本不进验签，直接返回初始值 `-ENOKEY`。
  （我一度把它当垃圾删掉，结果内核“看不见签名”，白烧一轮。）
- 文件布局：`[ELF][PKCS#7 DER][module_signature 12B][marker 28B]`。
- `module_sig_check` 在 marker 之后用**截断后的长度**读最后 12 字节 trailer，
  所以 marker 必须紧跟在 trailer 之后，trailer 之后不能有别的东西。

`pkcs7_verify()` 对 `VERIFYING_MODULE_SIGNATURE` 还有一条硬限制：

```c
	if (pkcs7->have_authattrs) {           /* 带 authenticatedAttributes */
		pr_warn("Invalid module sig (has authattrs)\n");
		return -EKEYREJECTED;
	}
```

⇒ 模块签名必须是 **no-attr** 的（openssl `cms -sign -noattr`），内核直接对原文做 digest。
带 `contentType/signingTime/messageDigest` 属性的签名会得到 `-EKEYREJECTED(129)`。

## 3. 信任查找为什么需要“内嵌证书”

`pkcs7_validate_trust_one()`（`crypto/asymmetric_keys/pkcs7_trust.c`）先用
**消息里内嵌的签名者证书**查受信 keyring：

```c
	for (x509 = sinfo->signer; x509; x509 = x509->signer) {
		key = find_asymmetric_key(trust_keyring, x509->id, x509->skid, false);
		...
```

`find_asymmetric_key` 构造描述串 `"ex:<hex(id)>"` 走 `keyring_search`，
匹配用的是 key 的 `asymmetric_key_ids`（X.509 的 `kids->id[0]=cert->id`（serial‖issuer）、
`kids->id[1]=cert->skid`），**不是 key 的 description 文本**。
没有内嵌证书时，内核退化成用 SignerInfo 的 `auth_ids[0]`（issuer 名）去查 ——
和 SKID/serial 索引永远对不上 ⇒ `-ENOKEY`。

所以签名必须 **detached + 内嵌签名者证书 + no-attr**。

## 4. 可复现的签名步骤

```sh
# 未签名 ELF
head -c 59304 hello.ko.unsigned > /tmp/content.bin
# detached、内嵌证书、no-attr、不含 smimeCapabilities
openssl cms -sign -binary -noattr -nosmimecap -md sha512 \
  -in /tmp/content.bin -outform DER -out /tmp/sig.der \
  -signer /tmp/c05-test.crt -inkey /tmp/c05-test.key
# 拼 trailer + marker
python3 - <<'EOF'
import struct
c=open('/tmp/content.bin','rb').read(); s=open('/tmp/sig.der','rb').read()
marker=b'~Module signature appended~\n'
ms=bytes([0,0,2,0,0,0,0,0])+struct.pack('>I',len(s))   # id_type=2(PKEY_ID_PKCS7)
open('hello.ko','wb').write(c+s+ms+marker)
EOF
```

自检：

```sh
# 末 28 字节必须是 marker；去掉 marker 后末 12 字节是 trailer（全零参数 + 大端 sig_len）
tail -c 28 hello.ko
# 本地验签
openssl cms -verify -inform DER -in sig.der -content content.bin -binary \
    -CAfile c05-test.pem -purpose any -out /dev/null    # CMS Verification successful
```

## 5. 真机印证（2026-12-04）

| boot | 模块 | 结果 | 归因 |
|---|---|---|---|
| #1 | 旧签名（no-attr、无内嵌证书；marker 位置正确） | probe/load 均 `-ENOKEY(126)` | 走到 validate_trust，没有内嵌证书 → 找不到受信 key |
| #2 | 同上（futex 修复后 BTK 真开火） | 仍 126 | 同上；并证明 BTK 轮能真实武装 |
| #3 | 我误删 marker 的版本（有证书、带 authattrs） | 仍 126 | marker 缺失 → `module_sig_check` 直接返回初始 -ENOKEY，内核根本没验签 |
| #5 | **本文件版本**（marker + detached 内嵌证书 + no-attr） | **`load ret=0 err=0`**，`/sys/module/hello` 出现，内核日志 `c05_hello: loaded` | 成功 |
| #4 | （环缓冲越界 bug 事故，未走到模块加载） | 进程在 `leak_task_main` SIGSEGV | 已修：4 处采样函数加 ring 回绕保护 |

## 6. 未独立复核

`module_layout` / `printk` 的 CRC：重建 ELF 没有 `__ksymtab`/`__kcrctab` 段头，无法常规独立重推；
沿用上一轮「ksymtab 相对索引 + 6 个源码 CRC 交叉验证」的值；若不符，probe 会是 `-ENOEXEC(8)`。
