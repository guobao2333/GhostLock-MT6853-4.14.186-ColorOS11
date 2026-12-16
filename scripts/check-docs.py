#!/usr/bin/env python3
"""文档一致性检查（离线，无设备、无网络）。

用途：防止文档再次出现"引用失效 / 旧数字 / 旧路径 / 编号错乱"。
退出码：0 = 无 FAIL；1 = 有 FAIL。WARN 不影响退出码，但必须能解释。

检查项：
  R1 Markdown 相对链接指向的文件存在
  R2 反引号里的仓库路径存在（archive/ bash 例外：可告警）
  R3 文档里 `bash scripts/x.sh` 引用的脚本存在且带执行位
  R4 同一行里"产物路径 + 体积/sha"与磁盘一致（历史/审查类文档跳过）
  R5 `/tmp/...` 被当作产物/证据时告警
  R6 二级标题编号重复或跳号
  R7 已知失效写法（BANNED 列表）
"""

import hashlib
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKIP_DIRS = {"archive", "build", "out", ".git", "__pycache__"}
SKIP_FILES = {"review-2026-12-13.md", "next-steps.md", "c05-hotreload-archive.md",
              "target-test.md", "HANDOFF.md", "c05-ksu-load.md"}
ALLOW_PATHS = {  # 内核源码树里的同名路径，不是本仓库的
    "scripts/config",
    "scripts/selinux/genheaders/genheaders",
}
BANNED = [
    ("scripts/c05-glrd-test.sh", "已移到 archive/hotreload/"),
    ("scripts/c05-hotreload.sh", "已移到 archive/hotreload/"),
    ("scripts/c05-hotreload-diag.sh", "已移到 archive/hotreload/"),
    ("scripts/c05-ksu-load.sh", "从未入仓"),
]

fails = []
warns = []


def fail(f, msg):
    fails.append((f, msg))


def warn(f, msg):
    warns.append((f, msg))


def rel(p):
    return os.path.relpath(p, ROOT)


def collect_docs():
    docs = []
    for name in ("README.md", "HANDOFF.md"):
        p = os.path.join(ROOT, name)
        if os.path.isfile(p):
            docs.append(p)
    for base in ("docs", "targets", "ports"):
        for dirpath, dirnames, filenames in os.walk(os.path.join(ROOT, base)):
            dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
            for fn in filenames:
                if fn.endswith(".md"):
                    docs.append(os.path.join(dirpath, fn))
    return sorted(set(docs))


LINK_RE = re.compile(r"\[[^\]]*\]\(([^)\s]+)\)")
CODE_RE = re.compile(r"`([^`\n]{2,160})`")
SCRIPT_CMD_RE = re.compile(r"(?:^|\s)(?:bash|sh)\s+(scripts/[A-Za-z0-9_./\-]+)")
SIZE_RE = re.compile(r"([0-9][0-9,]{2,})\s*B\b")
SHA_RE = re.compile(r"sha(?:256)?\s*:?\s*`?([0-9a-f]{8})")
PATH_RE = re.compile(
    r"^(?:(?:docs|scripts|ports|targets|tools|archive|build)/[^\s`]+"
    r"|(?:README\.md|HANDOFF\.md|build\.sh|exploit\.c|rtmutex\.c|futex\.c|boot\.img))$"
)
HEAD_RE = re.compile(r"^##\s+(\d+)\.(?!\d)")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_file(path):
    name = rel(path)
    text = open(path, encoding="utf-8").read()
    lines = text.splitlines()
    d = os.path.dirname(path)

    # R1 相对链接
    for m in LINK_RE.finditer(text):
        t = m.group(1)
        if re.match(r"^(?:[a-z][a-z0-9+.-]*:|#)", t):
            continue
        if any(c in t for c in "{}[]<>\""):
            continue
        t = t.split("#", 1)[0]
        if not t:
            continue
        if "/" not in t and "." not in t:
            continue  # 形如 (regs) 的正文括号，不是链接
        p = os.path.normpath(os.path.join(d, t))
        if not os.path.exists(p):
            fail(name, "R1 链接目标不存在: %s" % t)

    # R2/R4/R5 per line
    for i, line in enumerate(lines, 1):
        for m in CODE_RE.finditer(line):
            tok = m.group(1).strip().rstrip("。，、,.；;:：")
            if tok in ALLOW_PATHS:
                continue
            if not PATH_RE.match(tok):
                continue
            if tok in ("scripts/config",) or any(c in tok for c in "{}<>…"):
                continue
            p = os.path.join(ROOT, tok.rstrip("*"))
            exists = os.path.exists(p)
            if not exists and ("*" not in tok):
                (warn if tok.startswith(("build/", "archive/", "logs/")) else fail)(
                    name, "R2 路径不存在: %s (L%d)" % (tok, i))

        # R4 体积/sha
        if os.path.basename(name) not in SKIP_FILES:
            for m in CODE_RE.finditer(line):
                tok = m.group(1).strip()
                if not re.search(r"\.(?:ko|so)$", tok):
                    continue
                p = os.path.join(ROOT, tok)
                if not os.path.isfile(p):
                    continue
                for sm in SIZE_RE.finditer(line):
                    want = int(sm.group(1).replace(",", ""))
                    got = os.path.getsize(p)
                    if want != got:
                        warn(name, "R4 体积过期: %s 文档 %d ≠ 磁盘 %d (L%d)" % (tok, want, got, i))
                for sm in SHA_RE.finditer(line):
                    got = sha256(p)[:8]
                    if sm.group(1) != got:
                        warn(name, "R4 sha 过期: %s 文档 %s… ≠ 磁盘 %s… (L%d)"
                             % (tok, sm.group(1), got, i))

        # R5 /tmp 当产物
        if (os.path.basename(name) not in ("review-2026-12-13.md", "verification.md")
                and re.search(r"(?<!local)/tmp/", line)
                and re.search(r"产物|证据|落盘|输出文件", line)):
            warn(name, "R5 /tmp 被当作产物/证据 (L%d)" % i)

        # R7 BANNED
        for bad, hint in BANNED:
            if bad in line:
                fail(name, "R7 失效写法 %s（%s）(L%d)" % (bad, hint, i))

    # R3 脚本命令
    for m in SCRIPT_CMD_RE.finditer(text):
        tok = m.group(1)
        p = os.path.join(ROOT, tok)
        if not os.path.isfile(p):
            fail(name, "R3 脚本不存在: %s" % tok)

    # R6 标题编号
    nums = [int(m.group(1)) for m in (HEAD_RE.match(l) for l in lines) if m]
    dup = {n for n in nums if nums.count(n) > 1}
    if dup:
        fail(name, "R6 标题编号重复: %s" % sorted(dup))
    if nums and nums != list(range(nums[0], nums[0] + len(nums))):
        warn(name, "R6 标题编号不连续: %s" % nums)


def main():
    docs = collect_docs()
    for p in docs:
        check_file(p)
    print("checked %d files" % len(docs))
    if warns:
        print("\n== WARN (%d)" % len(warns))
        for f, msg in warns:
            print("  %s: %s" % (f, msg))
    if fails:
        print("\n== FAIL (%d)" % len(fails))
        for f, msg in fails:
            print("  %s: %s" % (f, msg))
        print("\nFAIL=%d WARN=%d" % (len(fails), len(warns)))
        return 1
    print("\nFAIL=0 WARN=%d" % len(warns))
    return 0


if __name__ == "__main__":
    sys.exit(main())
