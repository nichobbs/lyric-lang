#!/usr/bin/env python3
# Usage: ast-delete.py [--apply]   (run from the repo root)
# Removes every function of llvm_codegen.l unreachable from the pub entry points once
# lowerFunction, lowerFunctionEnv and lowerModuleVal are cut (docs/70 phase 4a deletion).
import re, collections, sys
P = 'lyric-compiler/lyric/llvm_codegen.l'
CUT = {'lowerFunction', 'lowerFunctionEnv', 'lowerModuleVal'}
src = open(P).read().split('\n')
def strip(l):
    l = re.sub(r'"(\\.|[^"\\])*"', '""', l); i = l.find('//'); return l if i < 0 else l[:i]
starts = []
for i, l in enumerate(src):
    m = re.match(r'^(pub )?func ([A-Za-z0-9_]+)', l)
    if m: starts.append((i, m.group(2), bool(m.group(1))))
defs = collections.defaultdict(list)
def is_top(l):
    return bool(l) and not l[0].isspace() and not l.startswith(('}', ')', ']', '//'))
for k, (i, n, p) in enumerate(starts):
    # the function ends at the next top-level declaration of any kind; the comment lines directly above that
    # declaration belong to it, not to this function
    e = i + 1
    while e < len(src) and not is_top(src[e]): e += 1
    while e > i + 1 and (src[e - 1].lstrip().startswith('//') or not src[e - 1].strip()): e -= 1
    if e < len(src) and False: pass
    defs[n].append((i, e, p))
names = set(defs); tok = re.compile(r'[A-Za-z_][A-Za-z0-9_]*')
calls = {n: set().union(*[{x for x in tok.findall(strip(l)) if x in names and x != n} for a, b, _ in v for l in src[a:b]]) for n, v in defs.items()}
roots = [n for n, v in defs.items() if any(p for _, _, p in v)]
seen = set(); st = list(roots)
while st:
    x = st.pop()
    if x in seen or x in CUT: continue
    seen.add(x); st.extend(calls[x])
dead = sorted(n for n in names if n not in seen)
size = lambda n: sum(b - a for a, b, _ in defs[n])
print('unreachable', len(dead), 'funcs', sum(size(n) for n in dead), 'lines of', sum(size(n) for n in names))
if '--apply' in sys.argv:
    kill = [False] * len(src)
    for n in dead:
        for a, b, _ in defs[n]:
            # take the doc comment lines directly above, and the blank line below the body
            s = a
            while s > 0 and src[s - 1].lstrip().startswith('//'): s -= 1
            for j in range(s, b): kill[j] = True
    out = [l for i, l in enumerate(src) if not kill[i]]
    open(P, 'w').write('\n'.join(out))
    print('applied; wrote', P)
else:
    print('\n'.join(dead))
