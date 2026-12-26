#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/uncol/test_rv64_go_gaps.sh -- Focused gate for RV64 recursion (#7) and Go := lexical scoping (#9).
# Usage: sh seed/uncol/test_rv64_go_gaps.sh [path/to/omc]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc}"
case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac
[ -x "$OMC" ] || { echo "FAIL missing executable omc: $OMC" >&2; exit 2; }

GO_BIN="${GO_BIN:-$HOME/.local/bin/go}"
RUSTC_BIN="${RUSTC_BIN:-$HOME/.cargo/bin/rustc}"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/rv64-go-gaps.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0
FAIL=0

fail_case() {
  echo "FAIL $*" >&2
  FAIL=$((FAIL + 1))
}

pass_case() {
  echo "PASS $*"
  PASS=$((PASS + 1))
}

run_bin() {
  tgt="$1"
  bin="$2"
  case "$tgt" in
    a64linux) timeout 30 "$bin" ;;
    x86linux) timeout 30 qemu-x86_64 "$bin" ;;
    rv64)     timeout 30 qemu-riscv64 "$bin" ;;
  esac
}

check_prog() {
  name="$1"
  mode="$2"
  src="$3"
  want="$4"
  printf '%b' "$src" > "$TMP/$name.src"
  for tgt in a64linux x86linux rv64; do
    rm -f "$TMP/$name.$tgt"
    set +e
    if [ -n "$mode" ]; then
      timeout 60 "$OMC" --mode "$mode" --target "$tgt" --out "$TMP/$name.$tgt" < "$TMP/$name.src" > "$TMP/$name.$tgt.out" 2> "$TMP/$name.$tgt.err"
    else
      timeout 60 "$OMC" --target "$tgt" --out "$TMP/$name.$tgt" < "$TMP/$name.src" > "$TMP/$name.$tgt.out" 2> "$TMP/$name.$tgt.err"
    fi
    crc=$?
    set -e
    if [ "$crc" -ne 0 ]; then
      fail_case "$name [$tgt] compile rc=$crc err=$(cat "$TMP/$name.$tgt.err")"
      continue
    fi
    chmod 755 "$TMP/$name.$tgt"
    set +e
    run_bin "$tgt" "$TMP/$name.$tgt"
    got=$?
    set -e
    if [ "$got" = "$want" ]; then
      pass_case "$name [$tgt] = $got"
    else
      fail_case "$name [$tgt] got=$got want=$want"
    fi
  done
}

check_go() {
  name="$1"
  body="$2"
  want="$3"
  if [ -x "$GO_BIN" ]; then
    printf 'package main\nimport "os"\n%s\nfunc main() { os.Exit(run()) }\n' "$(printf '%b' "$body" | sed 's/func main()/func run()/')" > "$TMP/go_${name}_ref.go"
    timeout 30 "$GO_BIN" build -o "$TMP/go_${name}_ref" "$TMP/go_${name}_ref.go"
    set +e
    "$TMP/go_${name}_ref"
    ref_rc=$?
    set -e
    if [ "$ref_rc" != "$want" ]; then
      fail_case "go_${name} reference go mismatch: ref=$ref_rc want=$want"
    fi
  fi
  check_prog "go_$name" go "${body}\n" "$want"
}

check_refuse_rc() {
  name="$1"
  want_rc="$2"
  want_pat="$3"
  src="$4"
  shift 4
  printf '%b' "$src" > "$TMP/$name.src"
  set +e
  timeout 30 "$OMC" "$@" < "$TMP/$name.src" > "$TMP/$name.out" 2> "$TMP/$name.err"
  got_rc=$?
  set -e
  out_sz=$(wc -c < "$TMP/$name.out" | tr -d ' ')
  if [ "$got_rc" != "$want_rc" ] || [ "$out_sz" != "0" ]; then
    fail_case "$name got_rc=$got_rc want_rc=$want_rc out_sz=$out_sz err=$(cat "$TMP/$name.err")"
    return
  fi
  if [ -n "$want_pat" ] && ! grep -q "$want_pat" "$TMP/$name.err"; then
    fail_case "$name missing diagnostic /$want_pat/ in: $(cat "$TMP/$name.err")"
    return
  fi
  pass_case "$name refused rc=$got_rc err=$(cat "$TMP/$name.err")"
}

# Rust nests block comments. C stops at the first closing delimiter.
check_prog rs_nested_comment rust 'fn main() -> u64 { /* outer /* inner */ return 91; // */\nreturn 7; }\n' 7
check_prog c_flat_comment c 'int main(void) { /* outer /* inner */ return 91; // */\nreturn 7; }\n' 91
check_refuse_rc rs_open_outer 61 'error 3: unclosed' 'fn main() -> u64 { /* outer /* inner */ return 91; }\n' --mode rust --target a64linux
check_refuse_rc rs_overlap 61 'error 3: unclosed' 'fn main() -> u64 { /*/*/ return 91; }\n' --mode rust --target a64linux

# Gap 1: RV64 self-recursion, forward calls, mutual recursion, and multi-language fib
check_prog c_fib10 c 'uint64_t fib(uint64_t n) { if (n <= 1) { return n; } return fib(n - 1) + fib(n - 2); }\nint main(void) { return (int)(fib(10) & 255); }\n' 55
check_prog c_fib11 c 'uint64_t fib(uint64_t n) { if (n <= 1) { return n; } return fib(n - 1) + fib(n - 2); }\nint main(void) { return (int)(fib(11) & 255); }\n' 89
check_prog c_fwd c 'int main(void) { return (int)helper(21); }\nuint64_t helper(uint64_t x) { return x * 2; }\n' 42
check_prog c_mut c 'uint64_t is_odd(uint64_t n) { if (n == 0) { return 0; } return is_even(n - 1); }\nuint64_t is_even(uint64_t n) { if (n == 0) { return 1; } return is_odd(n - 1); }\nint main(void) { return (int)(is_even(10) * 10 + is_odd(9) * 3); }\n' 13
check_prog om_fib10 '' 'om2\nfn fib n ulong to ulong\nif le n 1\nret n\nend\nret add fib sub n 1 fib sub n 2\nend\nfn main to int\nret int and fib 10 255\nend\n' 55
check_prog om_fwd '' 'om2\nfn main to int\nret int helper 21\nend\nfn helper x ulong to ulong\nret mul x 2\nend\n' 42
check_prog om_mut '' 'om2\nfn is_odd n ulong to ulong\nif eq n 0\nret 0\nend\nret is_even sub n 1\nend\nfn is_even n ulong to ulong\nif eq n 0\nret 1\nend\nret is_odd sub n 1\nend\nfn main to int\nret int add mul is_even 10 10 mul is_odd 9 3\nend\n' 13
check_prog om_sum200 '' 'om2\nfn sum n ulong acc ulong to ulong\nif eq n 0\nret acc\nend\nret sum sub n 1 add acc n\nend\nfn main to int\nif eq sum 200 0 20100\nret 1\nend\nret 0\nend\n' 1
check_prog om_rec6 '' 'om2\nfn acc a ulong b ulong c ulong d ulong e ulong f ulong to ulong\nif eq a 0\nret add add add add b c d e f\nend\nret acc sub a 1 add b 1 add c 2 add d 3 add e 4 add f 5\nend\nfn main to int\nif eq acc 5 0 0 0 0 0 75\nret 1\nend\nret 0\nend\n' 1
check_prog go_fib10 go 'func fib(n int) int { if n <= 1 { return n }; return fib(n - 1) + fib(n - 2) }\nfunc main() int { return fib(10) }\n' 55
check_prog py_fib10 python 'def fib(n):\n    if n <= 1:\n        return n\n    return fib(n - 1) + fib(n - 2)\ndef main():\n    return fib(10)\n' 55
check_prog rs_fib10 rust 'fn fib(n: u64) -> u64 { if n <= 1 { return n; } return fib(n - 1) + fib(n - 2); }\nfn main() -> u64 { return fib(10); }\n' 55
check_prog js_fib10 js 'function fib(n) { if (n <= 1) { return n; } return fib(n - 1) + fib(n - 2); }\nfunction main() { return fib(10); }\n' 55
check_prog zig_fib10 zig 'fn fib(n: u64) u64 { if (n <= 1) { return n; } return fib(n - 1) + fib(n - 2); }\npub fn main() u64 { return fib(10); }\n' 55
check_prog lean_fib10 lean 'def fib (n : UInt64) : UInt64 :=\n  if n <= 1 then n else fib (n - 1) + fib (n - 2)\ndef main : Int := (fib 10 &&& 255)\n' 55

# Gap 1 negative controls: undefined identifiers + strict explicit ir mode
check_refuse_rc om_undef_rv64 3 'line 3: error 3' 'om2\nfn main to int\nret int bogus 1\nend\n' --target rv64 --out "$TMP/u1.rv64"
check_refuse_rc ir_self_strict 3 'line 3: error 3' 'ir\nfn f n ulong to ulong\nret f n\nend\n'
check_refuse_rc ir_fwd_strict 3 'line 3: error 3' 'ir\nfn f to ulong\nret g\nend\nfn g to ulong\nret 1\nend\n'
check_refuse_rc ir_rv64_self_strict 3 'line 3: error 3' 'ir\nfn f n ulong to ulong\nret f n\nend\n' --target rv64 --out "$TMP/u2.rv64"

# Go predeclared aliases retain width and signedness, including function calls.
check_go alias_byte 'func main() int { var a byte = 255; a = a + 8; return int(a) }' 7
check_go alias_rune 'func main() int { var n int64 = 4294967295; var r rune = rune(n); if r == -1 { return 7 }; return 1 }' 7
check_go alias_uptr 'func main() int { var p uintptr = 4294967303; if p > 4294967295 { return int(p & 255) }; return 1 }' 7
check_go alias_call 'func f(x rune) byte { return byte(x) }\nfunc main() int { var r rune = -249; return int(f(r)) }' 7
check_go alias_shadow 'func byte(x int) int { return x + 3 }\nfunc main() int { return byte(4) }' 7
check_refuse_rc rs_no_rune 61 'syntax' 'fn main() -> i32 { let a: rune = 7; return a; }' --mode rust --target a64linux
check_go alias_byte_fn 'func u_gof0(x int) int { return x + 1 }\nfunc main() int { return byte(u_gof0(3)) }\nfunc byte(x int) int { return x + 3 }' 7
check_go alias_bool_fn 'func bool(x int) int { return x + 2 }\nfunc byte(x int) int { return x + 3 }\nfunc main() int { return bool(byte(2)) }' 7
check_go alias_byte_arg 'func f(byte int) int { return byte + 3 }\nfunc main() int { return f(4) }' 7
check_go alias_byte_local 'func main() int { u_v0 := 3; byte := 4; return u_v0 + byte }' 7
check_go alias_rune_scope 'func main() int { if true { rune := 3; if rune != 3 { return 1 } }; return int(rune(7)) }' 7
check_go alias_rune_arg 'func narrow(rune int) rune { return 7 }\nfunc main() int { return int(narrow(4)) }' 7
check_refuse_rc go_local_not_cast 61 'unsupported' 'func main() int { rune := 2; return rune(7) }' --mode go --target a64linux --emit-om2
check_refuse_rc go_local_not_type 61 'syntax' 'func main() int { rune := 2; var a rune = 7; return a }' --mode go --target a64linux --emit-om2
check_refuse_rc go_fn_not_type 61 'syntax' 'func rune(x int) int { return x }\nfunc main() int { var x rune = 7; return x }' --mode go --target a64linux --emit-om2
check_refuse_rc go_missing_type_init 61 'syntax' 'func main() int { var a; return 7 }' --mode go --target a64linux --emit-om2
for go_tgt in a64linux x86linux rv64; do
  check_refuse_rc "go_param_not_cast_$go_tgt" 61 'unsupported' 'func f(rune int) int { return rune(3) }\nfunc main() int { return f(7) }' --mode go --target "$go_tgt"
  check_refuse_rc "go_param_not_type_$go_tgt" 61 'tok=byte' 'func f(byte int) int { var b byte = 7; return b }\nfunc main() int { return f(7) }' --mode go --target "$go_tgt"
done
check_go alias_inferred 'func main() int { var a = 7; return a }' 7

# Gap 2: Go := lexical block scoping (matched against real go 1.27.4 when present)
check_go if_shadow 'func main() int { x := 1; if true { x := 5; x += 1; if x != 6 { return 99 } }; return x }' 1
check_go else_shadow 'func main() int { x := 1; if false { x := 2; if x != 2 { return 98 } } else { x := 5; x += 1; if x != 6 { return 99 } }; return x }' 1
check_go if_reassign 'func main() int { x := 1; if true { x = 5; x += 1 }; return x }' 6
check_go rhs_outer 'func main() int { x := 1; if true { x := x + 10; if x != 11 { return 99 } }; return x }' 1
check_go for_body_shadow 'func main() int { x := 1; s := 0; for i := 0; i < 3; i++ { x := 10; x += i; s += x }; return x * 100 + s }' 133
check_go for_ivar_shadow 'func main() int { i := 9; s := 0; for i := 0; i < 3; i++ { s += i }; return i * 10 + s }' 93
check_go nested_blocks 'func main() int { x := 1; if true { x := 2; if true { x := 3; x += 1; if x != 4 { return 98 } }; if x != 2 { return 99 } }; return x }' 1
check_go param_shadow 'func f(x int) int { if true { x := 7; x += 1; if x != 8 { return 99 } }; return x }\nfunc main() int { return f(4) }' 4
check_go sibling_types 'func main() int { if true { x := 5; if x != 5 { return 98 } }; if true { x := true; if !x { return 99 } }; return 7 }' 7
check_go var_shadow 'func main() int { x := 1; if true { var x int = 5; x += 1; if x != 6 { return 99 } }; return x }' 1
check_go for_step_inner 'func main() int { i := 8; s := 0; for i := 0; i < 4; i += 2 { if true { i := 50; s += i }; s += i }; return i * 100 + s }' 134
check_go guard_ret_shadow 'func main() int { x := 1; if false { x := 5; return x }; return x }' 1
check_refuse_rc go_inner_out_of_scope 61 'unknown identifier' 'func main() int { if true { y := 5 }; return y }\n' --mode go --target a64linux --out "$TMP/go_oos.a64"

# Go default integer type, including lookup before and after a loop body.
check_go infer_compare 'func main() int { x := 1; x -= 2; if x < 0 { return 7 }; return 8 }' 7
check_go infer_div 'func main() int { x := 1; x -= 4; return 10 + x / 2 }' 9
check_go infer_rem 'func main() int { var x = 1; x -= 4; return 10 + x % 2 }' 9
check_go infer_expr 'func main() int { x := 7 / 3; x -= 3; if x < 0 { return 7 }; return 8 }' 7
check_go infer_fold 'func main() int { x := 1 + 2; x -= 4; if x < 0 { return 7 }; return 8 }' 7
check_go infer_copy 'func main() int { x := 1; y := x; y--; y--; if y < 0 { return 7 }; return 8 }' 7
check_go infer_countdown 'func main() int { s := 0; for i := 2; i >= 0; i-- { s++; if s > 4 { return 99 } }; return s }' 3
check_go infer_unsigned 'func main() int { x := uint64(1); x -= 2; if x > 0 { return 7 }; return 8 }' 7
check_go infer_call 'func hi() uint64 { return 18446744073709551615 }\nfunc main() int { x := hi(); if x > 0 { return 7 }; return 8 }' 7
check_go infer_bool 'func main() int { x := 1 < 2; if x { return 7 }; return 8 }' 7
check_go infer_width 'func main() int { x := 2147483647; x++; var y int = x; if y > 2147483647 { return 7 }; return 8 }' 7
check_go infer_uint_width 'func main() int { x := uint(1); x <<= 32; if x > 0 { return 7 }; return 8 }' 7
check_go infer_typed_int 'func f(x int) int { return x + 1 }\nfunc main() int { if f(2147483647) > 2147483647 { return 7 }; return 8 }' 7
check_go infer_max 'func main() int { x := 9223372036854775807; x++; if x < 0 { return 7 }; return 8 }' 7
check_go infer_min 'func main() int { x := -9223372036854775808; x--; if x > 0 { return 7 }; return 8 }' 7
check_go infer_negate 'func main() int { x := -9223372036854775808; if -x == x { return 7 }; return 8 }' 7
check_go infer_product 'func main() int { x := 4611686018427387904; x *= 2; if x < 0 { return 7 }; return 8 }' 7
check_go infer_div_min 'func main() int { x := -9223372036854775808; y := -1; if x / y == x { return 7 }; return 8 }' 7
check_go infer_div32_min 'func main() int { var x int32 = -2147483648; if x / -1 == x { return 7 }; return 8 }' 7
check_go infer_short_circuit 'func main() int { x := 0; if x != 0 && 1 / x > 0 { return 91 }; if x == 0 || 1 << (x - 1) != 0 { return 7 }; return 8 }' 7
check_prog go_zero_divisor go 'func main() int { x := 0; return 7 / x }' 102
check_go infer_for_shadow 'func main() int { s := 0; for i := 0; i < 3; i++ { i := 7; s += i }; return s }' 21
check_go infer_for_rhs 'func main() int { i := 8; s := 0; for i := 0; i < 3; i++ { i := i + 1; if i == 2 { continue }; s += i }; return i + s }' 12
check_go infer_for_var 'func main() int { s := 0; for i := 0; i < 2; i++ { var i int = i + 5; s += i }; return s }' 11
check_go infer_for_assign 'func main() int { i := 4; for i = 1; i < 3; i++ { i := 1; if i != 1 { return 8 } }; return i }' 3
check_go infer_for_step 'func main() int { x := 1; s := 0; for i := 0; i < 2; i += x { x := 3; s += x }; return s }' 6
check_go infer_for_saved_step 'func main() int { s := 0; for i := 0; i < 1 << 33; i += 1 << 32 { y := 1 << 31; if y <= 0 { return 91 }; s++; if s > 2 { return 99 } }; return s }' 2
check_go infer_for_nested 'func main() int { s := 0; for i := 0; i < 2; i++ { for i := 0; i < 2; i++ { i := i + 1; s += i }; s += i }; return s }' 7
check_refuse_rc go_for_duplicate 61 'duplicate declaration' 'func main() int { for i := 0; i < 2; i++ { i := 5; i := 6; return i }; return 0 }' --mode go --emit-om2
check_refuse_rc go_for_expired 61 'unknown identifier' 'func main() int { for i := 0; i < 2; i++ { i := 5; if i == 5 { break } }; return i }' --mode go --target a64linux
check_refuse_rc go_for_expired_om2 61 'unknown identifier' 'func main() int { for i := 0; i < 2; i++ { }; return i }' --mode go --emit-om2

# Go fixed-width arithmetic. Compare with the host Go toolchain when installed.
check_go wrap_add 'func main() int { var a int32 = 2147483647; a = a + 1; if a == -2147483648 { return 11 }; return 22 }' 11
check_go wrap_sub 'func main() int { var a int32 = -2147483648; a -= 1; if a == 2147483647 { return 11 }; return 22 }' 11
check_go wrap_lhs 'func main() int { var a int32 = 2147483647; if 1 + a == -2147483648 { return 11 }; return 22 }' 11
check_go wrap_inc 'func main() int { var a int32 = 2147483647; a++; if a == -2147483648 { return 11 }; return 22 }' 11
check_go wrap_negative 'func main() int { var a int32 = -2147483648; if a + -1 == 2147483647 { return 11 }; return 22 }' 11
check_go shift_width 'func main() int { var x uint64 = 1; var y uint64 = x << 64; return int(y & 255) }' 0
check_go shift_var 'func sh(n uint32) uint32 { var x uint32 = 1; return x << n }\nfunc main() int { return int(sh(32) & 255) }' 0
check_go shift_wide_count 'func sh(n uint64) uint32 { var x uint32 = 15; return x >> n }\nfunc main() int { return int(sh(4294967296)) }' 0
check_go shift_below_width 'func main() int { var x uint32 = 1; var n uint32 = 31; if x << n == 2147483648 { return 11 }; return 22 }' 11
check_go shift_wide_right 'func main() int { var x uint64 = 127; var n int32 = 65; return int(x >> n) }' 0
check_go shift_inferred 'func main() int { x := 64; return 1 << x }' 0
check_go shift_signed_right 'func main() int { x := 1; x -= 2; n := 64; return 8 + (x >> n) }' 7
check_go shift_i32 'func main() int { var x int32 = -2; n := 32; return 8 + int(x >> n) }' 7
check_go shift_i32_left 'func main() int { var x int32 = 1; n := 32; return int(x << n) }' 0
check_go shift_int_width 'func main() int { var x int = 1; x = x << 32; if x == 0 { return 7 }; return 8 }' 8
check_go shift_count_width 'func main() int { var n uint32 = 40; x := 1 << n; if x > 0 { return 7 }; return 8 }' 7
check_go shift_signbit 'func main() int { x := 1; n := 63; if x << n < 0 { return 7 }; return 8 }' 7
check_go shift_zero 'func main() int { x := 0; return 7 << x }' 7
check_go shift_collision 'func u_gl64s(n int) int { return n + 1 }\nfunc main() int { n := 64; return u_gl64s(6) + (1 << n) }' 7
check_go shift_typed_uint 'func main() int { n := 63; var x uint64 = 1 << n; if x > 0 { return 7 }; return 8 }' 7
check_go shift_narrow 'func main() int { var n uint64 = 33; var x int32 = 1 << n; if x == 0 { return 7 }; return 8 }' 7
check_go shift_context_left 'func main() int { n := 32; var x int32 = 0; if 1 << n == x { return 7 }; return 8 }' 7
check_go shift_context_right 'func main() int { n := 31; var x int32 = -2147483648; if x == 1 << n { return 7 }; return 8 }' 7
check_go shift_context_or 'func main() int { n := 33; var x int32 = 1; if x | (1 << n) == 1 { return 7 }; return 8 }' 7
check_go shift_const_typed 'func main() int { var x uint64 = 1 << 63; if x > 0 { return 7 }; return 8 }' 7
check_go shift_cast_count 'func main() int { x := (1 << uint(70)) >> uint(70); if x == 1 { return 7 }; return 8 }' 7
check_go shift_const_name 'func main() int { const n = 1 << 63; var x uint64 = n; if x > 0 { return 7 }; return 8 }' 7
check_go shift_const_scope 'func main() int { const n = 1 << 62; x := 1 << 31; if x > 0 { const n = 1 << 40; if n != 1099511627776 { return 8 } }; if n == 4611686018427387904 { return 7 }; return 9 }' 7
check_go shift_runtime_count 'func main() int { y := uint64(63); x := 1 << y; if x < 0 { return 7 }; return 8 }' 7
check_go shift_const_typed_count 'func main() int { const n uint = 63; var x uint64 = 1 << n; if x > 0 { return 7 }; return 8 }' 7
check_go shift_const_operand 'func main() int { const x uint32 = 1; y := x << 31; y *= 2; if y == 0 { return 7 }; return 8 }' 7
check_go shift_typed_dynamic 'func main() int { y := 32; x := int32(1) << y; if x == 0 { return 7 }; return 8 }' 7
check_go const_reused 'func main() int { const k = -3; var a int8 = -2; var b int32 = 5; if a + k == -5 && b + k == 2 { return 7 }; return 8 }' 7
check_refuse_rc go_named_overflow 61 'overflows int' 'func main() int { const n = 63; x := 1 << n; return x }' --mode go --emit-om2
check_refuse_rc go_cast_overflow 61 'overflows int' 'func main() int { x := 1 << uint64(63); return x }' --mode go --emit-om2
check_refuse_rc go_const_count_overflow 61 'overflows int' 'func main() int { const n uint32 = 63; x := 1 << n; return x }' --mode go --emit-om2
check_refuse_rc go_width_overflow 61 'overflows' 'func main() int { x := int32(1) << 32; return int(x) }' --mode go --emit-om2
check_refuse_rc go_typed_const_overflow 61 'overflows' 'func main() int { const x uint8 = 256; return int(x) }' --mode go --emit-om2
check_refuse_rc go_unsigned_mismatch 61 'mismatched' 'func main() int { x := uint64(1); y := 1; if x == y {return 7}; return 8 }' --mode go --emit-om2
check_refuse_rc go_const_mutation 61 'immutable' 'func main() int { const n = 3; n++; return n }' --mode go --emit-om2
check_refuse_rc go_assign_sign 61 'overflows' 'func main() int { var x uint64 = -1; return int(x) }' --mode go --emit-om2
check_refuse_rc go_assign_narrow 61 'overflows' 'func main() int { x := uint8(2); x = 256; return int(x) }' --mode go --emit-om2
check_refuse_rc go_assign_mixed 61 'mismatched' 'func main() int { x := 1; var y uint64 = x; return int(y) }' --mode go --emit-om2
check_refuse_rc go_arg_range 61 'overflows' 'func f(x uint8) int { return int(x) }\nfunc main() int { return f(256) }' --mode go --emit-om2
check_refuse_rc go_arg_mixed 61 'mismatched' 'func f(x int32) int { return int(x) }\nfunc main() int { y := 1; return f(y) }' --mode go --emit-om2
check_refuse_rc go_ret_range 61 'overflows' 'func f() int32 { return 1 << 31 }\nfunc main() int { return int(f()) }' --mode go --emit-om2
check_refuse_rc go_ret_mixed 61 'mismatched' 'func f(x int) uint64 { return x }\nfunc main() int { return int(f(7)) }' --mode go --emit-om2
check_refuse_rc go_shift_left_width 61 'overflows' 'func main() int { n := 1; var x uint8 = 256 >> n; return int(x) }' --mode go --emit-om2
check_refuse_rc go_shift_left_sign 61 'overflows' 'func main() int { n := 1; var x uint8 = -1 << n; return int(x) }' --mode go --emit-om2
check_refuse_rc go_shift_neg_const 61 'shift count' 'func main() int { x := 1; const n int32 = -1; return x << n }' --mode go --emit-om2
check_refuse_rc go_shift_neg_cast 61 'shift count' 'func main() int { x := 1; return x >> int32(-1) }' --mode go --emit-om2
check_go assign_cast 'func main() int { x := -1; var y uint64 = uint64(x); if y > 0 { return 7 }; return 8 }' 7
check_go assign_neg_zero 'func main() int { var x uint64 = -0; if x == 0 { return 7 }; return 8 }' 7
check_go assign_arg 'func f(x int8) int { return int(x) + 10 }\nfunc main() int { const c = -3; return f(c) }' 7
check_go assign_ret 'func f(n int) uint64 { return 1 << n }\nfunc main() int { if f(63) >> 63 == 1 { return 7 }; return 8 }' 7
check_go assign_shift 'func main() int { n := 1; var x uint8 = 128 >> n; if x == 64 { return 7 }; return 8 }' 7
check_go assign_shift_signed 'func main() int { n := 1; var x int32 = -1 << n; if x == -2 { return 7 }; return 8 }' 7
check_go shift_nested_return 'func main() int { n := 32; return ((1 << n) >> n) + 6 }' 7
check_go shift_nested_cast 'func main() int { n := 40; if int32(((1 << n) + 1) >> n) == 0 { return 7 }; return 8 }' 7
check_go shift_nested_arg 'func f(x uint8) int { return int(x) + 6 }\nfunc main() int { n := 8; return f((1 << n) | 1) }' 7
check_go shift_nested_compare 'func main() int { n := 40; var x int32 = 0; if x == (1 << n) + 0 { return 7 }; return 8 }' 7
check_go shift_nested_count 'func main() int { n := 32; var y int32 = 1 << (1 << n); if y == 0 { return 7 }; return 8 }' 7
check_go shift_nested_neg 'func main() int { n := 8; var y int8 = -(1 << n); if y == 0 { return 7 }; return 8 }' 7
check_go shift_nested_add 'func main() int { n := 1; var x int32 = (1 << n) + 2147483647; if x == -2147483647 { return 7 }; return 8 }' 7
check_go const_typed_copy 'func main() int { const n int8 = -3; if false { x := n; if x > 0 { return 9 } }; y := n; if y == -3 { return 7 }; return 8 }' 7
check_go status_wide 'func main() int { return (1 << 32) + 7 }' 7
check_refuse_rc go_shift_runtime_const 61 '' 'func main() int { n := 3; const y = 1 << n; return y }' --mode go --emit-om2
check_refuse_rc go_shift_comparison_range 61 'overflows' 'func main() int { n := 1; if 9223372036854775808 >> n == 1 { return 7 }; return 8 }' --mode go --emit-om2
check_refuse_rc go_neg_typed_range 61 'overflows' 'func main() int { x := -int8(-128); return int(x) }' --mode go --emit-om2
check_refuse_rc go_bool_cast 61 'bool' 'func main() int { x := int(true); return x }' --mode go --emit-om2
check_refuse_rc go_bool_assign 61 'bool' 'func main() int { b := true; var x int = b; return x }' --mode go --emit-om2
check_refuse_rc go_shift_cond 61 'bool' 'func main() int { n := 1; if 1 << n { return 7 }; return 8 }' --mode go --emit-om2
check_go shift_cond_compare 'func main() int { n := 1; b := 1 << n == 2; if b { return 7 }; return 8 }' 7
check_go shift_const_chain 'func main() int { x := (1 << 63) >> 63; if x == 1 { return 7 }; return 8 }' 7
check_go shift_const_wide 'func main() int { x := (1 << 70) >> 70; if x == 1 { return 7 }; return 8 }' 7
check_go shift_const_right 'func main() int { x := 9223372036854775808 >> 1; if x == 4611686018427387904 { return 7 }; return 8 }' 7
check_go shift_const_sub 'func main() int { x := (1 << 63) - 1; if x == 9223372036854775807 { return 7 }; return 8 }' 7
check_go shift_const_min 'func main() int { x := -(1 << 63); if x < 0 && x / -1 == x { return 7 }; return 8 }' 7
check_go shift_const_max 'func main() int { var y uint64 = (1 << 64) - 1; y++; if y == 0 { return 7 }; return 8 }' 7
check_go shift_const_cmp 'func main() int { if 1 << 63 > 0 { return 7 }; return 8 }' 7
check_go shift_const_bits 'func main() int { x := ((1 << 63) | 1) >> 63; if x == 1 { return 7 }; return 8 }' 7
check_go shift_const_div 'func main() int { x := (1 << 63) / 2; if x == 4611686018427387904 { return 7 }; return 8 }' 7
check_go shift_const_rem 'func main() int { x := -((1 << 63) - 1) % 2; if x == -1 { return 7 }; return 8 }' 7
check_go shift_unsigned_assign 'func main() int { n := 1; var x uint64 = 9223372036854775808 >> n; if x == 4611686018427387904 { return 7 }; return 8 }' 7
check_go shift_unsigned_arg 'func f(x uint64) int { if x == 4611686018427387904 { return 7 }; return 8 }\nfunc main() int { n := 1; return f(9223372036854775808 >> n) }' 7
check_go shift_skipped 'func main() int { k := -1; if k >= 0 && 1 << k == 0 { return 8 }; return 7 }' 7
check_go infer_helper_names 'func u_gi64d(x int) int { return x + 1 }\nfunc main() int { u_hi64a := 12; return u_gi64d(u_hi64a / 2) }' 7
check_go infer_i8_step 'func main() int { var x int8 = 127; x++; if x == -128 { return 7 }; return 8 }' 7
check_go infer_i16_step 'func main() int { var x int16 = -32768; x--; if x == 32767 { return 7 }; return 8 }' 7
check_refuse_rc go_neg_const_overflow 61 'overflows int' 'func main() int { x := -9223372036854775809; return x }' --mode go --emit-om2
check_refuse_rc go_sum_overflow 61 'overflows int' 'func main() int { x := 9223372036854775807 + 1; return x }' --mode go --emit-om2
check_refuse_rc go_left_overflow 61 'overflows int' 'func main() int { n := 1; x := 9223372036854775808 >> n; return x }' --mode go --emit-om2
check_refuse_rc go_neg_shift_overflow 61 'overflows int' 'func main() int { x := (-1) << 64; return x }' --mode go --emit-om2
check_refuse_rc go_infer_const_overflow 61 'overflows int' 'func main() int { x := 1 << 63; return x }' --mode go --emit-om2
check_refuse_rc go_var_const_overflow 61 'overflows int' 'func main() int { var x = 9223372036854775808; return x }' --mode go --emit-om2
check_refuse_rc go_for_const_overflow 61 'overflows int' 'func main() int { for x := 1 << 64; x > 0; x-- { return 1 }; return 0 }' --mode go --emit-om2
check_go shift_signed_negative 'func main() int { n := 64; x := -3; return 8 + (x >> n) }' 7
check_prog go_shift_negative_dynamic go 'func main() int { x := -1; return 1 << x }' 105
check_refuse_rc go_neg_shift 61 '' 'func main() int { var x uint32 = 1; return int(x << -1) }' --mode go --target rv64
check_prog go_negative_count_trap go 'func sh(n int32) uint32 { var x uint32 = 1; return x << n }\nfunc main() int { return int(sh(-1)) }' 105

# Rust shadowing and typed negation across the same three native targets.
if [ -x "$RUSTC_BIN" ]; then
  printf 'fn main() { let x: i64 = 1; if true { let x: i64 = 5; let y = x + 1; if y != 6 { std::process::exit(99); } } std::process::exit(x as i32); }\n' > "$TMP/rs_if_ref.rs"
  timeout 30 "$RUSTC_BIN" -o "$TMP/rs_if_ref" "$TMP/rs_if_ref.rs"
  set +e
  "$TMP/rs_if_ref"
  rs_want=$?
  set -e
  printf 'fn main() -> i64 { let x: i64 = 1; if true { let x: i64 = 5; let y = x + 1; if y != 6 { return 99; } } return x; }\n' > "$TMP/rs_if.rs"
  timeout 30 "$OMC" --mode rust --target a64linux --out "$TMP/rs_if.a64" < "$TMP/rs_if.rs"
  chmod 755 "$TMP/rs_if.a64"
  set +e
  "$TMP/rs_if.a64"
  rs_got=$?
  set -e
  if [ "$rs_got" = "$rs_want" ]; then
    pass_case "rust_if_shadow [a64linux] rustc=$rs_want"
  else
    fail_case "rust_if_shadow [a64linux] got=$rs_got rustc=$rs_want"
  fi
fi
check_prog rs_bang_i32 rust 'fn f(x: i32) -> i32 { return (!x) + 10; } fn main() -> i32 { return f(5); }' 4
check_prog rs_bang_u32 rust 'fn f(x: u32) -> u32 { return !x; } fn main() -> i32 { if f(5) == 4294967290 { return 11; } return 22; }' 11
check_prog rs_bang_u64 rust 'fn f(x: u64) -> u64 { return !x; } fn main() -> i32 { if f(0) > 4294967295 { return 11; } return 22; }' 11
check_prog rs_bang_bool rust 'fn f(x: bool) -> bool { return !x; } fn main() -> i32 { if f(false) && !f(true) { return 11; } return 22; }' 11
check_prog rs_range_outer rust 'fn main() -> i32 { let i: u64 = 9; for i in 0..3 { let _y: u64 = i; } return i as i32; }' 9
check_prog rs_range_bounds rust 'fn main() -> i32 { let i: u64 = 3; let mut s: u64 = 0; for i in 0..i { s += i; } return (s + i) as i32; }' 6
check_prog rs_nested_range rust 'fn main() -> i32 { let mut s: u64 = 0; for i in 0..3 { for i in 0..2 { s += i; } s += i; } return s as i32; }' 6
check_prog rs_body_shadow rust 'fn main() -> i32 { let mut s: u64 = 0; for i in 0..3 { let i: u64 = i + 10; s += i; } return s as i32; }' 33
check_prog rs_signed_range rust 'fn main() -> i32 { let mut s: i32 = 0; for i in -2..2 { s += i; } return s + 10; }' 8
check_prog rs_range_max rust 'fn main() -> i32 { let endval: u64 = 18446744073709551615; let mut n: i32 = 0; for i in endval..=endval { n += 1; if n > 1 { return 99; } } return n; }' 1
check_prog rs_range_control rust 'fn main() -> i32 { let i: u64 = 9; let mut s: u64 = 0; for i in 0..=5 { if i == 1 { continue; } if i == 4 { break; } s += i; } return (s + i) as i32; }' 14
check_prog rs_bang_wide rust 'fn flip() -> u64 { return !4294967296; } fn main() -> i32 { if flip() == 18446744069414584319 { return 11; } return 22; }' 11
check_prog rs_range_signed_max rust 'fn main() -> i32 { let m: i64 = 9223372036854775807; let mut n: i32 = 0; for i in m..=m { n += 1; if n > 1 { return 99; } } return n; }' 1
check_prog rs_range_empty rust 'fn main() -> i32 { let mut n: i32 = 0; for i in 3..=1 { n += 1; } return n; }' 0
check_prog rs_bang_narrow rust 'fn main() -> i32 { let x: u8 = !0; return x as i32; }' 255
check_refuse_rc rs_mixed_bounds 61 'unsupported' 'fn main() -> i32 { let x: u64 = 18446744073709551615; let y: i64 = 1; for i in x..y { return 11; } return 22; }' --mode rust --target a64linux
check_refuse_rc rs_range_leak 61 'undeclared' 'fn main() -> i32 { for i in 0..3 {} return i as i32; }' --mode rust --target rv64
check_refuse_rc rs_range_mut 61 'immutable' 'fn main() -> i32 { for i in 0..3 { i = 7; } return 0; }' --mode rust --target rv64
check_refuse_rc rs_bang_float 61 '' 'fn main() -> i32 { let f: f64 = 1.0; if !f { return 2; } return 1; }' --mode rust --target a64linux
check_prog rs_same_blk_shadow rust 'fn main() -> i64 { let x: i64 = 1; let x: i64 = x + 5; return x; }\n' 6
check_prog rs_if_reassign rust 'fn main() -> i64 { let mut x: i64 = 1; if true { x = 5; x += 1; } return x; }\n' 6

echo "RV64_GO_GAPS pass=$PASS fail=$FAIL omc=$OMC"
[ "$FAIL" -eq 0 ]
