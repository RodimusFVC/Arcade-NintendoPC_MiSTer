#!/usr/bin/env python3
# pool_arrays.py <boards_dir | file>...  - the private-RAM half of the shared-pool guard (pool_check.sh runs it).
#
# Board RAM lives in the dispatcher's RAM pool (ram_pool_pkg blocks), whether a board would instance a RAM module or
# just declare a memory array for Quartus to infer. This lists every unpacked array in a board file that is RAM-sized:
# at least MAX_DEPTH entries or MAX_BITS bits, or with a size it can't work out from the file's own parameters. Small
# register arrays (a few sprite slots, a short FIFO) pass.
#
# A hit fails the build unless its declaration line carries "// POOL-EXCEPTION: <reason>", and that tag is valid only
# when the OWNER approved the exception in advance (entry "pool:<path>:<array>" in passaudit.py EXCEPTIONS; the gate
# fails any array or tag without one). Never add the tag yourself: stop and report the size and why it won't pool.
# Used as a library by passaudit.py: scan(path) -> [(line, name, reason, tagged)].
import os, re, sys

MAX_DEPTH = 64
MAX_BITS = 1024
TAG = 'POOL-EXCEPTION:'

DECL = re.compile(r'^[ \t]*(?:logic|reg|bit|wire)\b([^;]*);', re.M)
PARAM = re.compile(r'\b(?:localparam|parameter)\b([^;]*?)(?=;|\)\s*\(|\)\s*;)', re.S)
LIT = re.compile(r"(\d*)\s*'\s*[sS]?([bBoOdDhH])\s*([0-9a-fA-F_xXzZ]+)")


def _strip(txt):
    # comments and strings to spaces, newlines kept, so offsets and line numbers still match the file
    out, i, n = list(txt), 0, len(txt)
    while i < n:
        if txt.startswith('//', i):
            e = txt.find('\n', i); e = n if e < 0 else e
            for k in range(i, e): out[k] = ' '
            i = e
        elif txt.startswith('/*', i):
            e = txt.find('*/', i + 2); e = n if e < 0 else e + 2
            for k in range(i, e):
                if out[k] != '\n': out[k] = ' '
            i = e
        elif txt[i] == '"':
            e = i + 1
            while e < n and txt[e] != '"' and txt[e] != '\n':
                e += 2 if txt[e] == '\\' else 1
            for k in range(i, min(e + 1, n)): out[k] = ' '
            i = e + 1
        else:
            i += 1
    return ''.join(out)


def _lit(m):
    base = {'b': 2, 'o': 8, 'd': 10, 'h': 16}[m.group(2).lower()]
    digits = m.group(3).replace('_', '')
    if re.search(r'[xXzZ]', digits): return '0'
    return str(int(digits, base))


def _eval(expr, env):
    e = LIT.sub(_lit, expr).replace('$clog2', 'clog2')
    names = set(re.findall(r'\b[A-Za-z_]\w*\b', e)) - {'clog2'}
    if any(nm not in env for nm in names): return None
    for nm in sorted(names, key=len, reverse=True):
        e = re.sub(r'\b' + nm + r'\b', '(' + str(env[nm]) + ')', e)
    if not re.fullmatch(r'[\d\s+\-*/%()<>clog2]*', e): return None
    try:
        v = eval(e.replace('/', '//'), {'__builtins__': {}}, {'clog2': lambda x: max(0, (int(x) - 1).bit_length())})
        return int(v)
    except Exception:
        return None


def _params(code):
    raw = {}
    for m in PARAM.finditer(code):
        for part in re.split(r',(?![^()\[\]{}]*[\)\]}])', m.group(1)):
            pm = re.search(r'\b([A-Za-z_]\w*)\s*=\s*(.+)$', part.strip(), re.S)
            if pm: raw[pm.group(1)] = pm.group(2).strip()
    env = {}
    for _ in range(8):
        for k, v in raw.items():
            if k not in env:
                r = _eval(v, env)
                if r is not None: env[k] = r
    return env


def _dims(s):
    return re.findall(r'\[([^\]]+)\]', s)


def _size(dims, env):
    total = 1
    for d in dims:
        if ':' in d:
            a, b = d.split(':', 1)
            va, vb = _eval(a, env), _eval(b, env)
            if va is None or vb is None: return None
            total *= abs(va - vb) + 1
        else:
            v = _eval(d, env)
            if v is None: return None
            total *= v
    return total


def scan(path):
    txt = open(path, errors='replace').read()
    lines = txt.split('\n')
    code = _strip(txt)
    env = _params(code)
    hits = []
    for m in DECL.finditer(code):
        body, base = m.group(1), m.start(1)
        pk = re.match(r'\s*(?:(?:signed|unsigned)\s*)?((?:\[[^\]]+\]\s*)*)', body)
        width = _size(_dims(pk.group(1)), env) if pk.group(1) else 1
        rest_at = pk.end()
        depth_brk = 0
        start = rest_at
        for i in range(rest_at, len(body) + 1):
            ch = body[i] if i < len(body) else ','
            if ch in '([{': depth_brk += 1
            elif ch in ')]}': depth_brk -= 1
            elif ch == ',' and depth_brk == 0:
                decl = body[start:i]
                dm = re.match(r'\s*([A-Za-z_]\w*)\s*((?:\[[^\]]+\]\s*)+)', decl)
                if dm:
                    off = base + start + dm.start(1)
                    ln = code.count('\n', 0, off) + 1
                    depth = _size(_dims(dm.group(2)), env)
                    if depth is None or width is None:
                        reason = 'size not resolvable from the file: ' + dm.group(2).strip()
                    elif depth >= MAX_DEPTH or depth * width >= MAX_BITS:
                        reason = f'{depth} x {width} bits'
                    else:
                        reason = None
                    if reason:
                        hits.append((ln, dm.group(1), reason, TAG in lines[ln - 1]))
                start = i + 1
    return hits


def files_of(arg):
    if os.path.isfile(arg): return [arg]
    out = []
    for d, _, fs in os.walk(arg):
        for f in fs:
            if f.endswith(('.sv', '.v')) and f != 'board_template.sv': out.append(os.path.join(d, f))
    return sorted(out)


if __name__ == '__main__':
    if len(sys.argv) < 2: sys.exit('usage: pool_arrays.py <boards_dir | file>...')
    bad = []
    for a in sys.argv[1:]:
        for p in files_of(a):
            for ln, nm, why, tagged in scan(p):
                if not tagged: bad.append(f'{p}:{ln}: {nm} ({why})')
    if bad:
        print('pool_check: private RAM-sized arrays in board files (board RAM goes in the dispatcher\'s RAM pool):')
        print('\n'.join(bad))
        sys.exit(1)
