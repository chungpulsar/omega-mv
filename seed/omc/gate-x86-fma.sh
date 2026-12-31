#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-x86-fma.sh -- Verify x86-64 scalar FMA target semantics:
#   1. Preserves SSE2 x86linux baseline (soft_fma on qemu64,-fma, zero vfmadd*, core error 9).
#   2. Preserves x86efi refusal (error 9 on fma; rc=73 on --chip/--chips).
#   3. Verifies opt-in hardware scalar FMA3 (vfmadd231ss/vfmadd231sd) on FMA-capable x86-64 chips
#      (intel-x64, intel-xeon-avx512, amd-zen5, x64-linux, and custom --chips TSV) under QEMU
#      Haswell/EPYC + SIGILL control on qemu64,-fma + objdump ISA proof + size reduction.
#   4. Verifies fail-closed chip/target negative controls leaving --out untouched.
# Usage: sh seed/omc/gate-x86-fma.sh [path/to/omc]
set -eu
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$R"
OMC="${1:-seed/out/omc}"
[ -x "$OMC" ] || { printf 'FAIL gate-x86-fma: missing executable %s\n' "$OMC" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-x86-fma.XXXXXX")"
trap 'rm -rf "$T"' EXIT INT TERM

bad() { printf 'FAIL gate-x86-fma: %s\n' "$*" >&2; exit 1; }
say() { printf 'PASS [x86-fma] %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. SSE2 baseline preservation (no --chip): software FMA, zero vfmadd*, runs on qemu64,-fma
# ---------------------------------------------------------------------------
"$OMC" --target x86linux --out "$T/base_fma.x86" < seed/omc/tests/float/fma.om 2>"$T/base_fma.err" \
  || bad "1a baseline compile fma.om failed: $(cat "$T/base_fma.err")"
chmod 755 "$T/base_fma.x86"
qemu-x86_64 -cpu qemu64,-fma "$T/base_fma.x86" || bad "1a baseline fma.om failed on qemu64,-fma"
BASE_DIS="$(x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/base_fma.x86" 2>/dev/null || true)"
if printf '%s\n' "$BASE_DIS" | grep -q 'vfmadd'; then
  bad "1a baseline SSE2 x86linux binary unexpectedly emitted vfmadd"
fi
BASE_SZ=$(wc -c < "$T/base_fma.x86" | tr -d ' ')
say "1a SSE2 baseline x86linux fma.om runs on qemu64,-fma with zero vfmadd (${BASE_SZ} B)"

"$OMC" --target x86linux --out "$T/base_src.x86" < seed/omc/tests/float/fma_source.om 2>"$T/base_src.err" \
  || bad "1b baseline compile fma_source.om failed"
chmod 755 "$T/base_src.x86"
qemu-x86_64 -cpu qemu64,-fma "$T/base_src.x86" || bad "1b baseline fma_source.om failed on qemu64,-fma"
say "1b SSE2 baseline x86linux fma_source.om runs on qemu64,-fma"

# Standalone core (seed/omc/omc.om) still refuses neg_fma_x86 with error 9
"$OMC" < seed/omc/omc.om > "$T/omc-core" 2>"$T/core.err" || bad "1c core rebuild failed"
chmod 755 "$T/omc-core"
rc=0
"$T/omc-core" < seed/omc/tests/float/neg_fma_x86.om > "$T/core_neg.bin" 2>"$T/core_neg.err" || rc=$?
[ "$rc" = "9" ] || bad "1c standalone core expected error 9 on neg_fma_x86, got rc=$rc"
say "1c standalone omc-core preserves error 9 refusal on x86linux fma"

# x86efi refuses well-typed fma with error 9
rc=0
"$OMC" < seed/omc/tests/float/neg_fma_x86efi.om > "$T/efi_neg.bin" 2>"$T/efi_neg.err" || rc=$?
[ "$rc" = "9" ] || bad "1d x86efi expected error 9 on neg_fma_x86efi, got rc=$rc"
say "1d x86efi preserves error 9 refusal on fma"

# ---------------------------------------------------------------------------
# 2. Hardware scalar FMA3 on all 4 built-in FMA-capable x86-64 chips
# ---------------------------------------------------------------------------
for chip in intel-x64 intel-xeon-avx512 amd-zen5 x64-linux; do
  "$OMC" --target x86linux --chip "$chip" --out "$T/hw_${chip}.x86" < seed/omc/tests/float/fma.om 2>"$T/hw_${chip}.err" \
    || bad "2a --chip $chip compile fma.om failed: $(cat "$T/hw_${chip}.err")"
  chmod 755 "$T/hw_${chip}.x86"
  qemu-x86_64 -cpu Haswell "$T/hw_${chip}.x86" || bad "2a --chip $chip fma.om failed under Haswell"
  qemu-x86_64 -cpu EPYC "$T/hw_${chip}.x86" || bad "2a --chip $chip fma.om failed under EPYC"
  HW_DIS="$(x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/hw_${chip}.x86" 2>/dev/null || true)"
  printf '%s\n' "$HW_DIS" | grep -q 'vfmadd231ss' || bad "2a --chip $chip missing vfmadd231ss"
  printf '%s\n' "$HW_DIS" | grep -q 'vfmadd231sd' || bad "2a --chip $chip missing vfmadd231sd"
  HW_SZ=$(wc -c < "$T/hw_${chip}.x86" | tr -d ' ')
  [ "$HW_SZ" -lt "$BASE_SZ" ] || bad "2a --chip $chip binary ($HW_SZ B) not smaller than soft_fma baseline ($BASE_SZ B)"
  say "2a --chip $chip emitted vfmadd231ss + vfmadd231sd (${HW_SZ} B < ${BASE_SZ} B), Haswell+EPYC PASS"
done

# Negative CPU ISA proof: hardware FMA3 binary MUST fail (SIGILL / nonzero) on qemu64,-fma
rc=0
qemu-x86_64 -cpu qemu64,-fma "$T/hw_intel-x64.x86" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || bad "2b hardware FMA3 binary unexpectedly succeeded on qemu64,-fma (soft fallback leaked?)"
say "2b hardware FMA3 binary traps on non-FMA CPU qemu64,-fma (rc=$rc, proves genuine FMA3 ISA)"

# fma_source.om + target header mode (no --target flag) + register aliasing + @pure + export fn + omi
"$OMC" --target x86linux --chip intel-x64 --out "$T/hw_src.x86" < seed/omc/tests/float/fma_source.om 2>"$T/hw_src.err" \
  || bad "2c --chip intel-x64 fma_source.om compile failed"
chmod 755 "$T/hw_src.x86"
qemu-x86_64 -cpu Haswell "$T/hw_src.x86" || bad "2c --chip intel-x64 fma_source.om failed under Haswell"

"$OMC" --chip intel-x64 --out "$T/hw_hdr.x86" < seed/omc/tests/float/neg_fma_x86.om 2>"$T/hw_hdr.err" \
  || bad "2d target-header --chip intel-x64 compile failed"
chmod 755 "$T/hw_hdr.x86"
qemu-x86_64 -cpu Haswell "$T/hw_hdr.x86" || bad "2d target-header --chip intel-x64 failed under Haswell"
x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/hw_hdr.x86" | grep -q 'vfmadd231sd' \
  || bad "2d target-header --chip intel-x64 missing vfmadd231sd"

cat > "$T/alias_pure.om" <<'OM'
om2
@pure
fn pfma a f64 b f64 c f64 to f64
  x = a
  x = fma x b c
  y = b
  y = fma a y c
  z = c
  z = fma a b z
  if or ne x y ne y z
    ret -1.0f64
  end
  ret x
end
fn main to int
  a = bitcast f64 ulong 4607182418800017409
  b = bitcast f64 ulong 4607182418800017406
  r = pfma a b -1.0f64
  if ne bitcast ulong r 13362180094408261632
    ret 1
  end
  f = f32 2.0f32
  g = f32 3.0f32
  h = f32 5.0f32
  f = fma f g h
  if ne f 11.0f32
    ret 2
  end
  g = fma f g h
  if ne g 38.0f32
    ret 3
  end
  h = fma f g h
  if ne h 423.0f32
    ret 4
  end
  ret 0
end
OM
"$OMC" --target x86linux --chip intel-x64 --out "$T/alias_pure.x86" < "$T/alias_pure.om" 2>"$T/alias_pure.err" \
  || bad "2e alias_pure.om compile failed: $(cat "$T/alias_pure.err")"
chmod 755 "$T/alias_pure.x86"
qemu-x86_64 -cpu Haswell "$T/alias_pure.x86" || bad "2e alias_pure.om failed under Haswell"

cat > "$T/export_fn.om" <<'OM'
om2
export fn f a f64 b f64 c f64 to f64
  ret fma a b c
end
OM
"$OMC" --target x86linux --chip intel-x64 --out "$T/export_fn.bin" < "$T/export_fn.om" 2>"$T/export_fn.err" \
  || bad "2f export_fn.om compile failed: $(cat "$T/export_fn.err")"
x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/export_fn.bin" | grep -q 'vfmadd231sd' \
  || bad "2f export_fn.bin missing vfmadd231sd"

cat > "$T/omi_fma.omi" <<'OMI'
fn main() -> int {
  let r = fma(2.0f64, 3.0f64, 1.0f64)
  if r != 7.0f64 {
    return 1
  }
  return 0
}
OMI
"$OMC" --mode omi --target x86linux --chip intel-x64 --out "$T/omi_fma.x86" < "$T/omi_fma.omi" 2>"$T/omi_fma.err" \
  || bad "2g --mode omi --chip intel-x64 compile failed: $(cat "$T/omi_fma.err")"
chmod 755 "$T/omi_fma.x86"
qemu-x86_64 -cpu Haswell "$T/omi_fma.x86" || bad "2g omi_fma.x86 failed under Haswell"
x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/omi_fma.x86" | grep -q 'vfmadd231sd' \
  || bad "2g omi_fma.x86 missing vfmadd231sd"
say "2c-2g fma_source, target-header, dst-aliasing+@pure, export-fn, and --mode omi FMA3 PASS"

# ---------------------------------------------------------------------------
# 3. Custom --chips TSV feature-bit dispatch (feat=0 SSE2 vs feat=1 FMA3)
# ---------------------------------------------------------------------------
cat > "$T/custom_chips.tsv" <<'TSV'
id	vendor	family	exec	isa	backend	ngpr	nvec	smem	subgroup	l1_kb	l2_kb	mma	feat	l0i_kb	l1i_kb	insn_b	max_cryst_b	max_barriers	notes
x86-sse2-only	Generic	x86-64-SSE2	0	2	x64-linux	15	16	0	4	32	256	0	0	32	32	4	8192	0	Strict SSE2 baseline without FMA3
x86-fma3-min	Generic	x86-64-FMA3	0	2	x64-linux	15	16	0	4	32	256	0	1	32	32	4	8192	0	Minimal FMA3-capable x86-64 CPU
TSV

"$OMC" --target x86linux --chips "$T/custom_chips.tsv" --chip x86-sse2-only --out "$T/c_sse2.x86" < seed/omc/tests/float/fma.om 2>"$T/c_sse2.err" \
  || bad "3a custom SSE2-only chip compile failed: $(cat "$T/c_sse2.err")"
chmod 755 "$T/c_sse2.x86"
qemu-x86_64 -cpu qemu64,-fma "$T/c_sse2.x86" || bad "3a custom SSE2-only chip failed on qemu64,-fma"
if x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/c_sse2.x86" | grep -q 'vfmadd'; then
  bad "3a custom SSE2-only chip (feat=0) emitted vfmadd"
fi

"$OMC" --target x86linux --chips "$T/custom_chips.tsv" --chip x86-fma3-min --out "$T/c_fma3.x86" < seed/omc/tests/float/fma.om 2>"$T/c_fma3.err" \
  || bad "3b custom FMA3 chip compile failed: $(cat "$T/c_fma3.err")"
chmod 755 "$T/c_fma3.x86"
qemu-x86_64 -cpu Haswell "$T/c_fma3.x86" || bad "3b custom FMA3 chip failed on Haswell"
x86_64-linux-gnu-objdump -D -b binary -m i386:x86-64 "$T/c_fma3.x86" | grep -q 'vfmadd231sd' \
  || bad "3b custom FMA3 chip (feat=1) missing vfmadd231sd"
say "3 custom --chips feature bit dispatch (feat=0 SSE2 soft_fma vs feat=1 hardware FMA3) PASS"

# ---------------------------------------------------------------------------
# 4. Fail-closed negative controls (nonzero rc, empty stdout, untouched --out)
# ---------------------------------------------------------------------------
check_refuse() {
  label="$1"
  want_rc="$2"
  src="$3"
  shift 3
  printf 'SENTINEL_KEEP\n' > "$T/keep.out"
  rm -f "$T/absent.out"
  rc=0
  "$OMC" "$@" --out "$T/keep.out" < "$src" > "$T/neg.stdout" 2>"$T/neg.stderr" || rc=$?
  [ "$rc" = "$want_rc" ] || bad "$label: expected rc=$want_rc got rc=$rc stderr=$(cat "$T/neg.stderr")"
  [ ! -s "$T/neg.stdout" ] || bad "$label: stdout not empty"
  [ "$(cat "$T/keep.out")" = "SENTINEL_KEEP" ] || bad "$label: pre-existing --out modified"
  rc2=0
  "$OMC" "$@" --out "$T/absent.out" < "$src" > "$T/neg2.stdout" 2>"$T/neg2.stderr" || rc2=$?
  [ "$rc2" = "$want_rc" ] || bad "$label (absent): expected rc=$want_rc got rc=$rc2"
  [ ! -e "$T/absent.out" ] || bad "$label: fresh --out created on failure"
  say "4 neg $label refused rc=$rc (empty stdout, --out preserved)"
}

check_refuse "unknown_chip" 73 seed/omc/tests/float/fma.om --target x86linux --chip bogus-chip
check_refuse "arm64_chip_on_x86" 73 seed/omc/tests/float/fma.om --target x86linux --chip grace-x925
check_refuse "gpu_chip_on_x86" 73 seed/omc/tests/float/fma.om --target x86linux --chip sm121
check_refuse "missing_chips_tsv" 73 seed/omc/tests/float/fma.om --target x86linux --chips "$T/no_such.tsv" --chip intel-x64
check_refuse "x86efi_with_chip" 73 seed/omc/tests/float/neg_fma_x86efi.om --chip intel-x64
check_refuse "x86efi_cli_with_chip" 73 seed/omc/tests/float/fma.om --target x86efi --chip intel-x64
check_refuse "ill_typed_int_fma3" 7 seed/omc/tests/float/neg_fma_int.om --target x86linux --chip intel-x64
check_refuse "ill_typed_mix_fma3" 7 seed/omc/tests/float/neg_fma_mix2.om --target x86linux --chip intel-x64
check_refuse "ill_typed_ambig_fma3" 11 seed/omc/tests/float/neg_fma_ambig.om --target x86linux --chip intel-x64

printf 'GATE_X86_FMA PASS host=%s omc=%s\n' "$(uname -sm)" "$OMC"
