#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton
#
# seed/uncol/test_x86_import.sh: library calls from x86-64 Linux programs (DllImport in F# and C#, extern lines
# in OM-2). Builds a small C library and runs every call for real, so it needs an x86-64 Linux host with cc.
# libvulkan.so.1 must be installed for the vkEnumerateInstanceVersion check.
#
# Usage: sh seed/uncol/test_x86_import.sh path/to/omc     (a compiler built from this source)
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc-x86_64}"
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "NOT_RUN: needs Linux x86_64"; exit 3; }
[ -x "$OMC" ] || { echo "FAIL: omc not executable: $OMC" >&2; exit 2; }
SRC="$ROOT/seed/uncol/x86_import"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/x86_import.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
N=0
pass() { N=$((N + 1)); printf 'PASS [%d] %s\n' "$N" "$1"; }
fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }
# expect RC LABEL FILE: run $TMP/FILE (libraries come from its own folder through DT_RUNPATH)
expect() {
  chmod +x "$TMP/$3"; r=0; "$TMP/$3" > "$TMP/out" 2> "$TMP/err" || r=$?
  [ "$r" -eq "$1" ] || fail "$2: exit $r, want $1: $(head -c 400 "$TMP/err")"
}
# refuse RC LABEL: compile stdin; it must fail with RC, print nothing on stdout and say something on stderr
refuse() {
  r=0; "$OMC" > "$TMP/out" 2> "$TMP/err" || r=$?
  [ "$r" -eq "$1" ] || fail "$2: exit $r, want $1"
  [ ! -s "$TMP/out" ] && [ -s "$TMP/err" ] || fail "$2: output"
}

cc -O1 -shared -fPIC -o "$TMP/libab.so" "$SRC/abi.c"
"$OMC" < "$SRC/abi.om" > "$TMP/abi" || fail "compile abi.om"
expect 0 "abi.om" abi
[ "$(cat "$TMP/out")" = "ok " ] || fail "abi.om output"
pass "OM-2 extern: 1 to 16 arguments, all scalar types, arrays, live values, libc and libvulkan"

# The same program must notice a wrong callee.
sed 's/a5\*13+a6\*17/a5*17+a6*13/' "$SRC/abi.c" > "$TMP/bad.c"
mkdir "$TMP/bad"; cc -O1 -shared -fPIC -o "$TMP/bad/libab.so" "$TMP/bad.c"; cp "$TMP/abi" "$TMP/bad/abi"
r=0; "$TMP/bad/abi" > /dev/null 2> "$TMP/err" || r=$?
[ "$r" -eq 1 ] && grep -q BAD "$TMP/err" || fail "swapped arguments went unnoticed"
pass "negative control: arguments 5 and 6 swapped in the library are reported"

"$OMC" --mode fsharp --target x86linux < "$SRC/call.fs" > "$TMP/fs" || fail "compile call.fs"
expect 82 "call.fs" fs        # 15 + 78 + 245 = 338, modulo 256
pass "F# DllImport: 1, 4 and 6 arguments, EntryPoint"
"$OMC" --mode csharp --target x86linux < "$SRC/call.cs" > "$TMP/cs" || fail "compile call.cs"
expect 190 "call.cs" cs       # 13 + 34 + 143
pass "C# DllImport: 2, 3 and 5 arguments"

printf '%s\n' 'target x86linux' om2 'extern "libab.so" "f10" fn k10 packed 10 to ulong' \
  'fn main to int' 'a = new ulong 9 1' 'ret int k10 a' end | "$OMC" > "$TMP/short"
expect 103 "packed array too short" short
pass "a packed array with too few words traps 103 before the call"

printf '%s\n' 'target x86linux' om2 'extern "libab.so" fn f1 a ulong to ulong' 'global g ulong 4' \
  'fn deep to ulong' 'b = new uchar 4190000 0' 'put b 0 1' 'ret f1 ulong get b 0' end \
  'fn main to int' 'a = new uchar 4150000 0' 'put a 1 2' 'put g 0 deep' 'ret int add get g 0 ulong get a 1' end \
  | "$OMC" > "$TMP/deep"
expect 106 "stack guard" deep
pass "a call with less than 128 KiB of stack left stops with 106"

printf '%s\n' om2 'extern "libc.so.6" fn labs x long to long' 'fn main to int' 'ret 0' end | refuse 2 "a64 target"
printf '%s\n' 'target x86linux' om2 'extern "libc.so.6" fn labs x long' 'fn main to int' 'ret 0' end | refuse 16 "no result type"
grep -q 'line 3' "$TMP/err" || fail "refusal names the wrong line"
printf '%s\n' 'target x86linux' om2 'extern "l" fn q packed 17 to void' 'fn main to int' 'ret 0' end | refuse 16 "packed 17"
printf '%s\n' 'target x86linux' om2 'extern "l" fn q a ulong b ulong c ulong d ulong e ulong f ulong g ulong to void' \
  'fn main to int' 'ret 0' end | refuse 16 "seven slots"
printf '%s\n' 'target x86linux' om2 'extern "libc.so.6" fn labs x long to long' 'fn main to int' 'x = labs -1' 'ret x' end | refuse 7 "type error"
grep -q 'line 6' "$TMP/err" || fail "a diagnostic after an extern line names the wrong line: $(cat "$TMP/err")"
pass "refusals: target, syntax, argument limits; diagnostics keep source line numbers"
echo "X86_IMPORT PASS checks=$N"
