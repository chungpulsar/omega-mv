#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-uni-m4.sh -- Fail-closed verification gate for Unified Rung-6 omc (Milestone 4).
# Pure POSIX /bin/sh; works on both Darwin (arm64) and Linux (aarch64) with zero Python/Perl/C.
#
# Usage:
#   sh seed/omc/gate-uni-m4.sh [path/to/omc] [--self-host]
#
# Verifies all four Milestone 4 target backends + Rung-6 M4 self-host fixpoint:
#   1. wasm (--target wasm / target wasm\n):
#      - Direct binary OSC1IR v1 input (integers, control, mutant) matches standalone irwasm byte-for-byte.
#      - One-shot .om (target wasm\n, om2\n, --target wasm) & .omi source matches standalone irwasm byte-for-byte.
#      - Negative controls (bad magic=20, bad version=21, truncated=22, bad op=24, bad tag=25, bad reg=26)
#        refused fail-closed with empty stdout and no --out file.
#   2. stablehlo (--target stablehlo / target stablehlo\n, --n, --fn):
#      - Direct binary OSC1IR v1 (vecadd.unit.om default N=8 first fn, --n 16 --fn madi32) and wire v7 (f32)
#        match standalone irstablehlo byte-for-byte.
#      - One-shot .om (target stablehlo\n) & .omi source match standalone irstablehlo byte-for-byte.
#      - Negative controls (refuse.unit.om divi32=24, bad magic=20, bad version=21, --n 0=29,
#        missing --fn=30, bad --n=2) refused fail-closed with empty stdout and no --out file.
#   3. nki (--target nki / target nki\n, --f32):
#      - Direct binary OSC1IR v1 (vecadd.unit.om, ops.unit.om) in u32 & --f32 match standalone irnki byte-for-byte.
#      - One-shot .om (target nki\n) & .omi source match standalone irnki byte-for-byte.
#      - Negative controls (non-elementwise shape=29, bad magic=20, bad version=21) refused fail-closed.
#   4. rv64 (--target rv64 / target rv64\n):
#      - Real static Linux ELF64 EM_RISCV=243 (0x00f3), W^X (p_flags=5) from direct scalar OSC1IR v1/v7
#        and one-shot .om / .omi source.
#      - Standalone seed/rv64/rv64_sim.om (and qemu-riscv64 if installed) executes emitted ELF64 with
#        bit-exact exit-code parity vs native $OMC across arithmetic, loops, helper calls, branches,
#        AND Omega traps (signed overflow=101, div-by-zero=102, checked cast=105, shift-oob=107).
#      - Negative controls (bad magic=20, bad version=21, truncated=22, bad op=24, bad --target=2,
#        bad target header=25) refused fail-closed with empty stdout and no --out file.
#   5. Rung-6 M4 self-host fixpoint via omc_compose (uni_s2 == uni_s3 bit-exact + live 4-target smoke).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OS=$(uname -s)
ARCH=$(uname -m)

OMC=""
REQUIRE_SELF_HOST=0
for arg in "$@"; do
  case "$arg" in
    --self-host) REQUIRE_SELF_HOST=1 ;;
    -*)
      echo "GATE_UNI_M4 FAIL unknown argument: $arg" >&2
      exit 2
      ;;
    *)
      if [ -z "$OMC" ]; then
        OMC="$arg"
      else
        echo "GATE_UNI_M4 FAIL unexpected extra argument: $arg" >&2
        exit 2
      fi
      ;;
  esac
done

if [ -z "$OMC" ]; then
  if [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
    OMC="$ROOT/seed/out/omc-macos"
  else
    OMC="$ROOT/seed/out/omc"
  fi
fi

case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

if [ ! -x "$OMC" ]; then
  echo "GATE_UNI_M4 FAIL missing executable compiler: $OMC" >&2
  exit 2
fi

if [ "$OS" = "Darwin" ]; then
  HOST_TGT="a64macos"
  HOST_HDR="target a64macos
"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  HOST_TGT="a64linux"
  HOST_HDR=""
else
  echo "GATE_UNI_M4 NOT_RUN unsupported host $OS-$ARCH (requires Darwin arm64 or Linux aarch64)" >&2
  exit 3
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-uni-m4.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

CHECKS=0

fail() {
  printf 'GATE_UNI_M4 FAIL %s\n' "$*" >&2
  exit 1
}

pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [uni-m4] %s\n' "$*"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

hex_slice() {
  od -An -j "$2" -N "$3" -tx1 "$1" | tr -d ' \t\n\r' | tr 'A-F' 'a-f'
}

file_size() {
  wc -c < "$1" | tr -d ' \t\r\n'
}

emit_bytes() {
  for eb in "$@"; do
    printf "\\$(printf '%03o' "$eb")"
  done
}

# Replace 1 byte at offset $2 in $1 with decimal byte $3, writing to $4 (pure POSIX sh).
patch_byte() {
  pb_in="$1"
  pb_off="$2"
  pb_val="$3"
  pb_out="$4"
  {
    if [ "$pb_off" -gt 0 ]; then
      dd if="$pb_in" bs=1 count="$pb_off" 2>/dev/null
    fi
    printf "\\$(printf '%03o' "$pb_val")"
    dd if="$pb_in" bs=1 skip="$((pb_off + 1))" 2>/dev/null
  } > "$pb_out"
}

build_om_standalone() {
  bs_out="$1"
  shift
  {
    printf '%s' "$HOST_HDR"
    cat "$@"
  } | "$OMC" > "$bs_out" 2>"$TMP/build.err" \
    || fail "build failed for $bs_out: $(cat "$TMP/build.err")"
  chmod 755 "$bs_out"
}

emit_ir_v1() {
  ei_src="$1"
  ei_out="$2"
  { printf 'ir\n'; cat "$ei_src"; } | "$OMC" > "$ei_out" 2>"$TMP/ir.err" \
    || fail "emit_ir_v1 failed on $ei_src: $(cat "$TMP/ir.err")"
}

# Verify RV64 ELF64 header: magic 7f454c46, class=2, data=1, e_machine=0x00f3 (f300 LE),
# and PT_LOAD (p_type=1) W^X p_flags=5 (PF_R|PF_X, never PF_W|PF_X).
check_rv64_elf_hdr() {
  cr_bin="$1"
  cr_lbl="$2"
  [ "$(file_size "$cr_bin")" -ge 120 ] || fail "$cr_lbl: RV64 ELF too small ($(file_size "$cr_bin")B)"
  cr_mag=$(hex_slice "$cr_bin" 0 8)
  [ "$cr_mag" = "7f454c4602010100" ] || fail "$cr_lbl: bad ELF64 ident $cr_mag"
  cr_em=$(hex_slice "$cr_bin" 18 2)
  [ "$cr_em" = "f300" ] || fail "$cr_lbl: expected EM_RISCV=f300, got $cr_em"
  cr_pt=$(hex_slice "$cr_bin" 64 4)
  [ "$cr_pt" = "01000000" ] || fail "$cr_lbl: expected PT_LOAD=01000000 at phdr[0], got $cr_pt"
  cr_pf=$(hex_slice "$cr_bin" 68 4)
  [ "$cr_pf" = "05000000" ] || fail "$cr_lbl: expected W^X p_flags=05000000, got $cr_pf"
}

# ---------------------------------------------------------------------------
# 1. Target wasm (seed/wasm/irwasm_lib.om) & parity vs standalone irwasm.om
# ---------------------------------------------------------------------------
build_om_standalone "$TMP/irwasm_ref" seed/wasm/irwasm.om

for u in integers control mutant; do
  emit_ir_v1 "seed/wasm/$u.unit.om" "$TMP/w_$u.ir"
  "$TMP/irwasm_ref" < "$TMP/w_$u.ir" > "$TMP/w_${u}_ref.wasm" 2>"$TMP/w_${u}_ref.err" \
    || fail "1a standalone irwasm failed on $u: $(cat "$TMP/w_${u}_ref.err")"
  "$OMC" --target wasm < "$TMP/w_$u.ir" > "$TMP/w_${u}_uni.wasm" 2>"$TMP/w_${u}_uni.err" \
    || fail "1a \$OMC --target wasm failed on $u.ir: $(cat "$TMP/w_${u}_uni.err")"
  cmp -s "$TMP/w_${u}_ref.wasm" "$TMP/w_${u}_uni.wasm" \
    || fail "1a \$OMC --target wasm differs from standalone irwasm on $u.ir"
  [ "$(hex_slice "$TMP/w_${u}_uni.wasm" 0 8)" = "0061736d01000000" ] \
    || fail "1a $u.wasm bad magic/version"
done
"$OMC" --target wasm --out "$TMP/w_out.wasm" < "$TMP/w_integers.ir" > "$TMP/w_out.stdout" 2>"$TMP/w_out.err" \
  || fail "1a --target wasm --out failed: $(cat "$TMP/w_out.err")"
[ ! -s "$TMP/w_out.stdout" ] || fail "1a --target wasm --out wrote unexpected stdout"
cmp -s "$TMP/w_integers_ref.wasm" "$TMP/w_out.wasm" || fail "1a --target wasm --out mismatch"
pass "1a wasm direct OSC1IR v1 matches standalone irwasm byte-for-byte (integers, control, mutant, --out)"

# 1b. One-shot .om (target wasm\n, om2\n, --target wasm) & .omi source
for u in integers control; do
  { printf 'target wasm\n'; cat "seed/wasm/$u.unit.om"; } \
    | "$OMC" > "$TMP/w_${u}_hdr.wasm" 2>"$TMP/w_${u}_hdr.err" \
    || fail "1b target wasm\\n failed on $u: $(cat "$TMP/w_${u}_hdr.err")"
  cmp -s "$TMP/w_${u}_ref.wasm" "$TMP/w_${u}_hdr.wasm" \
    || fail "1b target wasm\\n one-shot differs from standalone irwasm on $u"
done
{ printf 'target wasm\nom2\n'; cat seed/wasm/mutant.unit.om; } \
  | "$OMC" > "$TMP/w_om2_hdr.wasm" 2>"$TMP/w_om2_hdr.err" \
  || fail "1b target wasm\\nom2\\n failed: $(cat "$TMP/w_om2_hdr.err")"
cmp -s "$TMP/w_mutant_ref.wasm" "$TMP/w_om2_hdr.wasm" \
  || fail "1b target wasm\\nom2\\n differs from standalone irwasm"

cat <<'EOF' > "$TMP/w_omi.omi"
target wasm
omi
fn sum2(a: int, b: int) -> int {
  return a + b
}
EOF
"$OMC" < "$TMP/w_omi.omi" > "$TMP/w_omi.wasm" 2>"$TMP/w_omi.err" \
  || fail "1b one-shot .omi target wasm failed: $(cat "$TMP/w_omi.err")"
[ "$(hex_slice "$TMP/w_omi.wasm" 0 8)" = "0061736d01000000" ] \
  || fail "1b .omi wasm bad magic"
printf 'ir\nfn sum2 a int b int to int\n  ret add a b\nend\n' | "$OMC" | "$TMP/irwasm_ref" > "$TMP/w_omi_ref.wasm"
cmp -s "$TMP/w_omi_ref.wasm" "$TMP/w_omi.wasm" \
  || fail "1b .omi target wasm differs from standalone irwasm"
pass "1b wasm one-shot .om (target wasm, om2) & .omi match standalone irwasm byte-for-byte"

# 1c. wasm negative controls (exact exit code parity with standalone irwasm, empty stdout, no --out)
patch_byte "$TMP/w_mutant.ir" 0 88 "$TMP/w_neg_20.ir"
patch_byte "$TMP/w_mutant.ir" 7 2 "$TMP/w_neg_21.ir"
dd if="$TMP/w_mutant.ir" bs=1 count=9 > "$TMP/w_neg_22.ir" 2>/dev/null
patch_byte "$TMP/w_mutant.ir" 38 7 "$TMP/w_neg_24.ir"
patch_byte "$TMP/w_mutant.ir" 18 10 "$TMP/w_neg_25.ir"
patch_byte "$TMP/w_mutant.ir" 44 3 "$TMP/w_neg_26.ir"

for spec in "w_neg_20.ir:20" "w_neg_21.ir:21" "w_neg_22.ir:22" "w_neg_24.ir:24" "w_neg_25.ir:25" "w_neg_26.ir:26"; do
  nf=${spec%%:*}
  ne=${spec#*:}
  ref_rc=0
  "$TMP/irwasm_ref" < "$TMP/$nf" > "$TMP/$nf.ref" 2>"$TMP/$nf.rerr" || ref_rc=$?
  [ "$ref_rc" -eq "$ne" ] || fail "1c standalone irwasm $nf expected rc=$ne got $ref_rc"
  uni_rc=0
  "$OMC" --target wasm --out "$TMP/$nf.out" < "$TMP/$nf" > "$TMP/$nf.stdout" 2>"$TMP/$nf.uerr" || uni_rc=$?
  [ "$uni_rc" -eq "$ne" ] || fail "1c \$OMC --target wasm $nf expected rc=$ne got $uni_rc"
  [ ! -s "$TMP/$nf.stdout" ] || fail "1c wasm $nf wrote non-empty stdout"
  [ ! -e "$TMP/$nf.out" ] || fail "1c wasm $nf created --out file on refusal"
  cmp -s "$TMP/$nf.rerr" "$TMP/$nf.uerr" || fail "1c wasm $nf stderr mismatch vs standalone irwasm"
done
pass "1c wasm negative controls match standalone irwasm (20/21/22/24/25/26, exact stderr, empty stdout, no --out)"

# ---------------------------------------------------------------------------
# 2. Target stablehlo (seed/stablehlo/irstablehlo_lib.om) & parity
# ---------------------------------------------------------------------------
build_om_standalone "$TMP/irstablehlo_ref" seed/stablehlo/irstablehlo.om
emit_ir_v1 seed/stablehlo/vecadd.unit.om "$TMP/s_vecadd.ir"
emit_ir_v1 seed/stablehlo/refuse.unit.om "$TMP/s_refuse.ir"

# 2a. Direct OSC1IR v1 (default N=8 first fn, explicit --n 16 --fn madi32) + wire v7 f32 fixture
"$TMP/irstablehlo_ref" 8 vaddi32 < "$TMP/s_vecadd.ir" > "$TMP/s_v8_ref.mlir" 2>"$TMP/s_v8_ref.err" \
  || fail "2a standalone irstablehlo 8 vaddi32 failed: $(cat "$TMP/s_v8_ref.err")"
"$OMC" --target stablehlo < "$TMP/s_vecadd.ir" > "$TMP/s_v8_uni.mlir" 2>"$TMP/s_v8_uni.err" \
  || fail "2a \$OMC --target stablehlo default failed: $(cat "$TMP/s_v8_uni.err")"
cmp -s "$TMP/s_v8_ref.mlir" "$TMP/s_v8_uni.mlir" \
  || fail "2a \$OMC --target stablehlo default differs from standalone irstablehlo 8 vaddi32"

"$TMP/irstablehlo_ref" 16 madi32 < "$TMP/s_vecadd.ir" > "$TMP/s_m16_ref.mlir" 2>"$TMP/s_m16_ref.err" \
  || fail "2a standalone irstablehlo 16 madi32 failed"
"$OMC" --target stablehlo --n 16 --fn madi32 --out "$TMP/s_m16_uni.mlir" < "$TMP/s_vecadd.ir" \
  > "$TMP/s_m16.stdout" 2>"$TMP/s_m16_uni.err" \
  || fail "2a \$OMC --target stablehlo --n 16 --fn madi32 failed: $(cat "$TMP/s_m16_uni.err")"
[ ! -s "$TMP/s_m16.stdout" ] || fail "2a --out wrote unexpected stdout"
cmp -s "$TMP/s_m16_ref.mlir" "$TMP/s_m16_uni.mlir" \
  || fail "2a --n 16 --fn madi32 differs from standalone irstablehlo"

# Wire v7 f32 fixture (same bytes as seed/stablehlo/gate-irstablehlo.sh)
{
  emit_bytes 79 83 67 49 73 82 0 7 0 0 0 1 0 7 118 97 100 100 102 51 50
  emit_bytes 2 13 3 0 13 13 13 1 0 0 0 0 0 2 0 0 0 2 0 0 0
  emit_bytes 3 1 2 0 0 0 1 0 15 2 0 0 0 0 0
} > "$TMP/s_v7f32.ir"
"$TMP/irstablehlo_ref" 8 vaddf32 < "$TMP/s_v7f32.ir" > "$TMP/s_f32_ref.mlir" \
  || fail "2a standalone irstablehlo v7 f32 failed"
"$OMC" --target stablehlo --n 8 --fn vaddf32 < "$TMP/s_v7f32.ir" > "$TMP/s_f32_uni.mlir" 2>"$TMP/s_f32_uni.err" \
  || fail "2a \$OMC --target stablehlo v7 f32 failed: $(cat "$TMP/s_f32_uni.err")"
cmp -s "$TMP/s_f32_ref.mlir" "$TMP/s_f32_uni.mlir" \
  || fail "2a v7 f32 output differs from standalone irstablehlo"
pass "2a stablehlo direct OSC1IR v1 (default N=8, --n 16 --fn madi32) & v7 f32 match standalone irstablehlo"

# 2b. One-shot .om (target stablehlo\n) & .omi source
{ printf 'target stablehlo\n'; cat seed/stablehlo/vecadd.unit.om; } \
  | "$OMC" --n 16 --fn madi32 > "$TMP/s_hdr_uni.mlir" 2>"$TMP/s_hdr_uni.err" \
  || fail "2b target stablehlo\\n failed: $(cat "$TMP/s_hdr_uni.err")"
cmp -s "$TMP/s_m16_ref.mlir" "$TMP/s_hdr_uni.mlir" \
  || fail "2b target stablehlo\\n differs from standalone irstablehlo"

cat <<'EOF' > "$TMP/s_omi.omi"
target stablehlo
omi
fn vaddi32(a: int, b: int) -> int {
  return a + b
}
EOF
"$OMC" < "$TMP/s_omi.omi" > "$TMP/s_omi.mlir" 2>"$TMP/s_omi.err" \
  || fail "2b .omi target stablehlo failed: $(cat "$TMP/s_omi.err")"
cmp -s "$TMP/s_v8_ref.mlir" "$TMP/s_omi.mlir" \
  || fail "2b .omi target stablehlo differs from standalone irstablehlo"
pass "2b stablehlo one-shot .om & .omi match standalone irstablehlo byte-for-byte"

# 2c. stablehlo negative controls
neg_rc=0
"$OMC" --target stablehlo --n 8 --fn divi32 --out "$TMP/s_n24.mlir" < "$TMP/s_refuse.ir" \
  > "$TMP/s_n24.stdout" 2>"$TMP/s_n24.err" || neg_rc=$?
[ "$neg_rc" -eq 24 ] || fail "2c stablehlo divi32 expected rc=24 got $neg_rc"
[ ! -s "$TMP/s_n24.stdout" ] && [ ! -e "$TMP/s_n24.mlir" ] || fail "2c stablehlo divi32 leaked output"

neg_rc=0
"$OMC" --target stablehlo --n 0 --fn vaddi32 < "$TMP/s_vecadd.ir" > "$TMP/s_n29.stdout" 2>"$TMP/s_n29.err" || neg_rc=$?
[ "$neg_rc" -eq 29 ] || fail "2c stablehlo --n 0 expected rc=29 got $neg_rc"
[ ! -s "$TMP/s_n29.stdout" ] || fail "2c stablehlo --n 0 wrote stdout"

neg_rc=0
"$OMC" --target stablehlo --fn nonexistent < "$TMP/s_vecadd.ir" > "$TMP/s_n30.stdout" 2>"$TMP/s_n30.err" || neg_rc=$?
[ "$neg_rc" -eq 30 ] || fail "2c stablehlo missing fn expected rc=30 got $neg_rc"
[ ! -s "$TMP/s_n30.stdout" ] || fail "2c stablehlo missing fn wrote stdout"

neg_rc=0
"$OMC" --target stablehlo --n abc < "$TMP/s_vecadd.ir" > "$TMP/s_n2.stdout" 2>"$TMP/s_n2.err" || neg_rc=$?
[ "$neg_rc" -eq 2 ] || fail "2c stablehlo --n abc expected rc=2 got $neg_rc"
[ ! -s "$TMP/s_n2.stdout" ] || fail "2c stablehlo --n abc wrote stdout"

patch_byte "$TMP/s_vecadd.ir" 0 88 "$TMP/s_neg_20.ir"
neg_rc=0
"$OMC" --target stablehlo < "$TMP/s_neg_20.ir" > "$TMP/s_n20.stdout" 2>"$TMP/s_n20.err" || neg_rc=$?
[ "$neg_rc" -eq 20 ] || fail "2c stablehlo bad magic expected rc=20 got $neg_rc"
[ ! -s "$TMP/s_n20.stdout" ] || fail "2c stablehlo bad magic wrote stdout"
pass "2c stablehlo negative controls refused (divi32=24, --n 0=29, missing fn=30, --n abc=2, bad magic=20)"

# ---------------------------------------------------------------------------
# 3. Target nki (seed/nki/irnki_lib.om) & parity vs standalone irnki.om
# ---------------------------------------------------------------------------
build_om_standalone "$TMP/irnki_ref" seed/nki/irnki.om
emit_ir_v1 seed/nki/vecadd.unit.om "$TMP/n_vecadd.ir"
emit_ir_v1 seed/nki/ops.unit.om "$TMP/n_ops.ir"

# 3a. Direct OSC1IR v1 (u32 & --f32)
for u in vecadd ops; do
  "$TMP/irnki_ref" < "$TMP/n_$u.ir" > "$TMP/n_${u}_u32_ref.py" \
    || fail "3a standalone irnki u32 failed on $u"
  "$OMC" --target nki < "$TMP/n_$u.ir" > "$TMP/n_${u}_u32_uni.py" 2>"$TMP/n_${u}_u32_uni.err" \
    || fail "3a \$OMC --target nki failed on $u: $(cat "$TMP/n_${u}_u32_uni.err")"
  cmp -s "$TMP/n_${u}_u32_ref.py" "$TMP/n_${u}_u32_uni.py" \
    || fail "3a \$OMC --target nki u32 differs from standalone irnki on $u"
done
"$TMP/irnki_ref" f32 < "$TMP/n_vecadd.ir" > "$TMP/n_vecadd_f32_ref.py" \
  || fail "3a standalone irnki f32 failed"
"$OMC" --target nki --f32 --out "$TMP/n_vecadd_f32_uni.py" < "$TMP/n_vecadd.ir" \
  > "$TMP/n_f32.stdout" 2>"$TMP/n_f32.err" \
  || fail "3a \$OMC --target nki --f32 failed: $(cat "$TMP/n_f32.err")"
[ ! -s "$TMP/n_f32.stdout" ] || fail "3a --out wrote unexpected stdout"
cmp -s "$TMP/n_vecadd_f32_ref.py" "$TMP/n_vecadd_f32_uni.py" \
  || fail "3a --target nki --f32 differs from standalone irnki f32"
pass "3a nki direct OSC1IR v1 (vecadd, ops, u32 & --f32) matches standalone irnki byte-for-byte"

# 3b. One-shot .om (target nki\n) & .omi source
{ printf 'target nki\n'; cat seed/nki/vecadd.unit.om; } \
  | "$OMC" > "$TMP/n_hdr_u32.py" 2>"$TMP/n_hdr_u32.err" \
  || fail "3b target nki\\n u32 failed: $(cat "$TMP/n_hdr_u32.err")"
cmp -s "$TMP/n_vecadd_u32_ref.py" "$TMP/n_hdr_u32.py" \
  || fail "3b target nki\\n u32 differs from standalone irnki"

{ printf 'target nki\n'; cat seed/nki/vecadd.unit.om; } \
  | "$OMC" --f32 > "$TMP/n_hdr_f32.py" 2>"$TMP/n_hdr_f32.err" \
  || fail "3b target nki\\n --f32 failed: $(cat "$TMP/n_hdr_f32.err")"
cmp -s "$TMP/n_vecadd_f32_ref.py" "$TMP/n_hdr_f32.py" \
  || fail "3b target nki\\n --f32 differs from standalone irnki"

cat <<'EOF' > "$TMP/n_omi.omi"
target nki
omi
fn vecadd(a: uint, b: uint) -> uint {
  return a + b
}
EOF
"$OMC" < "$TMP/n_omi.omi" > "$TMP/n_omi.py" 2>"$TMP/n_omi.err" \
  || fail "3b .omi target nki failed: $(cat "$TMP/n_omi.err")"
cmp -s "$TMP/n_vecadd_u32_ref.py" "$TMP/n_omi.py" \
  || fail "3b .omi target nki differs from standalone irnki"
pass "3b nki one-shot .om (u32 & --f32) & .omi match standalone irnki byte-for-byte"

# 3c. nki negative controls (invalid shape=29, wrong tag=25, bad magic=20, bad version=21)
printf 'ir\nfn badshape a uint to uint\n  ret add a uint 1\nend\n' | "$OMC" > "$TMP/n_badshape.ir"
neg_rc=0
"$OMC" --target nki --out "$TMP/n_n29.py" < "$TMP/n_badshape.ir" > "$TMP/n_n29.stdout" 2>"$TMP/n_n29.err" || neg_rc=$?
[ "$neg_rc" -eq 29 ] || fail "3c nki non-elementwise shape expected rc=29 got $neg_rc"
[ ! -s "$TMP/n_n29.stdout" ] && [ ! -e "$TMP/n_n29.py" ] || fail "3c nki shape refusal leaked output"

neg_rc=0
"$OMC" --target nki --out "$TMP/n_n25.py" < "$TMP/s_vecadd.ir" > "$TMP/n_n25.stdout" 2>"$TMP/n_n25.err" || neg_rc=$?
[ "$neg_rc" -eq 25 ] || fail "3c nki unsupported i32 tag expected rc=25 got $neg_rc"
[ ! -s "$TMP/n_n25.stdout" ] && [ ! -e "$TMP/n_n25.py" ] || fail "3c nki tag refusal leaked output"

patch_byte "$TMP/n_vecadd.ir" 0 88 "$TMP/n_neg_20.ir"
neg_rc=0
"$OMC" --target nki < "$TMP/n_neg_20.ir" > "$TMP/n_n20.stdout" 2>"$TMP/n_n20.err" || neg_rc=$?
[ "$neg_rc" -eq 20 ] || fail "3c nki bad magic expected rc=20 got $neg_rc"
[ ! -s "$TMP/n_n20.stdout" ] || fail "3c nki bad magic wrote stdout"

patch_byte "$TMP/n_vecadd.ir" 7 2 "$TMP/n_neg_21.ir"
neg_rc=0
"$OMC" --target nki < "$TMP/n_neg_21.ir" > "$TMP/n_n21.stdout" 2>"$TMP/n_n21.err" || neg_rc=$?
[ "$neg_rc" -eq 21 ] || fail "3c nki bad version expected rc=21 got $neg_rc"
[ ! -s "$TMP/n_n21.stdout" ] || fail "3c nki bad version wrote stdout"
pass "3c nki negative controls refused (shape=29, tag=25, bad magic=20, bad version=21; empty stdout, no --out)"

# ---------------------------------------------------------------------------
# 4. Target rv64 (seed/rv64/rv64_lib.om + seed/rv64/rv64_sim.om)
# ---------------------------------------------------------------------------
build_om_standalone "$TMP/rv64_sim" seed/rv64/rv64_sim.om
QEMU_RV64=$(command -v qemu-riscv64 || true)

run_rv64_case() {
  r_name="$1"
  r_src="$2"
  r_exp="$3"
  r_elf="$TMP/rv_${r_name}.elf"
  # One-shot target rv64\n
  { printf 'target rv64\n'; cat "$r_src"; } | "$OMC" --out "$r_elf" > "$TMP/rv_${r_name}.stdout" 2>"$TMP/rv_${r_name}.err" \
    || fail "4 rv64 one-shot failed on $r_name: $(cat "$TMP/rv_${r_name}.err")"
  [ ! -s "$TMP/rv_${r_name}.stdout" ] || fail "4 rv64 --out wrote stdout on $r_name"
  check_rv64_elf_hdr "$r_elf" "4 rv64 $r_name"
  # Strict ir source stays v1. Extended source uses --emit-ir to select v7.
  if [ "${4:-1}" = 7 ]; then
    "$OMC" --emit-ir < "$r_src" > "$TMP/rv_${r_name}.ir" || fail "rv64 $r_name --emit-ir"
    [ "$(hex_slice "$TMP/rv_${r_name}.ir" 7 4)" = 07000000 ] || fail "rv64 $r_name expected scalar v7"
  else
    emit_ir_v1 "$r_src" "$TMP/rv_${r_name}.ir"
  fi
  "$OMC" --target rv64 < "$TMP/rv_${r_name}.ir" > "$TMP/rv_${r_name}_oir.elf" 2>"$TMP/rv_${r_name}_oir.err" \
    || fail "4 rv64 direct OSC1IR failed on $r_name: $(cat "$TMP/rv_${r_name}_oir.err")"
  cmp -s "$r_elf" "$TMP/rv_${r_name}_oir.elf" \
    || fail "4 rv64 one-shot != direct OSC1IR on $r_name"
  # Execute in standalone Pure-OM-2 rv64_sim
  sim_rc=0
  "$TMP/rv64_sim" "$r_elf" >/dev/null 2>"$TMP/rv_${r_name}.sim.err" || sim_rc=$?
  [ "$sim_rc" -eq "$r_exp" ] \
    || fail "4 rv64_sim $r_name exit $sim_rc expected $r_exp ($(cat "$TMP/rv_${r_name}.sim.err"))"
  # Optional qemu-riscv64 cross-check when present
  if [ -n "$QEMU_RV64" ]; then
    chmod 755 "$r_elf"
    q_rc=0
    "$QEMU_RV64" "$r_elf" >/dev/null 2>&1 || q_rc=$?
    [ "$q_rc" -eq "$r_exp" ] || fail "4 qemu-riscv64 $r_name exit $q_rc expected $r_exp"
  fi
  # Native $OMC parity check
  "$OMC" --target "$HOST_TGT" --out "$TMP/rv_${r_name}_nat" < "$r_src" 2>"$TMP/rv_${r_name}_nat.err" \
    || fail "4 native compile failed on $r_name: $(cat "$TMP/rv_${r_name}_nat.err")"
  chmod 755 "$TMP/rv_${r_name}_nat"
  nat_rc=0
  "$TMP/rv_${r_name}_nat" >/dev/null 2>&1 || nat_rc=$?
  [ "$nat_rc" -eq "$r_exp" ] || fail "4 native $r_name exit $nat_rc expected $r_exp"
}

# 4a. Scalar arithmetic, bitwise, helper call, branch, bounded loop + .omi
cat <<'EOF' > "$TMP/rv_arith.om"
fn helper x int y int to int
  a = add mul x 3 sub y 5
  b = rem div a 2 17
  c = xor or and b 15 16 3
  ret shl shr c 1 1
end
fn main to int
  s = int 0
  i = int 1
  while le i 10 bound 16
    s = add s i
    i = add i 1
  end
  if gt s 50
    ret add s helper 7 11
  end
  ret 0
end
EOF
# helper(7,11): a = 21+6=27, b = (27/2)%17 = 13, c = ((13&15)|16)^3 = 29^3 = 30, (30>>1)<<1 = 30; s=55 -> 55+30 = 85
run_rv64_case arith "$TMP/rv_arith.om" 85

run_rv64_case scalar_fd seed/rv64/fd_scalar.om 73 7
"$OMC" --rv64 < seed/rv64/fd_scalar.om > "$TMP/rv_compat.elf" || fail "rv64 compatibility CLI"
cmp -s "$TMP/rv_scalar_fd.elf" "$TMP/rv_compat.elf" || fail "rv64 compatibility ELF differs"
{ printf 'target rv64\nom2\n'; cat seed/rv64/fd_scalar.om; } | "$OMC" --pack-native > "$TMP/rv_fd.omg" \
  || fail "rv64 pack scalar PROGRAM"
"$OMC" --native < "$TMP/rv_fd.omg" > "$TMP/rv_program.elf" || fail "rv64 unpack scalar PROGRAM"
cmp -s "$TMP/rv_scalar_fd.elf" "$TMP/rv_program.elf" || fail "rv64 PROGRAM ELF differs"
for board in --rv64-virt --rv64-virt-uart --rv64-rtl; do
  board_rc=0
  "$OMC" "$board" < "$TMP/rv_fd.omg" > "$TMP/board.out" 2> "$TMP/board.err" || board_rc=$?
  [ "$board_rc" = 9 ] && [ ! -s "$TMP/board.out" ] && [ -s "$TMP/board.err" ] \
    || fail "$board accepted scalar F/D or returned the wrong diagnostic: $board_rc"
done
pass "4a scalar F/D and bitcasts through Linux ELF, source and PROGRAM, IM boards rejected"

# PROGRAM used to redirect before validation and exit without renaming the file.
printf '%som2\nfn main to int\nret 73\nend\n' "$HOST_HDR" | "$OMC" --pack-native > "$TMP/host.omg" || fail "pack host PROGRAM"
"$OMC" --native < "$TMP/host.omg" > "$TMP/host.program" || fail "host PROGRAM reference"
printf 'previous file\n' > "$TMP/sentinel"
mkdir "$TMP/directory"
for arch in "$HOST_TGT" rv64; do
  input="$TMP/host.omg"
  reference="$TMP/host.program"
  header="$HOST_HDR"
  bare_rc=61
  # The Mach-O emitter itself rejects bare units before ob_require_program.
  if [ "$arch" = a64macos ]; then bare_rc=25; fi
  if [ "$arch" = rv64 ]; then
    input="$TMP/rv_fd.omg"
    reference="$TMP/rv_scalar_fd.elf"
    header="target rv64
"
  fi
  cp "$TMP/sentinel" "$TMP/program.out"
  "$OMC" --target "$arch" --out "$TMP/program.out" < "$input" > "$TMP/program.stdout" || fail "$arch PROGRAM --out"
  [ ! -s "$TMP/program.stdout" ] && cmp -s "$reference" "$TMP/program.out" || fail "$arch PROGRAM --out bytes"
  printf '%som2\nfn helper to int\nret 7\nend\n' "$header" | "$OMC" --pack-native > "$TMP/bare.omg" || fail "pack bare $arch"
  program_rc=0
  "$OMC" --out "$TMP/program.out" < "$TMP/bare.omg" > "$TMP/program.stdout" 2> "$TMP/program.err" || program_rc=$?
  [ "$program_rc" = "$bare_rc" ] && [ ! -s "$TMP/program.stdout" ] && [ -s "$TMP/program.err" ] \
    && cmp -s "$reference" "$TMP/program.out" || fail "$arch missing main changed output or returned $program_rc"
  program_rc=0
  "$OMC" --out "$TMP/directory" < "$input" > "$TMP/program.stdout" 2> "$TMP/program.err" || program_rc=$?
  [ "$program_rc" = 2 ] && [ ! -s "$TMP/program.stdout" ] && [ -s "$TMP/program.err" ] && [ -d "$TMP/directory" ] \
    || fail "$arch failed rename reported $program_rc"
  for leftover in "$TMP"/*.omctmp.*; do
    [ ! -e "$leftover" ] || fail "$arch PROGRAM leaked a temporary output"
  done
done
pass "4a host and rv64 PROGRAM --out replacement, missing main and failed rename"

# A global forces the private linker to lay out both helpers and user code
# again. Unpatched call sites used to be zero words (simulator fault 92).
cat > "$TMP/rv_relink.om" <<'EOF'
global cell ulong 1
fn next n ulong to ulong
  put cell 0 add n 1
  ret get cell 0
end
fn main to int
  ret int next 72
end
EOF
build_private_rv64() {
  p="$TMP/rv_$1"
  "$OMC" --target rv64 --out "$p.elf" < "$p.om" || fail "rv64 $1 private calls"
  # A PROGRAM has a mandatory om2 line immediately after its target.
  { printf 'target rv64\nom2\n'; sed '/^om2$/d' "$p.om"; } | "$OMC" --pack-native > "$p.omg" || fail "pack $1"
  "$OMC" --native < "$p.omg" > "$p.packed" || fail "unpack $1"
  cmp -s "$p.elf" "$p.packed" || fail "rv64 $1 private call layout differs"
}
check_private_rv64() {
  build_private_rv64 "$1"
  sim_rc=0
  if [ "$#" -eq 4 ]; then
    "$TMP/rv64_sim" "$p.elf" --replay <"$3" >"$p.sim" || sim_rc=$?
    cmp -s "$4" "$p.sim" || fail "rv64 $1 simulator output differs"
  else
    "$TMP/rv64_sim" "$p.elf" || sim_rc=$?
  fi
  [ "$sim_rc" = "$2" ] || fail "rv64 $1 returned $sim_rc, expected $2"
  if [ -n "$QEMU_RV64" ]; then
    chmod 755 "$p.elf"
    q_rc=0
    if [ "$#" -eq 4 ]; then
      "$QEMU_RV64" "$p.elf" <"$3" >"$p.qemu" || q_rc=$?
      cmp -s "$4" "$p.qemu" || fail "rv64 $1 QEMU output differs"
    else
      "$QEMU_RV64" "$p.elf" || q_rc=$?
    fi
    [ "$q_rc" = "$2" ] || fail "qemu $1 returned $q_rc, expected $2"
  fi
}
check_private_rv64 relink 73
pass "4a rv64 re-emission resolves user calls and global accessors"

# Exercise the original cancellation, overflow, subnormal and NaN checks.
# The source-only instruction is never part of the public OSC1IR format.
cp seed/omc/tests/float/fma.om "$TMP/rv_fma.om"
cp seed/omc/tests/float/globals.om "$TMP/rv_float_globals.om"
cp seed/rv64/fd_fma.om "$TMP/rv_fma_order.om"
check_private_rv64 fma 0
check_private_rv64 float_globals 0
check_private_rv64 fma_order 73

# The 512 literal stores exhaust the scalar register budget if emitted as
# one function. Compare raw bytes to a native run checked against the table.
cp seed/omc/tests/float/lit_round.om "$TMP/rv_round.om"
build_om_standalone "$TMP/round_host" "$TMP/rv_round.om"
"$TMP/round_host" >"$TMP/round.bin" || fail "rv64 literal reference"
[ "$(wc -c <"$TMP/round.bin")" -eq 4096 ] || fail "rv64 literal byte count"
# BSD od uses spaces where GNU od writes leading zeroes.
od -An -v -tx8 "$TMP/round.bin" | tr -s '[:space:]' '\n' |
  sed '/^$/d;s/^0*//;s/^$/0/' >"$TMP/round.hex"
cut -d' ' -f1 seed/omc/tests/float/lit_round.want |
  sed 's/^0*//;s/^$/0/' >"$TMP/round.want"
cmp -s "$TMP/round.want" "$TMP/round.hex" || fail "rv64 literal oracle differs"
check_private_rv64 round 0 /dev/null "$TMP/round.bin"
sed 's/^put g 64 /put g 512 /' "$TMP/rv_round.om" >"$TMP/rv_round_oob.om"
check_private_rv64 round_oob 103 /dev/null /dev/null
pass "4a rv64 512 rounded literals, packed byte equality and bounds"

# Report original lines inside and after a group, including the two
# header lines carried by a PROGRAM. Refusal must preserve a previous file.
for location in inside after; do
  case "$location" in
    inside)
      sed 's/^put g 64 .*/put g 64 bitcast ushort f64 0.0/' "$TMP/rv_round.om" >"$TMP/round_bad.om"
      err=7 ;;
    after)
      sed 's/^ret 0$/ret unknown_value/' "$TMP/rv_round.om" >"$TMP/round_bad.om"
      err=3 ;;
  esac
  { printf 'target rv64\nom2\n'; cat "$TMP/round_bad.om"; } >"$TMP/round_target.om"
  "$OMC" --pack-native <"$TMP/round_target.om" >"$TMP/round.omg" || fail "pack bad literal $location"
  printf 'keep\n' >"$TMP/round.keep"
  cp "$TMP/round.keep" "$TMP/round.out"
  for route in target direct header packed; do
    rc=0
    case "$route" in
      target) "$OMC" --target rv64 --out "$TMP/round.out" <"$TMP/round_bad.om" || rc=$? ;;
      direct) "$OMC" --rv64 <"$TMP/round_bad.om" || rc=$? ;;
      header) "$OMC" --out "$TMP/round.out" <"$TMP/round_target.om" || rc=$? ;;
      packed) "$OMC" --native <"$TMP/round.omg" || rc=$? ;;
    esac >"$TMP/round.stdout" 2>"$TMP/round.err"
    case "$route" in
      target|direct) input="$TMP/round_bad.om" ;;
      header|packed) input="$TMP/round_target.om" ;;
    esac
    line=$(grep -nE '^put g 64 bitcast ushort |^ret unknown_value$' "$input" | cut -d: -f1)
    [ "$rc" = "$err" ] && [ ! -s "$TMP/round.stdout" ] &&
      cmp -s "$TMP/round.keep" "$TMP/round.out" &&
      grep -q "^omc: line $line: error $err$" "$TMP/round.err" ||
      fail "rv64 $location $route expected line $line error $err, got $rc"
  done
done
pass "4a rv64 literal diagnostics preserve source lines and output"

# Reused constants already fit the vreg table. Keep a near-full call
# table valid, and force a separate long run across branches and loops.
build_om_standalone "$TMP/store_cases" seed/omc/tests/rv64-constant-stores.om
"$TMP/store_cases" >"$TMP/rv_repeat.om" || fail "rv64 repeated stores fixture"
"$TMP/store_cases" flow >"$TMP/rv_flow.om" || fail "rv64 branch stores fixture"
check_private_rv64 repeat 73
check_private_rv64 flow 73
pass "4a rv64 repeated constants, call capacity and conditional stores"

# A global forces a second layout. Reuse the same helper across functions,
# then check the first call returning through the private link register.
cat > "$TMP/rv_nan_payload.om" <<'EOF'
om2
global keep f32 1
fn product a f32 b f32 c f32 to f32
  ret fma a b c
end
fn pair64 a f64 b f64 to f64
  ret sub a b
end
fn main to int
  q = bitcast f32 uint 0xffc00001
  s = bitcast f32 uint 0x7f800007
  inf = bitcast f32 uint 0x7f800000
  put keep 0 product q 2.0f32 1.0f32
  if ne bitcast uint get keep 0 0xffc00001
    ret 11
  end
  if ne bitcast uint fma q s q 0x7fc00007
    ret 12
  end
  if ne bitcast uint product s q bitcast f32 uint 0xff800002 0xffc00002
    ret 13
  end
  if ne bitcast uint fma 0.0f32 inf q 0x7fc00000
    ret 14
  end
  if ne bitcast uint fma inf 0.0f32 s 0x7fc00007
    ret 15
  end
  if ne bitcast uint add q s 0x7fc00007
    ret 16
  end
  if ne bitcast uint div q 1.0f32 0xffc00001
    ret 17
  end
  wide = f64 q
  if ne bitcast ulong wide 0xfff8000020000000
    ret 18
  end
  if ne bitcast uint f32 wide 0xffc00001
    ret 19
  end
  sign = bitcast f64 ulong 0x7ff0000000000080
  if ne bitcast uint f32 sign 0x7fc00000
    ret 20
  end
  if ne bitcast ulong pair64 1.0f64 wide 0xfff8000020000000
    ret 21
  end
  if ne bitcast ulong mul wide sign 0x7ff8000000000080
    ret 22
  end
  if ne bitcast ulong fma wide sign 1.0f64 0x7ff8000000000080
    ret 23
  end
  ret int fma 8.0f64 9.0f64 1.0f64
end
EOF
check_private_rv64 nan_payload 73
pass "4a rv64 NaN selection, invalid products, payload conversion and relinking"
"$OMC" --rv64 < "$TMP/rv_fma_order.om" > "$TMP/rv_fma.direct" || fail "rv64 direct om2 FMA"
cmp -s "$TMP/rv_fma_order.elf" "$TMP/rv_fma.direct" || fail "rv64 direct om2 FMA differs"
# Packed L554 programs have a mandatory om2 header and historical scalar
# identifiers such as field. Do not enable unrelated keywords on this path.
cat > "$TMP/rv_legacy_field.om" <<'EOF'
fn number field ulong to int
  ret int field
end
fn main to int
  ret number 73
end
EOF
check_private_rv64 legacy_field 73
for literal in 0x 0X49 0xAC 0x00000000000000001 -0x1; do
  rc=0
  printf 'om2\nfn main to int\nret int %s\nend\n' "$literal" | "$OMC" --target rv64 \
    > "$TMP/reject.out" 2> "$TMP/reject.err" || rc=$?
  [ "$rc" = 6 ] && [ ! -s "$TMP/reject.out" ] || fail "rv64 malformed literal $literal rc=$rc"
done
printf 'target rv64\nomi\nfn main() -> int {\n  return int(fma(f64(2), f64(3), f64(1)))\n}\n' > "$TMP/rv_fma.omi"
"$OMC" --out "$TMP/rv_fma_omi.elf" < "$TMP/rv_fma.omi" || fail "rv64 .omi FMA"
sim_rc=0
"$TMP/rv64_sim" "$TMP/rv_fma_omi.elf" || sim_rc=$?
[ "$sim_rc" = 7 ] || fail "rv64 .omi FMA returned $sim_rc"
printf 'fn main to int\nret int fma 2.0f64 3.0f64 1.0f64\nend\n' > "$TMP/rv_only.om"
cp seed/omc/tests/float/intrinsics.om "$TMP/rv_intrinsics.om"
cp seed/omc/tests/float/vreg.om "$TMP/rv_vreg.om"
check_private_rv64 intrinsics 0
check_private_rv64 vreg 0
# A plain RISC-V FMIN would return 3 in the first case. Omega quiets the
# signaling operand and preserves its bits, as on the two host backends.
cat > "$TMP/rv_nan_priority.om" <<'EOF'
om2
fn choose x f32 y f32 a f64 b f64 to int
  if ne bitcast uint fmin x 3.0f32 0xffc12345
    ret 11
  end
  if ne bitcast uint fmax 3.0f32 x 0xffc12345
    ret 12
  end
  if ne bitcast uint fmin x y 0xffc12345
    ret 13
  end
  if ne bitcast uint fmax y x 0x7fc54321
    ret 14
  end
  if ne bitcast uint fsqrt x 0xffc12345
    ret 15
  end
  if ne bitcast ulong fmax a b 0x7ff8000000123456
    ret 16
  end
  if ne bitcast ulong fmin b a 0x7ff8000000123456
    ret 17
  end
  if ne bitcast ulong fmax a neg a 0xfff8000000000678
    ret 18
  end
  if ne bitcast ulong fsqrt a 0xfff8000000000678
    ret 19
  end
  if ne bitcast ulong fabs a 0x7ff8000000000678
    ret 20
  end
  if ne fmax a 3.0f64 3.0f64
    ret 21
  end
  ret 73
end
fn main to int
  x = bitcast f32 uint 0xff812345
  y = bitcast f32 uint 0x7f854321
  a = bitcast f64 ulong 0xfff8000000000678
  b = bitcast f64 ulong 0x7ff0000000123456
  ret choose x y a b
end
EOF
check_private_rv64 nan_priority 73
for name in only intrinsics; do
  for dst in --emit-ir --sem-id --rv64-virt --rv64-virt-uart --rv64-rtl; do
    rc=0
    "$OMC" "$dst" < "$TMP/rv_$name.om" > "$TMP/reject.out" 2> "$TMP/reject.err" || rc=$?
    case "$dst" in --emit-ir|--sem-id) want=7 ;; *) want=3 ;; esac
    [ "$rc" = "$want" ] && [ ! -s "$TMP/reject.out" ] && [ -s "$TMP/reject.err" ] || fail "$dst $name rc=$rc"
  done
done
pass "4a rv64 sqrt, abs, min/max, signed zero and NaN priority"
for bad in fma_ir:3 fma_int:7 fma_int2:7 fma_int3:7 fma_ambig:11 fma_ambig2:11 fma_ambig3:11 fma_mix2:7 fma_mix3:7 int_put:7 \
  intr_int:7 intr_ambig:11 intr_mixed:7; do
  rc=0
  "$OMC" --target rv64 --out "$TMP/reject.elf" < "seed/omc/tests/float/neg_${bad%:*}.om" \
    > "$TMP/reject.out" 2> "$TMP/reject.err" || rc=$?
  [ "$rc" = "${bad#*:}" ] && [ ! -s "$TMP/reject.out" ] && [ ! -e "$TMP/reject.elf" ] && [ -s "$TMP/reject.err" ] \
    || fail "rv64 negative $bad rc=$rc"
done
pass "4a rv64 private fused F/D, typed globals, operand order and target isolation"

# Keep equal-length ulong, f32 and f64 references distinct. A nested edit
# must preserve the caller's slots, negative zero and a noncanonical NaN.
cp seed/omc/tests/float/arrays.om "$TMP/rv_arrays.om"
check_private_rv64 arrays 0
cat > "$TMP/rv_typed.om" <<'EOF'
om2
global calls ulong 1
fn init32 to f32
  put calls 0 add get calls 0 1
  ret bitcast f32 uint 0x80000000
end
fn fill32 x edit f32 3 seedv view f64 3 to void
  put x 1 f32 get seedv 2
  put x 2 bitcast f32 uint 0xffc12345
end
fn inner32 x edit f32 3 y view f64 3 n ulong to bool
  local = new f32 3 f32 n
  fill32 x y
  if ne get local 0 f32 n
    ret false
  end
  ret eq get local 2 f32 n
end
fn main to int
  a = new f32 3 init32
  b = new f64 3 add 1.25f64 2.5f64
  c = new ulong 3 0
  put c 2 73
  if ne get calls 0 1
    ret 21
  end
  if not inner32 a b 3
    ret 22
  end
  if ne bitcast uint get a 0 0x80000000
    ret 23
  end
  if ne get a 1 3.75f32
    ret 24
  end
  if ne bitcast uint get a 2 0xffc12345
    ret 25
  end
  if ne get b 0 3.75f64
    ret 26
  end
  ret int get c 2
end
EOF
check_private_rv64 typed 73
cat > "$TMP/rv_full32.om" <<'EOF'
fn main to int
  v = new f32 8192 1.5f32
  put v 8191 71.5f32
  ret int add get v 8191 get v 0
end
EOF
check_private_rv64 full32 73
sed 's/put v 8191/put v 8192/' "$TMP/rv_full32.om" > "$TMP/rv_past32.om"
check_private_rv64 past32 103
# The byte global and three singles each take one aligned 16-byte slot.
# Exactly 4092 doubles fit after them. One more would fit without padding.
cat > "$TMP/rv_mixedlimit.om" <<'EOF'
om2
global marker uchar 1
fn touch src view f32 3 dst edit f64 4092 to void
  put dst 4091 fma get dst 0 2.0f64 f64 get src 2
end
fn main to int
  put marker 0 73
  src = new f32 3 bitcast f32 uint 0xff812345
  dst = new f64 4092 36.0f64
  touch src dst
  if ne bitcast ulong get dst 4091 0xfff82468a0000000
    ret 18
  end
  if ne get dst 4090 36.0f64
    ret 19
  end
  if ne bitcast uint get src 2 0xff812345
    ret 20
  end
  ret int get marker 0
end
EOF
check_private_rv64 mixedlimit 73
sed 's/4092/4093/g' "$TMP/rv_mixedlimit.om" > "$TMP/rv_mixedpast.om"
sed 's/new f32 8192/new f32 8193/' "$TMP/rv_full32.om" > "$TMP/rv_large32.om"
sed 's/new f32 8192/new f32 0/' "$TMP/rv_full32.om" > "$TMP/rv_empty32.om"
cat > "$TMP/rv_wrongtype.om" <<'EOF'
fn val x view f64 3 to int
  ret int get x 0
end
fn main to int
  x = new ulong 3 0
  ret val x
end
EOF
sed 's/x = new ulong 3 0/x = new f32 3 0.0f32/' "$TMP/rv_wrongtype.om" > "$TMP/rv_wrongwidth.om"
for bad in large32 empty32 wrongtype wrongwidth mixedpast; do
  rc=0
  "$OMC" --target rv64 --out "$TMP/fail_$bad.elf" < "$TMP/rv_$bad.om" > "$TMP/reject.out" 2> "$TMP/reject.err" || rc=$?
  [ "$rc" = 61 ] && [ ! -s "$TMP/reject.out" ] && [ ! -e "$TMP/fail_$bad.elf" ] && [ -s "$TMP/reject.err" ] \
    || fail "rv64 floating local $bad rc=$rc"
done
for dst in --rv64-virt --rv64-virt-uart --rv64-rtl; do
  rc=0
  "$OMC" "$dst" < "$TMP/rv_full32.om" > "$TMP/reject.out" 2> "$TMP/reject.err" || rc=$?
  [ "$rc" = 61 ] && [ ! -s "$TMP/reject.out" ] && [ -s "$TMP/reject.err" ] || fail "$dst floating local rc=$rc"
done
pass "4a rv64 typed local arrays, one-time fill, bounds and reference checks"

# Exercise signed loads and adjacent elements in both storage paths.
cp seed/omc/tests/float/bitcast_int.om "$TMP/rv_bitcast_int.om"
check_private_rv64 bitcast_int 0
cat > "$TMP/rv_int_globals.om" <<'EOF'
global x byte 4
global y uchar 4
global half short 4
global word int 4
global spare uint 4
fn main to int
  put x 1 byte -1
  put x 0 byte -128
  put y 0 uchar 255
  put half 1 short -1
  put half 0 short -32768
  put word 1 int -1
  put word 0 bitcast int uint 2147483648
  put spare 0 uint 4294967295
  if or ne long get x 0 -128 ne ulong get y 0 255
    ret 21
  end
  if or ne long get half 0 -32768 ne long get word 0 -2147483648
    ret 22
  end
  if or ne long get x 1 -1 ne long get half 1 -1
    ret 23
  end
  if or ne get word 1 -1 ne ulong get spare 0 4294967295
    ret 24
  end
  ret 73
end
EOF
check_private_rv64 int_globals 73
cat > "$TMP/rv_int_locals.om" <<'EOF'
om2
global calls ulong 1
fn seedval to int
  put calls 0 add get calls 0 1
  ret -1
end
fn subword a edit byte 3 b view uchar 3 c edit short 3 d view ushort 3 to bool
  if ne long get a 1 -127
    ret false
  end
  if ne ulong get b 2 255
    ret false
  end
  put a 2 bitcast byte get b 0
  if ne long get c 2 -32767
    ret false
  end
  put c 1 bitcast short get d 0
  ret eq ulong get d 1 65535
end
fn word a edit int 3 b view uint 3 c view long 3 d edit ulong 3 to bool
  if ne long get a 2 -1
    ret false
  end
  if ne ulong get b 1 4294967295
    ret false
  end
  put a 1 bitcast int uint 2147483648
  put d 2 bitcast ulong get c 2
  ret eq get d 1 73
end
fn main to int
  a = new byte 3 byte -127
  b = new uchar 3 uchar 255
  c = new short 3 short -32767
  d = new ushort 3 ushort 65535
  e = new int 3 seedval
  f = new uint 3 uint 4294967295
  g = new long 3 long -1
  h = new ulong 3 73
  if not subword a b c d
    ret 11
  end
  if ne long get a 2 -1
    ret 12
  end
  if ne long get c 1 -1
    ret 13
  end
  if not word e f g h
    ret 14
  end
  if ne get calls 0 1
    ret 15
  end
  if ne long get e 1 -2147483648
    ret 16
  end
  if ne get h 2 18446744073709551615
    ret 17
  end
  ret int get h 0
end
EOF
check_private_rv64 int_locals 73
sed 's/put a 2/put a 3/' "$TMP/rv_int_locals.om" >"$TMP/rv_int_past.om"
check_private_rv64 int_past 103
sed 's/new byte 3 byte -127/new uchar 3 uchar 127/' "$TMP/rv_int_locals.om" >"$TMP/rv_sign8.om"
sed 's/new short 3 short -32767/new ushort 3 ushort 32767/' "$TMP/rv_int_locals.om" >"$TMP/rv_sign16.om"
sed 's/new int 3 seedval/new uint 3 uint 1/' "$TMP/rv_int_locals.om" >"$TMP/rv_sign32.om"
sed 's/new long 3 long -1/new ulong 3 1/' "$TMP/rv_int_locals.om" >"$TMP/rv_sign64.om"
printf 'global b byte 3\nfn main to int\nret int write 1 b 0 3\nend\n' >"$TMP/rv_signed_io.om"
printf 'sentinel' >"$TMP/sentinel"
check_rv64_local_refusal() {
  cp "$TMP/sentinel" "$TMP/untouched"
  rc=0
  "$OMC" --target rv64 --out "$TMP/untouched" <"$TMP/rv_$1.om" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$?
  [ "$rc" = "${2:-61}" ] && [ ! -s "$TMP/reject.out" ] && [ -s "$TMP/reject.err" ] \
    && cmp -s "$TMP/sentinel" "$TMP/untouched" || fail "rv64 $1 refusal rc=$rc"
  if [ "$#" = 3 ]; then
    printf 'omc: line %s: error %s\n' "$3" "$2" >"$TMP/expected.err"
  else
    printf 'omgc: unsupported RV64 source or resource limit\n' >"$TMP/expected.err"
  fi
  cmp -s "$TMP/expected.err" "$TMP/reject.err" || fail "rv64 $1 diagnostic differs"
}
check_rv64_local_refusal sign8 7 41
check_rv64_local_refusal sign16 7 41
check_rv64_local_refusal sign32 7 50
check_rv64_local_refusal sign64 7 50
check_rv64_local_refusal signed_io
for dst in --rv64-virt --rv64-virt-uart --rv64-rtl; do
  rc=0
  "$OMC" "$dst" <"$TMP/rv_int_globals.om" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$?
  [ "$rc" = 61 ] && [ ! -s "$TMP/reject.out" ] && [ -s "$TMP/reject.err" ] || fail "$dst integer globals rc=$rc"
done
pass "4a rv64 signed and unsigned integer arrays, checked references and byte I/O"

# One typed helper handles two distinct buffers. Exercise both end offsets,
# embedded NUL and 0xff, a writable input and read-only output references.
cat > "$TMP/rv_bytepair.om" <<'EOF'
fn receive dst edit uchar 8 to long
  ret read 0 dst 2 4
end
fn sendbuf src view uchar 8 to long
  ret write 1 src 1 6
end
fn main to int
  data = new uchar 8 65
  other = new uchar 8 66
  n = receive data
  if ne n 4
    ret 21
  end
  if or ne get data 0 65 ne get data 7 65
    ret 22
  end
  if ne read 0 data 8 0 0
    ret 23
  end
  if ne write 1 data 8 0 0
    ret 24
  end
  if ne sendbuf data 6
    ret 25
  end
  if ne sendbuf other 6
    ret 26
  end
  ret 73
end
EOF
printf '\000\377B\012' >"$TMP/io.in"
printf 'A\000\377B\012ABBBBBB' >"$TMP/io.want"
: >"$TMP/io.empty"
check_private_rv64 bytepair 73 "$TMP/io.in" "$TMP/io.want"
sed 's/read 0 dst 2 4/read 0 dst 7 2/' "$TMP/rv_bytepair.om" >"$TMP/rv_readpast.om"
sed 's/write 1 src 1 6/write 1 src 7 2/' "$TMP/rv_bytepair.om" >"$TMP/rv_writepast.om"
sed 's/write 1 src 1 6/write 1 src 18446744073709551615 2/' "$TMP/rv_bytepair.om" >"$TMP/rv_wrapoff.om"
sed 's/write 1 src 1 6/write 1 src 2 18446744073709551615/' "$TMP/rv_bytepair.om" >"$TMP/rv_wraplen.om"
sed 's/write 1 src 1 6/write 1 src 9 0/' "$TMP/rv_bytepair.om" >"$TMP/rv_pastzero.om"
for name in readpast writepast wrapoff wraplen pastzero; do
  check_private_rv64 "$name" 103 "$TMP/io.in" "$TMP/io.empty"
done
sed 's/receive dst edit/receive dst view/' "$TMP/rv_bytepair.om" >"$TMP/rv_readonly.om"
sed 's/uchar/byte/g' "$TMP/rv_bytepair.om" >"$TMP/rv_signedbuf.om"
sed 's/read 0 dst/read 1 dst/' "$TMP/rv_bytepair.om" >"$TMP/rv_badfd.om"
cat > "$TMP/rv_indirect.om" <<'EOF'
fn fill a edit uchar 2 to long
  ret read 0 a 0 2
end
fn invalid b view uchar 2 to long
  ret fill b
end
fn main to int
  buf = new uchar 2 0
  ret int invalid buf
end
EOF
for bad in readonly signedbuf badfd indirect; do
  check_rv64_local_refusal "$bad"
done
pass "4a rv64 local byte I/O, exact slices, overflow and edit rights"

# The private argument ABI starts at the Linux entry stack. Compare to
# the host as well as the independent RV64 loader when QEMU is available.
check_rv64_args() {
  build_private_rv64 "$1"
  "$OMC" --rv64 <"$p.om" >"$p.direct" || fail "rv64 $1 direct"
  cmp -s "$p.elf" "$p.direct" || fail "rv64 $1 direct bytes differ"
  arg_exit=$2
  arg_want=$3
  shift 3
  rc=0
  "$TMP/rv64_sim" "$p.elf" -- "$@" >"$p.sim" || rc=$?
  [ "$rc" = "$arg_exit" ] && cmp -s "$arg_want" "$p.sim" || fail "rv64 $p arguments rc=$rc"
  if [ -n "$QEMU_RV64" ]; then
    chmod 755 "$p.elf"
    rc=0
    "$QEMU_RV64" "$p.elf" "$@" >"$p.qemu" || rc=$?
    [ "$rc" = "$arg_exit" ] && cmp -s "$arg_want" "$p.qemu" || fail "QEMU $p arguments rc=$rc"
  fi
}
cp seed/omc/tests/rv64-arguments.om "$TMP/rv_args.om"
printf '##cat###tool' >"$TMP/args.want"
build_om_standalone "$TMP/args_host" "$TMP/rv_args.om"
rc=0
"$TMP/args_host" cat tool '' >"$TMP/args.host" || rc=$?
[ "$rc" = 73 ] && cmp -s "$TMP/args.want" "$TMP/args.host" || fail "argument host reference rc=$rc"
check_rv64_args args 73 "$TMP/args.want" cat tool ''
cat >"$TMP/rv_echoargs.om" <<'EOF'
global buf uchar 4096
fn main to int
  for i ulong ulong argcnt bound 128
    n = argread i buf 0 len buf
    if lt n 0
      ret 41
    end
    if ne write 1 buf 0 ulong n n
      ret 42
    end
  end
  ret 73
end
EOF
word=$(printf 'a b\303\251')
printf '%s--replay--%s' "$TMP/rv_echoargs.elf" "$word" >"$TMP/echo.want"
check_rv64_args echoargs 73 "$TMP/echo.want" --replay -- "$word"
for expression in 'ulong argcnt b 0 0' '1 b 1 2' '1 b 3 0' '1 b 0 18446744073709551615'; do
  printf 'fn main to int\nb = new uchar 2 0\nret int argread %s\nend\n' "$expression" >"$TMP/rv_argtrap.om"
  check_rv64_args argtrap 103 "$TMP/io.empty" abc
done
pass "4a rv64 Linux argument bytes, nested calls, bounds and short buffers"

# Guest argument strings must never grant stdin access.
rc=0
"$TMP/rv64_sim" "$TMP/rv_bytepair.elf" -- --replay <"$TMP/io.in" >"$TMP/actual" 2>"$TMP/err" || rc=$?
[ "$rc" = 92 ] && [ ! -s "$TMP/actual" ] || fail "guest option enabled replay rc=$rc"
rc=0
"$TMP/rv64_sim" "$TMP/rv_bytepair.elf" --replay -- guest <"$TMP/io.in" >"$TMP/actual" || rc=$?
[ "$rc" = 73 ] && cmp -s "$TMP/io.want" "$TMP/actual" || fail "replay with guest args rc=$rc"
printf 'fn main to int\nret int argcnt\nend\n' >"$TMP/rv_count.om"
build_private_rv64 count
check_guest_count() {
  count_want=$1
  shift
  rc=0
  "$TMP/rv64_sim" "$TMP/rv_count.elf" "$@" >"$TMP/actual" 2>"$TMP/err" || rc=$?
  [ "$rc" = "$count_want" ] && [ ! -s "$TMP/actual" ] || fail "guest argument count $rc, expected $count_want"
  if [ "$rc" = 90 ]; then
    [ -s "$TMP/err" ] || fail "missing guest argument diagnostic"
  fi
}
check_guest_limits() {
  check_guest_count 1 --replay
  check_guest_count 90 --unknown
  set --
  while [ "$#" -lt 127 ]; do set -- "$@" ''; done
  check_guest_count 128 -- "$@"
  check_guest_count 90 -- "$@" extra
  long_arg=$(printf '%04095d' 0)
  check_guest_count 2 -- "$long_arg"
  check_guest_count 90 -- "$long_arg"x
  set -- "$long_arg" "$long_arg" "$long_arg" "$long_arg"
  check_guest_count 90 -- "$@" "$@" "$@" "$@"
}
check_guest_limits
pass "4a rv64 simulator separates replay and bounds the Linux entry stack"

sed 's/b edit uchar/b view uchar/' "$TMP/rv_args.om" >"$TMP/rv_argview.om"
printf 'fn main to int\nbuf = new uchar 8 0\nx = ulong 1\nret int argread 1 x 0 4\nend\n' >"$TMP/rv_argscalar.om"
sed 's/x = ulong 1/x = new ulong 4 0/' "$TMP/rv_argscalar.om" >"$TMP/rv_argwords.om"
check_rv64_local_refusal argview 20 8
for bad in argscalar argwords; do
  check_rv64_local_refusal "$bad"
done
printf 'global b uchar 8\nfn main to int\nret int argread 1 b 0 4\nend\n' >"$TMP/rv_argonly.om"
for source in count argonly; do
  for dst in --rv64-virt --rv64-virt-uart --rv64-rtl --emit-ir; do
    exp=3
    rc=0
    "$OMC" "$dst" <"$TMP/rv_$source.om" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$?
    [ "$rc" = "$exp" ] && [ ! -s "$TMP/reject.out" ] && [ -s "$TMP/reject.err" ] || fail "$dst $source refusal rc=$rc"
    # OSC1IR regions accept the global. Refuse the Linux-only argread itself.
    if [ "$dst" = --emit-ir ] && [ "$source" = argonly ]; then
      printf "omc: line 3: error 3\n" | cmp -s - "$TMP/reject.err" || fail "argread refusal must identify line 3"
    fi
  done
done
pass "4a rv64 arguments require writable byte arrays and Linux source"

# Run the generator itself on RV64. Its output must match the exact
# sources compiled and executed by the repeat and flow checks above.
cp seed/omc/tests/rv64-constant-stores.om "$TMP/rv_generator.om"
check_rv64_args generator 0 "$TMP/rv_repeat.om"
check_rv64_args generator 0 "$TMP/rv_flow.om" flow
check_rv64_args generator 2 "$TMP/io.empty" bad extra
pass "4a rv64 generator reconstructs both programs byte for byte"

cp seed/omc/tests/rv64-views.om "$TMP/rv_views.om"
build_om_standalone "$TMP/views_host" "$TMP/rv_views.om"
printf 'OK#cat#' >"$TMP/views.want"
rc=0
"$TMP/views_host" cat >"$TMP/views.host" || rc=$?
[ "$rc" = 73 ] && cmp -s "$TMP/views.want" "$TMP/views.host" || fail "view host reference rc=$rc"
check_rv64_args views 73 "$TMP/views.want" cat
check_rv64_args views 43 "$TMP/io.empty" nope
sed 's/get x 0/get x len x/' "$TMP/rv_views.om" >"$TMP/rv_textpast.om"
sed 's/put p sub len p 1/put p len p/' "$TMP/rv_views.om" >"$TMP/rv_fpast.om"
sed 's/write 1 b 0 len b/write 1 b 1 len b/' "$TMP/rv_views.om" >"$TMP/rv_iopast.om"
for kind in textpast fpast iopast; do
  check_rv64_args "$kind" 103 "$TMP/io.empty" cat
done
pass "4a rv64 eight argument slots, forwarded edits, dynamic lengths and checked views"

cp seed/omc/tests/rv64-parts.om "$TMP/rv_parts.om"
build_om_standalone "$TMP/parts_host" "$TMP/rv_parts.om"
printf 'BC#cat#' >"$TMP/parts.want"
rc=0
"$TMP/parts_host" cat >"$TMP/parts.host" || rc=$?
[ "$rc" = 73 ] && cmp -s "$TMP/parts.want" "$TMP/parts.host" || fail "part host reference rc=$rc"
check_rv64_args parts 73 "$TMP/parts.want" cat
check_rv64_args parts 32 "$TMP/io.empty" ''
sed 's/part whole step 1 step 3/part whole 3 3/' "$TMP/rv_parts.om" >"$TMP/rv_partpast.om"
check_rv64_args partpast 103 "$TMP/io.empty" cat

# Use the original OM-2 examples so the backends share one language contract.
s4=seed/omc/om2/s4
for name in p-ok v-ok v-text-empty; do
  cp "$s4/$name.om" "$TMP/rv_$name.om"
  check_rv64_args "$name" 0 "$TMP/io.empty"
done
for name in p-o p-wrap p-tail p-text-empty v-text-empty-get v-text-empty-write; do
  cp "$s4/$name.om" "$TMP/rv_$name.om"
  check_rv64_args "$name" 103 "$TMP/io.empty"
done
cp "$s4/v-write.om" "$TMP/rv_v-write.om"
check_rv64_args v-write 0 "$s4/v-write.out"
cp "$s4/p-order.om" "$TMP/rv_p-order.om"
check_rv64_args p-order 102 "$TMP/io.empty"
for name in base fresh global local sized stmt two type viewedit vieweditkw write; do
  cp "$s4/p-bad-$name.om" "$TMP/rv_p-bad-$name.om"
done
check_rv64_local_refusal p-bad-base 19 8
check_rv64_local_refusal p-bad-fresh 27 10
check_rv64_local_refusal p-bad-global 19 8
check_rv64_local_refusal p-bad-local 9 5
check_rv64_local_refusal p-bad-sized 7 8
check_rv64_local_refusal p-bad-stmt 9 5
check_rv64_local_refusal p-bad-two 19 8
check_rv64_local_refusal p-bad-type 7 9
check_rv64_local_refusal p-bad-viewedit 20 7
check_rv64_local_refusal p-bad-vieweditkw 20 8
check_rv64_local_refusal p-bad-write 9 5
cp "$s4/v-bad-text-empty.om" "$TMP/rv_emptyindex.om"
check_rv64_local_refusal emptyindex 21 5
printf 'om2\nfn f a edit uchar 4 fresh int to int\nret 0\nend\nfn main to int\nret 0\nend\n' >"$TMP/rv_freshparam.om"
check_rv64_local_refusal freshparam 16 2
for word in inline fresh part unroll rotr rotl; do
  printf 'om2\nfn f %s int to int\nret 0\nend\nfn main to int\nret 0\nend\n' "$word" >"$TMP/rv_badname.om"
  check_rv64_local_refusal badname 16 2
done
# Packing adds an om2 header. Exercise the legacy spelling directly.
"$OMC" --target rv64 --out "$TMP/part-om1" <"$s4/p-om1.om" || fail "part in OM-1"
rc=0
"$TMP/rv64_sim" "$TMP/part-om1" >"$TMP/legacy.out" || rc=$?
[ "$rc" = 7 ] && [ ! -s "$TMP/legacy.out" ] || fail "OM-1 part function rc=$rc"
pass "4a rv64 checked parts, parent extents, operand order and access rights"

# Use regular files. Mixing sequential and positioned calls detects an
# incorrect seek on either descriptor, even if the byte counts match.
printf abcdef >"$TMP/seek.in"
printf 'ab#bcde#!' >"$TMP/seek.want"
cp seed/omc/tests/rv64-positioned.om "$TMP/rv_positioned.om"
build_om_standalone "$TMP/seek_host" "$TMP/rv_positioned.om"
rc=0
"$TMP/seek_host" <"$TMP/seek.in" >"$TMP/seek.host" || rc=$?
[ "$rc" = 73 ] && cmp -s "$TMP/seek.want" "$TMP/seek.host" || fail "positioned host rc=$rc"
check_rv64_positioned() {
  build_private_rv64 "$1"
  "$OMC" --rv64 <"$p.om" >"$p.direct" || fail "rv64 $1 direct"
  cmp -s "$p.elf" "$p.direct" || fail "rv64 $1 direct bytes differ"
  rc=0
  "$TMP/rv64_sim" "$p.elf" --replay --positioned <"$TMP/seek.in" >"$p.sim" || rc=$?
  [ "$rc" = "$2" ] && cmp -s "$3" "$p.sim" || fail "rv64 $1 simulator rc=$rc"
  if [ -n "$QEMU_RV64" ]; then
    chmod 755 "$p.elf"
    rc=0
    "$QEMU_RV64" "$p.elf" <"$TMP/seek.in" >"$p.qemu" || rc=$?
    [ "$rc" = "$2" ] && cmp -s "$3" "$p.qemu" || fail "rv64 $1 QEMU rc=$rc"
  fi
}
check_rv64_positioned positioned 73 "$TMP/seek.want"
# A guest argument cannot opt in, even when ordinary reads are enabled.
rc=0
"$TMP/rv64_sim" "$p.elf" --replay -- --positioned <"$TMP/seek.in" >"$p.denied" 2>"$p.err" || rc=$?
[ "$rc" = 92 ] && [ ! -s "$p.denied" ] || fail "rv64 positioned permission rc=$rc"
sed 's/pread 0 bytes len bytes 0 long 0/pread 0 bytes len bytes 1 div long 1 long 0/' "$TMP/rv_positioned.om" >"$TMP/rv_seekpast.om"
check_rv64_positioned seekpast 103 "$TMP/seek.want"
cp "$s4/v-pwrite-text.om" "$TMP/rv_pwrite.om"
check_rv64_positioned pwrite 0 "$s4/v-pwrite-text.out"
rc=0
"$TMP/rv64_sim" "$p.elf" --positioned >"$p.alone" || rc=$?
[ "$rc" = 0 ] && cmp -s "$s4/v-pwrite-text.out" "$p.alone" || fail "rv64 positioned alone rc=$rc"
rc=0
"$TMP/rv64_sim" "$p.elf" --replay >"$p.denied" 2>"$p.err" || rc=$?
[ "$rc" = 92 ] && [ ! -s "$p.denied" ] || fail "rv64 replay allowed pwrite rc=$rc"
# Refuse a range crossing the simulator limit before touching stdout.
sed 's/len v 0$/len v 1048575/' "$s4/v-pwrite-text.om" >"$TMP/rv_seeklimit.om"
build_private_rv64 seeklimit
rc=0
"$TMP/rv64_sim" "$p.elf" --positioned >"$p.denied" 2>"$p.err" || rc=$?
[ "$rc" = 92 ] && [ ! -s "$p.denied" ] || fail "rv64 positioned limit rc=$rc"
for kind in view text; do
  cp "$s4/v-bad-pread-$kind.om" "$TMP/rv_pread-$kind.om"
done
check_rv64_local_refusal pread-view 20 4
check_rv64_local_refusal pread-text 20 5
printf 'om2\nfn main to int\nn = pread 0\nret 0\nend\n' >"$TMP/rv_missingbuf.om"
check_rv64_local_refusal missingbuf 4 4
printf 'om2\nfn main to int\nn = pread 0 view b 0 1 0\nret 0\nend\n' >"$TMP/rv_badbuf.om"
check_rv64_local_refusal badbuf 3 3
pass "4a rv64 positioned byte I/O, file offsets, bounds, permissions and opt-in"

s2=seed/omc/om2/s2
# Compare rolled and expanded programs on both RV64 runners and check the
# ordinary source, direct source and packed PROGRAM compiler entries.
for name in u1 u1r fold-guard fold-guard-r fold-trap fold-trap-r inner-break; do
  cp "$s2/$name.om" "$TMP/rv_$name.om"
  case "$name" in
    u1|u1r) want=117 ;;
    fold-guard*) want=150 ;;
    fold-trap*) want=101 ;;
    inner-break) want=8 ;;
  esac
  check_rv64_args "$name" "$want" "$TMP/io.empty"
done
cp seed/omc/tests/rv64-unroll.om "$TMP/rv_expanded.om"
sed 's/ unroll$//;s/ inline$//' "$TMP/rv_expanded.om" >"$TMP/rv_rolled.om"
sed 's/a = rotl a 1/a = rotl a 8/' "$TMP/rv_expanded.om" >"$TMP/rv_badrotate.om"
check_rv64_args expanded 73 "$TMP/io.empty"
check_rv64_args rolled 73 "$TMP/io.empty"
check_rv64_args badrotate 107 "$TMP/io.empty"
for name in break continue write-i k0 k65 kname growth idx; do
  cp "$s2/bad-$name.om" "$TMP/rv_unr-$name.om"
done
check_rv64_local_refusal unr-break 9 4
check_rv64_local_refusal unr-continue 9 4
check_rv64_local_refusal unr-write-i 7 4
check_rv64_local_refusal unr-k0 8 3
check_rv64_local_refusal unr-k65 8 3
check_rv64_local_refusal unr-kname 16 4
check_rv64_local_refusal unr-growth 14 6
check_rv64_local_refusal unr-idx 21 6
pass "4a rv64 OM-2 unroll, rotations, guarded folds and expansion limits"

cp seed/omc/tests/rv64-inline.om "$TMP/rv_inline.om"
check_rv64_args inline 73 "$TMP/io.empty"
# A direct JAL to ra ends in byte ef. The startup call stays, the four
# calls inside the chain disappear and all five function bodies remain.
cp "$s2/depth4.om" "$TMP/rv_marked.om"
sed 's/ inline$//' "$TMP/rv_marked.om" >"$TMP/rv_ordinary.om"
for name in marked ordinary; do
  check_rv64_args "$name" 2 "$TMP/io.empty"
  od -An -v -j 120 -tx4 "$TMP/rv_$name.elf" | tr -s '[:space:]' '\n' >"$TMP/$name.words"
  grep -Ec '^[[:xdigit:]]{6}ef$' "$TMP/$name.words" >"$TMP/$name.calls" || fail "$name missing startup call"
  [ "$(grep -c '^00008067$' "$TMP/$name.words")" = 5 ] || fail "$name dropped a function body"
done
[ "$(cat "$TMP/marked.calls")" = 1 ] && [ "$(cat "$TMP/ordinary.calls")" = 5 ] || fail "rv64 inline expansion"
for name in recur recur-g new depth5; do
  cp "$s2/bad-$name.om" "$TMP/rv_inl-$name.om"
done
check_rv64_local_refusal inl-recur 9 3
check_rv64_local_refusal inl-recur-g 9 15
check_rv64_local_refusal inl-new 9 3
check_rv64_local_refusal inl-depth5 14 6
pass "4a rv64 inline expansion, early returns, call graph cycles and depth"

# A static descriptor must never confer write access. A scalar identical
# to its descriptor stays a scalar. Two read-only views may share a base.
sed 's/y view uchar/y edit uchar/' "$TMP/rv_views.om" | sed 's/msg view msg/msg msg/' >"$TMP/rv_textedit.om"
sed 's/sizes view short/sizes edit short/' "$TMP/rv_views.om" >"$TMP/rv_globaledit.om"
sed 's/copyword dst edit/copyword dst view/;s/copyword edit w/copyword w/' "$TMP/rv_views.om" >"$TMP/rv_viewinput.om"
sed 's/sizes view short/sizes view ushort/' "$TMP/rv_views.om" >"$TMP/rv_viewtype.om"
sed 's/sizes view short \* to/sizes view short * extra int to/' "$TMP/rv_views.om" >"$TMP/rv_nine.om"
sed 's/  dumpbuf blank/  lookalike = ulong 1\
  dumpbuf lookalike/' "$TMP/rv_views.om" >"$TMP/rv_fakehandle.om"
printf 'om2\nfn f a view uchar 3 to int\nret 1\nend\nfn g b view uchar * to int\nret f b\nend\nfn main to int\nb = new uchar 3 0\nret g b\nend\n' >"$TMP/rv_unsizedfixed.om"
for modes in edit-view view-edit; do
  printf 'om2\nfn f a %s uchar * b %s uchar * to void\nend\nfn main to int\nx = new uchar 3 0\nf x x\nret 0\nend\n' \
    "${modes%-*}" "${modes#*-}" >"$TMP/rv_mutalias-$modes.om"
  check_rv64_local_refusal "mutalias-$modes" 19 6
done
cat >"$TMP/rv_readonlyalias.om" <<'EOF'
om2
fn both x view uchar * y edit uchar * to int
  ret add int len x int len y
end
fn f a view uchar * to int
  ret both a a
end
fn main to int
  a = new uchar 4 42
  ret f a
end
EOF
check_rv64_local_refusal readonlyalias 20 6
printf 'om2\nfn f a view uchar * to void\nput a 0 1\nend\nfn main to int\nret 0\nend\n' >"$TMP/rv_putview.om"
printf 'om2\ntext t "a"\nfn main to int\nret int read 0 t 0 1\nend\n' >"$TMP/rv_readtext.om"
printf 'om2\nfn main to int\nb = new ushort 2 0\nret int read 0 b 0 1\nend\n' >"$TMP/rv_readwords.om"
printf 'om2\nfn main to int\nret int get missing 1\nend\n' >"$TMP/rv_nobuf.om"
check_rv64_local_refusal putview 20 3
check_rv64_local_refusal readtext 20 4
check_rv64_local_refusal readwords 7 4
check_rv64_local_refusal nobuf 3 3
check_rv64_local_refusal textedit 20 50
check_rv64_local_refusal globaledit 19 50
check_rv64_local_refusal viewinput 20 23
check_rv64_local_refusal viewtype 7 50
check_rv64_local_refusal nine 9 9
check_rv64_local_refusal fakehandle 7 69
check_rv64_local_refusal unsizedfixed 7 6
pass "4a rv64 view permissions, mutating aliases, scalar forgery and slot limit"

# A folded literal and a nested block change instruction order. The
# diagnostic must follow the call, including through PROGRAM headers.
cat >"$TMP/rv_nestedcall.om" <<'EOF'
om2
fn sample data view uchar * to int
  ret int get data 0
end
fn main to int
  a = new ushort 2 7
  n = int 3
  for i ulong 2
    if eq i 1
      n = add n sample a
    end
  end
  ret n
end
EOF
sed 's/new ushort/new uchar/' "$TMP/rv_nestedcall.om" >"$TMP/rv_nestedok.om"
check_private_rv64 nestedok 10
printf 'om2\nfn bad a view uchar * to ulong\nret a\nend\nfn main to int\nret 0\nend\n' >"$TMP/rv_retview.om"
printf 'om2\nfn bad a view uchar 0 to int\nret 0\nend\nfn main to int\nret 0\nend\n' >"$TMP/rv_zeroextent.om"
for bad in nestedcall retview zeroextent; do
  case "$bad" in
    nestedcall) err=7; line=10 ;;
    retview) err=7; line=3 ;;
    zeroextent) err=8; line=2 ;;
  esac
  check_rv64_local_refusal "$bad" "$err" "$line"
  src="$TMP/rv_$bad.om"
  { printf 'target rv64\n'; cat "$src"; } >"$TMP/rv_target.om"
  "$OMC" --pack-native <"$TMP/rv_target.om" >"$TMP/rv_program.omg" 2>"$TMP/pack.err" &&
    [ -s "$TMP/rv_program.omg" ] && [ ! -s "$TMP/pack.err" ] || fail "pack $bad"
  for route in direct header native; do
    rc=0
    expected_line="$line"
    cp "$TMP/sentinel" "$TMP/untouched"
    case "$route" in
      direct) "$OMC" --rv64 <"$src" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$? ;;
      header) "$OMC" --out "$TMP/untouched" <"$TMP/rv_target.om" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$? ;;
      native) "$OMC" --native <"$TMP/rv_program.omg" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$? ;;
    esac
    if [ "$route" != direct ]; then
      expected_line=$((line + 1))
    fi
    printf 'omc: line %s: error %s\n' "$expected_line" "$err" >"$TMP/expected.err"
    [ "$rc" = "$err" ] && [ ! -s "$TMP/reject.out" ] && cmp -s "$TMP/reject.err" "$TMP/expected.err" &&
      cmp -s "$TMP/sentinel" "$TMP/untouched" \
      || fail "rv64 $bad $route diagnostic rc=$rc"
  done
done
pass "4a rv64 reference diagnostics preserve source locations across entry points"

printf 'fn leave n int to f32\nexit n\nend\nfn main to int\nret int leave -183\nend\n' >"$TMP/rv_leave.om"
check_private_rv64 leave 73
printf 'fn main to int\nexit 73\nend\n' >"$TMP/rv_endpath.om"
for dst in --rv64-virt --rv64-virt-uart --rv64-rtl --emit-ir; do
  rc=0
  "$OMC" "$dst" <"$TMP/rv_endpath.om" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$?
  [ "$rc" = 9 ] && [ ! -s "$TMP/reject.out" ] && [ -s "$TMP/reject.err" ] || fail "$dst exit refusal rc=$rc"
done
for exp in 4 5 7 17; do
  case "$exp" in
    4) body='exit' ;;
    5) body='exit 1 2' ;;
    7) body='exit uint 1' ;;
    17) body='exit 1\nret 73' ;;
  esac
  printf 'fn main to int\n%b\nend\n' "$body" >"$TMP/rv_badexit.om"
  cp "$TMP/sentinel" "$TMP/untouched"
  rc=0
  "$OMC" --target rv64 --out "$TMP/untouched" <"$TMP/rv_badexit.om" >"$TMP/reject.out" 2>"$TMP/reject.err" || rc=$?
  [ "$rc" = "$exp" ] && [ ! -s "$TMP/reject.out" ] && grep -q "error $exp$" "$TMP/reject.err" &&
    cmp -s "$TMP/sentinel" "$TMP/untouched" || fail "exit diagnostic $rc expected $exp"
done
pass "4a rv64 explicit exit terminates its block and stays Linux only"

# Each recursive activation owns its arrays and can still edit a caller's.
cat > "$TMP/rv_recursive.om" <<'EOF'
global calls ulong 1
fn visit parent edit ulong 2 depth ulong to ulong
  childbuf = new ulong 2 0
  scratch = new ulong 2 0
  put calls 0 add get calls 0 1
  put childbuf 0 depth
  put childbuf 1 20
  put scratch 0 31
  put parent 1 add get parent 1 1
  if gt depth 0
    r = visit childbuf sub depth 1
    if ne get childbuf 1 21
      ret 87
    end
    if ne get scratch 0 31
      ret 89
    end
    ret add r get childbuf 0
  end
  ret get childbuf 0
end
fn main to int
  top = new ulong 2 0
  r = visit top 4
  if ne get top 1 1
    ret 91
  end
  if ne get calls 0 5
    ret 92
  end
  ret int add r 63
end
EOF
check_private_rv64 recursive 73

# Two 16 KiB frames fit exactly and must be released between calls.
cat > "$TMP/rv_limit.om" <<'EOF'
fn fill n ulong to ulong
  words = new ulong 2048 0
  put words 2047 add 35 n
  if ne n 0
    x = fill sub n 1
    ret add x get words 2047
  end
  ret get words 2047
end
fn main to int
  x = fill 1
  if ne x 71
    ret 85
  end
  ret int fill 1
end
EOF
check_private_rv64 limit 71
{ printf 'global keep ulong 1\n'; cat "$TMP/rv_limit.om"; } > "$TMP/rv_exhaust.om"
check_private_rv64 exhaust 103
pass "4a rv64 recursive local frames, caller references and arena boundary"

cat > "$TMP/rv_alias.om" <<'EOF'
fn both x edit ulong 2 y edit ulong 2 to void
  put x 0 73
  put y 0 86
end
fn main to int
  a = new ulong 2 0
  both a a
  ret int get a 0
end
EOF
cat > "$TMP/rv_escape.om" <<'EOF'
fn main to ulong
  a = new ulong 2 0
  put a 0 73
  ret a
end
EOF
for bad_local in alias escape; do
  bad_rc=0
  "$OMC" --target rv64 < "$TMP/rv_$bad_local.om" > "$TMP/local.out" 2> "$TMP/local.err" || bad_rc=$?
  [ "$bad_rc" = 61 ] && [ ! -s "$TMP/local.out" ] && [ -s "$TMP/local.err" ] || fail "rv64 $bad_local refusal $bad_rc"
done
pass "4a rv64 refuses aliased and escaping local arrays"

# An RTL image is byte-oriented readmemh with an input length and payload.
printf 'fn main to int\nret 4\nend\n' > "$TMP/rtl.om"
printf '\000\377' > "$TMP/rtl.input"
"$OMC" --rv64-rtl "$TMP/rtl.om" "$TMP/rtl.input" > "$TMP/rtl.hex" || fail "rv64-rtl image"
printf '@000ffff8\n02\n00\n00\n00\n00\n00\n00\n00\n00\nff\n' > "$TMP/rtl.tail"
tail -n 11 "$TMP/rtl.hex" | cmp -s "$TMP/rtl.tail" - || fail "rv64-rtl ROM input layout"
grep -Eq '^[0-9a-f]{2}$' "$TMP/rtl.hex" && ! grep -Evq '^([0-9a-f]{2}|@000ffff8)$' "$TMP/rtl.hex" \
  || fail "rv64-rtl emitted non-hex bytes"
pass "4a rv64-rtl readmemh image and binary payload"

cat <<'EOF' > "$TMP/rv_omi.omi"
target rv64
omi
fn twice(x: int) -> int {
  return x + x
}
fn main() -> int {
  return twice(21)
}
EOF
"$OMC" --out "$TMP/rv_omi.elf" < "$TMP/rv_omi.omi" 2>"$TMP/rv_omi.err" \
  || fail "4a .omi target rv64 failed: $(cat "$TMP/rv_omi.err")"
check_rv64_elf_hdr "$TMP/rv_omi.elf" "4a rv64 .omi"
sim_rc=0
"$TMP/rv64_sim" "$TMP/rv_omi.elf" >/dev/null 2>"$TMP/rv_omi.sim.err" || sim_rc=$?
[ "$sim_rc" -eq 42 ] || fail "4a rv64 .omi expected exit 42 got $sim_rc"
if [ -n "$QEMU_RV64" ]; then
  chmod 755 "$TMP/rv_omi.elf"
  q_rc=0
  "$QEMU_RV64" "$TMP/rv_omi.elf" >/dev/null 2>&1 || q_rc=$?
  [ "$q_rc" -eq 42 ] || fail "4a qemu-riscv64 .omi expected exit 42 got $q_rc"
fi
if [ -n "$QEMU_RV64" ]; then
  pass "4a rv64 ELF64 EM_RISCV=243 W^X (one-shot .om == direct OSC1IR, .omi, rv64_sim + qemu-riscv64 + native parity)"
else
  pass "4a rv64 ELF64 EM_RISCV=243 W^X (one-shot .om == direct OSC1IR, .omi, rv64_sim + native parity)"
fi

# 4b. Omega trap parity: 101 (signed overflow), 102 (div-by-zero), 105 (checked cast), 107 (shift >= width)
cat <<'EOF' > "$TMP/rv_trap101.om"
fn main to int
  x = int 2147483647
  ret add x 1
end
EOF
cat <<'EOF' > "$TMP/rv_trap102.om"
fn main to int
  x = int 42
  z = int 0
  ret div x z
end
EOF
cat <<'EOF' > "$TMP/rv_trap105.om"
fn main to int
  x = int -1
  u = uint x
  ret int u
end
EOF
cat <<'EOF' > "$TMP/rv_trap107.om"
fn main to int
  x = int 1
  s = int 32
  ret shl x s
end
EOF
run_rv64_case trap101 "$TMP/rv_trap101.om" 101
run_rv64_case trap102 "$TMP/rv_trap102.om" 102
run_rv64_case trap105 "$TMP/rv_trap105.om" 105
run_rv64_case trap107 "$TMP/rv_trap107.om" 107
pass "4b rv64 Omega trap parity verified (overflow=101, div0=102, cast=105, shift=107)"

# 4c. rv64 & CLI negative controls
patch_byte "$TMP/rv_arith.ir" 0 88 "$TMP/rv_neg_20.ir"
patch_byte "$TMP/rv_arith.ir" 7 2 "$TMP/rv_neg_21.ir"
dd if="$TMP/rv_arith.ir" bs=1 count=9 > "$TMP/rv_neg_22.ir" 2>/dev/null
patch_byte "$TMP/w_mutant.ir" 38 7 "$TMP/rv_neg_24.ir"

# Single-function v7 controls. Assert wire layout before mutating operands.
printf 'fn main to int\nret bitcast int uint 1\nend\n' | "$OMC" --emit-ir > "$TMP/rv_bits.ir"
printf 'fn main to int\nret int 1.0f32\nend\n' | "$OMC" --emit-ir > "$TMP/rv_float.ir"
[ "$(hex_slice "$TMP/rv_bits.ir" 49 5)" = 2001000000 ] || fail "unexpected bitcast layout"
[ "$(hex_slice "$TMP/rv_float.ir" 41 8)" = 0000803f00000000 ] || fail "unexpected f32 immediate"
patch_byte "$TMP/rv_bits.ir" 8 1 "$TMP/rv_ext.ir"
patch_byte "$TMP/rv_bits.ir" 9 1 "$TMP/rv_region.ir"
patch_byte "$TMP/rv_bits.ir" 22 5 "$TMP/rv_width.ir"
patch_byte "$TMP/rv_bits.ir" 52 1 "$TMP/rv_undef.ir"
patch_byte "$TMP/rv_bits.ir" 49 6 "$TMP/rv_no_feature.ir"
patch_byte "$TMP/rv_bits.ir" 49 34 "$TMP/rv_private_fma.ir"
for op in 35 36 37 38; do
  patch_byte "$TMP/rv_bits.ir" 49 "$op" "$TMP/rv_private_$op.ir"
done
patch_byte "$TMP/rv_float.ir" 45 1 "$TMP/rv_high.ir"
patch_byte "$TMP/rv_float.ir" 22 12 "$TMP/rv_tag.ir"
{ cat "$TMP/rv_bits.ir"; printf '\000'; } > "$TMP/rv_tail.ir"
for spec in "rv_neg_20.ir:20" "rv_neg_21.ir:21" "rv_neg_22.ir:22" "rv_neg_24.ir:24" \
  "rv_ext.ir:25" "rv_region.ir:24" "rv_width.ir:26" "rv_undef.ir:26" \
  "rv_private_35.ir:24" "rv_private_36.ir:24" "rv_private_37.ir:24" "rv_private_38.ir:24" \
  "rv_no_feature.ir:21" "rv_private_fma.ir:24" "rv_high.ir:26" "rv_tag.ir:25" "rv_tail.ir:27"; do
  nf=${spec%%:*}
  ne=${spec#*:}
  uni_rc=0
  "$OMC" --target rv64 --out "$TMP/$nf.out" < "$TMP/$nf" > "$TMP/$nf.stdout" 2>"$TMP/$nf.uerr" || uni_rc=$?
  [ "$uni_rc" -eq "$ne" ] || fail "4c rv64 $nf expected rc=$ne got $uni_rc"
  [ ! -s "$TMP/$nf.stdout" ] && [ ! -e "$TMP/$nf.out" ] || fail "4c rv64 $nf leaked output"
done

neg_rc=0
"$OMC" --target bogus99 < "$TMP/rv_arith.om" > "$TMP/rv_btgt.stdout" 2>"$TMP/rv_btgt.err" || neg_rc=$?
[ "$neg_rc" -eq 2 ] || fail "4c bad --target bogus99 expected rc=2 got $neg_rc"
[ ! -s "$TMP/rv_btgt.stdout" ] || fail "4c bad --target wrote stdout"

neg_rc=0
{ printf 'target bogus99\n'; cat "$TMP/rv_arith.om"; } | "$OMC" > "$TMP/rv_bhdr.stdout" 2>"$TMP/rv_bhdr.err" || neg_rc=$?
[ "$neg_rc" -eq 25 ] || fail "4c bad target header bogus99 expected rc=25 got $neg_rc"
[ ! -s "$TMP/rv_bhdr.stdout" ] || fail "4c bad target header wrote stdout"
pass "4c rv64 v1/v7 malformed IR and target negative controls refused with empty stdout and no --out"

# ---------------------------------------------------------------------------
# 5. Rung-6 M4 self-host fixpoint via omc_compose (uni_s2 == uni_s3 bit-exact)
# ---------------------------------------------------------------------------
if [ -f seed/omc/uni/omc_compose.om ] && [ -f seed/omc/uni/omc-uni.units ]; then
  "$OMC" --target "$HOST_TGT" --out "$TMP/omc_compose" < seed/omc/uni/omc_compose.om \
    2>"$TMP/p5_comp_build.err" \
    || fail "5a compiling omc_compose.om failed: $(cat "$TMP/p5_comp_build.err")"
  chmod 755 "$TMP/omc_compose"

  "$TMP/omc_compose" --manifest seed/omc/uni/omc-uni.units --target "$HOST_TGT" --out "$TMP/uni.om" \
    2>"$TMP/p5_comp_run.err" \
    || fail "5a omc_compose failed: $(cat "$TMP/p5_comp_run.err")"
  [ -s "$TMP/uni.om" ] || fail "5a omc_compose produced empty uni.om"

  "$OMC" < "$TMP/uni.om" > "$TMP/uni_s1" 2>"$TMP/p5_s1.err" \
    || fail "5b uni_s1 compile failed: $(cat "$TMP/p5_s1.err")"
  chmod 755 "$TMP/uni_s1"

  "$TMP/uni_s1" < "$TMP/uni.om" > "$TMP/uni_s2" 2>"$TMP/p5_s2.err" \
    || fail "5b uni_s2 compile failed: $(cat "$TMP/p5_s2.err")"
  chmod 755 "$TMP/uni_s2"

  "$TMP/uni_s2" < "$TMP/uni.om" > "$TMP/uni_s3" 2>"$TMP/p5_s3.err" \
    || fail "5b uni_s3 compile failed: $(cat "$TMP/p5_s3.err")"
  chmod 755 "$TMP/uni_s3"

  cmp -s "$TMP/uni_s2" "$TMP/uni_s3" \
    || fail "5c Rung-6 M4 self-host fixpoint mismatch: uni_s2 != uni_s3"
  U2_SHA=$(sha256_file "$TMP/uni_s2")
  U3_SHA=$(sha256_file "$TMP/uni_s3")
  [ "$U2_SHA" = "$U3_SHA" ] \
    || fail "5c Rung-6 M4 self-host sha256 mismatch: $U2_SHA != $U3_SHA"
  if [ "$OS" = "Darwin" ]; then
    codesign --verify "$TMP/uni_s3" 2>"$TMP/p5_cs.err" \
      || fail "5c uni_s3 codesign --verify failed: $(cat "$TMP/p5_cs.err")"
  fi

  # Live 4-target smoke test on self-hosted uni_s3
  { printf 'target wasm\n'; cat seed/wasm/integers.unit.om; } | "$TMP/uni_s3" > "$TMP/p5_w.wasm" 2>"$TMP/p5_w.err" \
    || fail "5d self-hosted uni_s3 wasm failed: $(cat "$TMP/p5_w.err")"
  cmp -s "$TMP/w_integers_ref.wasm" "$TMP/p5_w.wasm" || fail "5d uni_s3 wasm mismatch"

  { printf 'target stablehlo\n'; cat seed/stablehlo/vecadd.unit.om; } | "$TMP/uni_s3" > "$TMP/p5_s.mlir" 2>"$TMP/p5_s.err" \
    || fail "5d self-hosted uni_s3 stablehlo failed: $(cat "$TMP/p5_s.err")"
  cmp -s "$TMP/s_v8_ref.mlir" "$TMP/p5_s.mlir" || fail "5d uni_s3 stablehlo mismatch"

  { printf 'target nki\n'; cat seed/nki/vecadd.unit.om; } | "$TMP/uni_s3" > "$TMP/p5_n.py" 2>"$TMP/p5_n.err" \
    || fail "5d self-hosted uni_s3 nki failed: $(cat "$TMP/p5_n.err")"
  cmp -s "$TMP/n_vecadd_u32_ref.py" "$TMP/p5_n.py" || fail "5d uni_s3 nki mismatch"

  { printf 'target rv64\n'; cat "$TMP/rv_arith.om"; } | "$TMP/uni_s3" > "$TMP/p5_rv.elf" 2>"$TMP/p5_rv.err" \
    || fail "5d self-hosted uni_s3 rv64 failed: $(cat "$TMP/p5_rv.err")"
  cmp -s "$TMP/rv_arith.elf" "$TMP/p5_rv.elf" || fail "5d uni_s3 rv64 mismatch"

  pass "5 Rung-6 M4 self-host fixpoint bit-exact (sha256=$U3_SHA, all 4 M4 targets smoke PASS)"
elif [ "$REQUIRE_SELF_HOST" -eq 1 ]; then
  fail "5 --self-host requested but seed/omc/uni/omc_compose.om or omc-uni.units missing"
else
  echo "SKIP [uni-m4] 5 self-host fixpoint (seed/omc/uni/omc_compose.om not yet present)"
fi

echo "GATE_UNI_M4 PASS checks=$CHECKS host=$OS-$ARCH omc=$OMC"
