#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/rustc-codegen-omega/build.sh -- Build Pure-OM-2 omega-cg (a64linux + a64macos)
# and the minimal thin Rust -Z codegen-backend shim (librustc_codegen_omega).
# Usage: sh apps/rustc-codegen-omega/build.sh [OMC] [OUT_DIR]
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
OUT="${2:-$ROOT/build/rustc-codegen-omega}"
mkdir -p "$OUT"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/omega-cg-build.XXXXXX")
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

"$TMP/omc_compose" --manifest apps/rustc-codegen-omega/om/omega-cg-linux.units --target a64linux --out "$TMP/omega-cg-linux.om"
"$OMC" < "$TMP/omega-cg-linux.om" > "$OUT/omega-cg"
chmod 755 "$OUT/omega-cg"

"$TMP/omc_compose" --manifest apps/rustc-codegen-omega/om/omega-cg-linux.units --target a64macos --out "$TMP/omega-cg-macos.om"
"$OMC" < "$TMP/omega-cg-macos.om" > "$OUT/omega-cg-macos"
chmod 755 "$OUT/omega-cg-macos"
if [ "$OS" = "Darwin" ]; then
  codesign -s - -f "$OUT/omega-cg-macos" >/dev/null 2>&1 || true
fi

echo "BUILT $OUT/omega-cg ($(wc -c < "$OUT/omega-cg" | tr -d ' ') bytes)"
echo "BUILT $OUT/omega-cg-macos ($(wc -c < "$OUT/omega-cg-macos" | tr -d ' ') bytes)"

if [ "${OMEGA_CG_OM_ONLY:-0}" = "1" ]; then
  exit 0
fi

TOOLCHAIN="${OMEGA_RUST_TOOLCHAIN:-+nightly-2026-12-13}"
SYSROOT=$(rustc $TOOLCHAIN --print sysroot)
SHIM_TARGET="${OMEGA_SHIM_TARGET:-$TMP/shim-target}"
SHIM_EXT="so"
if [ "$OS" = "Darwin" ]; then
  SHIM_EXT="dylib"
fi

(
  cd "$ROOT/apps/rustc-codegen-omega/shim"
  RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$SHIM_TARGET" cargo $TOOLCHAIN build --release --offline 2>/dev/null \
    || RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$SHIM_TARGET" cargo $TOOLCHAIN build --release
)
cp "$SHIM_TARGET/release/librustc_codegen_omega.$SHIM_EXT" "$OUT/librustc_codegen_omega.$SHIM_EXT"
echo "BUILT $OUT/librustc_codegen_omega.$SHIM_EXT ($(wc -c < "$OUT/librustc_codegen_omega.$SHIM_EXT" | tr -d ' ') bytes)"
