#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
OUT_DIR="${1:-$ROOT/build/omega-engine}"
mkdir -p "$OUT_DIR"

SRC_CORE="$ROOT/om/gpu/engine/qwen4_nvrm_unified.om"
SRC_CLI="$ROOT/om/gpu/engine/qwen4_nvrm_cli.om"
OUT="$OUT_DIR/qwen4-35b-nvrm"
TMP="$OUT.tmp"

{
  cat "$SRC_CORE"
  sed '1{/^om2$/d;}' "$SRC_CLI"
} | "$OMC" > "$TMP"
chmod 755 "$TMP"
mv -f "$TMP" "$OUT"
echo "PASS built qwen4-35b-nvrm -> $OUT"
