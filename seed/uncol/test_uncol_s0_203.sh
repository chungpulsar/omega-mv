#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/uncol/test_uncol_s0_203.sh -- Focused regression gate for omega-203 uncol-s0:
#   ZD-02: Go predeclared type aliases rune, byte, uintptr
#   ZDB-11: Preserve explicit integer return type on typed-language main
#   Lean parenthesized type ascription (expr : Type)
#   ZD-10: JS 0/0 and 5.5%2 parity confirmation (a64linux, x86linux, wasm)
# Pure POSIX /bin/sh.

set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc}"
case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

[ -x "$OMC" ] || { echo "UNCOL_S0_203 FAIL missing executable compiler: $OMC" >&2; exit 2; }
command -v qemu-x86_64 >/dev/null 2>&1 || { echo "UNCOL_S0_203 FAIL missing qemu-x86_64" >&2; exit 2; }
command -v qemu-riscv64 >/dev/null 2>&1 || { echo "UNCOL_S0_203 FAIL missing qemu-riscv64" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "UNCOL_S0_203 FAIL missing node" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/uncol-s0-203.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0
fail() {
  printf 'UNCOL_S0_203 FAIL %s\n' "$*" >&2
  exit 1
}
pass() {
  PASS=$((PASS + 1))
  printf 'PASS [uncol-s0-203] %s\n' "$*"
}

run_wasm() {
  node -e '
const fs = require("fs");
const b = fs.readFileSync(process.argv[1]);
if (!WebAssembly.validate(b)) process.exit(91);
console.log(new WebAssembly.Instance(new WebAssembly.Module(b)).exports.main());
' "$1"
}

check_targets() {
  nm="$1"
  md="$2"
  src="$3"
  exp="$4"
  tgts="$5"
  printf '%s\n' "$src" > "$TMP/$nm.$md"
  for tgt in $tgts; do
    out="$TMP/${nm}_${tgt}"
    rm -f "$out"
    timeout 30 "$OMC" --mode "$md" --target "$tgt" --out "$out" < "$TMP/$nm.$md" >"$TMP/so" 2>"$TMP/se" \
      || fail "$nm ($tgt): compile failed: $(cat "$TMP/se")"
    [ ! -s "$TMP/so" ] || fail "$nm ($tgt): unexpected stdout"
    if [ "$tgt" = "wasm" ]; then
      w=$(run_wasm "$out" 2>"$TMP/we") || fail "$nm (wasm): runtime failed: $(cat "$TMP/we")"
      [ "$w" = "$exp" ] || fail "$nm (wasm): got=$w expected=$exp"
    else
      chmod +x "$out"
      rc=0
      case "$tgt" in
        a64linux) timeout 15 "$out" >/dev/null 2>"$TMP/re" || rc=$? ;;
        x86linux) timeout 15 qemu-x86_64 "$out" >/dev/null 2>"$TMP/re" || rc=$? ;;
        rv64) timeout 15 qemu-riscv64 "$out" >/dev/null 2>"$TMP/re" || rc=$? ;;
      esac
      [ "$rc" -eq "$exp" ] || fail "$nm ($tgt): rc=$rc expected=$exp"
    fi
  done
  pass "$nm ($exp across $tgts)"
}

check_reject() {
  nm="$1"
  md="$2"
  src="$3"
  printf '%s\n' "$src" > "$TMP/$nm.$md"
  rc=0
  timeout 15 "$OMC" --mode "$md" --emit-om2 < "$TMP/$nm.$md" >"$TMP/so" 2>"$TMP/se" || rc=$?
  [ "$rc" -ne 0 ] || fail "$nm: expected rejection, got rc=0 stdout=$(cat "$TMP/so")"
  [ ! -s "$TMP/so" ] || fail "$nm: expected empty stdout on rejection"
  grep -q 'line ' "$TMP/se" || fail "$nm: expected line-located diagnostic, got: $(cat "$TMP/se")"
  pass "$nm (rejected rc=$rc)"
}

FOUR="a64linux x86linux rv64 wasm"

# C integer suffixes accept u/U before or after l/L/ll/LL. The two
# letters of a long long suffix must match case.
check_targets c_suffix_order c 'int main(void) {
  if (1lU != 1Ul || 2Lu != 2uL || 3llU != 3Ull || 4LLu != 4uLL) { return 3; }
  if (0xffLu != 0377lU || 0b11llU != 3ULL) { return 4; }
  if (4294967295U + 1 != 0 || 4294967295lU + 1 != 4294967296L) { return 5; }
  if (18446744073709551615LLu != 0xffffffffffffffffllU) { return 6; }
  return 11;
}' 11 "$FOUR"
check_targets c_suffix_bounds c 'int main(void) {
  if (9223372036854775807LL < 0 || 9223372036854775808U < 1) { return 3; }
  if (0xffffffffffffffffLL != 18446744073709551615uLL) { return 4; }
  if (0xffffffff + 1 != 0 || 4294967295 + 1 != 4294967296) { return 5; }
  if (0xffffffffffffffffLL < 0 || 0x8000000000000000L < 0) { return 6; }
  if (-1 > 2147483648 || -1 < 0x80000000 || -1 > 0x80000000L) { return 7; }
  if (0xffffffffffffffffLL / 2 != 9223372036854775807L) { return 8; }
  return 11;
}' 11 "$FOUR"
for lit in 1u32 0x2u64 3i32 04i64 5usize 0b1isize 1lL 2Ll 3uLu 4uU 1lll 1LuL 1lLu 1ULLU \
    1_2 0x_f 0b1_1 0o77 08 0xU 0b2 0x1g 0x10000000000000000ULL 02000000000000000000000 \
    9223372036854775808 9223372036854775808L 9223372036854775808LL 18446744073709551615LL 18446744073709551616ULL; do
  printf 'int main(void) {\n  return %s;\n}\n' "$lit" > "$TMP/c_bad.c"
  printf 'preserve\n' > "$TMP/c_keep"
  cp "$TMP/c_keep" "$TMP/c_out"
  rc=0
  timeout 15 "$OMC" --mode c --target a64linux --out "$TMP/c_out" <"$TMP/c_bad.c" >"$TMP/so" 2>"$TMP/se" || rc=$?
  [ "$rc" -eq 61 ] && [ ! -s "$TMP/so" ] && cmp -s "$TMP/c_keep" "$TMP/c_out" \
    || fail "C literal $lit: expected refusal, silent stdout and preserved output, got rc=$rc"
  grep -Fq 'uncol: line 2: error 8:' "$TMP/se" || fail "C literal $lit: $(cat "$TMP/se")"
  pass "c_literal_refuse_$lit"
done

# Suffixes and digit separators in other modes must survive C mode checks.
check_targets rust_suffix_u32 rust 'fn main() -> i32 { return 11u32 as i32; }' 11 "$FOUR"
check_targets go_digit_separator go 'func main() int { return 1_1 }' 11 "$FOUR"
check_targets python_octal_separator python 'def main() -> int:
    return 0o1_3' 11 "$FOUR"

# These expressions are shallow, but the right operand contains more
# than 4096 nodes. Use unsigned add so the scan must reach the final
# division. A signed add would need its own overflow guard.
terms=z
for level in 1 2 3 4 5 6 7 8 9 10 11; do
  terms="($terms + $terms)"
done
check_targets c_sc_late_div c "int f(unsigned int z) {
  if (z == 0 || $terms + 1 / z == 2049) { return 1; }
  return 0;
}
int main(void) {
  if (f(0) == 1 && f(1) == 1 && f(2) == 0) { return 11; }
  return 22;
}" 11 "$FOUR"
check_targets c_sc_no_hazard c "int f(unsigned int z) {
  if (z != 0 && $terms == 2048) { return 1; }
  return 0;
}
int main(void) {
  if (f(0) == 0 && f(1) == 1 && f(2) == 0) { return 11; }
  return 22;
}" 11 "$FOUR"

# A skipped signed operation must not trap. Recheck a loop condition
# after the guard changes, and distinguish a required RHS from a constant.
check_targets c_sc_loop_add c 'int f(int x) {
  int n = 0;
  while (x > 0 || x + 1 == 0) {
    x = 0;
    n = n + 1;
    if (n > 1) {return 22;}
  }
  if (n == 1) {return 11;}
  return 22;
}
int main(void) {return f(2147483647);}' 11 "$FOUR"
check_targets c_sc_sub c 'int f(int x) {
  if (x > 0 && x - 1 == 0) {return 1;}
  return 0;
}
int main(void) {
  if (f(-2147483647 - 1) == 0 && f(1) == 1 && f(2) == 0) {return 11;}
  return 22;
}' 11 "$FOUR"
check_targets c_sc_neg c 'int f(int x) {
  if (x < 0 || -x == -2) {return 1;}
  return 0;
}
int main(void) {
  if (f(-2147483647 - 1) == 1 && f(2) == 1 && f(0) == 0) {return 11;}
  return 22;
}' 11 "$FOUR"
check_targets c_sc_nested c 'int f(int x) {
  if (!(x > 0 || x + 1 == 0)) {return 22;}
  return 11;
}
int main(void) {return f(2147483647);}' 11 "$FOUR"
check_targets c_sc_unsigned c 'int f(unsigned int x) {
  if (x != 0 && x + 1U == 0U) {return 11;}
  return 22;
}
int main(void) {return f(4294967295U);}' 11 "$FOUR"
check_targets python_sc_mul python 'def f(x: int) -> int:
    if x < 0 and x * 2 == 0:
        return 22
    return 11
def main() -> int:
    return f(9223372036854775807)' 11 "$FOUR"
check_targets rust_sc_add rust 'fn f(x: i32) -> i32 {
  if x > 0 || x + 1 == 0 {return 11;}
  return 22;
}
fn main() -> i32 {return f(2147483647);}' 11 "$FOUR"
check_targets zig_sc_add zig 'fn f(x: i32) i32 {
  if (x > 0 or x + 1 == 0) {return 11;}
  return 22;
}
pub fn main() i32 {return f(2147483647);}' 11 "$FOUR"

# An IR temporary belongs to one expression. Both input registers and
# the operation must match before another use can share its value.
check_targets c_ir_assignment c 'int f(int x, int y) {
  x = x + y;
  return (x + y) + (x + y);
}
int main(void) { if (f(2, 3) == 16) { return 11; } return 22; }' 11 "$FOUR"
check_targets c_ir_key c 'int f(int a, int b, int c) {
  if ((a + b) * (a + c) == 35 && (a + c) * (b + c) == 56) { return 11; }
  return 22;
}
int main(void) { return f(2, 3, 5); }' 11 "$FOUR"
check_targets c_ir_operation c 'int f(int x, int y) {
  if ((x+y)+(x-y) == 12 && (x-y)-(y-x) == 6 && (x*y)-(x+y) == 9) { return 11; }
  return 22;
}
int main(void) { return f(6, 3); }' 11 "$FOUR"
check_targets c_ir_nested_call c 'int g(int x) { return x + 1; }
int f(int a, int b, int c) { return a + b + c; }
int h(int a, int b) { return f(a + b, g(0), a + b); }
int main(void) { return h(2, 3); }' 11 "$FOUR"

# 1. ZD-02: Go predeclared type aliases rune, byte, uintptr
check_targets zd02_go_rune go 'func main() int { var a rune = 7; return int(a) }' 7 "$FOUR"
check_targets zd02_go_uptr go 'func main() int { var a uintptr = 7; return int(a) }' 7 "$FOUR"
check_targets zd02_go_byte go 'func main() int { var a byte = 7; return int(a) }' 7 "$FOUR"
check_targets zd02_go_byte_wrap go 'func main() int { var x byte = 255; x++; if x == 0 { return 7 }; return 3 }' 7 "$FOUR"
check_targets zd02_go_casts go 'func f(a rune, b byte, c uintptr) uintptr { return uintptr(a) + uintptr(b) + c }; func main() int { return int(f(rune(2), byte(3), uintptr(4))) }' 9 "$FOUR"

# Non-Go languages preserve rune, byte, and uintptr as ordinary identifiers
check_targets zd02_c_ids c 'int main(void) { int rune = 3; int uintptr = 4; return rune + uintptr; }' 7 a64linux
check_targets zd02_rs_ids rust 'fn main() -> i32 { let rune: i32 = 3; let uintptr: i32 = 4; return rune + uintptr; }' 7 a64linux
check_targets zd02_js_ids js 'function main() { let rune = 3; let uintptr = 4; return rune + uintptr; }' 7 a64linux
check_targets zd02_zig_ids zig 'pub fn main() i32 { var rune: i32 = 3; var uintptr: i32 = 4; return rune + uintptr; }' 7 a64linux
printf 'def main():\n    rune = 3\n    uintptr = 4\n    return rune + uintptr\n' > "$TMP/zd02_py_ids.py"
timeout 30 "$OMC" --mode python --target a64linux --out "$TMP/zd02_py_ids" < "$TMP/zd02_py_ids.py" >"$TMP/so" 2>"$TMP/se" \
  || fail "zd02_py_ids: compile failed: $(cat "$TMP/se")"
chmod +x "$TMP/zd02_py_ids"
rc=0; timeout 15 "$TMP/zd02_py_ids" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 7 ] || fail "zd02_py_ids: rc=$rc expected=7"
pass "zd02_py_ids (7 on a64linux)"

# The source binding named byte must survive as a scalar. A literal "byte ="
# in OM-2 is an invalid type token. Check the binding and execute each case.
for spec in \
  "c|int main(void) { int byte = 2; int rune = 3; return byte + rune; }" \
  "rust|fn main() -> i32 { let byte: i32 = 2; let rune: i32 = 3; return byte + rune; }" \
  "js|function main() { let byte = 2; let rune = 3; return byte + rune; }" \
  "zig|pub fn main() i32 { var byte: i32 = 2; var rune: i32 = 3; return byte + rune; }" \
  "python|def main():
    byte = 2
    rune = 3
    return byte + rune"; do
  md="${spec%%|*}"
  src="${spec#*|}"
  om=$(printf '%s\n' "$src" | timeout 15 "$OMC" --mode "$md" --emit-om2) || fail "zd02_byte_ident_$md: emit-om2 failed"
  printf '%s\n' "$om" | grep -Eq '^u_v[0-9]+ = ' || fail "zd02_byte_ident_$md: missing scalar alias"
  check_targets "zd02_byte_ident_$md" "$md" "$src" 5 "$FOUR"
done

# Function and parameter names can also be OM-2 words. Check both lookup
# directions and avoid colliding with source names in the generated namespace.
check_targets zd02_go_word go 'func add(sub int) int { return sub + 2 }
func main() int { end := add(5); return end }' 7 "$FOUR"
check_targets zd02_go_prefix go 'func u_gof0(x int) int { return x + 1 }
func main() int { u_v0 := 5; add := u_gof0(u_v0); return add + 1 }' 7 "$FOUR"
check_targets zd02_go_bind go 'func f() int { return 7 }
func main() int { f := f(); return f }' 7 "$FOUR"
check_targets zd02_rs_word rust 'fn add(sub: i32) -> i32 { return sub + 2; }
fn main() -> i32 { let add = add(5); return add; }' 7 "$FOUR"
check_targets zd02_rs_loop rust 'fn main() -> i32 { let mut x = 1; for add in 1..4 { x += add; } return x; }' 7 "$FOUR"
check_targets zd02_zig_word zig 'fn add(sub: i32) i32 { return sub + 2; }
pub fn main() i32 { const end = add(5); return end; }' 7 "$FOUR"
check_targets zd02_js_word js 'function main() { let end = add(5); return end; }
function add(sub) { return sub + 2; }' 7 "$FOUR"
check_targets zd02_js_scope js 'function f() { return 7; }
function main() { let x = f(); if (true) { let f = 2; x += f; } return x - 2; }' 7 "$FOUR"
check_targets zd02_py_word python 'def add(sub):
    return sub + 2
def main():
    end = add(5)
    return end' 7 "$FOUR"
check_targets zd02_py_loop python 'def main():
    x = 1
    for add in range(1, 4):
        x += add
    return x' 7 "$FOUR"
check_targets zd02_py_branch python 'def main():
    if True:
        add = 7
    else:
        add = 2
    return add' 7 "$FOUR"
check_targets zd02_ln_word lean 'def add (sub mul : Int) : Int := sub + mul
def main : Int := add 5 2' 7 "$FOUR"
check_targets zd02_ln_bind lean 'def f : Int := 2
def main : Int :=
  let f : Int := f + 5
  f' 7 "$FOUR"

# A call to a user function must not turn into a cast or a built-in operation.
check_targets zd02_rs_type_fn rust 'fn i32(x: i32) -> i32 { return x + 2; }
fn main() -> i32 { return i32(5); }' 7 "$FOUR"
check_targets zd02_js_type_fn js 'function int(x) { return x + 2; }
function main() { return int(5); }' 7 "$FOUR"
check_targets zd02_py_type_fn python 'def int(x):
    return x + 2
def main():
    return int(5)' 7 "$FOUR"
check_targets zd02_py_sum_fn python 'def sum(x):
    return x + 2
def main():
    return sum(5)' 7 "$FOUR"
check_targets zd02_py_helper python 'def u_pfdiv(x):
    return x + 2
def main():
    return u_pfdiv(10 // 2)' 7 "$FOUR"
check_targets zd02_js_helper js 'function u_ji32(x) { return x + 2; }
function main() { return u_ji32(5); }' 7 "$FOUR"
check_targets zd02_ln_helper lean 'def main : Int :=
  let u_hi32a : Int32 := 5
  if u_hi32a + 2 == 7 then 7 else 3' 7 "$FOUR"
check_reject zd02_py_range_fn python 'def range(x):
    return x
def main():
    x = 1
    for i in range(4):
        x += i
    return x'
check_reject zd02_rs_scalar_call rust 'fn f() -> i32 { return 7; }
fn main() -> i32 { let f = 1; return f(); }'
check_reject zd02_js_early_call js 'function f() { return 7; }
function main() { let x = f(); let f = 2; return x; }'
check_reject zd02_js_scalar_call js 'function f() { return 7; }
function main() { let f = 2; return f(); }'
check_reject zd02_py_early_call python 'def f():
    return 7
def main():
    f = f()
    return f'
check_reject zd02_zig_hide_fn zig 'fn f() i32 { return 2; }
pub fn main() i32 { const f: i32 = 7; return f; }'
check_reject zd02_go_banned go 'func main() int { trap := 7; return trap }'

# 2. ZDB-11: Preserve explicit integer return type on typed-language main
sid_u64_cast_a=$(printf 'uint64_t main(void){return (uint64_t)-1;}\n' | timeout 15 "$OMC" --mode c --sem-id)
sid_u64_cast_b=$(printf 'uint64_t main(void){return (uint64_t)-1;}\n' | timeout 15 "$OMC" --mode c --sem-id)
sid_u64_neg=$(printf 'uint64_t main(void){return -1;}\n' | timeout 15 "$OMC" --mode c --sem-id)
sid_int_neg=$(printf 'int main(void){return -1;}\n' | timeout 15 "$OMC" --mode c --sem-id)

[ -n "$sid_u64_cast_a" ] || fail "zdb11: empty sem-id for uint64_t cast"
[ "$sid_u64_cast_a" = "$sid_u64_cast_b" ] || fail "zdb11: sem-id nondeterministic"
[ "$sid_u64_cast_a" != "$sid_int_neg" ] || fail "zdb11: uint64_t main collided with int main"
[ "$sid_u64_neg" != "$sid_int_neg" ] || fail "zdb11: uint64_t main(-1) collided with int main(-1)"
[ "$sid_u64_cast_a" = "$sid_u64_neg" ] || fail "zdb11: uint64_t (uint64_t)-1 differed from implicit -1"
pass "zdb11_sem_id_distinct_deterministic"

om_u64=$(printf 'uint64_t main(void){return (uint64_t)-1;}\n' | timeout 15 "$OMC" --mode c --emit-om2)
printf '%s\n' "$om_u64" | grep -q '^fn main to ulong$' || fail "zdb11: expected fn main to ulong"
om_int=$(printf 'int main(void){return -1;}\n' | timeout 15 "$OMC" --mode c --emit-om2)
printf '%s\n' "$om_int" | grep -q '^fn main to int$' || fail "zdb11: expected fn main to int"
om_void=$(printf 'void main(void){ return 0; }\n' | timeout 15 "$OMC" --mode c --emit-om2)
printf '%s\n' "$om_void" | grep -q '^fn main to int$' || fail "zdb11: expected void main normalized to int"
om_rs_un=$(printf 'fn main() { return 0; }\n' | timeout 15 "$OMC" --mode rust --emit-om2)
printf '%s\n' "$om_rs_un" | grep -q '^fn main to int$' || fail "zdb11: expected unannotated rust main normalized to int"
om_go_un=$(printf 'func main() { return 0 }\n' | timeout 15 "$OMC" --mode go --emit-om2)
printf '%s\n' "$om_go_un" | grep -q '^fn main to int$' || fail "zdb11: expected unannotated go main normalized to int"
om_py=$(printf 'def main() -> int:\n    return 0\n' | timeout 15 "$OMC" --mode python --emit-om2)
printf '%s\n' "$om_py" | grep -q '^fn main to int$' || fail "zdb11: expected python main normalized to int"
om_js=$(printf 'function main() { return 0; }\n' | timeout 15 "$OMC" --mode js --emit-om2)
printf '%s\n' "$om_js" | grep -q '^fn main to int$' || fail "zdb11: expected js main normalized to int"
om_ln=$(printf 'def main : Nat := 0\n' | timeout 15 "$OMC" --mode lean --emit-om2)
printf '%s\n' "$om_ln" | grep -q '^fn main to int$' || fail "zdb11: expected lean main normalized to int"
om_rs=$(printf 'fn main() -> u64 { return 0; }\n' | timeout 15 "$OMC" --mode rust --emit-om2)
printf '%s\n' "$om_rs" | grep -q '^fn main to ulong$' || fail "zdb11: expected rust u64 main preserved"
om_go=$(printf 'func main() uint64 { return 0 }\n' | timeout 15 "$OMC" --mode go --emit-om2)
printf '%s\n' "$om_go" | grep -q '^fn main to ulong$' || fail "zdb11: expected go uint64 main preserved"
om_zig=$(printf 'pub fn main() u64 { return 0; }\n' | timeout 15 "$OMC" --mode zig --emit-om2)
printf '%s\n' "$om_zig" | grep -q '^fn main to ulong$' || fail "zdb11: expected zig u64 main preserved"
pass "zdb11_main_return_types"

# 3. Lean parenthesized type ascription (expr : Type)
check_targets ln_nat_sat1 lean 'def main : Nat := (3 : Nat) - 5' 0 "$FOUR"
check_targets ln_nat_sat2 lean 'def main : Nat := (10 : Nat) - 3' 7 "$FOUR"
check_targets ln_nat_nest lean 'def main : Nat := ((3 : Nat) + 1) - 5' 0 "$FOUR"
check_targets ln_i32_wrap lean 'def main : Int := if ((-2147483648 : Int32) - 1) == 2147483647 then 11 else 1' 11 "$FOUR"
check_targets ln_i64_wrap lean 'def main : Int := if ((9223372036854775807 : Int64) + 1) == -9223372036854775808 then 11 else 1' 11 "$FOUR"
check_targets ln_u64_shl lean 'def main : Int := if (1 : UInt64) <<< 64 == 1 then 11 else 1' 11 "$FOUR"
check_targets ln_int_div lean 'def main : Int := ((-7 : Int) / 2) + 10' 6 "$FOUR"
check_targets ln_int_mod lean 'def main : Int := ((-7 : Int) % 3) + 10' 12 "$FOUR"
check_targets ln_nat_div0 lean 'def main : Nat := (7 : Nat) / 0' 0 "$FOUR"
check_targets ln_nat_mod0 lean 'def main : Nat := (7 : Nat) % 0' 7 "$FOUR"
check_targets ln_reascribe lean 'def main : Int := if (((3 : Nat) : Int) - 5) == -2 then 11 else 1' 11 "$FOUR"

check_reject ln_rej_empty lean 'def main : Nat := (3 : )'
check_reject ln_rej_bogus lean 'def main : Nat := (3 : Bogus)'
check_reject ln_rej_unclosed lean 'def main : Nat := (3 : Nat'
check_reject ln_rej_mixed lean 'def main : Int := (3 : Int32) - (5 : Nat)'

# 4. ZD-10: JS 0/0 and 5.5%2 parity confirmation on a64linux/x86linux/wasm
JS_TGTS="a64linux x86linux wasm"
check_targets zd10_js_div0 js 'function main() { let x = 0 / 0; if (x !== x) { return 7; } return 3; }' 7 "$JS_TGTS"
check_targets zd10_js_remf js 'function main() { let x = 5.5 % 2; if (x === 1.5) { return 7; } return 3; }' 7 "$JS_TGTS"

printf 'UNCOL_S0_203 PASS cases=%d\n' "$PASS"
