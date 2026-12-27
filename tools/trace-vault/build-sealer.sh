#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build and atomically install Pure Seeded OM-2 omega-vault-seal from
# om/sha256/sha256-om2.om + om/tls/chacha.om + omega_vault_seal.om.
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
OMEGA_MV="${OMEGA_MV:-$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)}"
OMC="${OMC:-$OMEGA_MV/seed/out/omc}"
SRC_DIR="${SRC_DIR:-$SCRIPT_DIR}"
OUT_BIN="${OUT_BIN:-$HOME/.local/bin/omega-vault-seal}"

SHA256_OM="$OMEGA_MV/om/sha256/sha256-om2.om"
CHACHA_OM="$OMEGA_MV/om/tls/chacha.om"
DRIVER_OM="$SRC_DIR/omega_vault_seal.om"

for f in "$OMC" "$SHA256_OM" "$CHACHA_OM" "$DRIVER_OM"; do
  [ -r "$f" ] || { echo "build-sealer: missing $f" >&2; exit 1; }
done

mkdir -p "$(dirname "$OUT_BIN")"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/omtv-build.XXXXXX")"
COMBINED="$WORK_DIR/omega_vault_seal.combined.om"
TMP_BIN="${OUT_BIN}.tmp.$$"
trap 'rm -rf "$WORK_DIR" "$TMP_BIN"' EXIT INT TERM

{
  printf 'om2\n'
  sed -e '/^om2$/d' -e 's/^export fn /fn /' "$SHA256_OM"
  printf '\n'
  cat "$CHACHA_OM"
  printf '\n'
  cat "$DRIVER_OM"
} > "$COMBINED"

"$OMC" < "$COMBINED" > "$TMP_BIN"
chmod 755 "$TMP_BIN"
mv -f "$TMP_BIN" "$OUT_BIN"
rm -rf "$WORK_DIR"
trap - EXIT INT TERM

echo "Built $OUT_BIN"
sha256sum "$OMC" "$OUT_BIN"
