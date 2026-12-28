#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/uncol/test_uncol_dew.sh: Qualification suite for the pure seeded OM-2 Dew UNCOL front end.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
case "$(uname -sm)" in
  "Linux x86_64") host=x86linux; binary=omc-x86_64 ;;
  "Darwin arm64") host=a64macos; binary=omc-macos ;;
  "Linux aarch64") host=a64linux; binary=omc ;;
  *) echo "NOT_RUN unsupported host" >&2; exit 3 ;;
esac
OMC="${OMC:-$ROOT/seed/out/$binary}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/uncol_dew.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

pass() { printf "PASS: %s\n" "$1"; }
fail() { printf "FAIL: %s\n" "$1" >&2; exit 1; }

[ -x "$OMC" ] || fail "omc not found or not executable: $OMC"

# Compose standalone uncol_dew_cli from uncol_front.om + temp Dew-enabled CLI wrapper.
sed -e 's/text uc_t_m_ln "lean"/text uc_t_m_ln "lean"\ntext uc_t_m_dew "dew"/' \
    -e 's/ret UF_LANG_LEAN/ret UF_LANG_LEAN\n  end\n  if uc_t_eq u_al uc_t_m_dew\n    ret UF_LANG_DEW/' \
    "$ROOT/seed/uncol/uncol_cli_test.om" > "$TMP/cli.om"

(printf 'om2\n'; cat "$ROOT/seed/uncol/uncol_front.om" "$TMP/cli.om") | timeout 120 "$OMC" --target "$host" > "$TMP/uncol_dew_cli" 2>"$TMP/build.err" \
  || fail "failed to build uncol_dew_cli: $(cat "$TMP/build.err")"
chmod +x "$TMP/uncol_dew_cli"
CLI="$TMP/uncol_dew_cli"
pass "standalone uncol_dew_cli compiled cleanly"

# 1. --print-langs contains 12 lines (header + 11 languages, ending with dew).
"$CLI" --print-langs > "$TMP/langs.tsv" || fail "--print-langs failed"
[ "$(wc -l < "$TMP/langs.tsv")" -eq 12 ] || fail "--print-langs expected 12 lines, got $(wc -l < "$TMP/langs.tsv")"
tail -n 1 "$TMP/langs.tsv" | grep -q '^dew	braces	//' || fail "last row of --print-langs is not dew"
pass "--print-langs emits 12 lines with dew row"

# 2. Cross-language SEMANTIC_ID SHA-256 identity (mix & gcd).
for base in mix gcd; do
  ref=""
  for ext in c rs go zig dew; do
    mode="$ext"
    [ "$ext" = "rs" ] && mode="rust"
    "$CLI" --mode "$mode" < "$ROOT/examples/uncol/${base}.${ext}" > "$TMP/${base}.${ext}.om" 2>"$TMP/${base}.${ext}.err" \
      || fail "lowering ${base}.${ext} failed: $(cat "$TMP/${base}.${ext}.err")"
    h=$(sha256sum "$TMP/${base}.${ext}.om" | cut -d' ' -f1)
    if [ -z "$ref" ]; then
      ref="$h"
    elif [ "$h" != "$ref" ]; then
      fail "SEMANTIC_ID mismatch for ${base}.${ext}: got=$h expect=$ref"
    fi
  done
  pass "${base}.dew SEMANTIC_ID matches c/rs/go/zig ($ref)"
done

# 3. Positive runtime controls (compiled via seed/out/omc).
run_pos() {
  name="$1"
  expect="$2"
  src_file="$3"
  "$CLI" --mode dew < "$src_file" > "$TMP/${name}.om" 2>"$TMP/${name}.err" \
    || fail "pos $name lower failed: $(cat "$TMP/${name}.err")"
  timeout 30 "$OMC" --target "$host" < "$TMP/${name}.om" > "$TMP/${name}.bin" 2>"$TMP/${name}.omc.err" \
    || fail "pos $name omc failed: $(cat "$TMP/${name}.omc.err")"
  chmod +x "$TMP/${name}.bin"
  set +e
  "$TMP/${name}.bin"
  got=$?
  set -e
  [ "$got" -eq "$expect" ] || fail "pos $name exit=$got expected=$expect"
  pass "pos $name exit=$got"
}

run_pos ex_hello 42 "$ROOT/examples/uncol/hello.dew"
run_pos ex_fib 55 "$ROOT/examples/uncol/fib.dew"
run_pos ex_gcd 21 "$ROOT/examples/uncol/gcd.dew"
run_pos ex_mix 241 "$ROOT/examples/uncol/mix.dew"

inline_pos() {
  name="$1"
  expect="$2"
  shift 2
  printf "%s\n" "$*" > "$TMP/${name}.dew"
  run_pos "$name" "$expect" "$TMP/${name}.dew"
}

inline_pos u32_add_wrap 9 'pub fn main() -> U32 { let v: U32 = 4294967295u32 + 10u32; guard v == 9u32 return v; return 99u32 }'
inline_pos u32_sub_wrap 251 'pub fn main() -> U32 { let v: U32 = 0u32 - 5u32; guard v == 4294967291u32 return v; return 99u32 }'
inline_pos u32_mul_wrap 7 'pub fn main() -> U32 { let v: U32 = (65536u32 * 65536u32) + 7u32; guard v == 7u32 return v; return 99u32 }'
inline_pos u64_wrap 17 'pub fn main() -> U64 {
    let a: U64 = 18446744073709551615u64
    let b: U64 = a + 3u64
    let c: U64 = 0u64 - 1u64
    let d: U64 = 4294967296u64 * 4294967296u64
    b + (c & 15u64) + d
}'
inline_pos u32_shift_mask 55 'pub fn main() -> U32 { (5u32 << 32u32) * 10u32 + (10u32 >> 33u32) }'
inline_pos u64_shift_mask 77 'pub fn main() -> U64 { (7u64 << 64u64) * 10u64 + ((7u64 << 1u64) >> 65u64) }'
inline_pos guard_ret 124 'pub fn f(x: U32) -> U32 {
    guard x < 10u32 return x + 100u32
    x + 1u32
}
pub fn main() -> U32 { f(3u32) + f(20u32) }'
inline_pos guard_blk 124 'pub fn f(x: U32) -> U32 {
    guard x < 10u32 { return x + 100u32 }
    x + 1u32
}
pub fn main() -> U32 { f(3u32) + f(20u32) }'
inline_pos tail_and_explicit 26 'local fn tail_ret(x: U32) -> U32 { x * 3u32 }
fn explicit_ret(x: U32) -> U32 { return x + 9u32 }
pub fn main() -> U32 { tail_ret(4u32) + explicit_ret(5u32) }'
inline_pos contracts_erased 42 'pub fn add_checked(a: U32, b: U32) -> U32 {
    requires a < 100u32 && b < 100u32;
    returns (r => r >= a && r >= b);
    prove a + b >= a by ring;
    a + b
}
pub fn main() -> U32 { add_checked(20u32, 22u32) }'
inline_pos top_erased_all 42 'spec fn double_spec(x: U32) -> U32 { x + x }
lemma add_comm(x: U32, y: U32) { prove x + y == y + x by ring }
proof "sanity" { let z: U32 = 1u32 + 1u32 }
test "check 42" { let a: U32 = 42u32 }
pub fn main() -> U32 { 42u32 }'
inline_pos suffixes_hex_bin 45 'pub fn main() -> U32 {
    let a: U8 = 0x10u8
    let b: U16 = 0b1010u16
    let c: I8 = 3i8
    let d: I16 = 4i16
    let e: I32 = 5i32
    let f: I64 = 6i64
    let g: USize = 1usize
    let h: ISize = 0isize
    return 45u32
}'
inline_pos while_var_break_cont 10 'pub fn main() -> U32 {
    var i: U32 = 0u32
    var s: U32 = 0u32
    while i < 10u32 {
        i = i + 1u32
        if i == 5u32 { continue }
        if i == 8u32 { break }
        s = s + 2u32
    }
    return 10u32
}'

# 4. Negative controls (must fail closed with rc=61, 0 stdout bytes, line number in stderr).
run_neg() {
  name="$1"
  src="$2"
  printf "%s\n" "$src" > "$TMP/neg_${name}.dew"
  set +e
  "$CLI" --mode dew < "$TMP/neg_${name}.dew" > "$TMP/neg_${name}.out" 2>"$TMP/neg_${name}.err"
  rc=$?
  set -e
  [ "$rc" -eq 61 ] || fail "neg $name expected rc=61 got=$rc stderr=$(cat "$TMP/neg_${name}.err")"
  [ ! -s "$TMP/neg_${name}.out" ] || fail "neg $name produced non-empty stdout"
  grep -q 'uncol: line [0-9]' "$TMP/neg_${name}.err" || fail "neg $name missing line number in stderr: $(cat "$TMP/neg_${name}.err")"
  pass "neg $name rc=61"
}

run_neg struct_decl 'struct Point { x: U32 }'
run_neg enum_decl 'enum Color { Red }'
run_neg array_type 'pub fn main(a: Array<U32>) -> U32 { 0u32 }'
run_neg extern_fn 'extern fn foo() -> U32;'
run_neg spawn_kw 'pub fn main() -> U32 { spawn 0u32 }'
run_neg pointer_param 'pub fn main(p: *U32) -> U32 { 0u32 }'
run_neg unclosed_test 'test "broken" { let x: U32 = 1u32'
run_neg bad_test_hdr 'test 123 { }'
run_neg unclosed_proof 'proof "broken" { let x: U32 = 1u32'
run_neg bad_lemma_hdr 'lemma bad { }'
run_neg bad_spec_hdr 'spec bad() -> U32 { 0u32 }'
run_neg empty_requires 'pub fn main() -> U32 { requires ; 0u32 }'
run_neg bad_returns_no_paren 'pub fn main() -> U32 { returns r >= 0; 0u32 }'
run_neg bad_returns_no_arrow 'pub fn main() -> U32 { returns (r >= 0); 0u32 }'
run_neg bad_prove_trailing_op 'pub fn main() -> U32 { prove 1u32 + ; 0u32 }'
run_neg bad_guard_no_ret 'pub fn main() -> U32 { guard true 0u32 }'
run_neg banned_in_test 'test "x" { struct S { a: U32 } }'
run_neg mutate_let 'pub fn main() -> U32 { let x: U32 = 1u32; x = 2u32; x }'
run_neg empty_input ''

inline_pos dew_forward 42 'pub fn main() -> U32 { BASE + DELTA }
const BASE: U32 = 0x00_20
const DELTA: U32 = 10u32'
inline_pos dew_shadow 12 'const N: U32 = 11
pub fn main() -> U32 { let N: U32 = 12u32; N }'
run_neg const_dup 'const X: U32 = 1; const X: U32 = 2; pub fn main() -> U32 { X }'
run_neg const_width 'const X: U32 = 4294967296; pub fn main() -> U32 { X }'
run_neg const_suffix 'const X: U32 = 1u64; pub fn main() -> U32 { X }'
run_neg const_overflow 'const X: U64 = 18446744073709551616; pub fn main() -> U64 { X }'

# These errors must be diagnosed by Dew before the process exit conversion.
run_neg immutable_param 'pub fn f(a: U64) -> U64 { a = 3u64; return a }'
run_neg immutable_update 'pub fn f(a: U64) -> U64 { a += 1u64; a }'
run_neg return_width 'pub fn main() -> I32 { let n: U64 = 7u64; return (n & 255) }'
run_neg tail_width 'fn f(v: U64) -> U64 { v } pub fn main() -> I32 { f(7) }'
run_neg ret_int_as_bool 'fn f() -> Bool { return 42 } pub fn main() -> I32 { if f() { return 1 } else { return 0 } }'
inline_pos mutable_shadow 21 'fn f(a: U64) -> U64 { var a: U64 = a; a = a + 1u64; a }
pub fn main() -> U64 { f(20) }'
inline_pos var_shadow_expr 22 'fn f(a: U64) -> U64 { var a: U64 = a + 1u64; a = a + 1u64; a }
pub fn main() -> U64 { f(20) }'
run_neg let_shadow_mut 'fn f(a: U64) -> U64 { let a: U64 = a; a = 2u64; a } pub fn main() -> U64 { f(1) }'
run_neg var_shadow_badty 'fn f(a: U64) -> U32 { var a: U32 = a; a } pub fn main() -> U32 { f(20) }'
run_neg var_shadow_init_badty 'fn f(a: U64) -> U64 { var a: U64 = 1u32; a } pub fn main() -> U64 { f(20) }'

# Verify the actual driver. No fallback to the native parser on backend errors.
for bad in 'relative' "$TMP/missing-backend"; do
  if "$OMC" --mode dew --dew-backend "$bad" --target "$host" "$ROOT/examples/uncol/hello.dew" > "$TMP/rejected" 2>"$TMP/err"; then
    fail "unexpected success for backend $bad"
  fi
  [ ! -s "$TMP/rejected" ] || fail "unexpected output on backend error"
done
pass "backend selection fails closed"

# Verify mock backend argv packet order, flexible flag ordering, stdin (0-file) mode, and negative flags.
cat > "$TMP/mock_dew.sh" <<'MOCK_EOF'
#!/bin/sh
printf 'ARGC=%s\n' "$#"
for a in "$@"; do
  printf 'ARG=%s\n' "$a"
done
if [ "$#" -eq 4 ]; then
  printf 'STDIN='
  cat
fi
MOCK_EOF
chmod +x "$TMP/mock_dew.sh"
if [ "$host" = "x86linux" ] || [ "$host" = "a64linux" ]; then
  "$OMC" --mode dew --dew-backend "$TMP/mock_dew.sh" --target x86linux a.dew b.dew > "$TMP/pkt1.out" 2>"$TMP/pkt1.err"
  grep -q '^omc: using explicit upstream Dew backend' "$TMP/pkt1.err" || fail "missing backend notice"
  printf 'ARGC=6\nARG=--target\nARG=x86_64\nARG=--os\nARG=linux\nARG=a.dew\nARG=b.dew\n' > "$TMP/pkt1.exp"
  cmp "$TMP/pkt1.exp" "$TMP/pkt1.out" || fail "unexpected x86linux backend packet"

  "$OMC" --target a64linux --dew-backend "$TMP/mock_dew.sh" --mode dew a.dew b.dew > "$TMP/pkt2.out" 2>"$TMP/pkt2.err"
  printf 'ARGC=6\nARG=--target\nARG=aarch64\nARG=--os\nARG=linux\nARG=a.dew\nARG=b.dew\n' > "$TMP/pkt2.exp"
  cmp "$TMP/pkt2.exp" "$TMP/pkt2.out" || fail "unexpected reordered a64linux backend packet"

  printf 'hello-stdin' | "$OMC" --dew-backend "$TMP/mock_dew.sh" --mode dew --target x86linux > "$TMP/pkt0.out" 2>"$TMP/pkt0.err"
  printf 'ARGC=4\nARG=--target\nARG=x86_64\nARG=--os\nARG=linux\nSTDIN=hello-stdin' > "$TMP/pkt0.exp"
  cmp "$TMP/pkt0.exp" "$TMP/pkt0.out" || fail "unexpected 0-file stdin backend packet"

  for bad_case in \
    "--mode dew --dew-backend $TMP/mock_dew.sh --target $host -bad.dew" \
    "--mode dew --dew-backend $TMP/mock_dew.sh --target $host @bad.dew" \
    "--mode c --dew-backend $TMP/mock_dew.sh --target $host a.dew" \
    "--mode dew --dew-backend $TMP/mock_dew.sh --target a64macos a.dew" \
    "--mode dew --dew-backend $TMP/mock_dew.sh --target $host --target $host a.dew" \
    "--dew-backend $TMP/mock_dew.sh --target $host a.dew" \
    "--mode dew --dew-backend $TMP/mock_dew.sh a.dew"
  do
    # shellcheck disable=SC2086
    if "$OMC" $bad_case > "$TMP/badpkt.out" 2>"$TMP/badpkt.err"; then
      fail "accepted invalid backend invocation: $bad_case"
    fi
    [ ! -s "$TMP/badpkt.out" ] || fail "invalid backend invocation emitted stdout: $bad_case"
  done
  pass "Dew backend argv packet, flag order, stdin mode, and fail-closed refusals"
fi

# Verify non-Linux stub composition and refusal behavior.
if [ -f "$ROOT/seed/omc/uni/uni_dew_stub.om" ]; then
  grep -q 'raw-nonlinux seed/omc/uni/uni_dew_stub.om' "$ROOT/seed/omc/uni/omc-uni.units" || fail "missing raw-nonlinux stub entry"
  cat > "$TMP/stub_test.om" <<'STUB_EOF'
om2
fn uc_fail u_m view uchar * to ulong
  u_w = write 2 u_m 0 len u_m
  ret 2
end
STUB_EOF
  cat "$ROOT/seed/omc/uni/uni_dew_stub.om" >> "$TMP/stub_test.om"
  cat >> "$TMP/stub_test.om" <<'STUB_EOF'
fn main to int
  ret udw_exec
end
STUB_EOF
  "$OMC" --target "$host" --out "$TMP/stub_bin" < "$TMP/stub_test.om"
  chmod +x "$TMP/stub_bin"
  stub_rc=0
  "$TMP/stub_bin" > "$TMP/stub.out" 2>"$TMP/stub.err" || stub_rc=$?
  [ "$stub_rc" -eq 2 ] || fail "non-Linux stub expected rc=2 got=$stub_rc"
  [ ! -s "$TMP/stub.out" ] || fail "non-Linux stub emitted stdout"
  grep -q 'requires a Linux host' "$TMP/stub.err" || fail "non-Linux stub missing error text"
  pass "non-Linux uni_dew_stub refusal path"
fi

# The driver must preserve every file, including the first one without a final LF.
printf '%s' 'const BASE: U32 = 40 // end' > "$TMP/base.dew"
printf '%s\n' 'pub fn main() -> U32 { BASE + 2u32 }' > "$TMP/use.dew"
"$OMC" --target "$host" "$TMP/base.dew" "$TMP/use.dew" --out "$TMP/forward"
"$OMC" --target "$host" --mode dew "$TMP/use.dew" "$TMP/base.dew" --out "$TMP/reverse"
cmp "$TMP/forward" "$TMP/reverse" || fail "file order changed constant result"
rc=0
"$TMP/forward" || rc=$?
[ "$rc" -eq 42 ] || fail "multiple input files returned $rc"
if "$OMC" --target "$host" "$TMP/base.dew" "$TMP/missing.dew" "$TMP/use.dew" > "$TMP/missing.out" 2> "$TMP/missing.err"; then
  fail "missing input silently ignored"
fi
[ ! -s "$TMP/missing.out" ] || fail "partial output on missing input"
pass "Dew module file order, boundary and missing file"

# Exercise >256 CLI arguments against the widened arg loop bound in uni_cli.om.
mkdir -p "$TMP/many"
set --
i=1
while [ "$i" -le 260 ]; do
  printf 'const K%03d: U32 = 1\n' "$i" > "$TMP/many/k$(printf '%03d' "$i").dew"
  set -- "$@" "$TMP/many/k$(printf '%03d' "$i").dew"
  i=$((i + 1))
done
printf 'pub fn main() -> U32 { K001 + K130 + K260 + 39u32 }\n' > "$TMP/many/main.dew"
"$OMC" --target "$host" "$@" "$TMP/many/main.dew" --out "$TMP/many_bin"
rc=0
"$TMP/many_bin" || rc=$?
[ "$rc" -eq 42 ] || fail ">256 CLI dew files returned $rc"
pass "Dew >256 CLI files (261 inputs) exit=42"

# 5. omega-inspector --strict check on seed/uncol/uncol_front.om
if command -v omega-inspector >/dev/null 2>&1; then
  omega-inspector scan --strict "$ROOT/seed/uncol/uncol_front.om" || fail "omega-inspector scan --strict failed"
  pass "omega-inspector scan --strict seed/uncol/uncol_front.om"
else
  fail "omega-inspector not found in PATH"
fi

echo "ALL DEW UNCOL TESTS PASSED"
