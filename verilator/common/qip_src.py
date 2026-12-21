#!/usr/bin/env python3
"""Print the Verilog / SystemVerilog files a core's files.qip compiles (recursing into QIP_FILEs), sys/ excluded,
as paths relative to the current directory. usage: qip_src.py <core root>"""
import os, re, sys
root = os.path.abspath(sys.argv[1]); out = []; seen = set()
def walk(q):
    if q in seen or not os.path.isfile(q): return
    seen.add(q)
    for l in open(q, errors='ignore'):
        if l.strip().startswith('#'): continue
        m = re.search(r'-name\s+(\w+)\s+(\[file join \$::quartus\(qip_path\)\s+)?"?([^"\]\s]+)', l)
        if not m: continue
        kind, joined, path = m.groups()
        f = os.path.normpath(os.path.join(os.path.dirname(q) if joined else root, path))
        if kind == 'QIP_FILE': walk(f)
        elif kind in ('SYSTEMVERILOG_FILE', 'VERILOG_FILE') and '/sys/' not in f + '/':
            r = os.path.relpath(f, os.getcwd())
            if r not in out: out.append(r)
walk(os.path.join(root, 'files.qip'))
print(' '.join(out))
