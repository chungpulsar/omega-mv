#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# tools/test_om_autosplit.sh -- End-to-end verification gate for tools/om_autosplit.om.
# Tests small-threshold split, >1 MiB rc=104 split, directory walk, join+compile
# semantic equivalence, omega-inspector --strict CLEAN, idempotency, and negative controls.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
INSP="${OMEGA_INSPECTOR:-$(command -v omega-inspector || echo "$HOME/.local/bin/omega-inspector")}"
SRC="$ROOT/tools/om_autosplit.om"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-om-autosplit.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

BIN="$TMP/om_autosplit"
timeout 120s "$OMC" < "$SRC" > "$BIN"
chmod 755 "$BIN"

# 0. Self-scan tools/om_autosplit.om with omega-inspector --strict
if [ -x "$INSP" ]; then
  timeout 120s "$INSP" scan "$SRC" --strict --json > "$TMP/self_scan.json"
  grep -q '"verdict":"CLEAN"' "$TMP/self_scan.json" || {
    echo "FAIL: omega-inspector self-scan not CLEAN" >&2
    cat "$TMP/self_scan.json" >&2
    exit 1
  }
fi

# 1. Synthetic multi-function .om program with --max-bytes 600
SYN="$TMP/syn"
mkdir -p "$SYN"
cat > "$SYN/demo.om" <<'EOF'
om2
note SPDX-License-Identifier: MIT
note Copyright (c) 2026 Drake Stapleton <drake@aienos.com>

const BASE ulong 100
text msg_ok "OK:"
text msg_nl "\n"

note helper f1
fn f1 x ulong to ulong
  y = add x BASE
  ret mul y ulong 2
end

note helper f2
fn f2 x ulong to ulong
  y = add x ulong 7
  ret add y f1 x
end

note helper f3
fn f3 x ulong to ulong
  acc = ulong 0
  for i ulong 5
    acc = add acc f2 add x i
  end
  ret acc
end

note helper f4
fn f4 x ulong to ulong
  a = f3 x
  b = f2 x
  ret add a b
end

fn main to int
  v = f4 ulong 3
  w0 = write 1 msg_ok 0 len msg_ok
  if eq v ulong 1326
    w1 = write 1 msg_nl 0 len msg_nl
    ret int 0
  end
  ret int 9
end
EOF

# Compile and run unsplit baseline
timeout 120s "$OMC" < "$SYN/demo.om" > "$TMP/demo_orig"
chmod 755 "$TMP/demo_orig"
ORIG_OUT=$("$TMP/demo_orig")

# --check must fail with rc=1 on oversized file
RC=0
"$BIN" --check --max-bytes 600 "$SYN/demo.om" > "$TMP/chk1.out" || RC=$?
[ "$RC" -eq 1 ] || { echo "FAIL: --check expected rc=1, got $RC" >&2; exit 1; }
grep -q '^OVERSIZE ' "$TMP/chk1.out" || { echo "FAIL: --check missing OVERSIZE line" >&2; exit 1; }

# --fix splits into shards < 600 B
"$BIN" --fix --max-bytes 600 "$SYN/demo.om" > "$TMP/fix1.out"
grep -q '^SPLIT ' "$TMP/fix1.out" || { echo "FAIL: --fix missing SPLIT line" >&2; exit 1; }
[ -f "$SYN/demo_part1.om" ] || { echo "FAIL: demo_part1.om not created" >&2; exit 1; }
[ -f "$SYN/demo.units" ] || { echo "FAIL: demo.units not created" >&2; exit 1; }

# Verify every shard < 600 B, has MIT SPDX header, and passes omega-inspector --strict CLEAN
for f in "$SYN"/demo*.om; do
  sz=$(wc -c < "$f")
  [ "$sz" -lt 600 ] || { echo "FAIL: $f is $sz B >= 600" >&2; exit 1; }
  grep -q 'note SPDX-License-Identifier: MIT' "$f" || { echo "FAIL: $f missing MIT SPDX header" >&2; exit 1; }
  if [ -x "$INSP" ]; then
    timeout 120s "$INSP" scan "$f" --strict --json > "$TMP/s.json" || {
      echo "FAIL: omega-inspector --strict failed on $f" >&2
      cat "$TMP/s.json" >&2
      exit 1
    }
    grep -q '"verdict":"CLEAN"' "$TMP/s.json" || { echo "FAIL: $f not CLEAN" >&2; exit 1; }
    grep -q '"decl_after_fn":0' "$TMP/s.json" || { echo "FAIL: $f decl_after_fn != 0" >&2; exit 1; }
    grep -q '"call_cycles":0' "$TMP/s.json" || { echo "FAIL: $f call_cycles != 0" >&2; exit 1; }
  fi
done

# --check must now pass with rc=0
"$BIN" --check --max-bytes 600 "$SYN"

# Idempotency: second --fix produces 0 changes
sha256sum "$SYN"/demo*.om "$SYN/demo.units" > "$TMP/before.sha"
"$BIN" --fix --max-bytes 600 "$SYN/demo.om" > "$TMP/fix2.out"
[ ! -s "$TMP/fix2.out" ] || { echo "FAIL: second --fix was not idempotent" >&2; cat "$TMP/fix2.out" >&2; exit 1; }
sha256sum -c "$TMP/before.sha" > /dev/null

# Semantic equivalence: --join demo.om and --join demo.units both compile & match baseline output
"$BIN" --join "$SYN/demo.om" | timeout 120s "$OMC" > "$TMP/demo_j1"
chmod 755 "$TMP/demo_j1"
J1_OUT=$("$TMP/demo_j1")
[ "$J1_OUT" = "$ORIG_OUT" ] || { echo "FAIL: --join demo.om output mismatch ($J1_OUT vs $ORIG_OUT)" >&2; exit 1; }

"$BIN" --join "$SYN/demo.units" | timeout 120s "$OMC" > "$TMP/demo_j2"
chmod 755 "$TMP/demo_j2"
J2_OUT=$("$TMP/demo_j2")
[ "$J2_OUT" = "$ORIG_OUT" ] || { echo "FAIL: --join demo.units output mismatch ($J2_OUT vs $ORIG_OUT)" >&2; exit 1; }

# 2. Directory walk with nested subdirectory
DIRT="$TMP/dirtest"
mkdir -p "$DIRT/sub/deep"
cp "$SYN/demo.om" "$DIRT/sub/deep/ok.om"
cat > "$DIRT/sub/deep/big.om" <<'EOF'
om2
note SPDX-License-Identifier: MIT
note Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
fn a1 x ulong to ulong
  ret add x ulong 1
end
fn a2 x ulong to ulong
  ret add x ulong 2
end
fn a3 x ulong to ulong
  ret add x ulong 3
end
fn a4 x ulong to ulong
  ret add x ulong 4
end
fn a5 x ulong to ulong
  ret add x ulong 5
end
fn a6 x ulong to ulong
  ret add x ulong 6
end
fn main to int
  if eq add a1 ulong 1 a6 ulong 1 ulong 9
    ret int 0
  end
  ret int 1
end
EOF
RC=0
"$BIN" --check --max-bytes 400 "$DIRT" > "$TMP/dchk.out" || RC=$?
[ "$RC" -eq 1 ] || { echo "FAIL: dir --check expected rc=1, got $RC" >&2; exit 1; }
"$BIN" --fix --max-bytes 400 "$DIRT" > "$TMP/dfix.out"
"$BIN" --check --max-bytes 400 "$DIRT"
"$BIN" --join "$DIRT/sub/deep/big.om" | timeout 120s "$OMC" > "$TMP/big_bin"
chmod 755 "$TMP/big_bin"
"$TMP/big_bin"

# 3. Real > 1,079,330 B (>1 MiB) synthetic .om file (reproduces omega-inspector rc=104 unsplit)
BIG="$TMP/big1m"
mkdir -p "$BIG"
{
  printf 'om2\nnote SPDX-License-Identifier: MIT\nnote Copyright (c) 2026 Drake Stapleton <drake@aienos.com>\n'
  i=1
  while [ "$i" -le 120 ]; do
    printf 'note block_%d padding line to grow past 1 MiB cleanly without violating register or edge limits\n' "$i"
    printf 'fn bf_%d x ulong to ulong\n' "$i"
    j=1
    while [ "$j" -le 140 ]; do
      printf '  note pad_%d_%d 0123456789abcdef0123456789abcdef0123456789abcdef\n' "$i" "$j"
      j=$((j + 1))
    done
    printf '  ret add x ulong %d\nend\n' "$i"
    i=$((i + 1))
  done
  printf 'fn main to int\n  v = add bf_1 ulong 10 bf_120 ulong 20\n  if eq v ulong 151\n    ret int 0\n  end\n  ret int 1\nend\n'
} > "$BIG/mega.om"

MEGA_SZ=$(wc -c < "$BIG/mega.om")
[ "$MEGA_SZ" -gt 1079330 ] || { echo "FAIL: mega.om only $MEGA_SZ B <= 1079330" >&2; exit 1; }

# Confirm --check flags >1 MiB file before split
RC=0
"$BIN" --check "$BIG/mega.om" > "$TMP/mega_chk.out" || RC=$?
[ "$RC" -eq 1 ] || { echo "FAIL: --check on >1 MiB mega.om expected rc=1, got $RC" >&2; exit 1; }

# Split with default 983,040 B (960 KiB) cap
"$BIN" --fix "$BIG/mega.om" > "$TMP/mega_fix.out"
grep -q '^SPLIT ' "$TMP/mega_fix.out"
"$BIN" --check "$BIG/mega.om"
for f in "$BIG"/mega*.om; do
  sz=$(wc -c < "$f")
  [ "$sz" -lt 983040 ] || { echo "FAIL: $f is $sz B >= 983040" >&2; exit 1; }
  if [ -x "$INSP" ]; then
    timeout 120s "$INSP" scan "$f" --strict --json > "$TMP/ms.json"
    grep -q '"verdict":"CLEAN"' "$TMP/ms.json" || { echo "FAIL: $f not CLEAN after split" >&2; exit 1; }
  fi
done
"$BIN" --join "$BIG/mega.om" | timeout 120s "$OMC" > "$TMP/mega_bin"
chmod 755 "$TMP/mega_bin"
"$TMP/mega_bin"

# 4. Negative controls (fail closed, original untouched, 0 shard files created)
NEG="$TMP/neg"
mkdir -p "$NEG"

# 4a. Indivisible giant function > max-bytes (rc=3)
{
  printf 'om2\nnote SPDX-License-Identifier: MIT\nfn giant x ulong to ulong\n'
  j=1
  while [ "$j" -le 30 ]; do
    printf '  note line_%d 0123456789abcdef0123456789abcdef\n' "$j"
    j=$((j + 1))
  done
  printf '  ret x\nend\n'
} > "$NEG/giant.om"
sha256sum "$NEG/giant.om" > "$TMP/giant.sha"
RC=0
"$BIN" --fix --max-bytes 400 "$NEG/giant.om" 2> "$TMP/giant.err" || RC=$?
[ "$RC" -eq 3 ] || { echo "FAIL: indivisible function expected rc=3, got $RC" >&2; exit 1; }
sha256sum -c "$TMP/giant.sha" > /dev/null
[ ! -e "$NEG/giant_part1.om" ] || { echo "FAIL: giant_part1.om leaked on error" >&2; exit 1; }

# 4b. Unclosed fn block (rc=4)
{
  printf 'om2\nnote SPDX-License-Identifier: MIT\nfn broken x ulong to ulong\n'
  j=1
  while [ "$j" -le 15 ]; do
    printf '  note pad_%d 0123456789abcdef0123456789abcdef\n' "$j"
    j=$((j + 1))
  done
  printf '  ret x\n'
} > "$NEG/unclosed.om"
sha256sum "$NEG/unclosed.om" > "$TMP/unclosed.sha"
RC=0
"$BIN" --fix --max-bytes 300 "$NEG/unclosed.om" 2> "$TMP/unclosed.err" || RC=$?
[ "$RC" -eq 4 ] || { echo "FAIL: unclosed fn expected rc=4, got $RC" >&2; exit 1; }
sha256sum -c "$TMP/unclosed.sha" > /dev/null
[ ! -e "$NEG/unclosed_part1.om" ] || { echo "FAIL: unclosed_part1.om leaked on error" >&2; exit 1; }

# 4c. Stray end at depth 0 (rc=4)
{
  printf 'om2\nnote SPDX-License-Identifier: MIT\n'
  j=1
  while [ "$j" -le 12 ]; do
    printf 'note pad_%d 0123456789abcdef0123456789abcdef\n' "$j"
    j=$((j + 1))
  done
  printf 'end\n'
} > "$NEG/stray_end.om"
sha256sum "$NEG/stray_end.om" > "$TMP/stray.sha"
RC=0
"$BIN" --fix --max-bytes 300 "$NEG/stray_end.om" 2> "$TMP/stray.err" || RC=$?
[ "$RC" -eq 4 ] || { echo "FAIL: stray end expected rc=4, got $RC" >&2; exit 1; }
sha256sum -c "$TMP/stray.sha" > /dev/null

# 4d. Unclosed brace in short { block (rc=4)
{
  printf 'om2\nnote SPDX-License-Identifier: MIT\nshort {\n'
  j=1
  while [ "$j" -le 20 ]; do
    printf '  x = add x ulong 1\n'
    j=$((j + 1))
  done
} > "$NEG/unclosed_brace.om"
sha256sum "$NEG/unclosed_brace.om" > "$TMP/brace.sha"
RC=0
"$BIN" --fix --max-bytes 260 "$NEG/unclosed_brace.om" 2> "$TMP/brace.err" || RC=$?
[ "$RC" -eq 4 ] || { echo "FAIL: unclosed brace expected rc=4, got $RC" >&2; exit 1; }
sha256sum -c "$TMP/brace.sha" > /dev/null

# 4e. Invalid --max-bytes (rc=2)
RC=0
"$BIN" --check --max-bytes 10 "$SYN/demo.om" 2> /dev/null || RC=$?
[ "$RC" -eq 2 ] || { echo "FAIL: invalid --max-bytes expected rc=2, got $RC" >&2; exit 1; }

echo "PASS tools/test_om_autosplit.sh (mega=${MEGA_SZ}B split+CLEAN+idempotent+neg_controls=5/5)"
