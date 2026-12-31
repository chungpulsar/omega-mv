#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build Mistral 5 Nano in Omega: build.sh OUT_DIR writes nano5-cpu (reference) and nano5 (GB10 GPU).
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=${ROOT:-$(CDPATH= cd -- "$DIR/../../.." && pwd)}
OMC=${OMC:-$ROOT/seed/out/omc}
OUT=${1:-/tmp/nano5}
T="$ROOT/gpu/tile"; N="$ROOT/gpu/nvidia/native"
mkdir -p "$OUT"
# Omega wants every declaration before the first function, so gather them across the units.
decl() { cat "$@" | sed -nE '/^(const|global|text|struct) /p'; }
body() { cat "$@" | sed -E '/^(const|global|text|struct) /d; /^om2$/d'; }
unit() { o=$1; shift; { echo om2; decl "$@"; body "$@"; } > "$OUT/$o.om"
  OMC_DIAGNOSTICS=2 "$OMC" < "$OUT/$o.om" > "$OUT/$o"; chmod +x "$OUT/$o"; echo "BUILT $OUT/$o"; }
REF="$DIR/model_ref.om $T/mxfp4_b32_ref.om $T/nano_m2_m3_ref.om"
unit nano5-cpu $REF "$DIR/cpu_main.om"
# No \b here: macOS sed does not know it. Twice, because neighbors share a separator.
W='s/(^|[^A-Za-z0-9_])rb($|[^A-Za-z0-9_])/\1bwRb\2/g'
sed -E -e "$W" -e "$W" "$ROOT/om/encoder/bw_enc_sm121.om" > "$OUT/enc.om"
U="$ROOT/core/sovereign-core/om/qwen-native/tokenizer"
unit nano5 $REF "$U/unicode.om" "$U/unicode-data.om" "$DIR/tok.om" "$N/nvrm/context.om" "$N/blackwell/vector.om" "$N/blackwell/launch.om" "$OUT/enc.om" \
  "$DIR/emit_sm121.om" "$DIR/gpu_run.om" "$DIR/words.om" "$DIR/gpu_main.om"
