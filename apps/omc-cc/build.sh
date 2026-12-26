#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/omc-cc/build.sh -- Build Pure Seeded OM-2 omc-cc for a64linux and/or a64macos.
# Usage: sh apps/omc-cc/build.sh [OMC] [OUT_DIR]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OS=$(uname -s)
if [ -n "${1:-}" ]; then
  OMC="$1"
elif [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
  OMC="$ROOT/seed/out/omc-macos"
else
  OMC="$ROOT/seed/out/omc"
fi
OUT="${2:-$ROOT/build/omc-cc}"
mkdir -p "$OUT"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/omc-cc-build.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

HOST_TGT="a64linux"
if [ "$OS" = "Darwin" ]; then
  HOST_TGT="a64macos"
fi

"$OMC" --target "$HOST_TGT" --out "$TMP/omc_compose" < seed/omc/uni/omc_compose.om
chmod 755 "$TMP/omc_compose"
if [ "$OS" = "Darwin" ]; then
  codesign -s - -f "$TMP/omc_compose" >/dev/null 2>&1 || true
fi

"$TMP/omc_compose" --manifest apps/omc-cc/omc-cc-linux.units --target a64linux --out "$TMP/omc-cc-linux.om"
"$OMC" < "$TMP/omc-cc-linux.om" > "$OUT/omc-cc"
chmod 755 "$OUT/omc-cc"

"$TMP/omc_compose" --manifest apps/omc-cc/omc-cc-macos.units --target a64macos --out "$TMP/omc-cc-macos.om"
"$OMC" < "$TMP/omc-cc-macos.om" > "$OUT/omc-cc-macos"
chmod 755 "$OUT/omc-cc-macos"
if [ "$OS" = "Darwin" ]; then
  codesign -s - -f "$OUT/omc-cc-macos" >/dev/null 2>&1 || true
fi

echo "BUILT $OUT/omc-cc ($(wc -c < "$OUT/omc-cc" | tr -d ' ') bytes)"
echo "BUILT $OUT/omc-cc-macos ($(wc -c < "$OUT/omc-cc-macos" | tr -d ' ') bytes)"
