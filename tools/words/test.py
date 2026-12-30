#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
"""External oracle for tools/words: reads the tables itself and compares every short frame. No production use.
BIN and GEN5 default to build/words. The proof replay needs evidentia_kernel_v2 and evidentia_store."""
import itertools, os, random, shutil, subprocess, sys, tempfile
from pathlib import Path

D = Path(__file__).resolve().parent
ROOT = D.parents[1]
BIN = os.environ.get('BIN', str(ROOT / 'build/words/words'))
GEN5 = os.environ.get('GEN5', str(ROOT / 'build/words/gen5'))
TMP = Path(tempfile.mkdtemp(prefix='words-test-', dir=os.environ.get('TMPDIR')))
P = F = S = 0

def chk(name, got, want):
    global P, F
    if got == want:
        P += 1
    else:
        F += 1
        print(f'FAIL {name}: got {str(got)[:160]!r} want {str(want)[:160]!r}')

def run(*args, data=''):
    r = subprocess.run([BIN, *map(str, args)], input=data.encode(), capture_output=True, timeout=60)
    return r.returncode, r.stdout.decode()

def batch(gen, mode, lines, tab=None):
    rc, out = run(gen, mode, tab or D / f'gen{gen}.tsv', data=''.join(l + '\n' for l in lines))
    return out.splitlines() if rc == 0 else [f'exit {rc}']

def table(gen):
    return [l.split('\t') for l in (D / f'gen{gen}.tsv').read_text().splitlines() if l[0] != '#']

T = {g: table(g) for g in (3, 5)}
BY = {g: {c: (f, n) for c, f, n in T[g]} for g in T}
CODE = {g: {n: c for c, f, n in T[g]} for g in T}
tsum = lambda w: sum(map(int, w)) % 3
dist = lambda a, b: sum(x != y for x, y in zip(a, b))
HALT = ('stop', 'emerg')

def read3(s):
    """(words, None) or (None, error)"""
    out, i = [], 0
    while i < len(s):
        n = 3
        for k in range(3):
            w = s[i + 3 * k:i + 3 * k + 3]
            if len(w) < 3:
                return None, 'ERR len'
            if set(w) - set('012'):
                return None, 'ERR digit'
            if k == 0:
                if tsum(w):
                    return None, 'ERR word'
                if w != '012':
                    break
            elif k == 1:
                n = 6
                if tsum(w) == 0:
                    return None, 'ERR word'
                if tsum(w) == 1:
                    break
            else:
                n = 9
                if tsum(w) != 1:
                    return None, 'ERR word'
        c = s[i:i + n]
        if c not in BY[3]:
            return None, 'ERR unassigned'
        out.append((*BY[3][c], False))
        i += n
    return out, None

def read5(s):
    out = []
    for i in range(0, len(s), 5):
        w = s[i:i + 5]
        if len(w) < 5:
            return None, 'ERR len'
        if set(w) - set('012'):
            return None, 'ERR digit'
        near = [c for c in BY[5] if dist(c, w) <= 1]
        assert len(near) <= 1
        if not near:
            return None, 'ERR word'
        out.append((*BY[5][near[0]], near[0] != w))
    return out, None

def want(gen, s):
    if not s:
        return 'ERR len', '1'
    ws, e = (read3 if gen == 3 else read5)(s)
    if e:
        return e, '1'
    if len(ws) > 1 and any(f == 'call' for f, _, _ in ws):
        return 'ERR frame', '1'
    text = ' '.join(('damaged-' if d and f in HALT else '') + n for f, n, d in ws)
    if any(f in HALT and not d for f, _, d in ws):
        return text, '2'
    return text, '0' if any(f in ('help', 'call') for f, _, _ in ws) else '1'

# Every frame of up to 9 (GEN 3) or 5 (GEN 5) trits, every two-word GEN 5 frame, and random longer ones.
rnd = random.Random(504)
allw = lambda n: map(''.join, itertools.product('012', repeat=n))
frames = {3: [w for n in range(0, 10) for w in allw(n)], 5: [w for n in range(0, 6) for w in allw(n)]}
frames[5] += [a + b for a in allw(5) for b in allw(5)]
for g in (3, 5):
    codes = list(BY[g])
    for _ in range(4000):
        s = list(''.join(rnd.choice(codes) for _ in range(rnd.randint(1, 6))))
        for _ in range(rnd.randint(0, 2)):
            s[rnd.randrange(len(s))] = rnd.choice('0123a 9')
        frames[g].append(''.join(s))
    w = [want(g, s) for s in frames[g]]
    chk(f'gen{g}-dec-{len(w)}', batch(g, 'dec', frames[g]), [t for t, _ in w])
    chk(f'gen{g}-wake-{len(w)}', batch(g, 'wake', frames[g]), [t for _, t in w])
    names = list(CODE[g])
    one = names + [f'{a} {b}' for a in names for b in names]
    exp = ['ERR frame' if ' ' in l and 'hr-call' in l.split() else ''.join(CODE[g][n] for n in l.split()) for l in one]
    chk(f'gen{g}-enc-{len(one)}', batch(g, 'enc', one), exp)
    chk(f'gen{g}-enc-refusals', batch(g, 'enc', ['', ' stop', 'stop ', 'stop  task', 'Stop', 'stop\ttask', 'nope', 'damaged-stop']),
        ['ERR syntax'] * 4 + ['ERR unknown'] * 4)

# One changed trit in a GEN 3 word is never a message; in a GEN 5 word it is corrected, and never halts.
def one_off(c):
    return [c[:i] + t + c[i + 1:] for i in range(len(c)) for t in '012' if t != c[i]]
hit3 = [w for c in BY[3] for w in one_off(c)]
chk('gen3-one-trit-detected', {l[:4] for l in batch(3, 'dec', hit3)}, {'ERR '})
chk('gen3-one-trit-never-halts', set(batch(3, 'wake', hit3)), {'1'})
hit5 = [(c, w) for c in BY[5] for w in one_off(c)]
chk('gen5-one-trit-corrected', batch(5, 'dec', [w for _, w in hit5]),
    [('damaged-' if BY[5][c][0] in HALT else '') + BY[5][c][1] for c, _ in hit5])
chk('gen5-one-or-two-trits-never-halt', '2' in batch(5, 'wake', [w for w in allw(5) if w not in BY[5]]), False)
chk('gen3-sweep', run(3, 'sweep', D / 'gen3.tsv'), (0, 'one-error detected 1200 of 1200\ntwo-frame detected 174936 of 174936\nhalting from damage 0 of 176136\n'))
chk('gen5-sweep', run(5, 'sweep', D / 'gen5.tsv'), (0, 'one-error corrected 180 of 180\ntwo-error detected 180 of 720\ntwo-error misread 540 of 720\nhalting from damage 0 of 900\n'))

# The GEN 5 code: the table is gen5's output, in distance, and holds the anchors.
r = subprocess.run([GEN5], capture_output=True, timeout=60)
chk('gen5-codes', (r.returncode, sorted(r.stdout.decode().split())), (0, sorted(BY[5])))
chk('gen5-distance', min(dist(a, b) for a, b in itertools.combinations(BY[5], 2)), 3)
free = sum(all(dist(w, a * 5) >= 3 for a in '012') for w in allw(5))
r = subprocess.run([GEN5, 'count'], capture_output=True, timeout=60)
chk('gen5-count', (r.returncode, r.stdout.decode()), (0, f'candidates {free}\nbest 18\n'))

# Tables: the committed ones pass with their own hash; each broken one is refused with exit 4.
import hashlib
for g in (3, 5):
    b = (D / f'gen{g}.tsv').read_bytes()
    chk(f'gen{g}-check', run(g, 'check', D / f'gen{g}.tsv'), (0, f'ok {len(T[g])} {hashlib.sha256(b).hexdigest()}\n'))
t3, t5 = ((D / f'gen{g}.tsv').read_text() for g in (3, 5))
bad = [
    ('empty', 3, ''), ('no-last-lf', 3, t3[:-1]), ('comments-only', 3, '# x\n'), ('blank-line', 3, t3 + '\n'),
    ('no-stop', 3, t3.replace('000\tstop\tstop\n', '')), ('no-help', 5, t5.replace('22222\thelp\thelp\n', '')),
    ('no-task', 5, t5.replace('11111\ttask\ttask\n', '')),
    ('stop-moved', 5, t5.replace('00000\tstop', '00000\ttag').replace('00112\temerg', '00112\tstop')),
    ('second-help', 5, t5.replace('22001\ttag', '22001\thelp')), ('second-stop', 5, t5.replace('22001\ttag', '22001\tstop')),
    ('second-task', 5, t5.replace('22001\ttag', '22001\ttask')),
    ('task-is-tag', 3, t3.replace('111\ttask', '111\ttag')), ('help-moved', 3, t3.replace('222\thelp', '222\temerg')),
    ('emerg-below-escape', 3, t3.replace('012001\thot', '012001\temerg')), ('layer-one-not-emerg', 3, t3.replace('021\temerg', '021\ttag')),
    ('hot-in-family', 3, t3.replace('110001\toutcome', '110001\thot')), ('six-trits-not-hot', 3, t3.replace('012001\thot', '012001\ttag')),
    ('escape-assigned', 3, t3 + '012\ttag\tx\n'), ('bad-sum', 3, t3 + '001\temerg\tx\n'), ('family-bad-item', 3, t3 + '012212000\ttag\tx\n'),
    ('two-words', 3, t3 + '012212001000\ttag\tx\n'), ('dup-code', 3, t3 + '000\tstop\tx\n'), ('dup-name', 3, t3 + '012212001\ttag\tstop\n'),
    ('upper-name', 3, t3 + '012212001\ttag\tX\n'), ('space-name', 3, t3 + '012212001\ttag\ta b\n'), ('empty-name', 3, t3 + '012212001\ttag\t\n'),
    ('long-name', 3, t3 + '012212001\ttag\t' + 'a' * 33 + '\n'), ('no-family', 3, t3 + '012212001\t\tx\n'), ('two-fields', 3, t3 + '012212001\ttag\n'),
    ('four-fields', 3, t3 + '012212001\ttag\tx\ty\n'), ('not-a-trit', 5, t5 + '00003\ttag\tx\n'),
    ('close-word', 5, t5.replace('22001\ttag\thold', '22002\ttag\thold')), ('wrong-gen', 5, t3), ('wrong-gen', 3, t5)]
for name, g, body in bad:
    chk(f'{name}-changed', body in (t3, t5) and name != 'wrong-gen', False)
    (TMP / 'bad.tsv').write_text(body)
    chk(f'table-{name}', run(g, 'check', TMP / 'bad.tsv'), (4, ''))
(TMP / 'ok.tsv').write_text(t3 + '012212001\ttag\t' + 'a' * 32 + '\n')
chk('table-append', run(3, 'check', TMP / 'ok.tsv')[0], 0)
chk('table-unreadable', run(3, 'dec', TMP / 'none.tsv'), (4, ''))
for a in ([], ['3'], ['3', 'dec'], ['4', 'dec', D / 'gen3.tsv'], ['3', 'decode', D / 'gen3.tsv'], ['33', 'dec', D / 'gen3.tsv'], ['3', 'dec', D / 'gen3.tsv', 'x']):
    chk(f'usage-{len(a)}', run(*a), (2, ''))
chk('empty-input', run(3, 'dec', D / 'gen3.tsv'), (0, ''))
chk('last-line-without-lf', run(3, 'dec', D / 'gen3.tsv', data='000')[1], 'stop\n')

# Proof of the GEN 3 sum rule: the committed file is what the source encodes, it passes, and the broken one fails.
EK, ES = shutil.which('evidentia_kernel_v2'), shutil.which('evidentia_store')
if EK and ES:
    for n, rc in (('sum', 0), ('sum-broken', 76)):
        a = subprocess.run([ES, 'author', D / f'proof/{n}.evp', TMP / f'{n}.omev2'], capture_output=True, timeout=60)
        chk(f'proof-{n}-encodes', a.returncode, 0)
        chk(f'proof-{n}-kernel', subprocess.run([EK, '--verify-v2', TMP / f'{n}.omev2', '--no-axioms'], capture_output=True, timeout=60).returncode, rc)
    chk('proof-committed-bytes', (TMP / 'sum.omev2').read_bytes() == (D / 'proof/sum.omev2').read_bytes(), True)
else:
    S += 1
    print('SKIP proof: evidentia_kernel_v2 or evidentia_store is not installed')

shutil.rmtree(TMP)
print(f'TOTAL pass={P} fail={F} skip={S}')
sys.exit(1 if F else 0)
