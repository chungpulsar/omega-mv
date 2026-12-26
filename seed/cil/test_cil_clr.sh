#!/usr/bin/env sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/cil/test_cil_clr.sh: Standalone and wired gate for Track A3 (ircil_lib.om)
# and Track A4 (clr_vm.om + ecma335_check.om).
# Usage:
#   sh seed/cil/test_cil_clr.sh [path/to/omc] [--wired] [--mono /path/to/mono]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="$ROOT/seed/out/omc"
# Use the local soak compiler when available. A compiler path argument always wins.
if [ -x "$ROOT/build/next-omc" ]; then
  OMC="$ROOT/build/next-omc"
fi
WIRED=0
MONO_BIN="${MONO_BIN:-}"

while [ "$#" -gt 0 ]; do
  arg=$1
  shift
  case "$arg" in
    --wired) WIRED=1 ;;
    --mono)
      [ "$#" -gt 0 ] || { echo "FAIL: missing Mono executable" >&2; exit 2; }
      MONO_BIN=$1
      shift ;;
    --mono=*) MONO_BIN="${arg#--mono=}" ;;
    --*) ;;
    *) OMC="$arg" ;;
  esac
done

if [ ! -x "$OMC" ]; then
  echo "FAIL: omc binary not executable: $OMC" >&2
  exit 1
fi

echo "CIL_CLR_GATE compiler=$(sha256sum "$OMC")"
if [ -z "$MONO_BIN" ] && command -v mono >/dev/null 2>&1; then
  MONO_BIN=$(command -v mono)
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cil_clr_gate.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

PASS_CNT=0
NEG_CNT=0
MUT_CNT=0
MONO_CNT=0

ok() {
  PASS_CNT=$((PASS_CNT + 1))
  echo "  PASS: $1"
}

fail() {
  echo "  FAIL: $1" >&2
  exit 1
}

echo "=== [1/7] Strict Hygiene & omega-inspector Gate ==="
for f in seed/cil/ircil_lib.om seed/cil/clr_vm.om seed/cil/ecma335_check.om seed/cil/ircil_cli.om; do
  grep -q "SPDX-License-Identifier: MIT" "$ROOT/$f" || fail "missing MIT SPDX in $f"
  if command -v omega-inspector >/dev/null 2>&1; then
    out=$(omega-inspector scan --strict "$ROOT/$f") || fail "omega-inspector strict failed on $f: $out"
    echo "$out" | grep -q '"verdict":"CLEAN"' || fail "omega-inspector non-CLEAN on $f: $out"
    echo "$out" | grep -q '"reg_over":0' || fail "reg_over != 0 on $f: $out"
  fi
done
ok "MIT SPDX + omega-inspector --strict CLEAN (4/4 .om files)"

echo "=== [2/7] Build Standalone & Detect Wired Modes ==="
{ printf 'om2\n'; cat "$ROOT/seed/cil/ircil_lib.om" "$ROOT/seed/cil/ircil_cli.om"; } | "$OMC" --out "$WORK/ircil"
chmod +x "$WORK/ircil"
"$OMC" --out "$WORK/clr_vm" < "$ROOT/seed/cil/clr_vm.om"
chmod +x "$WORK/clr_vm"
"$OMC" --out "$WORK/ecma335_check" < "$ROOT/seed/cil/ecma335_check.om"
chmod +x "$WORK/ecma335_check"
ok "built standalone ircil, clr_vm, ecma335_check"

# Cross-target build check for clr_vm (a64macos + x86linux)
{ printf 'target a64macos\n'; cat "$ROOT/seed/cil/clr_vm.om"; } | "$OMC" --out "$WORK/clr_vm_macos"
{ printf 'target x86linux\n'; cat "$ROOT/seed/cil/clr_vm.om"; } | "$OMC" --out "$WORK/clr_vm_x86"
ok "clr_vm.om cross-compiles cleanly to a64macos and x86linux"

# Auto-detect wired --target cil + --build-app clr-vm if supported by $OMC
if [ "$WIRED" -eq 0 ]; then
  if printf 'fn main to int\nret 7\nend\n' | "$OMC" --target cil --out "$WORK/probe.dll" >/dev/null 2>&1; then
    WIRED=1
  fi
fi

emit_cil_from_om() {
  src="$1"
  dst="$2"
  if [ "$WIRED" -eq 1 ]; then
    "$OMC" --target cil --out "$dst" < "$src"
  else
    "$OMC" --emit-ir < "$src" | "$WORK/ircil" > "$dst"
  fi
}

emit_cil_from_mode() {
  mode="$1"
  src="$2"
  dst="$3"
  if [ "$WIRED" -eq 1 ]; then
    "$OMC" --mode "$mode" --target cil --out "$dst" < "$src"
  else
    "$OMC" --mode "$mode" --emit-ir < "$src" | "$WORK/ircil" > "$dst"
  fi
}

if [ "$WIRED" -eq 1 ]; then
  "$OMC" --build-app clr-vm --out "$WORK/clr_vm_wired"
  chmod +x "$WORK/clr_vm_wired"
  CLR_VM="$WORK/clr_vm_wired"
  ok "wired mode active: omc --target cil + omc --build-app clr-vm"
else
  CLR_VM="$WORK/clr_vm"
  echo "  INFO: standalone mode (omc --target cil not yet wired in this worktree)"
fi

check_dll_all_referees() {
  dll="$1"
  exp_rc="$2"
  label="$3"
  "$CLR_VM" "$dll" --validate >/dev/null || fail "$label: clr_vm --validate failed"
  "$WORK/ecma335_check" "$dll" >/dev/null || fail "$label: ecma335_check failed"
  if command -v file >/dev/null 2>&1; then
    fdesc=$(file "$dll")
    echo "$fdesc" | grep -q "PE32+" || fail "$label: file did not see PE32+: $fdesc"
    echo "$fdesc" | grep -q "Mono/.Net assembly" || fail "$label: file did not see Mono/.Net assembly: $fdesc"
  fi
  set +e
  "$CLR_VM" "$dll"
  got_rc=$?
  set -e
  [ "$got_rc" -eq "$exp_rc" ] || fail "$label: clr_vm exit=$got_rc expected=$exp_rc"
  if [ -n "$MONO_BIN" ] && [ -x "$MONO_BIN" ]; then
    set +e
    "$MONO_BIN" "$dll"
    mono_rc=$?
    set -e
    [ "$mono_rc" -eq "$exp_rc" ] || fail "$label: live mono exit=$mono_rc expected=$exp_rc"
    MONO_CNT=$((MONO_CNT + 1))
  fi
}

echo "=== [3/7] 2x Byte Determinism & Multi-Language UNCOL Parity ==="
for prog in gcd mix; do
  exp=21
  [ "$prog" = "mix" ] && exp=241
  emit_cil_from_om "$ROOT/examples/uncol/$prog.om" "$WORK/${prog}_om_1.dll"
  emit_cil_from_om "$ROOT/examples/uncol/$prog.om" "$WORK/${prog}_om_2.dll"
  cmp "$WORK/${prog}_om_1.dll" "$WORK/${prog}_om_2.dll" || fail "$prog: non-deterministic .dll output"
  check_dll_all_referees "$WORK/${prog}_om_1.dll" "$exp" "$prog.om"
  ref_sha=$(sha256sum "$WORK/${prog}_om_1.dll" | awk '{print $1}')

  # Native ELF parity check
  "$OMC" --out "$WORK/${prog}_elf" < "$ROOT/examples/uncol/$prog.om" && chmod +x "$WORK/${prog}_elf"
  set +e; "$WORK/${prog}_elf"; elf_rc=$?; set -e
  [ "$elf_rc" -eq "$exp" ] || fail "$prog: native ELF exit=$elf_rc expected=$exp"

  for spec in "c:c:same" "rust:rs:same" "go:go:same" "zig:zig:same" "python:py:exec"; do
    mode=$(echo "$spec" | cut -d: -f1)
    ext=$(echo "$spec" | cut -d: -f2)
    kind=$(echo "$spec" | cut -d: -f3)
    src="$ROOT/examples/uncol/$prog.$ext"
    [ -f "$src" ] || continue
    emit_cil_from_mode "$mode" "$src" "$WORK/${prog}_${mode}.dll"
    check_dll_all_referees "$WORK/${prog}_${mode}.dll" "$exp" "$prog.$ext"
    if [ "$kind" = "same" ]; then
      got_sha=$(sha256sum "$WORK/${prog}_${mode}.dll" | awk '{print $1}')
      [ "$got_sha" = "$ref_sha" ] || fail "$prog.$ext: dll SHA mismatch vs .om ($got_sha != $ref_sha)"
    fi
  done

  # F# / C# parity with the native Omega example
  for spec in "fsharp:fs" "csharp:cs"; do
    mode=$(echo "$spec" | cut -d: -f1)
    ext=$(echo "$spec" | cut -d: -f2)
    src="$ROOT/examples/uncol/$prog.$ext"
    if [ -f "$src" ]; then
      emit_cil_from_mode "$mode" "$src" "$WORK/${prog}_${mode}.dll"
      check_dll_all_referees "$WORK/${prog}_${mode}.dll" "$exp" "$prog.$ext"
      got_sha=$(sha256sum "$WORK/${prog}_${mode}.dll" | awk '{print $1}')
      [ "$got_sha" = "$ref_sha" ] || fail "$prog.$ext: dll SHA mismatch vs .om"
    fi
  done
  ok "UNCOL parity + 2x determinism + byte-identical .dll for $prog (exit=$exp, sha=${ref_sha%????????????????????????????????????????????????})"
done

echo "=== [4/7] Scalar i8..u64, f32/f64, Bitcast, Recursion, Mutual Recursion, Library Mode ==="
cat << 'EOF' > "$WORK/alltypes.om"
om2
fn f_i8 a byte b byte to byte
  ret add a b
end
fn f_u8 a uchar b uchar to uchar
  ret add a b
end
fn f_i16 a short b short to short
  ret sub a b
end
fn f_u16 a ushort b ushort to ushort
  ret mul a b
end
fn f_u32 a uint b uint to uint
  ret xor shl a 3 shr b 1
end
fn f_i64 a long b long to long
  ret add mul a 7 rem b -1
end
fn f_u64 a ulong b ulong to ulong
  ret div add a b 3
end
fn f_f32 a f32 b f32 to f32
  ret add mul a b 1.5f32
end
fn f_f64 a f64 b f64 to f64
  ret div sub a b 2.0f64
end
fn f_bc a f32 to uint
  ret bitcast uint a
end
fn f_fc a f64 to int
  ret int a
end
fn f_bool a int b int to bool
  ret and lt a b ne a 0
end
fn main to int
  x1 = int f_i8 byte 40 byte -10
  x2 = int f_u8 uchar 250 uchar 20
  x3 = int f_i16 short 100 short 40
  x4 = int f_u16 ushort 10 ushort 3
  x5 = int and f_u32 uint 5 uint 10 255
  x6 = int and f_i64 long 3 long -9223372036854775808 255
  x7 = int and f_u64 ulong 100 ulong 50 255
  f1 = f_f32 2.0f32 3.0f32
  x8 = int f1
  f2 = f_f64 25.0f64 5.0f64
  x9 = f_fc f2
  u1 = f_bc 1.0f32
  x10 = int and shr u1 23 255
  ok = f_bool 3 7
  x11 = int 0
  if ok
    x11 = 1
  end
  s = add add add x1 x2 add x3 x4 add add x5 x6 add add x7 x8 add x9 add x10 x11
  ret and s 255
end
EOF
"$OMC" --out "$WORK/alltypes.elf" < "$WORK/alltypes.om" && chmod +x "$WORK/alltypes.elf"
set +e; "$WORK/alltypes.elf"; exp_all=$?; set -e
emit_cil_from_om "$WORK/alltypes.om" "$WORK/alltypes.dll"
check_dll_all_referees "$WORK/alltypes.dll" "$exp_all" "alltypes"
inv_bc=$("$CLR_VM" "$WORK/alltypes.dll" --invoke f_bc 0x3f800000)
[ "$inv_bc" = "RESULT=1065353216" ] || fail "f_bc invoke got: $inv_bc"
inv_f64=$("$CLR_VM" "$WORK/alltypes.dll" --invoke f_f64 0x4039000000000000 0x4014000000000000)
[ "$inv_f64" = "RESULT=0x4024000000000000" ] || fail "f_f64 invoke got: $inv_f64"
ok "alltypes (i8..u64, f32/f64, bitcast, INT64_MIN%-1, --invoke) matches native ELF ($exp_all)"

cat << 'EOF' > "$WORK/fib.om"
fn fib n int to int
  if le n 1
    ret n
  end
  ret add fib sub n 1 fib sub n 2
end
fn main to int
  ret fib 10
end
EOF
emit_cil_from_om "$WORK/fib.om" "$WORK/fib.dll"
check_dll_all_referees "$WORK/fib.dll" 55 "fib(10)"
inv_fib=$("$CLR_VM" "$WORK/fib.dll" --invoke fib 12)
[ "$inv_fib" = "RESULT=144" ] || fail "fib(12) got: $inv_fib"
ok "recursion fib(10)=55, --invoke fib(12)=144"

cat << 'EOF' > "$WORK/mutrec.om"
fn even n int to int
  if eq n 0
    ret 1
  end
  ret odd sub n 1
end
fn odd n int to int
  if eq n 0
    ret 0
  end
  ret even sub n 1
end
fn main to int
  ret add mul even 20 10 odd 19
end
EOF
emit_cil_from_om "$WORK/mutrec.om" "$WORK/mutrec.dll"
check_dll_all_referees "$WORK/mutrec.dll" 11 "mutual_recursion"
ok "mutual recursion / forward call even/odd=11"

cat << 'EOF' > "$WORK/flt_edge.om"
om2
fn f_nan a f64 to int
  nan = div 0.0f64 0.0f64
  r = int 0
  if eq nan nan
    r = add r 1
  end
  if ne nan nan
    r = add r 2
  end
  if le nan a
    r = add r 4
  end
  if ge nan a
    r = add r 8
  end
  if lt nan a
    r = add r 16
  end
  if gt nan a
    r = add r 32
  end
  s1 = int nan
  s2 = int 1.0e30f64
  s3 = int -1.0e30f64
  if eq s1 0
    r = add r 64
  end
  if and eq s2 2147483647 eq s3 -2147483648
    r = add r 128
  end
  ret r
end
fn main to int
  ret f_nan 5.0f64
end
EOF
emit_cil_from_om "$WORK/flt_edge.om" "$WORK/flt_edge.dll"
check_dll_all_referees "$WORK/flt_edge.dll" 194 "flt_edge"
ok "IEEE-754 NaN comparisons + saturating float-to-int = 194"

cat << 'EOF' > "$WORK/libonly.om"
fn addmul a int b int c int to int
  ret add mul a b c
end
EOF
emit_cil_from_om "$WORK/libonly.om" "$WORK/libonly.dll"
"$CLR_VM" "$WORK/libonly.dll" --validate >/dev/null || fail "libonly --validate failed"
"$WORK/ecma335_check" "$WORK/libonly.dll" >/dev/null || fail "libonly ecma335_check failed"
inv_lib=$("$CLR_VM" "$WORK/libonly.dll" --invoke addmul 6 7 5)
[ "$inv_lib" = "RESULT=47" ] || fail "libonly addmul got: $inv_lib"
ok "library-only .dll (EntryPointToken=0, Characteristics=0x2022) --invoke addmul=47"

# OSC1IR v7 regions (global u32[4] + text u8[2]="Hi", .cctor, ldsfld/stsfld/newarr/ldelem/stelem + OOB trap 103)
printf 'OSC1IR\000\007\000\002\000' > "$WORK/v7reg.oir"
printf '\001g\004\000\377\377\004\000\000\000\000\000\000\000' >> "$WORK/v7reg.oir"
printf '\001s\002\002\377\377\002\000\000\000\002\000\000\000Hi' >> "$WORK/v7reg.oir"
printf '\002\000' >> "$WORK/v7reg.oir"
# fn f(v0:u32)->i32: store 33 at g[2], load g[v0] + u32(s[0]='H'=72)
printf '\001f\001\010\010\000\004\004\004\004\004\002\004\010' >> "$WORK/v7reg.oir"
printf '\001\000\000\000\000\000\012\000\000\000\012\000\000\000' >> "$WORK/v7reg.oir"
printf '\001\001\000\002\000\000\000\000\000\000\000' >> "$WORK/v7reg.oir"
printf '\001\002\000\041\000\000\000\000\000\000\000' >> "$WORK/v7reg.oir"
printf '\037\000\000\001\000\002\000' >> "$WORK/v7reg.oir"
printf '\036\003\000\000\000\000\000' >> "$WORK/v7reg.oir"
printf '\001\004\000\000\000\000\000\000\000\000\000' >> "$WORK/v7reg.oir"
printf '\036\005\000\001\000\004\000' >> "$WORK/v7reg.oir"
printf '\006\006\000\005\000' >> "$WORK/v7reg.oir"
printf '\003\001\006\000\003\000\006\000' >> "$WORK/v7reg.oir"
printf '\006\007\000\006\000' >> "$WORK/v7reg.oir"
printf '\017\007\000\000\000\000\000' >> "$WORK/v7reg.oir"
# fn main()->i32: return f(2)
printf '\004main\000\010\002\000\004\010' >> "$WORK/v7reg.oir"
printf '\001\000\000\000\000\000\003\000\000\000\003\000\000\000' >> "$WORK/v7reg.oir"
printf '\001\000\000\002\000\000\000\000\000\000\000' >> "$WORK/v7reg.oir"
printf '\013\001\000\000\000\001\000\000' >> "$WORK/v7reg.oir"
printf '\017\001\000\000\000\000\000' >> "$WORK/v7reg.oir"
if [ "$WIRED" -eq 1 ]; then
  "$OMC" --target cil --out "$WORK/v7reg.dll" < "$WORK/v7reg.oir"
else
  "$WORK/ircil" < "$WORK/v7reg.oir" > "$WORK/v7reg.dll"
fi
check_dll_all_referees "$WORK/v7reg.dll" 105 "v7_regions"
set +e
"$CLR_VM" "$WORK/v7reg.dll" --invoke f 4 > "$WORK/v7oob.out" 2> "$WORK/v7oob.err"
oob_rc=$?
set -e
[ "$oob_rc" -eq 103 ] || fail "v7 region OOB expected rc=103 got $oob_rc"
[ ! -s "$WORK/v7oob.out" ] || fail "v7 region OOB leaked stdout"
NEG_CNT=$((NEG_CNT + 1))
ok "OSC1IR v7 regions (global+text+.cctor+Field+newarr+ldelem+stelem=105, OOB trap=103)"

echo "=== [5/7] Runtime Trap Parity (div0, ovf, cast, shift, trap9) ==="
run_trap_case() {
  name="$1"
  exp_rc="$2"
  src="$3"
  printf '%s\n' "$src" > "$WORK/trap_$name.om"
  "$OMC" --out "$WORK/trap_$name.elf" < "$WORK/trap_$name.om" && chmod +x "$WORK/trap_$name.elf"
  set +e; "$WORK/trap_$name.elf" >/dev/null 2>&1; elf_rc=$?; set -e
  [ "$elf_rc" -eq "$exp_rc" ] || fail "trap $name native ELF rc=$elf_rc expected=$exp_rc"
  emit_cil_from_om "$WORK/trap_$name.om" "$WORK/trap_$name.dll"
  "$WORK/ecma335_check" "$WORK/trap_$name.dll" >/dev/null || fail "trap $name ecma335_check failed"
  set +e
  "$CLR_VM" "$WORK/trap_$name.dll" > "$WORK/trap_$name.out" 2> "$WORK/trap_$name.err"
  clr_rc=$?
  set -e
  [ "$clr_rc" -eq "$exp_rc" ] || fail "trap $name clr_vm rc=$clr_rc expected=$exp_rc"
  [ ! -s "$WORK/trap_$name.out" ] || fail "trap $name produced non-empty stdout"
  if [ -n "$MONO_BIN" ] && [ -x "$MONO_BIN" ]; then
    set +e
    "$MONO_BIN" "$WORK/trap_$name.dll" > "$WORK/trap_${name}_m.out" 2> "$WORK/trap_${name}_m.err"
    m_rc=$?
    set -e
    [ "$m_rc" -ne 0 ] || fail "trap $name: live mono unexpectedly returned 0"
    MONO_CNT=$((MONO_CNT + 1))
  fi
  NEG_CNT=$((NEG_CNT + 1))
}

run_trap_case div0  102 "$(printf 'fn d a int b int to int\nret div a b\nend\nfn main to int\nret d 10 0\nend')"
run_trap_case ovf   101 "$(printf 'fn f a int b int to int\nret add a b\nend\nfn main to int\nret f 2147483647 1\nend')"
run_trap_case cast  105 "$(printf 'fn f a int to int\nb = uchar a\nret int b\nend\nfn main to int\nret f 300\nend')"
run_trap_case shift 107 "$(printf 'fn f a int b int to int\nret shl a b\nend\nfn main to int\nret f 1 32\nend')"
run_trap_case trap9 109 "$(printf 'fn f x int to int\nif eq x 0\ntrap 9\nend\nret x\nend\nfn main to int\nret f 0\nend')"
ok "all 5 runtime traps match native ELF (div0=102, ovf=101, cast=105, shift=107, trap9=109, zero stdout)"

echo "=== [6/7] Fail-Closed Structural & Binary Negative Controls ==="
expect_refuse() {
  label="$1"
  cmd_out="$WORK/neg.out"
  cmd_err="$WORK/neg.err"
  shift
  set +e
  "$@" > "$cmd_out" 2> "$cmd_err"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "negative control $label unexpectedly exited 0"
  [ ! -s "$cmd_out" ] || fail "negative control $label leaked stdout bytes!"
  NEG_CNT=$((NEG_CNT + 1))
}

# Helper to patch 1 byte at decimal offset using pure POSIX dd
patch_byte() {
  src="$1"; dst="$2"; off="$3"; oct="$4"
  cp "$src" "$dst"
  printf "\\$oct" | dd of="$dst" bs=1 seek="$off" count=1 conv=notrunc 2>/dev/null
}

# N1: Tampered DOS MZ magic (offset 0 -> 'X' = 0130)
patch_byte "$WORK/fib.dll" "$WORK/bad_mz.dll" 0 130
expect_refuse "N1_tampered_MZ_clrvm" "$CLR_VM" "$WORK/bad_mz.dll"
expect_refuse "N1_tampered_MZ_ecma" "$WORK/ecma335_check" "$WORK/bad_mz.dll"

# N2: Tampered PE signature (offset 0x80 = 128 -> 'X')
patch_byte "$WORK/fib.dll" "$WORK/bad_pe.dll" 128 130
expect_refuse "N2_tampered_PE_clrvm" "$CLR_VM" "$WORK/bad_pe.dll"
expect_refuse "N2_tampered_PE_ecma" "$WORK/ecma335_check" "$WORK/bad_pe.dll"

# N3: Truncated CLI COR20 header (truncate to 0x210 = 528 bytes)
dd if="$WORK/fib.dll" of="$WORK/trunc_cor20.dll" bs=1 count=528 2>/dev/null
expect_refuse "N3_trunc_COR20_clrvm" "$CLR_VM" "$WORK/trunc_cor20.dll"
expect_refuse "N3_trunc_COR20_ecma" "$WORK/ecma335_check" "$WORK/trunc_cor20.dll"

# N4: Corrupted BSJB signature (find BSJB offset = 0x2b0 = 688 in fib.dll -> 'X')
bsjb_off=$(grep -abo "BSJB" "$WORK/fib.dll" | head -n 1 | cut -d: -f1)
patch_byte "$WORK/fib.dll" "$WORK/bad_bsjb.dll" "$bsjb_off" 130
expect_refuse "N4_corrupt_BSJB_clrvm" "$CLR_VM" "$WORK/bad_bsjb.dll"
expect_refuse "N4_corrupt_BSJB_ecma" "$WORK/ecma335_check" "$WORK/bad_bsjb.dll"

# N5: Corrupted #~ table header (BSJB + 108 + 4 = MajorVersion 2 -> 9 = 011)
tilde_ver_off=$((bsjb_off + 112))
patch_byte "$WORK/fib.dll" "$WORK/bad_tilde.dll" "$tilde_ver_off" 011
expect_refuse "N5_corrupt_tilde_clrvm" "$CLR_VM" "$WORK/bad_tilde.dll"
expect_refuse "N5_corrupt_tilde_ecma" "$WORK/ecma335_check" "$WORK/bad_tilde.dll"

# N6: Invalid CIL opcode (offset 0x254 = 596 inside fib body -> 0xFF = 0377)
patch_byte "$WORK/fib.dll" "$WORK/bad_op.dll" 596 377
expect_refuse "N6_invalid_opcode_clrvm" "$CLR_VM" "$WORK/bad_op.dll"

# N7: Library-only .dll run without --invoke
expect_refuse "N7_no_entrypoint_clrvm" "$CLR_VM" "$WORK/libonly.dll"

# N8: Malformed OSC1IR inputs to ircil (bad magic, truncated, trailing garbage)
printf 'BAD1IR\000\001' > "$WORK/bad_magic.oir"
expect_refuse "N8a_bad_oir_magic" sh -c "\"$WORK/ircil\" < \"$WORK/bad_magic.oir\""
printf 'OSC1IR\000\001\001' > "$WORK/trunc.oir"
expect_refuse "N8b_trunc_oir" sh -c "\"$WORK/ircil\" < \"$WORK/trunc.oir\""
"$OMC" --emit-ir < "$WORK/fib.om" > "$WORK/fib.oir"
cp "$WORK/fib.oir" "$WORK/trail.oir"
printf 'Z' >> "$WORK/trail.oir"
expect_refuse "N8c_trailing_oir" sh -c "\"$WORK/ircil\" < \"$WORK/trail.oir\""

ok "all structural/binary negative controls refused cleanly with zero stdout (total negative checks=$NEG_CNT)"

echo "=== [7/7] Mutation Self-Checks (6 Injected Mutants) ==="
# M1: ircil emits corrupt PE32+ magic 0x020c instead of 0x020b
sed 's/cl_out_u16 0x020b/cl_out_u16 0x020c/' "$ROOT/seed/cil/ircil_lib.om" > "$WORK/m1_lib.om"
{ printf 'om2\n'; cat "$WORK/m1_lib.om" "$ROOT/seed/cil/ircil_cli.om"; } | "$OMC" --out "$WORK/m1_ircil" && chmod +x "$WORK/m1_ircil"
"$WORK/m1_ircil" < "$WORK/fib.oir" > "$WORK/m1.dll"
if "$WORK/ecma335_check" "$WORK/m1.dll" >/dev/null 2>&1 || "$CLR_VM" "$WORK/m1.dll" --validate >/dev/null 2>&1; then
  fail "M1_pe_magic survived!"
fi
MUT_CNT=$((MUT_CNT + 1))

# M2: ircil swaps signed add.ovf (0xd6) -> sub.ovf (0xda)
sed 's/cl_code_u8 0xd6/cl_code_u8 0xda/' "$ROOT/seed/cil/ircil_lib.om" > "$WORK/m2_lib.om"
{ printf 'om2\n'; cat "$WORK/m2_lib.om" "$ROOT/seed/cil/ircil_cli.om"; } | "$OMC" --out "$WORK/m2_ircil" && chmod +x "$WORK/m2_ircil"
"$WORK/m2_ircil" < "$WORK/fib.oir" > "$WORK/m2.dll"
set +e; "$CLR_VM" "$WORK/m2.dll" >/dev/null 2>&1; m2_rc=$?; set -e
[ "$m2_rc" -ne 55 ] || fail "M2_add_sub_swap survived!"
MUT_CNT=$((MUT_CNT + 1))

# M3: ircil drops shift bounds check branch (0x44 -> 0x41 in cl_emit_shift_chk)
awk '
  /fn cl_emit_shift_chk/ { in_fn=1 }
  in_fn && /cl_code_u8 0x44/ { sub(/0x44/, "0x41"); in_fn=0 }
  { print }
' "$ROOT/seed/cil/ircil_lib.om" > "$WORK/m3_lib.om"
{ printf 'om2\n'; cat "$WORK/m3_lib.om" "$ROOT/seed/cil/ircil_cli.om"; } | "$OMC" --out "$WORK/m3_ircil" && chmod +x "$WORK/m3_ircil"
"$OMC" --emit-ir < "$WORK/trap_shift.om" | "$WORK/m3_ircil" > "$WORK/m3.dll"
set +e; "$CLR_VM" "$WORK/m3.dll" >/dev/null 2>&1; m3_rc=$?; set -e
[ "$m3_rc" -ne 107 ] || fail "M3_shift_chk_flip survived!"
MUT_CNT=$((MUT_CNT + 1))

# M4: ircil drops COR20 ILONLY flag (cl_out_u32 1 -> cl_out_u32 0 in cl_emit_assembly)
awk '
  /fn cl_emit_assembly/ { in_fn=1 }
  in_fn && /cl_out_u32 1$/ { sub(/1$/, "0"); in_fn=0 }
  { print }
' "$ROOT/seed/cil/ircil_lib.om" > "$WORK/m4_lib.om"
{ printf 'om2\n'; cat "$WORK/m4_lib.om" "$ROOT/seed/cil/ircil_cli.om"; } | "$OMC" --out "$WORK/m4_ircil" && chmod +x "$WORK/m4_ircil"
"$WORK/m4_ircil" < "$WORK/fib.oir" > "$WORK/m4.dll"
if "$WORK/ecma335_check" "$WORK/m4.dll" >/dev/null 2>&1 || "$CLR_VM" "$WORK/m4.dll" --validate >/dev/null 2>&1; then
  fail "M4_drop_ilonly survived!"
fi
MUT_CNT=$((MUT_CNT + 1))

# M5: clr_vm skips DOS MZ magic check
sed 's/vm_chk and eq vm_rd8 0 0x4d eq vm_rd8 1 0x5a/vm_chk true/' "$ROOT/seed/cil/clr_vm.om" > "$WORK/m5_vm.om"
"$OMC" --out "$WORK/m5_vm" < "$WORK/m5_vm.om" && chmod +x "$WORK/m5_vm"
set +e; "$WORK/m5_vm" "$WORK/bad_mz.dll" --validate >/dev/null 2>&1; m5_rc=$?; set -e
[ "$m5_rc" -eq 0 ] || fail "M5_skip_mz_check mutant did not behave as expected (rc=$m5_rc)"
# Confirm real clr_vm catches it while mutant accepted it!
set +e; "$CLR_VM" "$WORK/bad_mz.dll" --validate >/dev/null 2>&1; real_rc=$?; set -e
[ "$real_rc" -ne 0 ] || fail "M5_skip_mz_check: real clr_vm failed to catch bad_mz"
MUT_CNT=$((MUT_CNT + 1))

# M6: clr_vm returns 0 instead of trapping 102 on div0
awk '
  /vm_trap 102/ && !done { sub(/vm_trap 102/, "ret 0"); done=1 }
  { print }
' "$ROOT/seed/cil/clr_vm.om" > "$WORK/m6_vm.om"
"$OMC" --out "$WORK/m6_vm" < "$WORK/m6_vm.om" && chmod +x "$WORK/m6_vm"
set +e; "$WORK/m6_vm" "$WORK/trap_div0.dll" >/dev/null 2>&1; m6_rc=$?; set -e
[ "$m6_rc" -ne 102 ] || fail "M6_div0_no_trap mutant still exited 102!"
MUT_CNT=$((MUT_CNT + 1))

ok "all 6/6 injected mutants caught (M1..M4 in ircil_lib.om, M5..M6 in clr_vm.om)"

MONO_STATUS="NOT_RUN (not installed on Spark)"
if [ "$MONO_CNT" -gt 0 ]; then
  MONO_STATUS="PASS ($MONO_CNT executions on $MONO_BIN)"
fi
DOTNET_STATUS="NOT_RUN (not installed on Spark)"
if command -v dotnet >/dev/null 2>&1; then
  DOTNET_STATUS="PRESENT ($(command -v dotnet))"
fi

echo "CIL_CLR_GATE PASS mode=$([ "$WIRED" -eq 1 ] && echo wired || echo standalone) checks=$PASS_CNT negative_controls=$NEG_CNT mutants=$MUT_CNT/6 mono=\"$MONO_STATUS\" dotnet=\"$DOTNET_STATUS\""
