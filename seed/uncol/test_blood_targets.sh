#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Atlas at the direction of Drake Stapleton
# seed/uncol/test_blood_targets.sh -- host checks for every .blood target: x86, Arm, Apple Silicon,
# NVIDIA, AMD, Intel, SPIR-V and WebGPU. Fails closed. Runs on x86-64 or AArch64 Linux.
# Hardware stays NOT_RUN: this proves what the compiler builds, and runs the CPU program natively.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
case "$(uname -m)" in
  x86_64)  HOST=x86linux; DEF="$ROOT/seed/out/omc-x86_64" ;;
  aarch64) HOST=a64linux; DEF="$ROOT/seed/out/omc" ;;
  *) echo "BLOOD_TARGETS FAIL unsupported host $(uname -m)" >&2; exit 2 ;;
esac
OMC="${1:-$DEF}"
case "$OMC" in /*) ;; *) OMC="$PWD/$OMC" ;; esac
[ -x "$OMC" ] || { echo "BLOOD_TARGETS FAIL missing compiler: $OMC" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/blood-targets.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"
N=0
pass() { N=$((N + 1)); printf 'PASS [targets] %s\n' "$*"; }
fail() { printf 'BLOOD_TARGETS FAIL %s\n' "$*" >&2; exit 1; }
made() { [ -s "$1" ] || fail "$2 wrote an empty file"; }

# x86 and Arm CPUs, Apple Silicon: one fixed-point attention step written in Blood.
cat > "$TMP/attn.blood" <<'BLOOD'
namespace tg

priv fn cell(i: u64, j: u64) -> u64 { (i * 7u64 + j * 13u64) % 31u64 }

pub fn main() needs { std.sys.Stdio } {
    let out: u64 = 0u64
    for row in 0u64..16u64 {
        let best: u64 = 0u64
        let pick: u64 = 0u64
        for col in 0u64..row + 1u64 {
            let score: u64 = 0u64
            for k in 0u64..8u64 { score += cell(row, k) * cell(col, k) }
            if score > best {
                best = score
                pick = col
            }
        }
        out = (out * 31u64 + pick + best) % 1000003u64
    }
    let _ = try { std.sys.Stdio.write_out("attn=$out\n")? } catch { _ => () }
}
BLOOD
WANT=$(python3 -c '
c=lambda i,j:(i*7+j*13)%31
out=0
for r in range(16):
    best=pick=0
    for col in range(r+1):
        s=sum(c(r,k)*c(col,k) for k in range(8))
        if s>best: best,pick=s,col
    out=(out*31+pick+best)%1000003
print("attn=%d"%out)')
for T in x86linux a64linux a64macos; do
  "$OMC" --mode blood --target "$T" --out "$TMP/attn.$T" < "$TMP/attn.blood" 2>"$TMP/err" \
    || fail "$T build: $(cat "$TMP/err")"
  made "$TMP/attn.$T" "$T"
  pass "$T Blood program builds"
done
chmod +x "$TMP/attn.$HOST"
GOT=$("$TMP/attn.$HOST") || fail "$HOST program exited nonzero"
[ "$GOT" = "$WANT" ] || fail "$HOST answer '$GOT', expected '$WANT'"
pass "$HOST Blood attention step matches Python ($GOT)"
printf 'fn main( {\n' > "$TMP/bad.blood"
if "$OMC" --mode blood --target "$HOST" --out "$TMP/bad.bin" < "$TMP/bad.blood" 2>/dev/null; then
  fail "control: a broken Blood program was accepted"
fi
pass "control: a broken Blood program is refused"

# NVIDIA, Intel and SPIR-V: Tile kernels through tilec.
{ printf 'target %s\nom2\n' "$HOST"; cat $(cat gpu/tile/compiler.units) gpu/tile/tilec.om; } > "$TMP/tilec.om"
"$OMC" < "$TMP/tilec.om" > "$TMP/tilec" 2>"$TMP/err" || fail "tilec build: $(cat "$TMP/err")"
chmod +x "$TMP/tilec"
emit() { # backend chip op
  "$TMP/tilec" "emit-$1" --chips seed/ng/target/chips.tsv --chip "$2" --op "$3" \
    --out "$TMP/$1-$2-$3" --cert "$TMP/$1-$2-$3.cert" > "$TMP/err" 2>&1 || fail "$1 $2 $3: $(cat "$TMP/err")"
  made "$TMP/$1-$2-$3" "$1 $2 $3"
}
for OP in mxfp4_gemv rope_f32 sdpa_tile; do emit sm121 sm121 "$OP"; done
pass "NVIDIA SM121 kernels emit (3)"
for CHIP in intel-xe2-b60 intel-xe3-ptl; do
  for OP in mxfp4_gemv rope_f32 sdpa_tile gdn_step mxfp4_moe_gemm rmsnorm_mxfp4_moe; do
    emit xe "$CHIP" "$OP"
  done
done
pass "Intel Xe2 and Xe3 kernels emit (12)"
for OP in mxfp4_gemv rope_f32 sdpa_tile; do
  emit spv spirv-vulkan "$OP"
  if command -v spirv-val >/dev/null 2>&1; then
    spirv-val --target-env opencl2.2 "$TMP/spv-spirv-vulkan-$OP" || fail "spirv-val refused $OP"
  fi
done
pass "SPIR-V kernels emit (3)"

for APP in intel-xe-launch intel-xe3-launch spirv-val spirv-run; do
  "$OMC" --build-app "$APP" --target "$HOST" --out "$TMP/$APP" > "$TMP/err" 2>&1 || fail "$APP build: $(cat "$TMP/err")"
  made "$TMP/$APP" "$APP"
done
pass "Intel launchers and SPIR-V tools build"
OMC="$OMC" sh gpu/spirv/check.sh > "$TMP/spv.log" 2>&1 || fail "gpu/spirv/check.sh: $(tail -5 "$TMP/spv.log")"
pass "SPIR-V OpenCL and Vulkan check"

# AMD: every code object the MI300X ran must come out byte for byte.
{ printf 'target %s\n' "$HOST"; cat gpu/amd/gfx942/hsaco.om; } > "$TMP/hsaco.om"
"$OMC" < "$TMP/hsaco.om" > "$TMP/hsaco" 2>"$TMP/err" || fail "AMD code-object writer build: $(cat "$TMP/err")"
chmod +x "$TMP/hsaco"
OBJ=0
while read -r KIND NAME SHA; do
  [ "$KIND" = obj ] || continue
  "$TMP/hsaco" "gpu/amd/gfx942/$NAME.isa" > "$TMP/$NAME.hsaco" 2>"$TMP/err" || fail "AMD $NAME: $(cat "$TMP/err")"
  GOT=$(sha256sum "$TMP/$NAME.hsaco" | cut -d' ' -f1)
  [ "$GOT" = "$SHA" ] || fail "AMD $NAME object differs from the MI300X receipt"
  OBJ=$((OBJ + 1))
done < gpu/amd/card.tsv
[ "$OBJ" -gt 0 ] || fail "AMD card.tsv names no objects"
pass "AMD gfx942 objects match the MI300X receipts ($OBJ)"

# WebGPU: every WGSL kernel.
{ printf 'target %s\nom2\n' "$HOST"; cat $(cat gpu/tile/compiler.units) gpu/tile/emit_wgsl.om gpu/tile/gate_wgsl_core.om; } > "$TMP/wgsl.om"
"$OMC" < "$TMP/wgsl.om" > "$TMP/wgsl" 2>"$TMP/err" || fail "WebGPU check build: $(cat "$TMP/err")"
chmod +x "$TMP/wgsl"
"$TMP/wgsl" > "$TMP/wgsl.log" 2>&1 || fail "WebGPU check: $(tail -5 "$TMP/wgsl.log")"
grep -q '^WGSL_CORE_GATE PASS' "$TMP/wgsl.log" || fail "WebGPU check printed no PASS"
pass "WebGPU WGSL kernels"

printf 'BLOOD_TARGETS PASS checks=%d hardware=NOT_RUN\n' "$N"
