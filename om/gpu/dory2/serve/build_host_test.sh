#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build and run Pure Seeded-Omega dory2-serve host unit test suite (Omega 2.0.0).
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/../../../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
OMC_EXPECT_SHA=$(cut -d" " -f1 "$ROOT/seed/out/omc.sha256")
OMC_GOT_SHA=$(sha256sum "$OMC" | awk '{print $1}')
if [ "$OMC_GOT_SHA" != "$OMC_EXPECT_SHA" ]; then
  echo "ERROR: omc sha256 mismatch: got=$OMC_GOT_SHA exp=$OMC_EXPECT_SHA ($OMC)" >&2
  exit 2
fi
OUT="${1:-/tmp/dory2-m6b-serve-test}"
mkdir -p "$OUT"
SRC="$OUT/test_dory2_serve_combined.om"
BIN="$OUT/test_dory2_serve"

{
  printf "om2\n"
  cat "$DIR/json_top.om" \
      "$DIR/chat_template.om" \
      "$DIR/stream_parse.om" \
      "$DIR/elastic_loop.om" \
      "$DIR/engine_iface.om" \
      "$DIR/prefix_cache.om" \
      "$DIR/self_spec.om" \
      "$DIR/http_sse.om" \
      "$DIR/tests/mock_engine.om" \
      "$DIR/tests/test_dory2_serve.om"
} > "$SRC"

timeout --kill-after=10s 120s "$OMC" --out "$BIN" < "$SRC"
chmod 755 "$BIN"
timeout --kill-after=10s 30s "$BIN"

SSRC="$OUT/test_disconnect_sock_combined.om"
SBIN="$OUT/test_disconnect_sock"
{
  printf "om2\n"
  cat "$DIR/net_srv.om" "$DIR/tests/test_disconnect_sock.om"
} > "$SSRC"
timeout --kill-after=10s 120s "$OMC" --out "$SBIN" < "$SSRC"
chmod 755 "$SBIN"
timeout --kill-after=10s 30s "$SBIN"
