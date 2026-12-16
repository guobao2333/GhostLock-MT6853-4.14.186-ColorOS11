#!/bin/sh
# 生成 kernel/compat/c05_applets.h（toybox applet 列表，编译期内置）。
# 用法：sh ports/c05/sukisu/gen-applets.sh [toybox路径] [输出路径]
# 默认读设备（本机）的 /system/bin/toybox，写到权威工作区 /tmp/sukisu-mine。
set -eu
TOYBOX=${1:-/system/bin/toybox}
OUT=${2:-/tmp/sukisu-mine/kernel/compat/c05_applets.h}
TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
"$TOYBOX" 2>/dev/null | tr -d '[]' | tr ' ' '\n' | sed '/^$/d' | sort -u > "$TMP"
python3 - "$TMP" "$OUT" <<'PY'
import sys
src, out = sys.argv[1], sys.argv[2]
names = [l.strip() for l in open(src) if l.strip()]
assert names, 'no applets parsed'
lines = [
    '/* 自动生成：/system/bin/toybox applet 列表（C.05 ColorOS 11，toybox 自带）。',
    ' * 重新生成：ports/c05/sukisu/gen-applets.sh（设备侧 /system/bin/toybox 输出解析）。 */',
    'static const char *const c05_applets[] = {',
]
row = []
for n in names:
    row.append('"%s",' % n)
    if len(row) == 6:
        lines.append('\t' + ' '.join(row)); row = []
if row:
    lines.append('\t' + ' '.join(row))
lines.append('};')
open(out, 'w').write('\n'.join(lines) + '\n')
print('written %s (%d applets)' % (out, len(names)))
PY
