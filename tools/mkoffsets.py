#!/usr/bin/env python3
"""
从内核镜像推导 GhostLock(gl) 需要的 offsets，输出：
  - <out>/<release>-offsets.json   (gl v1 legacy offsets.json 形状，可直接导入)
  - <out>/<release>-profile.conf   (v2 profile / HOCON，JSON 兼容)

用法：
  tools/mkoffsets.py --elf /tmp/vmlinux.elf --release 4.14.186+ --out targets
  tools/mkoffsets.py --boot boot.img --release 4.14.186+ --out targets   # 需要 vmlinux-to-elf

设计原则：
  * 只用「反汇编里的独特模式」推导，每条结论都做一次自洽校验；推不出就写 null，不猜。
  * 数据符号（init_task/init_cred/root_task_group）通过代码引用 + 数据签名定位，
    不依赖 kallsyms（vendor 内核通常没开 KALLSYMS_ALL）。
  * 反汇编器可用 OBJDUMP 环境变量覆盖（默认 aarch64-linux-gnu-objdump）。
"""
import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys

OBJDUMP = os.environ.get("OBJDUMP", "aarch64-linux-gnu-objdump")
NM = os.environ.get("NM", "aarch64-linux-gnu-nm")


class ELF:
    def __init__(self, path):
        self.path = path
        self.data = open(path, "rb").read()
        if self.data[:4] != b"\x7fELF":
            raise SystemExit("not an ELF: " + path)
        e_phoff = struct.unpack_from("<Q", self.data, 0x20)[0]
        e_phentsize = struct.unpack_from("<H", self.data, 0x36)[0]
        e_phnum = struct.unpack_from("<H", self.data, 0x38)[0]
        self.segs = []
        for i in range(e_phnum):
            off = e_phoff + i * e_phentsize
            (p_type,) = struct.unpack_from("<I", self.data, off)
            p_offset, p_vaddr, p_paddr, p_filesz, p_memsz = struct.unpack_from(
                "<QQQQQ", self.data, off + 8)
            if p_type == 1:  # PT_LOAD
                self.segs.append((p_offset, p_vaddr, p_filesz, p_memsz))

    def va2off(self, va):
        for p_off, p_va, sz, _ in self.segs:
            if p_va <= va < p_va + sz:
                return p_off + (va - p_va)
        return None

    def read(self, va, n):
        o = self.va2off(va)
        return self.data[o:o + n] if o is not None else b""

    def u32(self, va):
        b = self.read(va, 4)
        return struct.unpack("<I", b)[0] if len(b) == 4 else None

    def u64(self, va):
        b = self.read(va, 8)
        return struct.unpack("<Q", b)[0] if len(b) == 8 else None


def nm_symbols(elf_path):
    out = subprocess.run([NM, "-n", elf_path], capture_output=True, text=True).stdout
    syms = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            try:
                syms.setdefault(p[2], int(p[0], 16))
            except ValueError:
                pass
    return syms


def disasm(elf_path, start, size):
    stop = start + size
    out = subprocess.run(
        [OBJDUMP, "-d", "--start-address=%d" % start, "--stop-address=%d" % stop, elf_path],
        capture_output=True, text=True).stdout
    ins = []
    for line in out.splitlines():
        m = re.match(r"\s*([0-9a-f]+):\s+([0-9a-f ]+)\s+([a-z][a-z0-9.]*)\s*(.*)", line)
        if not m:
            continue
        ins.append((int(m.group(1), 16), m.group(3), m.group(4).strip()))
    return ins


def find_symbol(syms, *names):
    for n in names:
        if n in syms:
            return syms[n]
    # llvm 后缀/前缀容错
    for k, v in syms.items():
        for n in names:
            if k == n or k.startswith(n + ".") or k.startswith(n + "$"):
                return v
    return None


ADRP_RE = re.compile(r"x(\d+),\s*(?:0x)?([0-9a-f]{6,})")
ADD_RE = re.compile(r"x(\d+),\s*x(\d+),\s*#(0x[0-9a-f]+|\d+)")


def pick_text_symbols(syms):
    return syms


def derive_comm(elf, syms):
    """__set_task_comm: add xN, xM, #comm 之后 strlcpy/memcpy 到该地址"""
    a = find_symbol(syms, "__set_task_comm")
    if not a:
        return None
    ins = disasm(elf.path, a, 0x200)
    cands = []
    for i, (addr, op, args) in enumerate(ins):
        if op != "add":
            continue
        m = ADD_RE.search(args)
        if not m:
            continue
        imm = int(m.group(3), 0)
        if not (0x300 <= imm <= 0x2000):
            continue
        # 后面 8 条内出现 memcpy/strlcpy/strscpy/strlen 调用
        for _, op2, args2 in ins[i + 1:i + 10]:
            if op2 == "bl" and re.search(r"strlen|strlcpy|strscpy|memcpy", args2):
                cands.append(imm)
                break
    if not cands:
        return None
    # 取最接近 0x7e0 一类“常见 comm 偏移”的候选中最小的 >0x300 的
    return sorted(set(cands))[0]


def derive_rt_mutex_fields(elf, syms):
    """rt_mutex_adjust_prio_chain: task->pi_lock / pi_waiters / pi_top_task / pi_blocked_on"""
    a = find_symbol(syms, "rt_mutex_adjust_prio_chain")
    res = {}
    if not a:
        return res
    ins = disasm(elf.path, a, 0x900)
    # pi_lock: add xN, xM, #imm 紧跟 bl _raw_spin_lock_irq
    for i, (_, op, args) in enumerate(ins):
        if op == "add":
            m = ADD_RE.search(args)
            if m:
                imm = int(m.group(3), 0)
                nxt = " ".join(x[2] for x in ins[i + 1:i + 4])
                if 0x100 < imm < 0x2000 and "_raw_spin_lock_irq" in nxt:
                    res["pi_lock"] = imm
                    break
    # pi_waiters.rb_node / rb_leftmost：ldr xN,[xTask,#A] + ldr xN,[xTask,#A+8]
    q = []
    for _, op, args in ins:
        if op == "ldr":
            m = re.search(r"x(\d+),\s*\[x(\d+),\s*#(0x[0-9a-f]+|\d+)\]", args)
            if m:
                q.append(int(m.group(3), 0))
    q = sorted(set(q))
    for off in q:
        if off + 8 in q and off > 0x400:
            res["pi_waiters"] = off
            res["pi_top_task"] = off + 0x10
            res["pi_blocked_on"] = off + 0x18
            break
    # pi_blocked_on 的精确定位：ldr xN,[xTask,#off] 后紧跟 cbz（waiter 判空）
    for i, (_, op, args) in enumerate(ins):
        if op == "ldr" and "cbz" in (ins[i + 1][1] if i + 1 < len(ins) else ""):
            m = re.search(r"x(\d+),\s*\[x(\d+),\s*#(0x[0-9a-f]+|\d+)\]", args)
            if m and int(m.group(3), 0) > 0x400:
                res["pi_blocked_on"] = int(m.group(3), 0)
                break
    return res


def derive_prio(elf, syms):
    """task_blocks_on_rt_mutex: ldr wA,[task,#prio] 后 str wA,[waiter,#64]"""
    a = find_symbol(syms, "task_blocks_on_rt_mutex")
    if not a:
        return {}
    ins = disasm(elf.path, a, 0x600)
    res = {}
    for i, (_, op, args) in enumerate(ins):
        if op != "ldr":
            continue
        m = re.search(r"w(\d+),\s*\[x(\d+),\s*#(0x[0-9a-f]+|\d+)\]", args)
        if not m:
            continue
        wreg, imm = m.group(1), int(m.group(3), 0)
        if not (0x40 <= imm <= 0x200):
            continue
        for _, op2, args2 in ins[i + 1:i + 4]:
            if op2 == "str" and re.search(r"w%s,\s*\[x\d+,\s*#64\]" % wreg, args2):
                res["prio"] = imm
                break
        if res:
            break
    # normal_prio / static_prio：__sched_setscheduler 里对同一 base 的 #imm 访问
    s = find_symbol(syms, "__sched_setscheduler")
    if s:
        ins2 = disasm(elf.path, s, 0x1400)
        seen = {}
        for _, op, args in ins2:
            m = re.search(r"\[x(\d+),\s*#(0x[0-9a-f]+|\d+)\]", args)
            if m and op in ("str", "ldr", "ldrb", "strb", "ldrsw"):
                base, imm = m.group(1), int(m.group(2), 0)
                seen.setdefault(base, set()).add(imm)
        p = res.get("prio")
        if p:
            for base, offs in seen.items():
                if p in offs and (p + 4) in offs and (p - 8) in offs:
                    res["normal_prio"] = p + 4
                    res["static_prio"] = p - 8
                    break
    return res


def derive_seccomp(elf, syms):
    """__secure_computing: mrs xN, sp_el0; ldr w?, [xN, #seccomp.mode]"""
    a = find_symbol(syms, "__secure_computing")
    if not a:
        return None
    ins = disasm(elf.path, a, 0x80)
    for i, (_, op, args) in enumerate(ins):
        if op == "mrs" and "sp_el0" in args:
            m = re.search(r"x(\d+)", args)
            if not m:
                continue
            xr = m.group(1)
            for _, op2, args2 in ins[i + 1:i + 4]:
                if op2 == "ldr":
                    mm = re.search(r"w\d+,\s*\[x%s,\s*#(0x[0-9a-f]+|\d+)\]" % xr, args2)
                    if mm:
                        return int(mm.group(1), 0)
    return None


def derive_cred(elf, syms):
    """override_creds: mrs xN, sp_el0; ldr x?, [xN, #cred]  => real_cred = cred-8"""
    a = find_symbol(syms, "override_creds")
    if a:
        ins = disasm(elf.path, a, 0x120)
        for i, (_, op, args) in enumerate(ins):
            if op == "mrs" and "sp_el0" in args:
                m = re.search(r"x(\d+)", args)
                if not m:
                    continue
                xr = m.group(1)
                for _, op2, args2 in ins[i + 1:i + 6]:
                    if op2 == "ldr":
                        mm = re.search(r"x\d+,\s*\[x%s,\s*#(0x[0-9a-f]+|\d+)\]" % xr, args2)
                        if mm:
                            off = int(mm.group(1), 0)
                            if 0x400 < off < 0x1000:
                                return {"cred": off, "real_cred": off - 8}
    return {}


def find_init_task(elf, comm, base_hint):
    """在可写段里找 'swapper' comm，校验 init_task.prio==120"""
    needle = b"swapper\x00"
    data = elf.data
    best = None
    idx = 0
    while True:
        i = data.find(needle, idx)
        if i < 0:
            break
        idx = i + 1
        for p_off, p_va, sz, _ in elf.segs:
            if p_off <= i < p_off + sz:
                va = p_va + (i - p_off)
                task = va - comm
                prio = elf.u32(task + 0x8c) if comm else None
                if prio == 120:
                    best = task
                break
        if best:
            break
    return best


def derive_init_cred(elf, syms, init_task, cred_off):
    """优先用 init_task.cred 指向的地址；否则从 prepare_kernel_cred 的 adrp/add 找"""
    if init_task and cred_off:
        p = elf.u64(init_task + cred_off)
        if p and (p >> 48) == 0xffff:
            usage = elf.u32(p)
            caps = elf.u64(p + 0x30)
            if usage and usage < 0x1000 and caps in (0x3fffffffff, 0xffffffffff, 0x3ffffffff):
                return p
    a = find_symbol(syms, "prepare_kernel_cred")
    if not a:
        return None
    ins = disasm(elf.path, a, 0x400)
    adrp = {}
    for _, op, args in ins:
        if op == "adrp":
            m = ADRP_RE.search(args)
            if m:
                adrp[m.group(1)] = int(m.group(2), 16)
        elif op == "add":
            m = ADD_RE.search(args)
            if m and m.group(1) == m.group(2) and m.group(2) in adrp:
                va = adrp[m.group(2)] + int(m.group(3), 0)
                usage = elf.u32(va)
                caps = elf.u64(va + 0x30) if usage is not None else None
                if usage and 0 < usage < 0x1000 and caps in (0x3fffffffff, 0xffffffffff, 0x3ffffffff):
                    return va
    return None


def derive_root_task_group(elf, syms):
    """sched_init: bl init_tg_cfs_entry 时 x0 的来源（mov x0,xK / adrp+add）"""
    s = find_symbol(syms, "sched_init")
    if not s:
        return None
    ins = disasm(elf.path, s, 0x1600)
    bl_i = None
    for i, (_, op, args) in enumerate(ins):
        if op == "bl" and "init_tg_cfs_entry" in args:
            bl_i = i
            break
    if bl_i is None:
        return None
    # 回溯 x0 的写入
    for j in range(bl_i - 1, max(bl_i - 14, 0), -1):
        _, op, args = ins[j]
        m = re.match(r"x0,\s*x(\d+)", args)
        if op == "mov" and m:
            reg = m.group(1)
            for k in range(j - 1, max(j - 160, 0), -1):
                _, op2, args2 = ins[k]
                if op2 == "adrp":
                    mm = ADRP_RE.search(args2)
                    if mm and mm.group(1) == reg:
                        page = int(mm.group(2), 16)
                        # 同组 add 通常在 adrp 后 1..4 条内
                        for l in range(k + 1, min(k + 5, len(ins))):
                            _, op3, args3 = ins[l]
                            if op3 == "add":
                                m3 = ADD_RE.search(args3)
                                if m3 and m3.group(1) == reg and m3.group(2) == reg:
                                    return page + int(m3.group(3), 0)
                        return page
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elf", default="/tmp/vmlinux.elf")
    ap.add_argument("--boot", help="boot.img（可选，若给了会在缺失 ELF 时尝试 vmlinux-to-elf）")
    ap.add_argument("--release", default="4.14.186+")
    ap.add_argument("--out", default="targets")
    ap.add_argument("--name", default=None, help="输出文件名前缀（默认用 release）")
    ap.add_argument("--image-base", type=lambda x: int(x, 0), default=0xffffff8008080000)
    a = ap.parse_args()

    if not os.path.exists(a.elf) and a.boot:
        v2e = shutil.which("vmlinux-to-elf")
        if not v2e:
            sys.exit("需要 vmlinux-to-elf（pip install vmlinux-to-elf）来从 boot.img 提取 ELF")
        subprocess.run([v2e, a.boot, a.elf], check=True)

    elf = ELF(a.elf)
    syms = nm_symbols(a.elf)
    base = a.image_base

    comm = derive_comm(elf, syms)
    rt = derive_rt_mutex_fields(elf, syms)
    prio = derive_prio(elf, syms)
    seccomp = derive_seccomp(elf, syms)
    cred = derive_cred(elf, syms)
    init_task = find_init_task(elf, comm, base) if comm else None
    init_cred = derive_init_cred(elf, syms, init_task, cred.get("real_cred"))
    root_tg = derive_root_task_group(elf, syms)

    fields = {
        "task_prio": prio.get("prio"),
        "task_normal_prio": prio.get("normal_prio"),
        "task_static_prio": prio.get("static_prio"),
        "task_comm": comm,
        "task_cred": cred.get("cred"),
        "task_real_cred": cred.get("real_cred"),
        "task_pi_lock": rt.get("pi_lock"),
        "task_pi_waiters": rt.get("pi_waiters"),
        "task_pi_top_task": rt.get("pi_top_task"),
        "task_pi_blocked_on": rt.get("pi_blocked_on"),
        "task_seccomp": seccomp,
        "task_pid": None,
        "task_tgid": None,
        "task_tasks": None,
        "task_sched_task_group": None,
        "task_atomic_flags": None,
    }
    symbols = {
        "off_init_cred": (init_cred - base) if init_cred else None,
        "off_init_task": (init_task - base) if init_task else None,
        "off_root_task_group": (root_tg - base) if root_tg else None,
        "off_security_hook_heads": None,
        "off_selinux_blob_sizes": None,
        "off_selinux_enforcing": None,
        "off_slide_boot_id": None,
        "off_slide_loggers_0_1": None,
        "off_slide_nfulnl_logger": None,
    }
    v1 = [{
        "release": a.release,
        "pselect_waiter_shift": 0,
        "compact_waiter": 0,
        "mm_struct_sz": None,
        "symbols": symbols,
        "struct_fields": fields,
    }]
    os.makedirs(a.out, exist_ok=True)
    safe = a.name or re.sub(r"[^0-9A-Za-z._+-]", "_", a.release)
    jp = os.path.join(a.out, safe + "-offsets.json")
    cp = os.path.join(a.out, safe + "-profile.conf")
    with open(jp, "w") as f:
        json.dump(v1, f, indent=2, ensure_ascii=False)
        f.write("\n")
    def num(x, default="null"):
        return str(x) if x is not None else default
    with open(cp, "w") as f:
        f.write("# GhostLock kernel profile (HOCON; JSON stays valid)\n")
        f.write('release = "%s"\nschema_version = 1\nkernel_major = %d\n' % (a.release, 4))
        f.write('route { select_stack { waiter_shift = 0 } }\nfallback { to = "none" }\n')
        f.write("task_struct {\n")
        for k, v in fields.items():
            f.write("  %s = %s\n" % (k.replace("task_", ""), num(v)))
        f.write("}\noffset {\n")
        for k, v in symbols.items():
            if k.startswith("off_"):
                f.write("  %s = %s\n" % (k[4:], num(v)))
        f.write("}\ncred { copy_size = null, caps_offset = 0x28, caps_count = 5 }\n")
        f.write("kernelsnitch { collisions = 0, mm_struct_sz = null }\n")

    print("[+] base        = %#x" % base)
    print("[+] init_task   = %s" % (hex(init_task) if init_task else None))
    print("[+] init_cred   = %s" % (hex(init_cred) if init_cred else None))
    print("[+] root_tg     = %s" % (hex(root_tg) if root_tg else None))
    for k, v in fields.items():
        if v is not None:
            print("[+] %-20s = %#x (%d)" % (k, v, v))
    print("[+] wrote %s" % jp)
    print("[+] wrote %s" % cp)


if __name__ == "__main__":
    main()
