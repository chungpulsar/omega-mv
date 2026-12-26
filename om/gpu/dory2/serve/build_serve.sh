#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build Pure Seeded-Omega Dory 2.0 4B NVFP4 HTTP/SSE server (dory2-serve, Omega 2.0.0).
set -eu
OUT_DIR=${1:-/tmp/dory2-m6b-build}
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
D2=$(CDPATH= cd -- "$DIR/.." && pwd)
ROOT=$(CDPATH= cd -- "$D2/../../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
OMC_EXPECT_SHA=$(cut -d" " -f1 "$ROOT/seed/out/omc.sha256")
OMC_GOT_SHA=$(sha256sum "$OMC" | awk '{print $1}')
if [ "$OMC_GOT_SHA" != "$OMC_EXPECT_SHA" ]; then
  echo "ERROR: omc sha256 mismatch: got=$OMC_GOT_SHA exp=$OMC_EXPECT_SHA ($OMC)" >&2
  exit 2
fi
mkdir -p "$OUT_DIR"

TMP_ENC="$OUT_DIR/bw_enc_sm121_d2.om"
sed -E 's/\brb\b/bwRb/g' "$ROOT/om/encoder/bw_enc_sm121.om" > "$TMP_ENC"

SRC="$OUT_DIR/dory2_serve_combined.om"
BIN="$OUT_DIR/dory2-serve"
{
  printf "om2\n"
  for f in \
    "$D2/spec.om" "$D2/safetensors.om" "$D2/tokenizer.om" "$D2/cpu_ref.om" \
    "$ROOT/gpu/nvidia/native/nvrm/context.om" \
    "$ROOT/gpu/nvidia/native/blackwell/vector.om" \
    "$ROOT/gpu/nvidia/native/blackwell/launch.om" \
    "$ROOT/gpu/nvidia/native/blackwell/batch.om" \
    "$TMP_ENC" \
    "$ROOT/gpu/tile/dory2_ir.om" \
    "$D2/emit_sm121.om" "$D2/gpu_weights.om" "$D2/gpu_run.om" \
    "$DIR/json_top.om" "$DIR/chat_template.om" "$DIR/stream_parse.om" \
    "$DIR/elastic_loop.om" "$DIR/engine_iface.om" "$DIR/prefix_cache.om" \
    "$DIR/self_spec.om" "$DIR/http_sse.om" "$DIR/net_srv.om" \
    "$DIR/gpu_adapter.om" "$DIR/dory2_serve_main.om"; do
    sed '/^om2$/d' "$f"
  done
} > "$SRC"

timeout --kill-after=10s 120s "$OMC" --out "$BIN" < "$SRC"
chmod 755 "$BIN"
echo "BUILT $BIN ($(wc -c < "$BIN") B) omc_sha256=$OMC_GOT_SHA"
