#!/usr/bin/env python3
"""给内核模块追加 C.05 需要的签名尾部（detached PKCS#7 + 内嵌证书 + no-attr）。

格式（4.14 module_sig_check）：
    [ELF 内容][PKCS#7 DER][module_signature 12B: id_type=2, zeros, be32 sig_len]
    [MODULE_SIG_STRING "~Module signature appended~\n"]
"""
import argparse, struct, subprocess, tempfile, os


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--in', dest='src', required=True)
    ap.add_argument('--key', required=True)
    ap.add_argument('--crt', required=True)
    ap.add_argument('--out', required=True)
    a = ap.parse_args()

    content = open(a.src, 'rb').read()
    with tempfile.TemporaryDirectory() as td:
        sig = os.path.join(td, 'sig.der')
        subprocess.run(['openssl', 'cms', '-sign', '-binary', '-noattr', '-nosmimecap',
                        '-md', 'sha512', '-in', a.src, '-outform', 'DER', '-out', sig,
                        '-signer', a.crt, '-inkey', a.key], check=True)
        der = open(sig, 'rb').read()
    trailer = bytes([0, 0, 2, 0, 0, 0, 0, 0]) + struct.pack('>I', len(der))
    marker = b'~Module signature appended~\n'
    open(a.out, 'wb').write(content + der + trailer + marker)
    print('[ok] 已签名：%s (%d 字节, sig=%d)' % (a.out, len(content) + len(der) + 12 + 28, len(der)))


if __name__ == '__main__':
    main()
