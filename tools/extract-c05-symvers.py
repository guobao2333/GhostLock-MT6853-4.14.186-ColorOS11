#!/usr/bin/env python3
"""从 C.05 的内核 ELF（由 boot.img 重建）提取设备侧 __ksymtab + __kcrctab 全量符号表。

为什么需要
----------
该内核 CONFIG_MODVERSIONS=y 且 CONFIG_MODULE_FORCE_LOAD 未开：外部模块的
__versions 必须与设备 __kcrctab 的 CRC 完全一致，否则 check_version() 返回
-ENOEXEC。内核树是 A12 源、设备是 A11 镜像，struct module 等布局有差，
不能用源码 genksyms 的 CRC。

做法
----
1. 重建 ELF 里的指针字段是**未应用 relocation** 的（ksymtab 的 value/name 全为 0），
   先把 .rela.dyn 全部应用（R_AARCH64_RELATIVE / ABS64 / GLOB_DAT / JUMP_SLOT）。
2. 由 "module_layout" 字符串的绝对地址反查 8 字节 name 指针，回推条目 VA；
   前后各走一遍得到整个 ksymtab 连续区间。
3. 内核 each_symbol_section() 里的 static struct symsearch arr[] 形如
   {start, stop, crcs}；用已知 CRC（module_layout=0xb5869efc）在镜像里反查这个三元组，
   再顺读 arr[0..] 拿到所有段。
4. 按“ksymtab 与 kcrctab 同序并联”逐条配对，输出 Module.symvers。
5. 自校验：printk=0x985558a1、module_layout=0xb5869efc。

用法
----
    python3 tools/extract-c05-symvers.py /tmp/vmlinux-c05.elf /tmp/c05-device.symvers

CRC 依赖设备镜像；换内核必须重跑，不要用源码树的值替代。
"""
import struct, subprocess, re, sys

IMG_LO, IMG_HI = 0xffffff8008080000, 0xffffff800b1c3800
EXP_MOD, EXP_PRINTK = 0xb5869efc, 0x985558a1


def main():
    if len(sys.argv) < 3:
        print(__doc__); return 2
    elf, outpath = sys.argv[1], sys.argv[2]
    data = bytearray(open(elf, 'rb').read())
    sh = subprocess.run(['readelf', '-SW', elf], capture_output=True, text=True).stdout
    secs = []
    for line in sh.splitlines():
        m = re.match(r'\s*\[\s*\d+\]\s+(\S+)\s+(\S+)\s+([0-9a-f]+)\s+([0-9a-f]+)\s+([0-9a-f]+)', line)
        if m and m.group(1):
            secs.append(dict(name=m.group(1), typ=m.group(2), addr=int(m.group(3), 16),
                             off=int(m.group(4), 16), size=int(m.group(5), 16)))

    def va2off(va):
        for s in secs:
            if s['typ'] == 'PROGBITS' and s['addr'] <= va < s['addr'] + s['size']:
                return s['off'] + (va - s['addr'])
        return None

    def off2va(off):
        for s in secs:
            if s['typ'] == 'PROGBITS' and s['off'] <= off < s['off'] + s['size']:
                return s['addr'] + (off - s['off'])
        return None

    def rd(va, n):
        o = va2off(va)
        return None if o is None or o + n > len(data) else data[o:o + n]

    def q(va):
        b = rd(va, 8)
        return None if b is None else struct.unpack('<Q', b)[0]

    def cstr(va):
        b = rd(va, 120)
        if b is None:
            return None
        e = b.find(b'\x00')
        if e <= 0:
            return None
        try:
            return b[:e].decode('ascii')
        except Exception:
            return None

    def ent(va):
        v, nm = q(va), q(va + 8) if q(va) is not None else None
        if v is None or nm is None:
            return None
        if not (IMG_LO <= v < IMG_HI) or not (IMG_LO <= nm < IMG_HI):
            return None
        s = cstr(nm)
        if not s or not (s[0].isalpha() or s[0] == '_') or len(s) > 90:
            return None
        return (v, nm, s)

    # 1) 应用 relocation
    symtab = [s for s in secs if s['typ'] == 'SYMTAB'][0]
    symvals = {}
    for i in range(symtab['size'] // 24):
        _, _, _, _, val, _ = struct.unpack_from('<IBBHQQ', data, symtab['off'] + i * 24)
        symvals[i] = val
    applied = 0
    for s in secs:
        if s['typ'] != 'RELA':
            continue
        for i in range(s['size'] // 24):
            r_off, r_info, r_add = struct.unpack_from('<QQq', data, s['off'] + i * 24)
            rtype, rsym = r_info & 0xffffffff, r_info >> 32
            fo = va2off(r_off)
            if fo is None:
                continue
            if rtype == 1027:                      # R_AARCH64_RELATIVE
                val = r_add
            elif rtype in (257, 1025, 1026):       # ABS64 / GLOB_DAT / JUMP_SLOT
                val = symvals.get(rsym, 0) + r_add
            else:
                continue
            struct.pack_into('<Q', data, fo, val & 0xffffffffffffffff)
            applied += 1
    print('relocations applied:', applied)

    # 2) 由名字字符串反查 module_layout 条目
    mod_va = None
    needle = b'module_layout\x00'
    pos = data.find(needle)
    while pos >= 0 and mod_va is None:
        name_va = off2va(pos)
        if name_va:
            j = data.find(struct.pack('<Q', name_va))
            while j >= 0:
                eva = off2va(j - 8)
                if eva is not None and ent(eva) and ent(eva)[2] == 'module_layout':
                    mod_va = eva
                    break
                j = data.find(struct.pack('<Q', name_va), j + 1)
        pos = data.find(needle, pos + 1)
    if mod_va is None:
        print('module_layout entry not found'); return 3

    lo = hi = mod_va
    while ent(lo - 16):
        lo -= 16
    while ent(hi + 16):
        hi += 16
    hi += 16
    print('ksymtab run: %016x..%016x (%d entries)' % (lo, hi, (hi - lo) // 16))

    # 3) 找 symsearch 三元组
    tri = None
    for s in secs:
        if s['typ'] != 'PROGBITS':
            continue
        blob = data[s['off']:s['off'] + s['size']]
        for i in range((len(blob) // 8) - 3):
            a, b, c = struct.unpack_from('<QQQ', blob, i * 8)
            if not (lo <= a < hi) or not (a + 16 <= b <= hi) or (b - a) % 16:
                continue
            if not (IMG_LO <= c < IMG_HI):
                continue
            k = (mod_va - a) // 16
            if not (0 <= k < (b - a) // 16):
                continue
            cb = rd(c + 4 * k, 4)
            if cb and struct.unpack('<I', cb)[0] == EXP_MOD:
                tri = s['addr'] + i * 8
                break
        if tri:
            break
    if not tri:
        print('symsearch entry not found'); return 4
    print('symsearch @%016x' % tri)

    # 4) 逐段抽取
    lines = []
    for j in range(3):
        a, b, c = q(tri + j * 32), q(tri + j * 32 + 8), q(tri + j * 32 + 16)
        if not a or not b or b <= a:
            continue
        et = 'EXPORT_SYMBOL' if j == 0 else 'EXPORT_SYMBOL_GPL'
        n = (b - a) // 16
        got = 0
        for i in range(n):
            e = ent(a + i * 16)
            if not e:
                continue
            cb = rd(c + 4 * i, 4)
            if not cb:
                continue
            lines.append('0x%08x\t%s\tvmlinux\t%s' % (struct.unpack('<I', cb)[0], e[2], et))
            got += 1
        print('section[%d]: %016x..%016x n=%d extracted=%d' % (j, a, b, n, got))

    open(outpath, 'w').write('\n'.join(lines) + '\n')
    d = {l.split('\t')[1]: l.split('\t')[0] for l in lines}
    ok = d.get('printk') == '0x%08x' % EXP_PRINTK and d.get('module_layout') == '0x%08x' % EXP_MOD
    print('wrote %s: %d symbols; self-check %s' % (outpath, len(lines), 'OK' if ok else 'FAILED'))
    return 0 if ok else 5


if __name__ == '__main__':
    sys.exit(main())
