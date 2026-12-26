#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/uncol/test_lean_semantics.sh -- Verification gate for Lean #19 (Euclidean /, %, total zero-divisor)
# and #18 (natural exponentiation ^ vs ^^^ bitwise XOR, C ^ untouched).
# Pure POSIX /bin/sh.

set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc}"
case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac
LEAN_BIN="${LEAN_BIN:-$HOME/.elan/bin/lean}"

[ -x "$OMC" ] || { echo "LEAN_SEM_GATE FAIL missing executable compiler: $OMC" >&2; exit 2; }
command -v qemu-x86_64 >/dev/null 2>&1 || { echo "LEAN_SEM_GATE FAIL missing qemu-x86_64" >&2; exit 2; }
command -v qemu-riscv64 >/dev/null 2>&1 || { echo "LEAN_SEM_GATE FAIL missing qemu-riscv64" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "LEAN_SEM_GATE FAIL missing node" >&2; exit 2; }
[ -x "$LEAN_BIN" ] || { echo "LEAN_SEM_GATE FAIL missing lean binary: $LEAN_BIN" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/lean-sem.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0
fail() {
  printf 'LEAN_SEM_GATE FAIL %s\n' "$*" >&2
  exit 1
}
pass() {
  PASS=$((PASS + 1))
  printf 'PASS [lean-sem] %s\n' "$*"
}

lean_eval() {
  expr="$1"
  out=$(printf '#eval %s\n' "$expr" | timeout 30 "$LEAN_BIN" --stdin 2>"$TMP/lean.err") \
    || fail "lean --stdin failed on [$expr]: $(cat "$TMP/lean.err")"
  printf '%s' "$out" | tail -n 1 | tr -d ' \r\n'
}

run_wasm() {
  wf="$1"
  node -e '
const fs = require("fs");
const b = fs.readFileSync(process.argv[1]);
if (!WebAssembly.validate(b)) process.exit(91);
const inst = new WebAssembly.Instance(new WebAssembly.Module(b));
const v = inst.exports.main();
console.log(v);
' "$wf"
}

check_4tgt() {
  name="$1"
  mode="$2"
  src="$3"
  exp_rc="$4"
  exp_wasm="$5"
  printf '%s\n' "$src" > "$TMP/$name.$mode"
  for tgt in a64linux x86linux rv64 wasm; do
    out="$TMP/${name}_${tgt}"
    rm -f "$out"
    if timeout 30 "$OMC" --mode "$mode" --target "$tgt" --out "$out" < "$TMP/$name.$mode" >"$TMP/so" 2>"$TMP/se"; then
      [ ! -s "$TMP/so" ] || fail "$name ($tgt): unexpected stdout"
      if [ "$tgt" = "wasm" ]; then
        wout=$(run_wasm "$out" 2>"$TMP/we") || fail "$name (wasm): runtime failed: $(cat "$TMP/we")"
        [ "$wout" = "$exp_wasm" ] || fail "$name (wasm): got=$wout expected=$exp_wasm"
      else
        chmod +x "$out"
        rc=0
        case "$tgt" in
          a64linux) timeout 15 "$out" >/dev/null 2>"$TMP/re" || rc=$? ;;
          x86linux) timeout 15 qemu-x86_64 "$out" >/dev/null 2>"$TMP/re" || rc=$? ;;
          rv64) timeout 15 qemu-riscv64 "$out" >/dev/null 2>"$TMP/re" || rc=$? ;;
        esac
        [ "$rc" -eq "$exp_rc" ] || fail "$name ($tgt): rc=$rc expected=$exp_rc"
      fi
    else
      fail "$name ($tgt): compile failed: $(cat "$TMP/se")"
    fi
  done
  pass "$name (exp=$exp_wasm across a64/x86/rv64/wasm)"
}

check_trap_4tgt() {
  name="$1"
  src="$2"
  expected_trap="${3:-101}"
  printf '%s\n' "$src" > "$TMP/$name.lean"
  for tgt in a64linux x86linux rv64 wasm; do
    out="$TMP/${name}_${tgt}"
    rm -f "$out"
    timeout 30 "$OMC" --mode lean --target "$tgt" --out "$out" < "$TMP/$name.lean" >"$TMP/so" 2>"$TMP/se" \
      || fail "$name ($tgt): compile failed: $(cat "$TMP/se")"
    if [ "$tgt" = "wasm" ]; then
      if run_wasm "$out" >"$TMP/wo" 2>"$TMP/we"; then
        fail "$name (wasm): expected trap, got $(cat "$TMP/wo")"
      fi
      grep -q 'RuntimeError: unreachable' "$TMP/we" \
        || fail "$name (wasm): expected unreachable, got $(head -c 320 "$TMP/we")"
    else
      chmod +x "$out"
      rc=0
      case "$tgt" in
        a64linux) timeout 15 "$out" >/dev/null 2>&1 || rc=$? ;;
        x86linux) timeout 15 qemu-x86_64 "$out" >/dev/null 2>&1 || rc=$? ;;
        rv64) timeout 15 qemu-riscv64 "$out" >/dev/null 2>&1 || rc=$? ;;
      esac
      [ "$rc" -eq "$expected_trap" ] || fail "$name ($tgt): rc=$rc expected=$expected_trap"
    fi
  done
  pass "$name (fail-closed trap $expected_trap on ELF, unreachable on wasm)"
}

check_reject() {
  name="$1"
  mode="$2"
  src="$3"
  shift 3
  printf '%s\n' "$src" > "$TMP/$name.src"
  sentinel="$TMP/${name}.out"
  printf 'KEEP_SENTINEL_BYTES\n' > "$sentinel"
  chmod 640 "$sentinel"
  sha_before=$(sha256sum "$sentinel" | awk '{print $1}')
  rc=0
  timeout 30 "$OMC" --mode "$mode" "$@" --out "$sentinel" < "$TMP/$name.src" >"$TMP/so" 2>"$TMP/se" || rc=$?
  [ "$rc" -eq 61 ] || fail "$name: expected frontend rejection, got rc=$rc"
  [ ! -s "$TMP/so" ] || fail "$name: expected empty stdout, got: $(cat "$TMP/so")"
  grep -Eq 'line [0-9]+:' "$TMP/se" || fail "$name: missing line N: diagnostic in stderr: $(cat "$TMP/se")"
  sha_after=$(sha256sum "$sentinel" | awk '{print $1}')
  [ "$sha_before" = "$sha_after" ] || fail "$name: --out sentinel was modified on reject"
  pass "$name (rejected rc=$rc, line-located, empty stdout, untouched --out)"
}

# 1. Verify Lean reference oracle parity for #19 literals across 4 quadrants, exact multiples, zero divisors
for pair in \
  "q1_div|((-7 : Int) / 2) + 10|6" \
  "q1_mod|((-7 : Int) % 3) + 10|12" \
  "q2_div|((7 : Int) / -2) + 10|7" \
  "q2_mod|((7 : Int) % -3) + 10|11" \
  "q3_div|((-7 : Int) / -2) + 10|14" \
  "q3_mod|((-7 : Int) % -3) + 10|12" \
  "ex_m1|((-6 : Int) / 3) + 10|8" \
  "ex_m2|((-6 : Int) / -3) + 10|12" \
  "ex_m3|((-6 : Int) % 3) + 10|10" \
  "ex_m4|((-6 : Int) % -3) + 10|10" \
  "z_pd|(7 : Int) / 0|0" \
  "z_pm|(7 : Int) % 0|7" \
  "z_nd|((-7 : Int) / 0) + 10|10" \
  "z_nm|((-7 : Int) % 0) + 10|3" \
  "z_ud|(7 : Nat) / 0|0" \
  "z_um|(7 : Nat) % 0|7"; do
  oldIFS="$IFS"; IFS='|'; set -- $pair; IFS="$oldIFS"
  nm="$1"; expr="$2"; want="$3"
  got=$(lean_eval "$expr")
  [ "$got" = "$want" ] || fail "lean oracle mismatch for $nm: got=$got want=$want"
done
pass "lean_oracle_19 (16/16 reference evaluations match ~/.elan/bin/lean)"

check_4tgt "l19_q1_div" lean 'def main : Int := (-7 / 2) + 10' 6 6
check_4tgt "l19_q1_mod" lean 'def main : Int := (-7 % 3) + 10' 12 12
check_4tgt "l19_q2_div" lean 'def main : Int := (7 / -2) + 10' 7 7
check_4tgt "l19_q2_mod" lean 'def main : Int := (7 % -3) + 10' 11 11
check_4tgt "l19_q3_div" lean 'def main : Int := (-7 / -2) + 10' 14 14
check_4tgt "l19_q3_mod" lean 'def main : Int := (-7 % -3) + 10' 12 12
check_4tgt "l19_ex_m1" lean 'def main : Int := (-6 / 3) + 10' 8 8
check_4tgt "l19_ex_m2" lean 'def main : Int := (-6 / -3) + 10' 12 12
check_4tgt "l19_ex_m3" lean 'def main : Int := (-6 % 3) + 10' 10 10
check_4tgt "l19_ex_m4" lean 'def main : Int := (-6 % -3) + 10' 10 10
check_4tgt "l19_z_pd" lean 'def main : Int := 7 / 0' 0 0
check_4tgt "l19_z_pm" lean 'def main : Int := 7 % 0' 7 7
check_4tgt "l19_z_nd" lean 'def main : Int := (-7 / 0) + 10' 10 10
check_4tgt "l19_z_nm" lean 'def main : Int := (-7 % 0) + 10' 3 3

# 2. Runtime params, locals, helper return type propagation, UInt64/UInt32/Int32, if/while conditions
check_4tgt "l19_rt_int_quads" lean '
def ed (a b : Int) : Int := a / b
def em (a b : Int) : Int := a % b
def main : Int := Id.run do
  let a : Int := -7
  let b : Int := 2
  let c : Int := 3
  if (ed a b) != -4 then return 1
  if (em a c) != 2 then return 2
  if (ed 7 (-b)) != -3 then return 3
  if (em 7 (-c)) != 1 then return 4
  if (ed a (-b)) != 4 then return 5
  if (em a (-c)) != 2 then return 6
  return 42
' 42 42

check_4tgt "l19_rt_int_exact_zero" lean '
def ed (a b : Int) : Int := a / b
def em (a b : Int) : Int := a % b
def main : Int := Id.run do
  let a : Int := -7
  let c : Int := 3
  let d : Int := 0
  if (ed (-6) c) != -2 then return 7
  if (ed (-6) (-c)) != 2 then return 8
  if (ed 7 d) != 0 then return 9
  if (em 7 d) != 7 then return 10
  if (ed a d) != 0 then return 11
  if (em a d) != -7 then return 12
  return 42
' 42 42

check_4tgt "l19_rt_int_nested" lean '
def ed (a b : Int) : Int := a / b
def main : Int := Id.run do
  let a : Int := -7
  let b : Int := 2
  let c : Int := 3
  if ((ed a b) / c) != -2 then return 13
  return 42
' 42 42

check_4tgt "l19_rt_nat_u64_u32" lean '
def nd (a b : Nat) : Nat := a / b
def nm (a b : Nat) : Nat := a % b
def ud (a b : UInt64) : UInt64 := a / b
def um (a b : UInt64) : UInt64 := a % b
def u32d (a b : UInt32) : UInt32 := a / b
def u32m (a b : UInt32) : UInt32 := a % b
def main : Int := Id.run do
  let z : Nat := 0
  let zu : UInt64 := 0
  let z3 : UInt32 := 0
  if (nd 7 z) != 0 then return 1
  if (nm 7 z) != 7 then return 2
  if (ud 42 zu) != 0 then return 3
  if (um 42 zu) != 42 then return 4
  if (u32d 19 z3) != 0 then return 5
  if (u32m 19 z3) != 19 then return 6
  if (ud 42 5) != 8 then return 7
  if (um 42 5) != 2 then return 8
  return 42
' 42 42

# Int32 matches real Lean 4.37.1 fixed-width 2's-complement wrapping + truncated tdiv/tmod
check_4tgt "l19_rt_int32" lean '
def i32d (a b : Int32) : Int32 := a / b
def i32m (a b : Int32) : Int32 := a % b
def main : Int := Id.run do
  let a : Int32 := -7
  let b : Int32 := 2
  let c : Int32 := 3
  let z : Int32 := 0
  if (i32d a b) != -3 then return 1
  if (i32m a c) != -1 then return 2
  if (i32d 7 (-2)) != -3 then return 3
  if (i32m 7 (-3)) != 1 then return 4
  if (i32d a z) != 0 then return 5
  if (i32m a z) != -7 then return 6
  if (i32m (-2147483648) (-1)) != 0 then return 7
  return 42
' 42 42

check_4tgt "l19_min_mod" lean '
def em (a b : Int) : Int := a % b
def main : Int := em (-9223372036854775808) (-1)
' 0 0

check_trap_4tgt "l19_i64min_div_m1" '
def ed (a b : Int) : Int := a / b
def main : Int := ed (-9223372036854775808) (-1)
'

check_4tgt "l19_i32min_div_m1_wrap" lean '
def ed (a b : Int32) : Int32 := a / b
def main : Int := if (ed (-2147483648) (-1)) == -2147483648 then 42 else 1
' 42 42

# Nonzero-guard invalidation: mutating b to 0 inside while b != 0 must NOT trap
check_4tgt "l19_nz_mutated" lean '
def f (a b : UInt64) : UInt64 := Id.run do
  let mut x : UInt64 := b
  let mut r : UInt64 := 0
  while x != 0 do
    x := 0
    r := a % x
  return r
def main : Int := f 17 5
' 17 17

check_4tgt "l19_nz_if_else" lean '
def f (a b : UInt64) : UInt64 :=
  if b != 0 then a / b else a % b
def main : Int := Id.run do
  if (f 20 4) != 5 then return 1
  if (f 20 0) != 20 then return 2
  return 42
' 42 42

# Single evaluation of div/mod operands (call count in emitted OM-2)
cat <<'EOF' > "$TMP/single_eval.lean"
def idv (x : Int) : Int := x
def main : Int := ((idv (-7)) / (idv 2)) + ((idv 9) % (idv 4))
EOF
timeout 30 "$OMC" --mode lean --emit-om2 < "$TMP/single_eval.lean" > "$TMP/single_eval.om" 2>"$TMP/se" \
  || fail "single_eval --emit-om2 failed: $(cat "$TMP/se")"
CALL_CNT=$(grep -c 'idv ' "$TMP/single_eval.om" || true)
[ "$CALL_CNT" -eq 5 ] || fail "single_eval expected 5 idv lines (1 def + 4 calls), got $CALL_CNT"
pass "l19_single_eval (each operand call emitted once in OM-2)"

# while condition hoisting
check_4tgt "l19_while_cond" lean '
def main : Int := Id.run do
  let mut x : Int := -7
  let mut n : Int := 0
  while (x / 2) < 0 do
    x := x + 2
    n := n + 1
  return n
' 4 4

# 3. #18 Lean exponentiation ^ vs ^^^ bitwise XOR & oracle parity
for pair in \
  "pow_2_3|(2 : Nat) ^ 3|8" \
  "pow_2_3_int|(2 ^ 3 : Int)|8" \
  "pow_2_0|2 ^ 0|1" \
  "pow_0_0|(0 : Nat) ^ 0|1" \
  "pow_0_3|(0 : Nat) ^ 3|0" \
  "pow_m3_3|(-3 : Int) ^ 3|-27" \
  "pow_m3_2|(-3 : Int) ^ 2|9" \
  "pow_neg_prec|-3 ^ 2|-9" \
  "pow_rassoc|2 ^ 3 ^ 2|512" \
  "pow_mul_prec|2 * 3 ^ 2|18" \
  "pow_div_prec|6 / 2 ^ 2|1" \
  "pow_add_prec|1 + 2 ^ 3|9" \
  "xor_nat|(7 : Nat) ^^^ 3|4"; do
  oldIFS="$IFS"; IFS='|'; set -- $pair; IFS="$oldIFS"
  nm="$1"; expr="$2"; want="$3"
  got=$(lean_eval "$expr")
  [ "$got" = "$want" ] || fail "lean oracle mismatch for $nm: got=$got want=$want"
done
pass "lean_oracle_18 (13/13 reference evaluations match ~/.elan/bin/lean)"

check_4tgt "l18_pow_2_3" lean 'def main : Int := 2 ^ 3' 8 8
check_4tgt "l18_pow_2_0" lean 'def main : Int := 2 ^ 0' 1 1
check_4tgt "l18_pow_0_0" lean 'def main : Int := 0 ^ 0' 1 1
check_4tgt "l18_pow_0_3" lean 'def main : Int := 0 ^ 3' 0 0
check_4tgt "l18_pow_m3_3" lean 'def main : Int := (-3) ^ 3 + 50' 23 23
check_4tgt "l18_pow_m3_2" lean 'def main : Int := (-3) ^ 2' 9 9
check_4tgt "l18_pow_neg_prec" lean 'def main : Int := -3 ^ 2 + 20' 11 11
check_4tgt "l18_pow_neg_div" lean 'def main : Int := (-3 ^ 2) / 2 + 10' 5 5
check_4tgt "l18_pow_rassoc" lean 'def main : Int := if (2 ^ 3 ^ 2) == 512 then 42 else 1' 42 42
check_4tgt "l18_pow_mul_prec" lean 'def main : Int := 2 * 3 ^ 2' 18 18
check_4tgt "l18_pow_div_prec" lean 'def main : Int := 6 / 2 ^ 2' 1 1
check_4tgt "l18_pow_add_prec" lean 'def main : Int := 1 + 2 ^ 3' 9 9
check_4tgt "l18_pow_nat_rt" lean '
def p (a b : Nat) : Nat := (a + 1) ^ (b + 1)
def main : Int := Id.run do
  let two : Nat := 2
  if (p 1 2) != 8 then return 1
  if (p 2 0) != 3 then return 2
  if (two ^ 10) != 1024 then return 3
  return 42
' 42 42
check_4tgt "l18_pow_int_nat" lean '
def ip (b : Int) (e : Nat) : Int := b ^ e
def main : Int := (ip (-3) 3) + 50
' 23 23
check_4tgt "l18_pow_u64_hi" lean '
def p2 (b e : UInt64) : UInt64 := b ^ e
def main : Int := Id.run do
  let v : UInt64 := p2 2 63
  if v == 9223372036854775808 then return 42
  return 1
' 42 42
check_4tgt "l18_xor_nat" lean '
def xr (a b : UInt64) : UInt64 := a ^^^ b
def main : Int := Id.run do
  if (7 ^^^ 3) != 4 then return 1
  if (xr 7 3) != 4 then return 2
  return 42
' 42 42

# 4. C and Python semantics untouched
check_4tgt "ctl_c_xor_div" c '
int main(void) {
  int a = -7;
  int b = 2;
  int q = (a / b) + 10;
  int x = 7 ^ 3;
  return q * 10 + x;
}
' 74 74
# Python #3 floor division and modulo semantics verified against live python3
cat <<'EOF' > "$TMP/ctl_py_divmod.py"
def main() -> int:
    a = -7
    b = 2
    c = 3
    q = (a // b) + 10
    r = (a % c) + 10
    return (q * 100 + r) & 255
EOF
PY_EXP=$(python3 -c 'a=-7; b=2; c=3; print((((a//b)+10)*100+((a%c)+10))&255)')
check_4tgt "ctl_py_divmod" python "$(cat "$TMP/ctl_py_divmod.py")" "$PY_EXP" "$PY_EXP"

# 5. Deterministic compile-time rejections (#19 mixed/untracked, #18 negative/signed/^ in evp/^=)
check_reject "rej19_int_nat_div" lean 'def f (a : Int) (b : Nat) : Int := a / b' --emit-om2
check_reject "rej19_nat_int_mod" lean 'def f (a : Nat) (b : Int) : Int := a % b' --emit-om2
check_reject "rej19_i64_i32_div" lean 'def f (a : Int64) (b : Int32) : Int64 := a / b' --emit-om2
check_reject "rej19_u64_u32_mod" lean 'def f (a : UInt64) (b : UInt32) : UInt64 := a % b' --emit-om2
check_reject "rej19_bool_div" lean 'def f (a : Bool) (b : Int) : Int := a / b' --emit-om2
check_reject "rej18_pow_neg_lit" lean 'def main : Int := 2 ^ (-1)' --emit-om2
check_reject "rej18_pow_signed_rt" lean 'def f (e : Int) : Int := 2 ^ e' --emit-om2
check_reject "rej18_pow_int_int" lean 'def f (a e : Int) : Int := a ^ e' --emit-om2
check_reject "rej18_pow_evp" lean 'theorem p : 2 ^ 3 = 8 := by rfl' --emit-evp
check_reject "rej18_pow_assign" lean '
def main : Int := Id.run do
  let mut x : Nat := 2
  x ^= 3
  return x
' --emit-om2
check_reject "rej18_c_caret3" c 'int main(void) { return 7 ^^^ 3; }' --emit-om2

# 6. #24 Lean --emit-evp bounded sound by rfl precheck + independent Evidentia OMEV02 replay
EV_STORE="${EVIDENTIA_STORE:-$HOME/.local/bin/evidentia_store}"
EV_KERN="${EVIDENTIA_KERNEL:-$HOME/.local/bin/evidentia_kernel_v2}"
[ -x "$EV_STORE" ] || fail "missing evidentia_store: $EV_STORE"
[ -x "$EV_KERN" ] || fail "missing evidentia_kernel_v2: $EV_KERN"

# Replay the mathematical sign rule independently of source recognition.
# A bad magnitude claim must encode successfully and fail kernel checking.
proof="$ROOT/seed/uncol/proofs/int_power_sign"
timeout 30 "$EV_STORE" author "$proof.evp" "$TMP/sign.omev2" >"$TMP/sign.out" 2>&1 \
  || fail "power sign encoding failed: $(cat "$TMP/sign.out")"
grep -qw 'goals=0' "$TMP/sign.out" || fail "open power sign goals"
timeout 30 "$EV_KERN" --verify-v2 "$TMP/sign.omev2" --no-axioms >"$TMP/sign.verify" 2>&1 \
  || fail "power sign verification failed: $(cat "$TMP/sign.verify")"
grep -q 'OMEV02_KERNEL_V2_PASS' "$TMP/sign.verify" || fail "missing power sign verdict"
grep -qw 'axiom_mask=0' "$TMP/sign.verify" || fail "nonzero power sign axiom mask"
timeout 30 "$EV_STORE" author "$proof-broken.evp" "$TMP/magnitude.omev2" "$TMP/sign.omev2" >"$TMP/mag.out" 2>&1 \
  || fail "power magnitude negative control did not encode"
grep -qw 'goals=0' "$TMP/mag.out" || fail "open power magnitude goals"
mag_rc=0
timeout 30 "$EV_KERN" --verify-v2 "$TMP/magnitude.omev2" --no-axioms >"$TMP/mag.verify" 2>&1 || mag_rc=$?
[ "$mag_rc" -eq 76 ] || fail "power magnitude kernel rc=$mag_rc, expected 76"
pass "power sign law (OMEV02, no axioms, false magnitude rejected)"

# The Nat proof imports the verified Int proof and includes a separate 0^0 control.
nat_proof="$ROOT/seed/uncol/proofs/nat_power_sign"
timeout 30 "$EV_STORE" author "$nat_proof.evp" "$TMP/nat.omev2" "$TMP/sign.omev2" >"$TMP/nat.out" 2>&1 \
  || fail "natural power encoding failed"
grep -qw 'goals=0' "$TMP/nat.out" || fail "open natural power goals"
timeout 30 "$EV_KERN" --verify-v2 "$TMP/nat.omev2" --no-axioms >"$TMP/nat.verify" 2>&1 \
  || fail "natural power verification failed"
grep -q 'OMEV02_KERNEL_V2_PASS' "$TMP/nat.verify" || fail "missing natural power verdict"
grep -qw 'axiom_mask=0' "$TMP/nat.verify" || fail "nonzero natural power axiom mask"
timeout 30 "$EV_STORE" author "$nat_proof-broken.evp" "$TMP/badzero.omev2" "$TMP/nat.omev2" >"$TMP/badzero.out" 2>&1 \
  || fail "zero exponent control did not encode"
grep -qw 'goals=0' "$TMP/badzero.out" || fail "open zero exponent goals"
zero_rc=0
timeout 30 "$EV_KERN" --verify-v2 "$TMP/badzero.omev2" --no-axioms >"$TMP/badzero.verify" 2>&1 || zero_rc=$?
[ "$zero_rc" -eq 76 ] || fail "zero exponent control kernel rc=$zero_rc, expected 76"
pass "natural power sign law (OMEV02, no axioms, false 0^0 rejected)"

# Compare the natural and signed domains without narrowing the larger one.
mixed_proof="$ROOT/seed/uncol/proofs/nat_int_compare"
timeout 30 "$EV_STORE" author "$mixed_proof.evp" "$TMP/mixed.omev2" "$TMP/nat.omev2" >"$TMP/mixed.out" 2>&1 \
  || fail "mixed comparison encoding failed"
grep -qw 'goals=0' "$TMP/mixed.out" || fail "open mixed comparison goals"
timeout 30 "$EV_KERN" --verify-v2 "$TMP/mixed.omev2" --no-axioms >"$TMP/mixed.verify" 2>&1 \
  || fail "mixed comparison verification failed"
grep -q 'OMEV02_KERNEL_V2_PASS' "$TMP/mixed.verify" || fail "missing comparison verdict"
grep -qw 'axiom_mask=0' "$TMP/mixed.verify" || fail "nonzero mixed comparison axiom mask"
timeout 30 "$EV_STORE" author "$mixed_proof-broken.evp" "$TMP/badcmp.omev2" "$TMP/mixed.omev2" >"$TMP/badcmp.out" 2>&1 \
  || fail "unsigned comparison control did not encode"
grep -qw 'goals=0' "$TMP/badcmp.out" || fail "open unsigned comparison control goals"
cmp_rc=0
timeout 30 "$EV_KERN" --verify-v2 "$TMP/badcmp.omev2" --no-axioms >"$TMP/badcmp.verify" 2>&1 || cmp_rc=$?
[ "$cmp_rc" -eq 76 ] || fail "unsigned comparison kernel rc=$cmp_rc, expected 76"
pass "mixed comparison in both orders (OMEV02, no axioms, false ordering rejected)"

check_reject "rej24_false_num" lean 'theorem demo : 2 + 3 = 6 := by rfl' --emit-evp
check_reject "rej24_false_num_default" lean 'theorem demo : 2 + 3 = 6 := by rfl'
check_reject "rej24_zero_one" lean 'theorem bad : 0 = 1 := by rfl' --emit-evp
check_reject "rej24_overflow_256" lean 'theorem bad : 255 + 1 = 0 := by rfl' --emit-evp
check_reject "rej24_open_inc" lean 'theorem bad (x : Nat) : x = x + 1 := by rfl' --emit-evp
check_reject "rej24_open_diff" lean 'theorem bad (x y : Nat) : x = y := by rfl' --emit-evp
check_reject "rej24_open_shift" lean 'theorem bad (x : Nat) : x + 1 = x + 2 := by rfl' --emit-evp
check_reject "rej24_var_eq_256" lean 'theorem bad (x : Nat) : x = 256 := by rfl' --emit-evp
check_reject "rej24_var_add0_eq_256" lean 'theorem bad (x : Nat) : x + 0 = 256 := by rfl' --emit-evp
check_reject "rej24_left_zero_add" lean 'theorem bad (x : Nat) : 0 + x = x := by rfl' --emit-evp
check_reject "rej24_left_zero_mul" lean 'theorem bad (x : Nat) : 0 * x = 0 := by rfl' --emit-evp
check_reject "rej24_binder_int" lean 'theorem bad (x : Int) : x = x := by rfl' --emit-evp
check_reject "rej24_binder_bool" lean 'theorem bad (x : Bool) : x = x := by rfl' --emit-evp
check_reject "rej24_unsup_sub" lean 'theorem bad : 2 - 1 = 1 := by rfl' --emit-evp
check_reject "rej24_unsup_missing" lean 'theorem bad : missing = missing := by rfl' --emit-evp
check_reject "rej24_lit_256_eq" lean 'theorem bad : 256 = 256 := by rfl' --emit-evp

# Batch whose last theorem is invalid MUST report line 2, empty stdout, untouched --out
cat <<'EOF' > "$TMP/r24_batch.lean"
theorem good : 2 + 3 = 5 := by rfl
theorem bad : 2 + 3 = 6 := by rfl
EOF
printf 'KEEP_BATCH_SENTINEL\n' > "$TMP/r24_batch.out"
sha_b0=$(sha256sum "$TMP/r24_batch.out" | awk '{print $1}')
rc_b=0
timeout 30 "$OMC" --mode lean --emit-evp --out "$TMP/r24_batch.out" < "$TMP/r24_batch.lean" >"$TMP/so" 2>"$TMP/se" || rc_b=$?
[ "$rc_b" -ne 0 ] || fail "rej24_batch_last: expected nonzero exit, got 0"
[ ! -s "$TMP/so" ] || fail "rej24_batch_last: expected empty stdout"
grep -q 'line 2:' "$TMP/se" || fail "rej24_batch_last: expected line 2:, got: $(cat "$TMP/se")"
sha_b1=$(sha256sum "$TMP/r24_batch.out" | awk '{print $1}')
[ "$sha_b0" = "$sha_b1" ] || fail "rej24_batch_last: --out sentinel modified"
pass "rej24_batch_last (rejected rc=$rc_b, line 2:, empty stdout, untouched --out)"

# Positive #24 cases replayed unconditionally via evidentia_store + evidentia_kernel_v2 --verify-v2 --no-axioms
check_evp_pass() {
  name="$1"
  src_file="$2"
  timeout 30 "$OMC" --mode lean --emit-evp < "$src_file" > "$TMP/$name.evp" 2>"$TMP/se" \
    || fail "$name: --emit-evp failed: $(cat "$TMP/se")"
  timeout 30 "$EV_STORE" author "$TMP/$name.evp" "$TMP/$name.omev2" >"$TMP/es.out" 2>&1 \
    || fail "$name: evidentia_store failed: $(cat "$TMP/es.out")"
  ev_out=$(timeout 30 "$EV_KERN" --verify-v2 "$TMP/$name.omev2" --no-axioms 2>&1) \
    || fail "$name: evidentia_kernel_v2 failed: $ev_out"
  echo "$ev_out" | grep -q 'OMEV02_KERNEL_V2_PASS' || fail "$name: missing OMEV02_KERNEL_V2_PASS: $ev_out"
  echo "$ev_out" | grep -q 'axiom_mask=0' || fail "$name: non-zero axiom_mask: $ev_out"
  pass "$name (OMEV02_KERNEL_V2_PASS axiom_mask=0)"
}

check_evp_pass "evp24_ident_fixture" "$ROOT/examples/uncol/ident.lean"
cat <<'EOF' > "$TMP/r24_valid.lean"
theorem good : 2 + 3 = 5 := by rfl
theorem mixed : (2 + 3) * 4 + 1 = 21 := by rfl
theorem identity (x : Nat) : x = x := by rfl
theorem right_zero_add (x : Nat) : x + 0 = x := by rfl
theorem right_zero_mul (x : Nat) : x * 0 = 0 := by rfl
theorem nested_zero (x : Nat) : (x + 0) * 0 = 0 := by rfl
EOF
check_evp_pass "evp24_valid_mixed_open" "$TMP/r24_valid.lean"

# 7. Lean Nat saturating subtraction vs UInt64/UInt32 wrapping & Int signed & -2 ^ 2 precedence
for pair in \
  "nsub_3_5|(3 : Nat) - 5|0" \
  "nsub_5_3|(5 : Nat) - 3|2" \
  "nsub_3_3|(3 : Nat) - 3|0" \
  "nsub_0_1|(0 : Nat) - 1|0" \
  "u64sub_3_5|(3 : UInt64) - 5|18446744073709551614" \
  "u32sub_3_5|(3 : UInt32) - 5|4294967294" \
  "intsub_3_5|(3 : Int) - 5|-2" \
  "neg_pow_2_2|-2 ^ 2|-4" \
  "paren_pow_m2_2|(-2) ^ 2|4"; do
  oldIFS="$IFS"; IFS='|'; set -- $pair; IFS="$oldIFS"
  nm="$1"; expr="$2"; want="$3"
  got=$(lean_eval "$expr")
  [ "$got" = "$want" ] || fail "lean oracle mismatch for $nm: got=$got want=$want"
done
pass "lean_oracle_nsub_pow (9/9 reference evaluations match ~/.elan/bin/lean)"

check_4tgt "l_nsub_lit" lean '
def f : Nat := 3 - 5
def main : Int := f
' 0 0
check_4tgt "l_nsub_pos" lean '
def f : Nat := 5 - 3
def main : Int := f
' 2 2
check_4tgt "l_nsub_eq" lean '
def f : Nat := 3 - 3
def main : Int := f
' 0 0
check_4tgt "l_nsub_zero" lean '
def f : Nat := 0 - 1
def main : Int := f
' 0 0
check_4tgt "l_nsub_rt" lean '
def f (a b : Nat) : Nat := a - b
def main : Int := Id.run do
  if (f 3 5) != 0 then return 1
  if (f 5 3) != 2 then return 2
  if (f 0 1) != 0 then return 3
  return 42
' 42 42
check_4tgt "l_nsub_local_chain" lean '
def main : Int := Id.run do
  let a : Nat := 3
  let b : Nat := 5
  let c := a - b
  if c != 0 then return 1
  if (c - 1) != 0 then return 2
  if ((a - b) + 10) != 10 then return 3
  return 42
' 42 42
check_4tgt "l_nsub_expr_ret" lean '
def f : Nat := (3 + 1) - 5
def g : Nat := (3 - 5) + 10
def main : Int := f + g
' 10 10
check_4tgt "l_u64_sub_wrap" lean '
def f (a b : UInt64) : UInt64 := a - b
def g : UInt64 := 3 - 5
def main : Int := Id.run do
  if (f 3 5) != 18446744073709551614 then return 1
  if g != 18446744073709551614 then return 2
  return 42
' 42 42
check_4tgt "l_u32_sub_wrap" lean '
def f (a b : UInt32) : UInt32 := a - b
def main : Int := if (f 3 5) == 4294967294 then 42 else 1
' 42 42
check_4tgt "l_int_sub_signed" lean '
def f (a b : Int) : Int := a - b
def main : Int := (f 3 5) + 10
' 8 8
check_4tgt "l_neg_pow_m2_2" lean 'def main : Int := -2 ^ 2 + 10' 6 6
check_4tgt "l_paren_pow_m2_2" lean 'def main : Int := ((-2) ^ 2) + 10' 14 14
check_4tgt "l_u64_in_nat_ret_wrap" lean '
def f (a : UInt64) : Nat := a - 5
def main : Int := if (f 3) == 18446744073709551614 then 42 else 1
' 42 42
check_4tgt "l_nsub_main_nat_multi" lean 'def main : Nat := (0 - 5) + (3 - 10) + 10' 10 10
check_4tgt "l_nsub_main_nat_simple" lean 'def main : Nat := 3 - 5' 0 0
check_4tgt "l_nsub_main_nat_pair" lean 'def main : Nat := (0 - 5) + 10' 10 10
check_4tgt "l_nsub_main_nat_u64_wrap" lean '
def main : Nat := Id.run do
  let u : UInt64 := 3
  let v : UInt64 := 5
  if (u - v) == 18446744073709551614 then return 42
  return 1
' 42 42
check_reject "rej_nsub_mix_nat_u64" lean '
def main : Int := Id.run do
  let a : Nat := 3
  let b : UInt64 := 5
  return a - b
' --emit-om2

# 8. Red-team zero-days: ZD-08 (Int32/Int64 wrapping + IR budget), ZD-09 (UInt64/UInt32 mod shifts + Int pow64), ZD-12 (let mut shadow)
check_4tgt "zd08_i32a" lean '
def checkI (a : Int32) : Int :=
  if a - 1 <= 0 then 1 else
  if a + a != 0 then 2 else
  if a * 2 != 0 then 3 else
  if a / (-1) != a then 4 else
  if a % (-1) != 0 then 5 else
  if a / 0 != 0 then 6 else
  if a % 0 != a then 8 else 7
def main : Int := checkI (-2147483648)
' 7 7

check_4tgt "zd08_i64a" lean '
def checkI (a : Int64) : Int :=
  if a - 1 <= 0 then 1 else
  if a + a != 0 then 2 else
  if a * 2 != 0 then 3 else
  if a / (-1) != a then 4 else
  if a % (-1) != 0 then 5 else
  if a / 0 != 0 then 6 else
  if a % 0 != a then 8 else 7
def main : Int := checkI (-9223372036854775808)
' 7 7

check_4tgt "zd08_neg_min" lean '
def n32 (a : Int32) : Int32 := -a
def n64 (a : Int64) : Int64 := -a
def main : Int := Id.run do
  if (n32 (-2147483648)) != -2147483648 then return 1
  if (n64 (-9223372036854775808)) != -9223372036854775808 then return 2
  return 42
' 42 42

check_4tgt "zd09_u64_u32_mod_shifts" lean '
def sl64 (a b : UInt64) : UInt64 := a <<< b
def sr64 (a b : UInt64) : UInt64 := a >>> b
def sl32 (a b : UInt32) : UInt32 := a <<< b
def sr32 (a b : UInt32) : UInt32 := a >>> b
def main : Int := Id.run do
  if (sl64 1 64) != 1 then return 1
  if (sl64 1 65) != 2 then return 2
  if (sr64 1 64) != 1 then return 3
  if (sr64 8 65) != 4 then return 4
  if (sl32 1 32) != 1 then return 5
  if (sr32 1 32) != 1 then return 6
  return 42
' 42 42

check_reject "zd09_int_pow64_const_rej" lean 'def main : Int := (-2) ^ 64' --emit-om2
check_trap_4tgt "zd09_int_pow64_rt_trap" '
def f (a : Int) (b : Nat) : Int := a ^ b
def main : Int := f 2 64
'

# A comparison with zero needs only the sign. Returning or using the
# magnitude still requires a representable scalar, as checked above.
check_4tgt "zd09_int_pow_sign" lean '
def power (a : Int) (b : Nat) : Int := a ^ b
def direct (a : Int) (b : Nat) : Int := if a ^ b < 0 then 1 else 0
def main : Int := Id.run do
  if power 2 64 <= 0 then return 1
  if 0 >= power (-3) 100 then return 2
  if power (-2) 65 >= 0 then return 3
  if power 0 0 != 1 then return 4
  if power 0 0 == 0 then return 5
  if power 0 64 != 0 then return 6
  if direct (-3) 99 != 1 then return 7
  if direct (-3) 100 != 0 then return 8
  if power 3 3 != 27 then return 9
  if 0 < power (-2) 65 then return 10
  if 0 > power 3 63 then return 11
  return 42
' 42 42
check_trap_4tgt "zd09_int_pow_magnitude" '
def power (a : Int) (b : Nat) : Int := a ^ b
def main : Int := if power 2 64 > 1 then 11 else 22
'
check_4tgt "zd09_int_pow_zero_forms" lean '
def power (a : Int) (b : Nat) : Int := a ^ b
def main : Int := Id.run do
  if power 2 64 <= (0 : Int) then return 1
  if (-0) <= power (-3) 99 then return 2
  if power (-3) 100 <= (-(0 : Int)) then return 3
  if (0 : Int) != power 0 64 then return 4
  if power 2 64 <= (0 : Nat) then return 5
  if (0 : Int) <= (1 - 3) ^ (65 : Nat) then return 6
  if 2 ^ 64 <= (-0) then return 7
  if power (1 - 3) 65 >= 0 then return 8
  if power (18446744073709551615 : Nat) 3 <= 0 then return 9
  if power 0 (63 - 64) == 0 then return 10
  return 42
' 42 42
check_4tgt "zd09_nat_pow_sign" lean '
def np (a b : Nat) : Nat := a ^ b
def direct (a b : Nat) : Int := if a ^ b > 0 then 11 else 22
def main : Int := Id.run do
  if 2 ^ 64 <= 0 then return 1
  if (2 : Nat) ^ 64 == 0 then return 2
  if (2 ^ 64 : Nat) <= (0 : Nat) then return 3
  if 0 >= np 9223372036854775808 2 then return 4
  if np 0 0 == 0 then return 5
  if np 0 64 != 0 then return 6
  if direct 2 64 != 11 then return 7
  if np 3 3 != 27 then return 8
  if np (np 2 64) 2 == 0 then return 9
  if np (3 - 4) 64 != 0 then return 10
  if (1 - 3) ^ 65 != 0 then return 11
  if 0 ^ (63 - 64) != (1 : Nat) then return 12
  if (2 ^ 64 : Nat) <= (0 : Int) then return 13
  if (9223372036854775808 : Nat) ^ 1 <= (0 : Int) then return 14
  return 42
' 42 42
check_4tgt "zd09_uint_pow_modular" lean '
def wrap (a : UInt64) (b : Nat) : UInt64 := a ^ b
def direct (a : UInt64) (b : Nat) : Int := if a ^ b == 0 then 11 else 22
def main : Int := Id.run do
  if wrap 2 64 != 0 then return 1
  if (2 : UInt64) ^ 64 != 0 then return 2
  if (2 ^ 64 : UInt64) != 0 then return 3
  if 2 ^ 64 != (0 : UInt64) then return 4
  if direct 2 64 != 11 then return 5
  if (1 + 1 : UInt64) ^ 64 != 0 then return 6
  if (9223372036854775808 : UInt64) ^ 2 != 0 then return 7
  if ((2 ^ 64 : UInt64) ^ 2) != 0 then return 8
  return 42
' 42 42
check_trap_4tgt "zd09_int_pow_computed_zero" '
def power (a : Int) (b : Nat) : Int := a ^ b
def main : Int := if power 2 64 > (1 - 1) then 11 else 22
'
# Check the accumulator multiply and the square separately. The natural
# exponent must not change the base width for a subsequent operation.
check_4tgt "zd09_fixed_pow_wrap" lean '
def p32 (a : Int32) (n : Nat) : Int32 := a ^ n
def p64 (a : Int64) (n : Nat) : Int64 := a ^ n
def nested (a : Int64) (n : Nat) : Int64 := (a ^ n) ^ 2
def below (a : Int32) (n : Nat) : Int32 := a ^ n - 1
def negate (a : Int64) (n : Nat) : Int64 := -(a ^ n)
def main : Int := Id.run do
  if p32 2 31 >= 0 then return 1
  if p64 2 63 >= 0 then return 2
  if p32 32768 3 != 0 then return 3
  if p64 2147483648 3 != 0 then return 4
  if p32 65537 2 != (65537 : Int32) * 65537 then return 5
  if p64 4294967297 2 != (4294967297 : Int64) * 4294967297 then return 6
  if nested 2 32 != 0 then return 7
  if below 2 31 <= 0 then return 8
  if negate 2 63 >= 0 then return 9
  if p64 0 0 != 1 then return 10
  if p32 (-2) 32 != 0 then return 11
  if p64 (-2) 64 != 0 then return 12
  return 42
' 42 42
check_4tgt "zd09_fixed_pow_context" lean '
def literal (n : Nat) : Int64 := (-2) ^ n
def second (x y : Int64) : Int64 := x + y
def main : Int := Id.run do
  let mut v : Int64 := (-2) ^ 64
  if v != 0 then return 1
  v := (-2) ^ 66
  if v != 0 then return 2
  if literal 64 != 0 then return 3
  if second 1 ((-2) ^ 64) != 1 then return 4
  if (0 : Int32) <= 2 ^ 31 then return 5
  if 2 ^ 63 >= (-0 : Int64) then return 6
  if ((-2) ^ 64 : Int64) != 0 then return 7
  if (-2 : Int32) ^ 32 != 0 then return 8
  if (-2 : Int64) ^ 64 != 0 then return 9
  if (0 : Nat) >= (2 : Int) ^ 64 then return 10
  if (-0) <= (2 : Int32) ^ 31 then return 11
  if (2 : Int64) ^ 63 >= (-(0 : Int64)) then return 12
  return 42
' 42 42
check_4tgt "zd09_signed_boundaries" lean '
def neg32 (a b c d e : Int) (x : Int32) : Int := if x < 0 then a + b + c + d + e else 0
def neg64 (x : Int64) : Int := if x < 0 then 42 else 0
def below (_x : Int64) : Int64 := -9223372036854775809
def main : Int := Id.run do
  if (9223372036854775807 : Int) <= 0 then return 1
  if (-9223372036854775808 : Int) >= 0 then return 2
  if (18446744073709551615 : Nat) <= 0 then return 3
  if (0xffff_ffff_ffff_ffff : UInt64) <= 0 then return 4
  if (2147483648 : Int32) >= 0 then return 5
  if (-2147483649 : Int32) <= 0 then return 6
  if (0x8000_0000_0000_0000 : Int64) >= 0 then return 7
  if (-0xffff_ffff_ffff_ffff : Int64) != 1 then return 8
  if neg32 1 2 3 4 32 4294967295 != 42 then return 9
  if neg64 18446744073709551615 != 42 then return 10
  if below 1 != 9223372036854775807 then return 11
  let mut x : Int64 := 9223372036854775808
  if x >= 0 then return 12
  x := 18446744073709551615
  if x != -1 then return 13
  return 42
' 42 42
check_4tgt "zd09_signed_arithmetic" lean '
def main : Int := Id.run do
  if (2147483648 / 2 : Int32) >= 0 then return 1
  if ((9223372036854775807 + 1) / 2 : Int64) >= 0 then return 2
  if (-9223372036854775809 + 1 : Int64) >= 0 then return 3
  if (2147483647 + 2147483647 : Int32) != -2 then return 4
  if (9223372036854775808 % 17 : Int64) >= 0 then return 5
  if (-(-2147483649) : Int32) >= 0 then return 6
  if (0 : Int64) <= 9223372036854775808 + 1 then return 7
  if 9223372036854775808 + 1 >= (0 : Int64) then return 8
  if (2 + 1) ^ 32 != (-501334399 : Int32) then return 9
  if ((-9223372036854775809) ^ 1 : Int64) <= 0 then return 10
  if (1 - 2 : Int64) >= 0 then return 11
  return 42
' 42 42
check_4tgt "zd09_width_scope" lean '
def positive (x : Int) : Int32 := if x > 0 then 42 else 0
def sized (_x : Int32) : Int32 := Id.run do
  let z : Int := 2147483647 + 1
  if z <= 0 then return 1
  if 2147483647 + 1 <= 2147483647 then return 2
  if 1 - 2 != 0 then return 3
  if (1 : Int32) ^ (1 + 2) != 1 then return 4
  if (2147483647 + 1 : Int64) <= 0 then return 5
  return positive (2147483647 + 1)
def power (a : Int) (b : Nat) : Int := (a ^ b : Int)
def main : Int := Id.run do
  if power 2 64 <= 0 then return 6
  if (2 : Int) ^ 64 <= (0 : Int) then return 7
  if sized 1 != 42 then return 8
  return 42
' 42 42
check_reject "zd09_int_range_high" lean 'def main : Int := if (9223372036854775808 : Int) > 0 then 1 else 0' --emit-om2
grep -Eq 'line 1:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_high: missing source range diagnostic"
check_reject "zd09_int_range_low" lean 'def main : Int := -9223372036854775809' --emit-om2
grep -Eq 'line 1:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_low: missing source range diagnostic"
check_reject "zd09_int_range_bind" lean 'def main : Int :=
  let x : Int := 0x8000_0000_0000_0000 + 1
  if x > 0 then 42 else 1' --emit-om2
grep -Eq 'line 2:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_bind: missing source range diagnostic"
check_reject "zd09_int_range_arg" lean 'def positive (x : Int) : Int := if x > 0 then 1 else 0
def main : Int := positive (9223372036854775808 + 1)' --emit-om2
grep -Eq 'line 2:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_arg: missing source range diagnostic"
check_reject "zd09_int_range_mut" lean 'def main : Int := Id.run do
  let mut x : Int := 1
  x := -0x8000_0000_0000_0001
  return x' --emit-om2
grep -Eq 'line 3:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_mut: missing source range diagnostic"
check_reject "zd09_int_range_deferred" lean 'def main : Int := if True then 42 else (18446744073709551615 : Int)' --emit-om2
grep -Eq 'line 1:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_deferred: missing source range diagnostic"
check_reject "zd09_int_range_pow" lean 'def main : Int := if (-9223372036854775809) ^ 2 > 0 then 42 else 1' --emit-om2
grep -Eq 'line 1:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_pow: missing source range diagnostic"
check_reject "zd09_int_range_nat" lean 'def main : Int := if ((18446744073709551615 : Nat) : Int) > 0 then 42 else 1' --emit-om2
grep -Eq 'line 1:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_nat: missing source range diagnostic"
check_reject "zd09_int_range_nested" lean 'def main : Int := if (-(-9223372036854775809) : Int) > 0 then 42 else 1' --emit-om2
grep -Eq 'line 1:.*Int literal outside the signed 64-bit range' "$TMP/se" || fail "zd09_int_range_nested: missing source range diagnostic"
check_4tgt "zd09_signed_peers" lean '
def div32 (x : Int32) : Int32 := x / (4294967295 + 0)
def offset (x : Int32) : Int32 := x + (2 + 1) ^ 32
def main : Int := Id.run do
  if div32 10 != -10 then return 1
  if (10 : Int64) / (18446744073709551615 + 0) != -10 then return 2
  if (4294967295 + 0) / (1 : Int32) != -1 then return 3
  if (18446744073709551615 + 0) / (1 : Int64) != -1 then return 4
  if (-7 % (3 : Int32)) != -1 then return 5
  if (-2147483648 / -1) != (-2147483648 : Int32) then return 6
  if offset 1 >= 0 then return 7
  return 42
' 42 42
check_4tgt "zd09_nat_destinations" lean '
def chooseNatValues (a : Int) (x y : Nat) : Nat := if a - 2 < 0 then x - y else 99
def i32Branch (_x : Nat) : Nat := if (1 - 2 : Int32) < 0 then 42 else 0
def intBranch (_x : Nat) : Nat := if (1 - 2 : Int) < 0 then 42 else 0
def main : Int := Id.run do
  let a : Nat := 1 - 2
  if a != 0 then return 1
  let b := 2 - 4
  if b != 0 then return 2
  let mut m : Nat := 2
  m := 2 - 3
  if m != 0 then return 3
  if chooseNatValues 1 (1 - 2) 0 != 0 then return 4
  if chooseNatValues 1 3 (1 - 2) != 3 then return 5
  if chooseNatValues 1 1 2 != 0 then return 6
  if i32Branch 0 != 42 then return 7
  if intBranch 0 != 42 then return 8
  return 42
' 42 42
check_reject "zd09_int_mixed_width" lean 'def main : Int := if (1 : Int32) == (1 : Int64) then 42 else 1' --emit-om2
check_reject "zd09_pow_int_dead" lean '
def main : Int := if 0 == 0 then 11 else (-2) ^ 64
' --emit-om2
check_reject "zd09_pow_int_argument" lean '
def pick (a : Int) (b : Int64) : Int64 := b
def main : Int := if pick ((-2) ^ 64) 1 == 1 then 11 else 22
' --emit-om2
check_reject "zd09_pow_int_as_fixed" lean '
def main : Int := if ((-2 : Int) ^ 64 : Int64) == 0 then 11 else 22
' --emit-om2
check_reject "zd09_pow_int_fixed_zero" lean '
def power (a : Int) (n : Nat) : Int := a ^ n
def main : Int := if power 2 64 > (0 : Int64) then 11 else 22
' --emit-om2
check_reject "zd09_pow_signed_nat_zero" lean '
def power (a : Int64) (n : Nat) : Int64 := a ^ n
def main : Int := if (0 : Nat) > power 2 63 then 11 else 22
' --emit-om2
check_reject "zd09_pow_unsigned_int_zero" lean '
def main : Int := if (2 : UInt64) ^ 64 == (0 : Int) then 11 else 22
' --emit-om2
check_reject "zd09_pow_nat_unsigned_zero" lean '
def main : Int := if (0 : UInt64) == (2 : Nat) ^ 64 then 11 else 22
' --emit-om2
check_reject "zd09_pow_signed_mixed_negative_zero" lean '
def power (a : Int64) (n : Nat) : Int64 := a ^ n
def main : Int := if power 2 63 < (-0 : Int32) then 11 else 22
' --emit-om2
check_reject "zd09_pow_bad_base_argument" lean '
def power (a : Int) (n : Nat) : Int := a ^ n
def main : Int := if power (2 : UInt64) 64 > 0 then 11 else 22
' --emit-om2
check_reject "zd09_pow_bad_exponent_argument" lean '
def power (a : Int64) (n : Nat) : Int64 := a ^ n
def main : Int := if power 2 (63 : UInt64) < 0 then 11 else 22
' --emit-om2
check_reject "zd09_pow_bad_exponent" lean '
def main : Int := if (2 : Int) ^ (64 : UInt64) > 0 then 11 else 22
' --emit-om2
check_trap_4tgt "zd09_int_pow_nested" '
def power (a : Int) (b : Nat) : Int := a ^ b
def main : Int := if power (power 2 64) 0 > 0 then 11 else 22
'
check_trap_4tgt "zd09_int_pow_branch" '
def choose (a : Int) (b : Nat) : Int := if a > 0 then a ^ b else 0
def main : Int := if choose 2 64 > 0 then 11 else 22
'
check_trap_4tgt "zd09_int_pow_bound" '
def power (a : Int) (b : Nat) : Int := a ^ b
def main : Int := Id.run do
  let value : Int := power 2 64
  if value > 0 then return 11
  return 22
'

# Resolve unsigned arithmetic before lowering a division, power or mask.
# A Nat divisor can exceed the width of the dividend.
check_4tgt "zd09_unsigned_context" lean '
def u32arg (x : UInt32) : UInt32 := x
def u32sum (x : UInt32) : UInt32 := x + (1 - 4) / 2
def u32branch (x : UInt32) : UInt32 := if x > 1 then (-1) / 2 else 0
def u64quot (x : UInt64) : UInt64 := (-1) / x
def u64right (x : UInt64) : UInt64 := x / (-1)
def main : Int := Id.run do
  let mut v : UInt64 := 0
  v := (-1) / 2
  if v != 9223372036854775807 then return 1
  if u32arg (4294967296 / 2) != 0 then return 2
  if u32sum 1 != 2147483647 then return 3
  if u32branch 2 != 2147483647 then return 4
  if u64quot 2 != v then return 5
  if u64right 1 != 0 then return 6
  if (-1 % 2 : UInt64) != 1 then return 7
  if (-18446744073709551615 : UInt64) != 1 then return 8
  if (-4294967295) != (1 : UInt32) then return 9
  if (4294967295 + 1 : UInt32) != 0 then return 10
  if ((-1) / (-2) : UInt32) != 1 then return 11
  if (18446744073709551615 + 1 : UInt64) != 0 then return 12
  if ((65536 * 65536) / 2 : UInt32) != 0 then return 13
  if (65536 * 65536 : UInt64) != 4294967296 then return 14
  if ((0 - 1) + 1 : UInt32) != 0 then return 15
  return 42
' 42 42

check_4tgt "zd09_unsigned_power" lean '
def u32pow (n : Nat) : UInt32 := 2 ^ n
def main : Int := Id.run do
  if ((-1) ^ 3 : UInt32) != 4294967295 then return 1
  if ((-1) ^ 3 : UInt64) != 18446744073709551615 then return 2
  if ((-18446744073709551615) ^ 2 : UInt64) != 1 then return 3
  if (2 : UInt32) ^ (1 - 4) != 1 then return 4
  if ((-1) ^ (1 - 4) : UInt64) != 1 then return 5
  if u32pow 64 != 0 then return 6
  if (1 - 4 : Nat) != 0 then return 7
  if (1 - 4 : UInt32) != 4294967293 then return 8
  return 42
' 42 42

check_4tgt "zd09_unsigned_bits" lean '
def main : Int := Id.run do
  if ((1 : UInt32) <<< 4294967296) != 1 then return 1
  if ((1 : UInt32) <<< (4294967296 % 3)) != 1 then return 2
  if ((1 : UInt64) <<< (-1 % 3)) != 1 then return 3
  if ((1 : UInt32) <<< (-1 % 3)) != 1 then return 4
  if ((-1 : UInt32) &&& (-1 / 2)) != 2147483647 then return 5
  if ((-1 : UInt64) &&& (-1 / 2)) != 9223372036854775807 then return 6
  if ((-1 : UInt32) >>> 1) != 2147483647 then return 7
  if ((-1 : UInt64) >>> 1) != 9223372036854775807 then return 8
  if (((-1 / 2) &&& (-1)) : UInt32) != 2147483647 then return 9
  if ((-1 / 2) ||| (0 : UInt64)) != 9223372036854775807 then return 10
  if ((0 : UInt32) ^^^ (-1 / 2)) != 2147483647 then return 11
  return 42
' 42 42

check_4tgt "zd09_unsigned_nat_mod" lean '
def smallRem (x : UInt32) (n : Nat) : UInt32 := x % n
def largeRem (x : UInt64) (n : Nat) : UInt64 := x % n
def remStep (x : UInt32) (n : Nat) : UInt32 := x % (n + 1) - 2
def main : Int := Id.run do
  if smallRem 5 3 != 2 then return 1
  if smallRem 5 0 != 5 then return 2
  if smallRem 5 4294967297 != 5 then return 3
  if smallRem 4294967295 4294967296 != 4294967295 then return 4
  if ((7 : UInt32) % (1 - 4 : Nat)) != 7 then return 5
  if remStep 7 2 != 4294967295 then return 6
  if largeRem (-1) 0 != 18446744073709551615 then return 7
  if ((7 : UInt64) % (3 : Nat) - 2) != 18446744073709551615 then return 8
  return 42
' 42 42

check_4tgt "zd09_unsigned_zero" lean '
def quotient (x : UInt32) : UInt32 := 19 / (x + 1)
def residue (x : UInt32) : UInt32 := 19 % (x + 1)
def main : Int := Id.run do
  if quotient 4294967295 != 0 then return 1
  if residue 4294967295 != 19 then return 2
  if quotient 0 != 19 then return 3
  if residue 0 != 0 then return 4
  if (-1 : UInt32) / (65536 * 65536) != 0 then return 5
  if (-1 : UInt32) % (65536 * 65536) != 4294967295 then return 6
  if (-1 : UInt64) / (18446744073709551615 + 1) != 0 then return 7
  if (-1 : UInt64) % (18446744073709551615 + 1) != 18446744073709551615 then return 8
  return 42
' 42 42

check_trap_4tgt "zd09_unsigned_nat_overflow" '
def remainder (x : UInt32) (n : Nat) : UInt32 := x % (n ^ 2)
def main : Int := if remainder 5 9223372036854775809 == 5 then 11 else 22
'

# A balanced tree can exceed 4096 visits without approaching the depth
# limit. The final leaf fixes the width of the complete sum.
zeros='0'
for level in 1 2 3 4 5 6 7 8 9 10 11; do
  zeros="($zeros + $zeros)"
done
check_4tgt "zd09_unsigned_tree" lean "
def deep (x : UInt64) : UInt64 := ($zeros + x) + 1
def main : Int := if deep 18446744073709551615 == 0 then 42 else 1
" 42 42

check_reject "zd09_unsigned_width" lean '
def main : Int := if ((-1 : UInt32) / (2 : UInt64)) == 0 then 11 else 22
' --emit-om2
check_reject "zd09_unsigned_over" lean '
def main : Int := if (-18446744073709551616 : UInt64) == 0 then 11 else 22
' --emit-om2
check_reject "zd09_unsigned_exponent" lean '
def main : Int := if ((1 : UInt64) ^ (3 : UInt32)) == 1 then 11 else 22
' --emit-om2
check_reject "zd09_unsigned_nat_div" lean '
def main : Int := if ((7 : UInt64) / (3 : Nat)) == 2 then 11 else 22
' --emit-om2
check_reject "zd09_unsigned_nat_left" lean '
def main : Int := if ((7 : Nat) % (3 : UInt64)) == 1 then 11 else 22
' --emit-om2
check_reject "zd09_unsigned_shift_width" lean '
def main : Int := if ((1 : UInt32) <<< (3 : UInt64)) == 8 then 11 else 22
' --emit-om2
check_reject "zd09_unsigned_compare_width" lean '
def main : Int := if (1 : UInt64) == (1 : UInt32) then 11 else 22
' --emit-om2

# Exact Int arithmetic uses the destination type. An explicitly typed Nat
# expression still saturates. OM-2 detects an invalid ulong-to-long cast
# with trap 5, distinct from the arithmetic overflow trap 1.
check_4tgt "zd09_integer_context" lean '
def signedQuot (x : Int) : Int := x / (1 - 4)
def signedRem (x : Int) : Int := x % (2 + 1)
def signedDiff (n m : Nat) : Int := n - m
def signedPower (n : Nat) : Int := (n - 3) ^ 3
def signedArg (v : Int) : Int := v
def signedBase (v : Int) (k : Nat) : Int := v ^ k
def signedNeg (n : Nat) : Int := -n
def signedShift (n : Nat) (x : Int) : Int := x * (n - 2)
def main : Int := Id.run do
  if signedQuot 10 != -3 then return 1
  if signedRem (-10) != 2 then return 2
  if (1 - 3) / (2 : Int) != -1 then return 3
  if (10 : Int) / (2 + 3) != 2 then return 4
  if -(1 + 2) != -3 then return 5
  if signedDiff 1 3 != -2 then return 6
  if signedPower 1 != -8 then return 7
  if signedArg ((3 : Nat) - 5) != -2 then return 8
  if signedBase ((3 : Nat) - 5) 1 >= 0 then return 9
  if signedNeg 2 != -2 then return 10
  if signedShift 1 6 != -6 then return 11
  if (-(18446744073709551615 + 1) : Int64) != 0 then return 12
  return 42
' 42 42
check_4tgt "zd09_natural_boundaries" lean '
def total (v : Int) : Int := v
def fromNat (n : Nat) : Int := n
def sat (n : Nat) : Int := (n - 3 : Nat)
def step (n : Nat) : Nat := n - 3
def asPower (a : Int) (b : Nat) : Int := a ^ b
def main : Int := Id.run do
  let m : Nat := 9223372036854775807
  let i : Int := m
  if total m != i then return 1
  if fromNat m != 9223372036854775807 then return 2
  if sat 1 != 0 then return 3
  if step 1 != 0 then return 4
  if asPower 3 ((1 : Nat) - 3) != 1 then return 5
  let large : Nat := 18446744073709551615
  if asPower large 3 <= 0 then return 6
  if 0 >= large ^ 3 then return 7
  if (2 : Int) ^ 64 <= (0 : Nat) then return 8
  if (0 : Int) >= (2 : Nat) ^ 64 then return 9
  if (1 - 3 : UInt64) == 0 then return 10
  return 42
' 42 42
# Cover all six comparisons in both directions, including opposite
# signs with identical 64-bit representations at the two extremes.
check_4tgt "zd09_mixed_order" lean '
def larger (n : Nat) (i : Int) : Int := Id.run do
  if n == i || i == n || n < i || i > n || n <= i || i >= n then return 1
  if n != i && i != n && n > i && i < n && n >= i && i <= n then return 42
  return 2
def sameValue (n : Nat) (i : Int) : Int := Id.run do
  if n != i || i != n || n < i || i < n || n > i || i > n then return 1
  if n == i && i == n && n <= i && i >= n && n >= i && i <= n then return 42
  return 2
def smaller (n : Nat) (i : Int) : Int := Id.run do
  if n == i || i == n || n > i || i < n || n >= i || i <= n then return 1
  if n != i && i != n && n < i && i > n && n <= i && i >= n then return 42
  return 2
def main : Int := Id.run do
  if larger 0 (-9223372036854775808) != 42 then return 1
  if larger 0 (-1) != 42 then return 2
  if sameValue 0 0 != 42 then return 3
  if smaller 0 1 != 42 then return 4
  if smaller 0 9223372036854775807 != 42 then return 5
  if larger 1 (-9223372036854775808) != 42 then return 6
  if larger 1 (-1) != 42 then return 7
  if larger 1 0 != 42 then return 8
  if sameValue 1 1 != 42 then return 9
  if smaller 1 9223372036854775807 != 42 then return 10
  if larger 9223372036854775807 (-9223372036854775808) != 42 then return 11
  if larger 9223372036854775807 (-1) != 42 then return 12
  if larger 9223372036854775807 0 != 42 then return 13
  if larger 9223372036854775807 1 != 42 then return 14
  if sameValue 9223372036854775807 9223372036854775807 != 42 then return 15
  if larger 9223372036854775808 (-9223372036854775808) != 42 then return 16
  if larger 9223372036854775808 (-1) != 42 then return 17
  if larger 9223372036854775808 0 != 42 then return 18
  if larger 9223372036854775808 1 != 42 then return 19
  if larger 9223372036854775808 9223372036854775807 != 42 then return 20
  if larger 18446744073709551615 (-9223372036854775808) != 42 then return 21
  if larger 18446744073709551615 (-1) != 42 then return 22
  if larger 18446744073709551615 0 != 42 then return 23
  if larger 18446744073709551615 1 != 42 then return 24
  if larger 18446744073709551615 9223372036854775807 != 42 then return 25
  return 42
' 42 42
check_4tgt "zd09_mixed_calls" lean '
def fetchNat (n : Nat) : Nat := n
def fetchInt (i : Int) : Int := i
def main : Int := Id.run do
  if fetchNat 7 <= fetchInt (-1) then return 1
  if fetchInt (-1) < fetchNat 7 then return 42
  return 2
' 42 42
check_4tgt "zd09_mixed_names" lean '
def u_cmpni (n : Nat) : Nat := n
def u_cmpin (i : Int) : Int := i
def main : Int := Id.run do
  if u_cmpni 1 <= u_cmpin (-1) then return 1
  if u_cmpin (-1) >= u_cmpni 1 then return 2
  return 42
' 42 42
check_4tgt "zd09_nat_limits" lean '
def nadd (x y : Nat) : Nat := x + y
def nmul (x y : Nat) : Nat := x * y
def npower (x y : Nat) : Nat := x ^ y
def uadd (x y : UInt64) : UInt64 := x + y
def umul (x y : UInt64) : UInt64 := x * y
def upower (x : UInt64) (y : Nat) : UInt64 := x ^ y
def main : Int := Id.run do
  let m : Nat := 18446744073709551615
  if nadd m 0 != m then return 1
  if nadd 1 18446744073709551614 != m then return 2
  if nmul 0 m != 0 then return 3
  if nmul m 0 != 0 then return 4
  if nmul 4294967295 4294967297 != m then return 5
  if npower m 0 != 1 then return 6
  if npower m 1 != m then return 7
  if npower 2 63 != 9223372036854775808 then return 8
  if uadd 18446744073709551615 1 != 0 then return 9
  if umul 9223372036854775808 2 != 0 then return 10
  if upower 2 64 != 0 then return 11
  if false && (2 ^ 64 : Nat) > 1 then return 12
  if true || (18446744073709551615 : Nat) + 1 > 1 then return 42
  return 13
' 42 42
check_4tgt "zd09_nat_names" lean '
def u_natmul (x : Nat) : Nat := x * 3
def u_natadd (x : Nat) : Nat := x + 2
def main : Int := if u_natmul 4 + u_natadd 3 == 17 then 11 else 22
' 11 11
check_4tgt "zd09_nat_main" lean '
def main : Nat := 18446744073709551615
' 255 -1
check_4tgt "zd09_nat_main_in_range" lean '
def main : Int :=
  let n : Nat := 4294967338
  n
' 42 42
check_trap_4tgt "zd09_nat_main_implicit" '
def main : Int :=
  let n : Nat := 9223372036854775808
  n
' 105
check_trap_4tgt "zd09_nat_main_explicit" '
def main : Int :=
  let n : Nat := 9223372036854775808
  (n : Int)
' 105
# These parameters prevent constant folding of the guard. Check both
# branches and keep the overflow trap when evaluation really is required.
check_4tgt "zd09_sc_nat_add" lean '
def f (x : Nat) : Int := if x > 3 || x + 1 == 4 then 11 else 22
def main : Int := if f 18446744073709551615 == 11 && f 3 == 11 && f 1 == 22 then 11 else 22
' 11 11
check_4tgt "zd09_sc_nat_mul" lean '
def f (x : Nat) : Int := if x < 3 && x * 2 == 4 then 11 else 22
def main : Int := if f 18446744073709551615 == 22 && f 2 == 11 && f 1 == 22 then 11 else 22
' 11 11
check_4tgt "zd09_sc_int_neg" lean '
def f (x : Int) : Int := if x < 0 || -x == 0 then 11 else 22
def main : Int := f (-9223372036854775808)
' 11 11
check_trap_4tgt "zd09_sc_take_nat_add" '
def f (x : Nat) : Int := if x > 0 && x + 1 == 0 then 22 else 11
def main : Int := f 18446744073709551615
'
check_trap_4tgt "zd09_sc_take_nat_mul" '
def f (x : Nat) : Int := if x > 0 && x * 2 == 0 then 22 else 11
def main : Int := f 18446744073709551615
'
check_trap_4tgt "zd09_sc_take_int_neg" '
def f (x : Int) : Int := if x > 0 || -x == 0 then 11 else 22
def main : Int := f (-9223372036854775808)
'
check_trap_4tgt "zd09_nat_add" '
def main : Int :=
  let n : Nat := 18446744073709551615 + 1
  if n > 1 then 42 else 1
'
check_trap_4tgt "zd09_nat_mul" '
def product (x y : Nat) : Nat := x * y
def main : Int := if product 9223372036854775808 2 > 1 then 42 else 1
'
check_trap_4tgt "zd09_nat_pow_square" '
def square (n : Nat) : Nat := n ^ 2
def main : Int := if square 4294967296 > 1 then 42 else 1
'
check_trap_4tgt "zd09_nat_pow_product" '
def main : Int := if (3 ^ 41 : Nat) > 1 then 42 else 1
'
check_trap_4tgt "zd09_nat_pow_mixed" '
def main : Int := if (2 : Nat) ^ 64 > (1 : Int) then 42 else 1
'
check_trap_4tgt "zd09_nat_ret_overflow" '
def fromNat (n : Nat) : Int := n
def main : Int := if fromNat 18446744073709551615 > 0 then 42 else 1
' 105
check_trap_4tgt "zd09_nat_let_overflow" '
def main : Int :=
  let n : Nat := 9223372036854775808
  let z : Int := n
  if z > 0 then 42 else 1
' 105
check_trap_4tgt "zd09_nat_arg_overflow" '
def signOf (i : Int) : Int := if i > 0 then 42 else 1
def main : Int :=
  let n : Nat := 9223372036854775808
  signOf n
' 105
check_trap_4tgt "zd09_nat_pow_arg_overflow" '
def power (a : Int) (k : Nat) : Int := a ^ k
def main : Int :=
  let n : Nat := 18446744073709551615
  if power n 1 > 1 then 42 else 1
' 105
check_trap_4tgt "zd09_nat_cast_overflow" '
def main : Int :=
  let n : Nat := 18446744073709551615
  if (n : Int) > 0 then 42 else 1
' 105
check_reject "zd09_nat_neg_return" lean '
def bad (n : Nat) : Nat := -n
def main : Nat := bad 1
' --emit-om2
check_reject "zd09_nat_neg_let" lean '
def main : Int :=
  let n : Nat := 1
  let x : Nat := -n
  if x > 0 then 42 else 1
' --emit-om2
check_reject "zd09_nat_neg_arg" lean '
def takeNat (n : Nat) : Nat := n
def main : Nat :=
  let n : Nat := 1
  takeNat (-n)
' --emit-om2
check_reject "zd09_nat_neg_mut" lean '
def bad (n : Nat) : Nat := Id.run do
  let mut y : Nat := 4
  y := -n
  return y
def main : Nat := bad 3
' --emit-om2
check_reject "zd09_nat_signed_result" lean '
def bad (i : Int) : Nat := i
def main : Nat := bad (-1)
' --emit-om2
check_reject "zd09_nat_power_fixed" lean '
def invalid (n k : Nat) : Int32 := (n + 1) ^ k
def main : Int := if invalid 2 2 == 9 then 42 else 1
' --emit-om2
check_reject "zd09_nat_negative_peer" lean '
def main : Int := if (0 : Nat) > -1 then 42 else 1
' --emit-om2
timeout 30 "$OMC" --mode lean --emit-om2 < "$TMP/zd09_mixed_calls.lean" >"$TMP/mixed_calls.om" 2>"$TMP/se" \
  || fail "mixed comparison lowering failed"
grep -Fxq 'if le u_cmpni fetchNat 7 fetchInt neg long 1 long 0' "$TMP/mixed_calls.om" \
  || fail "Nat vs Int comparison lost source order"
grep -Fxq 'if lt u_cmpin fetchInt neg long 1 fetchNat 7 long 0' "$TMP/mixed_calls.om" \
  || fail "Int vs Nat comparison lost source order"
for operand in fetchNat fetchInt; do
  [ "$(grep -ow "$operand" "$TMP/mixed_calls.om" | wc -l)" -eq 3 ] \
    || fail "expected one definition and two calls for $operand"
done
pass "mixed comparison evaluates each operand once in source order"

check_reject "zd12_mut_shadow_if" lean '
def main : Int := Id.run do
  let mut x : Int := 1
  if true then
    let x : Int := 5
    x := x + 1
  return x
' --emit-om2

check_reject "zd12_mut_shadow_while" lean '
def main : Int := Id.run do
  let mut x : Int := 1
  while x < 2 do
    let x : Int := 5
    x := x + 1
  return x
' --emit-om2

# 9. ZDB-08: Reject duplicate Lean theorem names in --emit-evp
cat <<'EOF' > "$TMP/zdb08_dup.lean"
theorem a : 1 = 1 := by rfl
theorem a : 2 = 2 := by rfl
EOF
printf 'KEEP_DUP_SENTINEL\n' > "$TMP/zdb08_dup.out"
sha_d0=$(sha256sum "$TMP/zdb08_dup.out" | awk '{print $1}')
rc_d=0
timeout 30 "$OMC" --mode lean --emit-evp --out "$TMP/zdb08_dup.out" < "$TMP/zdb08_dup.lean" >"$TMP/so" 2>"$TMP/se" || rc_d=$?
[ "$rc_d" -eq 61 ] || fail "zdb08_dup_thm: expected rc=61, got $rc_d"
[ ! -s "$TMP/so" ] || fail "zdb08_dup_thm: expected empty stdout"
grep -q 'line 2:' "$TMP/se" || fail "zdb08_dup_thm: expected line 2:, got: $(cat "$TMP/se")"
sha_d1=$(sha256sum "$TMP/zdb08_dup.out" | awk '{print $1}')
[ "$sha_d0" = "$sha_d1" ] || fail "zdb08_dup_thm: --out sentinel modified"
pass "zdb08_dup_thm (rejected rc=61, line 2:, empty stdout, untouched --out)"

cat <<'EOF' > "$TMP/zdb08_dup3.lean"
theorem a : 1 = 1 := by rfl
theorem b : 2 = 2 := by rfl
theorem a : 3 = 3 := by rfl
EOF
printf 'KEEP_DUP3_SENTINEL\n' > "$TMP/zdb08_dup3.out"
sha_d30=$(sha256sum "$TMP/zdb08_dup3.out" | awk '{print $1}')
rc_d3=0
timeout 30 "$OMC" --mode lean --emit-evp --out "$TMP/zdb08_dup3.out" < "$TMP/zdb08_dup3.lean" >"$TMP/so" 2>"$TMP/se" || rc_d3=$?
[ "$rc_d3" -eq 61 ] || fail "zdb08_dup_thm_3rd: expected rc=61, got $rc_d3"
[ ! -s "$TMP/so" ] || fail "zdb08_dup_thm_3rd: expected empty stdout"
grep -q 'line 3:' "$TMP/se" || fail "zdb08_dup_thm_3rd: expected line 3:, got: $(cat "$TMP/se")"
sha_d31=$(sha256sum "$TMP/zdb08_dup3.out" | awk '{print $1}')
[ "$sha_d30" = "$sha_d31" ] || fail "zdb08_dup_thm_3rd: --out sentinel modified"
pass "zdb08_dup_thm_3rd (rejected rc=61, line 3:, empty stdout, untouched --out)"

# Confirm separate functions do NOT leak let mut tracking across scopes (ZD-12 negative control)
check_4tgt "zd12_mut_separate_fns" lean '
def f : Int := Id.run do
  let mut x : Int := 10
  x := x + 5
  return x
def g : Int := Id.run do
  let x : Int := 27
  return x
def main : Int := f + g
' 42 42

printf 'LEAN_SEM_GATE PASS cases=%d\n' "$PASS"
