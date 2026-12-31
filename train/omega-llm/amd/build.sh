#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build pure-Omega ollm-amd (x86-64 Linux ELF for AMD MI300X / gfx942) and ollm-amd-host (native host unit tests).
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/../../.." && pwd)
OMC=${OMC:-$ROOT/seed/out/omc}
OUT_X86=${1:-$DIR/ollm-amd}
OUT_HOST=${2:-$DIR/ollm-amd-host}

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

decl() { cat "$@" | sed -nE '/^(const|global|text|struct) /p'; }
body() { cat "$@" | sed -E '/^(const|global|text|struct) /d; /^om2$/d'; }

SRC_X86="$DIR/kfd_multi.om $DIR/kernels.om $DIR/ckpt_io.om $DIR/ref_oracle.om $DIR/ollm_amd.om"
{
  printf 'target x86linux\nom2\n'
  decl $SRC_X86
  body $SRC_X86
} > "$T/ollm_amd_x86.om"

OMC_DIAGNOSTICS=2 "$OMC" < "$T/ollm_amd_x86.om" > "$OUT_X86.tmp"
chmod +x "$OUT_X86.tmp"
mv -f "$OUT_X86.tmp" "$OUT_X86"

SRC_HOST="$DIR/kfd_multi.om $DIR/ckpt_io.om $DIR/ref_oracle.om $DIR/host_test.om"
{
  printf 'om2\n'
  decl $SRC_HOST
  body $SRC_HOST
} > "$T/ollm_amd_host.om"

OMC_DIAGNOSTICS=2 "$OMC" < "$T/ollm_amd_host.om" > "$OUT_HOST.tmp"
chmod +x "$OUT_HOST.tmp"
mv -f "$OUT_HOST.tmp" "$OUT_HOST"

echo "BUILT $OUT_X86 ($(wc -c < "$OUT_X86") bytes, x86-64 Linux ELF, zero ROCm)"
echo "BUILT $OUT_HOST ($(wc -c < "$OUT_HOST") bytes, native host test binary)"
