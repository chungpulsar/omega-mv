#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build Pure Seeded-Omega Dory 2.0 4B NVFP4 M2 host audit and GB10 GPU gate binaries.
set -eu
OUT_DIR=${1:-/tmp/dory2-m2-build}
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/../../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
mkdir -p "$OUT_DIR"

OM2_HDR="$OUT_DIR/_om2_hdr.om"
printf "om2\n" > "$OM2_HDR"

cat "$OM2_HDR" \
  "$ROOT/om/encoder/bw_enc_sm121.om" \
  "$ROOT/gpu/tile/dory2_ir.om" \
  "$DIR/emit_sm121.om" \
  "$DIR/tests/m2_host_audit.om" \
  "$ROOT/gpu/tile/sm121_addresses.om" \
  | timeout --kill-after=10s 120s "$OMC" --out "$OUT_DIR/m2_host_audit"
chmod 755 "$OUT_DIR/m2_host_audit"
echo "BUILT $OUT_DIR/m2_host_audit"

if [ -f "$DIR/tests/m2_gpu_gate.om" ]; then
  sed "s/\\brb\\b/bwRb/g" "$ROOT/om/encoder/bw_enc_sm121.om" > "$OUT_DIR/_bw_enc_sm121.om"
  # Keep the mode at the start of spec.om once across the component units.
  sed -e 1b -e '/^om2$/d' "$DIR/spec.om" \
    "$DIR/safetensors.om" \
    "$DIR/tokenizer.om" \
    "$DIR/cpu_ref.om" \
    "$ROOT/gpu/nvidia/native/nvrm/context.om" \
    "$ROOT/gpu/nvidia/native/blackwell/vector.om" \
    "$ROOT/gpu/nvidia/native/blackwell/launch.om" \
    "$ROOT/gpu/nvidia/native/blackwell/batch.om" \
    "$OUT_DIR/_bw_enc_sm121.om" \
    "$ROOT/gpu/tile/dory2_ir.om" \
    "$DIR/emit_sm121.om" \
    "$DIR/gpu_weights.om" \
    "$DIR/gpu_run.om" \
    "$DIR/tests/m2_gpu_gate.om" \
    | timeout --kill-after=10s 120s "$OMC" --out "$OUT_DIR/m2_gpu_gate"
  chmod 755 "$OUT_DIR/m2_gpu_gate"
  echo "BUILT $OUT_DIR/m2_gpu_gate"
fi

if [ -f "$DIR/tests/m6_prefill_gate.om" ]; then
  sed "s/\\brb\\b/bwRb/g" "$ROOT/om/encoder/bw_enc_sm121.om" > "$OUT_DIR/_bw_enc_sm121.om"
  sed -e 1b -e '/^om2$/d' "$DIR/spec.om" \
    "$DIR/safetensors.om" \
    "$DIR/tokenizer.om" \
    "$DIR/cpu_ref.om" \
    "$ROOT/gpu/nvidia/native/nvrm/context.om" \
    "$ROOT/gpu/nvidia/native/blackwell/vector.om" \
    "$ROOT/gpu/nvidia/native/blackwell/launch.om" \
    "$ROOT/gpu/nvidia/native/blackwell/batch.om" \
    "$OUT_DIR/_bw_enc_sm121.om" \
    "$ROOT/gpu/tile/dory2_ir.om" \
    "$DIR/emit_sm121.om" \
    "$DIR/gpu_weights.om" \
    "$DIR/gpu_run.om" \
    "$DIR/tests/m6_prefill_gate.om" \
    | timeout --kill-after=10s 120s "$OMC" --out "$OUT_DIR/m6_prefill_gate"
  chmod 755 "$OUT_DIR/m6_prefill_gate"
  echo "BUILT $OUT_DIR/m6_prefill_gate"
fi
