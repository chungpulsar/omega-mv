#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 chungpulsar (OmegaPulsar) & Drake Stapleton <drake@aienos.com>
# gpu/nvidia/ada/gate.sh: Offline and optional live silicon gate for Pure-OM-2 NVIDIA Ada Lovelace (sm_89 / RTX 4090) Native bring-up.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../../.." && pwd)
HOST_ARCH=$(uname -m)
if [ -z "${OMC:-}" ]; then
  if [ "$HOST_ARCH" = "x86_64" ] && [ -x "$ROOT/seed/out/omc-x86_64" ]; then
    OMC="$ROOT/seed/out/omc-x86_64"
  else
    OMC="$ROOT/seed/out/omc"
  fi
fi
INSP="${OMEGA_INSPECTOR:-${HOME:-}/.local/bin/omega-inspector}"
NVDISASM="${NVDISASM:-/usr/local/cuda/bin/nvdisasm}"
TMP=$(mktemp -d /tmp/rtx4090-gate.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

echo "[1/5] omega-inspector strict scan (4 .om units)"
if [ ! -x "$INSP" ]; then
  INSP_TGT="a64linux"
  if [ "$HOST_ARCH" = "x86_64" ]; then
    INSP_TGT="x86linux"
  elif [ "$(uname -s)" = "Darwin" ]; then
    INSP_TGT="a64macos"
  fi
  if "$OMC" --build-app omega-inspector --target "$INSP_TGT" --out "$TMP/omega-inspector" >/dev/null 2>&1; then
    chmod 755 "$TMP/omega-inspector"
    INSP="$TMP/omega-inspector"
  fi
fi
if [ -x "$INSP" ]; then
  for f in context.om qmd.om sm89_enc.om rtx4090_bringup.om; do
    "$INSP" scan --strict "$ROOT/gpu/nvidia/ada/$f"
  done
else
  echo "note: omega-inspector not installed on host; skipping scan"
fi

echo "[2/5] build static x86-64 ELF rtx4090-bringup-x86"
{
  printf 'target x86linux\nom2\n'
  cat "$ROOT/gpu/nvidia/ada/context.om" \
      "$ROOT/gpu/nvidia/ada/qmd.om" \
      "$ROOT/gpu/nvidia/ada/sm89_enc.om" \
      "$ROOT/gpu/nvidia/ada/rtx4090_bringup.om"
} > "$TMP/rtx4090_bringup_all.om"
"$OMC" < "$TMP/rtx4090_bringup_all.om" > "$TMP/rtx4090-bringup-x86"
chmod 755 "$TMP/rtx4090-bringup-x86"

file "$TMP/rtx4090-bringup-x86"
if readelf -d "$TMP/rtx4090-bringup-x86" 2>/dev/null | grep -q 'NEEDED'; then
  echo "FAIL: binary has dynamic NEEDED entries" >&2
  exit 1
fi
if readelf -l "$TMP/rtx4090-bringup-x86" 2>/dev/null | grep -q 'INTERP'; then
  echo "FAIL: binary has dynamic PT_INTERP header" >&2
  exit 1
fi

run_x86() {
  if [ "$HOST_ARCH" = "x86_64" ]; then
    "$@"
  else
    qemu-x86_64 "$@"
  fi
}

echo "[3/5] --dry gate (QMDV03_00 validation + nonexistent /dev/nvidia unwind + SASS lens)"
run_x86 "$TMP/rtx4090-bringup-x86" --dry > "$TMP/dry.log"
cat "$TMP/dry.log"
grep -qF "RTX4090_DRY_GATE=PASS" "$TMP/dry.log"
grep -qF "neg_controls=6" "$TMP/dry.log"

echo "[4/5] --dump-sass and SM89 SASS verification of all 3 emitted kernels"
mkdir -p "$TMP/sass"
run_x86 "$TMP/rtx4090-bringup-x86" --dump-sass "$TMP/sass" | grep -F "RTX4090_DUMP_SASS=PASS"
for k in vecadd vram_copy bf16_gemm; do
  sz=$(wc -c < "$TMP/sass/$k.sass" | tr -d ' ')
  if [ "$sz" -eq 0 ] || [ $((sz % 128)) -ne 0 ]; then
    echo "FAIL: $k.sass invalid byte size ($sz)" >&2
    exit 1
  fi
done
vec_sz=$(wc -c < "$TMP/sass/vecadd.sass" | tr -d ' ')
if [ "$vec_sz" -gt 512 ]; then
  echo "FAIL: vecadd.sass exceeds 512-byte microkernel budget ($vec_sz)" >&2
  exit 1
fi
if [ ! -x "$NVDISASM" ] && command -v nvdisasm >/dev/null 2>&1; then
  NVDISASM=$(command -v nvdisasm)
fi
if [ -x "$NVDISASM" ]; then
  for k in vecadd vram_copy bf16_gemm; do
    "$NVDISASM" --binary SM89 "$TMP/sass/$k.sass" > "$TMP/sass/$k.dis"
    if grep -qE 'INVALID|\?' "$TMP/sass/$k.dis"; then
      echo "FAIL: invalid opcode in $k.sass" >&2
      exit 1
    fi
    grep -q 'EXIT' "$TMP/sass/$k.dis"
  done
  grep -q 'FADD' "$TMP/sass/vecadd.dis"
  grep -q 'LDG\.E\.128' "$TMP/sass/vram_copy.dis"
  grep -q 'STG\.E\.128' "$TMP/sass/vram_copy.dis"
  grep -q 'LDSM\.16\.M88\.4' "$TMP/sass/bf16_gemm.dis"
  grep -q 'HMMA\.16816\.F32\.BF16' "$TMP/sass/bf16_gemm.dis"
else
  echo "note: nvdisasm not installed on host; binary SM89 SASS alignment and bounds verified"
fi

echo "[5/5] verify pinned cudapp.lock, Hopper, and Blackwell files untouched"
git -C "$ROOT" diff --exit-code -- \
  seed/ng/cudapp.lock \
  gpu/nvidia/hopper \
  gpu/nvidia/blackwell \
  gpu/nvidia/native/nvrm/context.om \
  gpu/nvidia/native/blackwell/launch.om \
  gpu/nvidia/om/encoder/bw_enc_sm121.om

echo "RTX4090_OFFLINE_GATE=PASS units=4 kernels=3 neg_controls=6"

if [ "${1:-}" = "--live" ]; then
  echo "[LIVE] executing native RTX 4090 (sm_89) silicon gate"
  run_x86 "$TMP/rtx4090-bringup-x86" --live | tee "$TMP/live.log"
  grep -qF "STAGE_A0_HOST_SEM=PASS" "$TMP/live.log"
  grep -qF "STAGE_A1_SYSMEM=PASS" "$TMP/live.log"
  grep -qF "STAGE_A1_VRAM=PASS" "$TMP/live.log"
  grep -qF "STAGE_A1_QMD_CHAIN=PASS" "$TMP/live.log"
  grep -qF "STAGE_A2_VRAM_COPY=PASS" "$TMP/live.log"
  grep -qF "STAGE_A3_GEMM_256=PASS" "$TMP/live.log"
  grep -qF "RTX4090_LIVE_GATE=PASS" "$TMP/live.log"
fi
