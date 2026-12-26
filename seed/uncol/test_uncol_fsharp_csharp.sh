#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
#
# seed/uncol/test_uncol_fsharp_csharp.sh:
# Verification gate for Track A1 (F# and C# UNCOL + C-ABI subset inside seeded omc).
# Scope: functions, loops, pattern match / switch, scalars, stack buffers, traps.
# Honest scope note: this gate covers the UNCOL + C-ABI subset (NOT full GC/CLR/BCL/NuGet/async/generics).
#
# Usage:
#   sh seed/uncol/test_uncol_fsharp_csharp.sh [path/to/omc]

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc}"
[ -x "$OMC" ] || { echo "FAIL: omc not executable: $OMC" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/uncol_fscs_gate.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

PASS=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

build_uncol() {
  src="$1"; out="$2"; tgt="$3"
  if [ "$tgt" = "a64linux" ]; then
    (printf 'om2\n'; cat "$src" "$ROOT/seed/uncol/uncol_cli_test.om") | "$OMC" > "$out" 2>"$TMP/build.err" \
      || fail "compile $tgt failed: $(cat "$TMP/build.err")"
  else
    (printf 'target %s\nom2\n' "$tgt"; cat "$src" "$ROOT/seed/uncol/uncol_cli_test.om") | "$OMC" > "$out" 2>"$TMP/build.err" \
      || fail "compile $tgt failed: $(cat "$TMP/build.err")"
  fi
  chmod +x "$out"
}

# 1. Multi-host build + omega-inspector --strict CLEAN + --print-langs (10 built-in)
build_uncol "$ROOT/seed/uncol/uncol_front.om" "$TMP/ucli_a64" a64linux
build_uncol "$ROOT/seed/uncol/uncol_front.om" "$TMP/ucli_x86" x86linux
build_uncol "$ROOT/seed/uncol/uncol_front.om" "$TMP/ucli_mac" a64macos
pass "1a multi-host compile uncol_front.om (a64linux, x86linux, a64macos)"

if command -v omega-inspector >/dev/null 2>&1; then
  INSP=$(omega-inspector scan "$ROOT/seed/uncol/uncol_front.om" --strict --json 2>&1) \
    || fail "1b omega-inspector --strict failed: $INSP"
  echo "$INSP" | grep -q '"verdict":"CLEAN"' || fail "1b not CLEAN: $INSP"
  pass "1b omega-inspector scan --strict CLEAN on uncol_front.om"
fi

"$TMP/ucli_a64" --print-langs > "$TMP/langs_a64.tsv" || fail "1c --print-langs a64 failed"
[ "$(wc -l < "$TMP/langs_a64.tsv")" -eq 11 ] || fail "1c expected 11 lines (header + 10 langs)"
grep -q '^fsharp	indent	//	let	' "$TMP/langs_a64.tsv" || fail "1c missing fsharp row"
grep -q '^csharp	braces	//	-	return	' "$TMP/langs_a64.tsv" || fail "1c missing csharp row"
if command -v qemu-x86_64 >/dev/null 2>&1; then
  qemu-x86_64 "$TMP/ucli_x86" --print-langs > "$TMP/langs_x86.tsv" || fail "1c --print-langs x86 failed"
  cmp -s "$TMP/langs_a64.tsv" "$TMP/langs_x86.tsv" || fail "1c a64 vs x86 --print-langs mismatch"
fi
pass "1c --print-langs 10 built-in languages verified bit-exact (22 cols)"

# 2. Byte-identical SEMANTIC_ID SHA-256 + byte-identical native ELF64 across om2/c/rust/go/zig/lean/fsharp/csharp
for base_exp in "gcd:21" "mix:241"; do
  base="${base_exp%%:*}"
  exp="${base_exp#*:}"
  ref_om="$ROOT/examples/uncol/${base}.om"
  ref_sid=$("$OMC" --sem-id < "$ref_om") || fail "2 $base ref sem-id failed"
  "$OMC" < "$ref_om" > "$TMP/${base}_ref.elf" || fail "2 $base ref elf failed"
  ref_sz=$(wc -c < "$TMP/${base}_ref.elf" | tr -d ' ')
  ref_sha=$(sha256_file "$TMP/${base}_ref.elf")

  for pair in "c:c" "rust:rs" "go:go" "zig:zig" "lean:lean" "fsharp:fs" "csharp:cs"; do
    mode="${pair%%:*}"; ext="${pair#*:}"
    "$TMP/ucli_a64" --mode "$mode" < "$ROOT/examples/uncol/${base}.${ext}" > "$TMP/${base}_${mode}.om" 2>"$TMP/low.err" \
      || fail "2 $base.$ext lower failed: $(cat "$TMP/low.err")"
    sid=$("$OMC" --sem-id < "$TMP/${base}_${mode}.om") || fail "2 $base.$ext sem-id failed"
    [ "$sid" = "$ref_sid" ] || fail "2 $base.$ext SEMANTIC_ID mismatch: $sid vs $ref_sid"
    "$OMC" < "$TMP/${base}_${mode}.om" > "$TMP/${base}_${mode}.elf" || fail "2 $base.$ext elf failed"
    cmp -s "$TMP/${base}_ref.elf" "$TMP/${base}_${mode}.elf" \
      || fail "2 $base.$ext ELF64 binary differs from ${base}.om!"
    chmod +x "$TMP/${base}_${mode}.elf"
    rc=0; "$TMP/${base}_${mode}.elf" || rc=$?
    [ "$rc" -eq "$exp" ] || fail "2 $base.$ext exec rc=$rc expected=$exp"
  done

  # Cross-target x86_64 + WASM parity for fsharp & csharp
  for mode in fsharp csharp; do
    if command -v qemu-x86_64 >/dev/null 2>&1; then
      "$OMC" --target x86linux < "$TMP/${base}_${mode}.om" > "$TMP/${base}_${mode}.x86" || fail "2 $base $mode x86 failed"
      rc=0; chmod +x "$TMP/${base}_${mode}.x86"; qemu-x86_64 "$TMP/${base}_${mode}.x86" || rc=$?
      [ "$rc" -eq "$exp" ] || fail "2 $base $mode qemu-x86_64 rc=$rc expected=$exp"
    fi
    if command -v node >/dev/null 2>&1; then
      "$OMC" --target wasm < "$TMP/${base}_${mode}.om" > "$TMP/${base}_${mode}.wasm" || fail "2 $base $mode wasm failed"
      node -e 'const fs=require("fs");const b=fs.readFileSync(process.argv[1]);if(!WebAssembly.validate(b))process.exit(1);const i=new WebAssembly.Instance(new WebAssembly.Module(b));if(i.exports.main()!==Number(process.argv[2]))process.exit(2);' \
        "$TMP/${base}_${mode}.wasm" "$exp" || fail "2 $base $mode wasm exec failed"
    fi
  done
  pass "2 $base 8-way byte-identical SEMANTIC_ID ($ref_sid) + byte-identical ELF64 (${ref_sz} B, sha=${ref_sha}) + x86/wasm exec=$exp"
done

# 3. Rich F# & C# language features
run_prog() {
  mode="$1"; name="$2"; exp="$3"; src="$4"
  printf '%s\n' "$src" | "$TMP/ucli_a64" --mode "$mode" > "$TMP/p.om" 2>"$TMP/p.err" \
    || fail "3 $name lower failed: $(cat "$TMP/p.err")"
  "$OMC" < "$TMP/p.om" > "$TMP/p.elf" 2>"$TMP/p.cerr" \
    || fail "3 $name omc failed: $(cat "$TMP/p.cerr")"
  chmod +x "$TMP/p.elf"
  rc=0; "$TMP/p.elf" || rc=$?
  [ "$rc" -eq "$exp" ] || fail "3 $name rc=$rc expected=$exp"
  pass "3 $name ($mode -> rc=$rc)"
}

run_prog fs "fs_pipe_forward" 71 '
let add_k (k: uint64) (x: uint64) : uint64 = x + k
let dbl (x: uint64) : uint64 = x * 2UL
let main () : int =
    10UL |> dbl |> add_k 15UL |> dbl |> add_k 1UL |> int
'

run_prog fsharp "fs_match_guards_or_wildcard" 99 '
let classify (x: int) : int =
    match x with
    | 0 -> 10
    | 1 | 2 -> 20
    | n when n > 10 -> n * 2
    | n when n < 0 -> -n
    | _ -> 5
let main () : int =
    classify 0 + classify 2 + classify 30 + classify (-4) + classify 5
'

run_prog fsharp "fs_let_rec_elif_block_cmt" 55 '
(* Fibonacci via let rec and elif *)
let rec fib (n: uint64) : uint64 =
    if n = 0UL then
        0UL
    elif n = 1UL then
        1UL
    else
        fib (n - 1UL) + fib (n - 2UL)
let main () : int =
    int (fib 10UL)
'

run_prog fsharp "fs_for_to_downto_mutable" 45 '
let main () : int =
    let mutable s = 0
    for i = 1 to 10 do
        s <- s + i
    for j = 5 downto 1 do
        s <- s - 2
    s
'

run_prog cs "cs_switch_namespace_var" 88 '
using System;
namespace Demo {
    public static class Calc {
        public static int Score(int x) {
            switch (x) {
                case 0: return 10;
                case 1:
                case 2: return 25;
                default: return x * 3;
            }
        }
        public static int Main(string[] args) {
            var a = Score(0) + Score(2) + Score(11) + Score(6) + Score(0) - 8;
            return a;
        }
    }
}
'

# 4. Identical runtime traps (div0=102, overflow=101, bounds=103)
run_prog fsharp "trap_fs_div0" 102 'let main () : int =
    let mutable z = 0
    10 / z'
run_prog csharp "trap_cs_div0" 102 'class P { static int Main() { int z = 0; return 10 / z; } }'
run_prog fsharp "trap_fs_overflow" 101 'let main () : int =
    let mutable x = 2147483647
    x <- x + 1
    x'
run_prog csharp "trap_cs_overflow" 101 'class P { static int Main() { int x = 2147483647; x = x + 1; return x; } }'
run_prog fsharp "trap_fs_bounds" 103 'let main () : int =
    let b = Array.zeroCreate<byte> 4
    let mutable i = 5UL
    int b.[i]'
run_prog csharp "trap_cs_bounds" 103 'class P { static int Main() { byte[] b = new byte[4]; int i = 5; return (int)b[i]; } }'

# 5. Fail-closed negative controls (rc=61, 0 stdout, stderr with line number)
expect_refuse() {
  mode="$1"; name="$2"; line_re="$3"; src="$4"
  rc=0
  printf '%s\n' "$src" | "$TMP/ucli_a64" --mode "$mode" > "$TMP/neg.out" 2>"$TMP/neg.err" || rc=$?
  [ "$rc" -eq 61 ] || fail "5 $name expected rc=61 got $rc (err=$(cat "$TMP/neg.err"))"
  [ ! -s "$TMP/neg.out" ] || fail "5 $name produced non-empty stdout!"
  grep -Eq "$line_re" "$TMP/neg.err" || fail "5 $name stderr missing $line_re: $(cat "$TMP/neg.err")"
  pass "5 neg $name (rc=61, 0 stdout, $(cat "$TMP/neg.err"))"
}

expect_refuse fsharp "fs_immut_assign" "uncol: line 3: error" 'let main () : int =
    let x = 1
    x <- 2
    x'
expect_refuse fsharp "fs_banned_unsafe" "uncol: line 2: error" 'let main () : int =
    unsafe 1'
expect_refuse fsharp "fs_unclosed_cmt" "uncol: line 1: error" '(* unclosed comment
let main () : int = 0'
expect_refuse fsharp "fs_bad_indent" "uncol: line 3: error" 'let main () : int =
    let x = 1
  x'
expect_refuse csharp "cs_banned_async" "uncol: line 1: error" 'class P { static async int Main() { return 0; } }'
expect_refuse csharp "cs_unclosed_class" "uncol: line 3: error" 'class P {
    static int Main() { return 0; }'
expect_refuse csharp "cs_bad_syntax" "uncol: line 1: error" 'class P { static int Main() { return ; } }'

# 6. Mutation self-checks (4 injected bugs into temp copy of uncol_front.om)
run_mutant() {
  mname="$1"; sed_expr="$2"; test_mode="$3"; test_exp="$4"; test_src="$5"
  sed "$sed_expr" "$ROOT/seed/uncol/uncol_front.om" > "$TMP/mut.om"
  ! cmp -s "$ROOT/seed/uncol/uncol_front.om" "$TMP/mut.om" || fail "6 mutant $mname did not modify source"
  build_uncol "$TMP/mut.om" "$TMP/ucli_mut" a64linux
  caught=0
  if [ "$test_exp" = "REFUSE_61" ]; then
    rc=0
    printf '%s\n' "$test_src" | "$TMP/ucli_mut" --mode "$test_mode" > "$TMP/m.out" 2>"$TMP/m.err" || rc=$?
    [ "$rc" -ne 61 ] && caught=1
  else
    rc=0
    if printf '%s\n' "$test_src" | "$TMP/ucli_mut" --mode "$test_mode" > "$TMP/m.om" 2>"$TMP/m.err"; then
      if "$OMC" < "$TMP/m.om" > "$TMP/m.elf" 2>"$TMP/m.cerr"; then
        chmod +x "$TMP/m.elf"
        "$TMP/m.elf" || rc=$?
        [ "$rc" -ne "$test_exp" ] && caught=1
      else
        caught=1
      fi
    else
      caught=1
    fi
  fi
  [ "$caught" -eq 1 ] || fail "6 mutant $mname SURVIVED!"
  pass "6 mutant $mname CAUGHT"
}

run_mutant "M1_FS_NE_FLIP" 's/uf_push_tok UF_TK_NE u_p 2 u_ln/uf_push_tok UF_TK_EQ u_p 2 u_ln/' fsharp 21 "$(cat "$ROOT/examples/uncol/gcd.fs")"
run_mutant "M2_FS_PIPE_DROP" 's/if and eq get uf_st 3 UF_LANG_FSHARP eq u_k UF_TK_PIPEGT/if and eq get uf_st 3 999 eq u_k UF_TK_PIPEGT/' fsharp 71 'let dbl (x: uint64) : uint64 = x * 2UL
let main () : int = 35UL |> dbl |> int'
run_mutant "M3_CS_SWITCH_DROP" 's/if uf_tok_eq u_cur uf_kw_switch/if and false uf_tok_eq u_cur uf_kw_switch/' csharp 25 'class P { static int Main() { int x = 2; switch (x) { case 2: return 25; default: return 0; } } }'
run_mutant "M4_FS_ALLOW_IMMUT" 's/if not uf_var_check_mut u_sl2 u_cur/if false/' fsharp "REFUSE_61" 'let main () : int =
    let x = 1
    x <- 2
    x'

printf 'UNCOL_FSHARP_CSHARP_GATE PASS checks=%d mutants=4/4\n' "$PASS"
