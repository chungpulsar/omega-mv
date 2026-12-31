#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
"""External oracle for tools/inst: a regular expression for the grammar, checked against the native tool. No production use.
BIN defaults to build/inst/inst, CBIN (the codebook tool, for the append-only check) to build/codebook/codebook."""
import hashlib, itertools, os, random, re, shutil, subprocess, sys, tempfile
from pathlib import Path

D = Path(__file__).resolve().parent
ROOT = D.parents[1]
BIN = os.environ.get('BIN', str(ROOT / 'build/inst/inst'))
CBIN = os.environ.get('CBIN', str(ROOT / 'build/codebook/codebook'))
V1, V2 = ROOT / 'tools/codebook/codebook.tsv', ROOT / 'tools/codebook/codebook-v2.tsv'
TMP = Path(tempfile.mkdtemp(prefix='inst-test-', dir=os.environ.get('TMPDIR')))
P = F = 0

def chk(name, got, want):
    global P, F
    if got == want:
        P += 1
        return
    F += 1
    if isinstance(got, list) and isinstance(want, list) and len(got) == len(want):
        i = next(i for i in range(len(got)) if got[i] != want[i])
        got, want = (i, got[i]), (i, want[i])
    print(f'FAIL {name}: got {str(got)[:200]!r} want {str(want)[:200]!r}')

def run(*args, data='', exe=BIN):
    r = subprocess.run([exe, *map(str, args)], input=data.encode('latin-1'), capture_output=True, timeout=60)
    return r.returncode, r.stdout.decode('latin-1')

def batch(mode, lines, cb=V2):
    rc, out = run(mode, cb, data=''.join(l + '\n' for l in lines))
    return out.splitlines() if rc == 0 else [f'exit {rc}']

ID, CLS = {}, {}
for l in V2.read_text().splitlines():
    if l[0] == '#' or int(l[:3]) >= 100:
        continue
    code, typ, mean = l.split('\t')
    cls, word = mean.split(' ') if typ == 'inst' else ('r45', mean)
    ID[word] = int(code)
    CLS[word] = {'verb': 'v', 'obj': 'o', 'mod': 'o', 'kind': 'I'}.get(cls) or \
        {'end': 'E', 'ushort': 'u', 'ulong': 'l', '0x': 'x'}.get(word) or ('h' if re.fullmatch('[0-9a-f]', word) else 'z')
WORD = {v: k for k, v in ID.items()}
NINST = sum(v >= 41 for v in ID.values())
GOOD = re.compile('I(v(o|uxhhh|lxhhhh)*)+E')
# Every proper prefix of a sentence, for the position of the first word that cannot continue one.
PRE = re.compile('(I(v(o|uxhhh|lxhhhh)*)*(v(o|uxhhh|lxhhhh)*(u|ux|uxh|uxhh|l|lx|lxh|lxhh|lxhhh))?)?')

def judge(words):
    """words: known words or None. '' when legal, else the error."""
    s = ''
    for n, w in enumerate(words, 1):
        if n > 31:
            return 'ERR long'
        if w is None:
            return f'ERR unknown {n}'
        s += CLS[w]
        if not (PRE.fullmatch(s) or GOOD.fullmatch(s)):
            return f'ERR grammar {n}'
    return '' if GOOD.fullmatch(s) else f'ERR grammar {len(words) + 1}'

def want_enc(l):
    ws = l.split(' ')
    for i, w in enumerate(ws):
        if w == '':
            e = judge(ws2(ws[:i]))
            return e if e and not e.endswith(f' {i + 1}') else 'ERR syntax'
    return judge(ws2(ws)) or ''.join('%03d' % ID[w] for w in ws)

def ws2(ws):
    return [w if w in ID else None for w in ws]

def want_dec(s):
    if not s or len(s) % 3:
        return 'ERR len'
    if not re.fullmatch('[0-9]+', s):
        return 'ERR digit'
    ws = [WORD.get(int(s[i:i + 3])) for i in range(0, len(s), 3)]
    return judge(ws) or ' '.join(ws)

rnd = random.Random(99)
verbs = [w for w in CLS if CLS[w] == 'v']
objs = [w for w in CLS if CLS[w] == 'o']
hexd = [w for w in CLS if CLS[w] == 'h']
def arg():
    return ['ushort', '0x'] + rnd.choices(hexd, k=3) if rnd.random() < .5 else ['ulong', '0x'] + rnd.choices(hexd, k=4)
def sentence():
    s = ['inst']
    for _ in range(rnd.randint(1, 5)):
        s.append(rnd.choice(verbs))
        for _ in range(rnd.randint(0, 4)):
            s += arg() if rnd.random() < .25 else [rnd.choice(objs)]
    return s + ['end']

rep = ['inst', 'find', 'pr', 'now', 'end', 'ushort', 'ulong', '0x', '7', 'goal', 'nope']
lines = [' '.join(c) for n in range(1, 5) for c in itertools.product(rep, repeat=n)]
good = [sentence() for _ in range(5000)]
lines += [' '.join(s) for s in good]
for s in good:
    s = list(s)
    k = rnd.randrange(len(s))
    op = rnd.randrange(4)
    if op == 0: s[k] = rnd.choice(list(ID))
    elif op == 1: del s[k]
    elif op == 2: s.insert(k, rnd.choice(list(ID) + ['Find', 'finds', 'fin', '']))
    else: s = s[:k]
    if s: lines.append(' '.join(s))
for n in (29, 30, 31, 40):                      # 31, 32, 33 words: the limit itself is legal
    lines.append(' '.join(['inst'] + ['find'] * (n - 1) + ['end']))
lines += ['', ' ', 'inst find end ', ' inst find end', 'inst\tfind\tend', 'inst find end\r', '\xe9']
w = [want_enc(l) for l in lines]
chk(f'enc-{len(lines)}', batch('enc', lines), w)
chk('enc-has-both', (sum(x[:3] == 'ERR' for x in w) > 1000, sum(x[:3] != 'ERR' for x in w) > 5000), (True, True))
digs = sorted({x for x in w if x[:3] != 'ERR'})
chk(f'dec-round-trip-{len(digs)}', batch('enc', batch('dec', digs)), digs)
bad = []
for x in digs:
    k = rnd.randrange(len(x))
    bad += [x[:k] + rnd.choice('0123456789') + x[k + 1:], x[:k], x[:k] + rnd.choice('a. ') + x[k + 1:]]
bad += ['%03d' % i for i in range(1000)] + ['041%03d005' % i for i in range(1000)] + ['041043%03d005' % i for i in range(1000)]
chk(f'dec-{len(bad)}', batch('dec', bad), [want_dec(x) for x in bad])
ex = 'inst draft campaign tweet find engineer follow account network end'
chk('design-example', batch('enc', [ex]), ['041042070065043071044066072005'])

# Codebook v2 is v1 plus rows; v1 itself has no instruction rows, so this tool refuses it.
sha = hashlib.sha256(V2.read_bytes()).hexdigest()
chk('check', run('check', V2), (0, f'ok {NINST} {sha}\n'))
chk('v1-prefix', V2.read_bytes().startswith(V1.read_bytes()), True)
chk('v1-bytes', hashlib.sha256(V1.read_bytes()).hexdigest(), 'd2942e9f3c014781f38bc33054e117fef70c52941ad11beeb6f68c89cdac21fb')
chk('codebook-ext', run('ext', V1, V2, exe=CBIN), (0, f'ok {sha}\n'))
chk('v1-refused', run('check', V1), (4, ''))
v2 = V2.read_text()
tabs = [('class', v2 + '091\tinst\tnoun x\n'), ('no-class', v2 + '091\tinst\tx\n'), ('no-word', v2 + '091\tinst\tverb \n'), ('two-words', v2 + '091\tinst\tverb a b\n'),
        ('dup-word', v2 + '091\tinst\tobj find\n'), ('r45-word', v2 + '091\tinst\tverb goal\n'), ('r45-type', v2 + '091\tr45\tx\n'), ('inst-in-r45', v2.replace('012\tr45\tfail', '012\tinst\tverb fail')),
        ('missing-r45', v2.replace('012\tr45\tfail\n', '')), ('dup-code', v2 + '043\tinst\tverb x\n'), ('no-last-lf', v2[:-1]), ('empty', '')]
for n, b in tabs:
    chk(f'{n}-changed', b != v2, True)
    (TMP / 'cb').write_text(b)
    chk(f'codebook-{n}', run('enc', TMP / 'cb', data='inst find end\n'), (4, ''))
(TMP / 'cb').write_text(v2 + '091\tinst\tverb x\n900100\tsig\tlater layer\n')
chk('codebook-append', batch('enc', ['inst x end'], TMP / 'cb'), ['041091005'])
for a in ([], ['enc'], ['encode', V2], ['enc', V2, 'x']):
    chk(f'usage-{len(a)}', run(*a), (2, ''))
chk('unreadable', run('enc', TMP / 'none'), (4, ''))
shutil.rmtree(TMP)
print(f'TOTAL pass={P} fail={F} skip=0')
sys.exit(1 if F else 0)
