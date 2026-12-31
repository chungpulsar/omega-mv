#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build Pure Seeded-Omega Dory 2.0 4B NVFP4 M1 verification binary.
set -eu
OUT=${1:-/tmp/dory2-m1-build/m1_gate}
if [ -d "$OUT" ]; then OUT="$OUT/m1_gate"; fi
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/../../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
mkdir -p "$(dirname "$OUT")"
# spec.om supplies the program mode. Keep only its leading OM-2 directive.
sed -e 1b -e '/^om2$/d' "$DIR/spec.om" "$DIR/safetensors.om" "$DIR/tokenizer.om" "$DIR/cpu_ref.om" "$DIR/tests/m1_gate.om" \
  | timeout --kill-after=10s 120s "$OMC" --out "$OUT"
chmod 755 "$OUT"
echo "BUILT $OUT"
