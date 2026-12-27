#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build and atomically install Pure Seeded OM-2 omega-vault-seal from
# om/sha256/sha256-om2.om + om/tls/chacha.om + omega_vault_seal.om.
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
if [ -z "${OMEGA_MV:-}" ]; then
  if [ -r "$SCRIPT_DIR/../../om/sha256/sha256-om2.om" ]; then
    OMEGA_MV="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)"
  elif [ -r "$HOME/omega-mv/om/sha256/sha256-om2.om" ]; then
    OMEGA_MV="$HOME/omega-mv"
  else
    echo "build-sealer: set OMEGA_MV to an omega-mv checkout" >&2
    exit 1
  fi
fi

UNAME_S="$(uname -s)"
UNAME_M="$(uname -m)"
if [ -z "${TARGET:-}" ]; then
  case "${UNAME_S}-${UNAME_M}" in
    Linux-aarch64|Linux-arm64) TARGET="a64linux" ;;
    Darwin-arm64|Darwin-aarch64) TARGET="a64macos" ;;
    Linux-x86_64|Linux-amd64) TARGET="x86linux" ;;
    *) echo "build-sealer: unsupported host ${UNAME_S}-${UNAME_M} (set TARGET)" >&2; exit 1 ;;
  esac
fi

if [ -z "${OMC:-}" ]; then
  case "${UNAME_S}-${UNAME_M}" in
    Linux-aarch64|Linux-arm64)
      if [ -x "$OMEGA_MV/seed/out/omc" ]; then OMC="$OMEGA_MV/seed/out/omc"
      else OMC="$HOME/.local/bin/omc"; fi ;;
    Darwin-arm64|Darwin-aarch64)
      if [ -x "$OMEGA_MV/seed/out/omc-macos" ]; then OMC="$OMEGA_MV/seed/out/omc-macos"
      else OMC="$HOME/.local/bin/omc-macos"; fi ;;
    Linux-x86_64|Linux-amd64)
      if [ -x "$OMEGA_MV/seed/out/omc-x86_64" ]; then OMC="$OMEGA_MV/seed/out/omc-x86_64"
      else OMC="$HOME/.local/bin/omc-x86_64"; fi ;;
    *) OMC="$HOME/.local/bin/omc" ;;
  esac
fi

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
  printf 'target %s\nom2\n' "$TARGET"
  sed -e '/^om2$/d' -e 's/^export fn /fn /' "$SHA256_OM"
  printf '\n'
  if [ "$TARGET" = "x86linux" ]; then
    sed -e '/^prev = dit 1$/d' -e '/^z = dit int prev$/d' -e '/^z = scrub 2048$/d' "$CHACHA_OM"
    printf '\n'
    sed -e '/^z[0-9]* = scrub 2048$/d' "$DRIVER_OM"
  else
    cat "$CHACHA_OM"
    printf '\n'
    cat "$DRIVER_OM"
  fi
} > "$COMBINED"

"$OMC" < "$COMBINED" > "$TMP_BIN"
chmod 755 "$TMP_BIN"
mv -f "$TMP_BIN" "$OUT_BIN"
rm -rf "$WORK_DIR"
trap - EXIT INT TERM

echo "Built $OUT_BIN (target=$TARGET)"
sha256sum "$OMC" "$OUT_BIN"
