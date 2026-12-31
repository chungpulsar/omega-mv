#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Assemble gpu/amd/gfx942/ollm_train/kernels.s -> train/omega-llm/amd/kernels.om.
# Only needed when kernels.s changes; build.sh consumes kernels.om directly with seed/out/omc.
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$DIR/../../.." && pwd)
OMC=${OMC:-$ROOT/seed/out/omc}
MC=${LLVM_MC:-llvm-mc-18}
OC=${LLVM_OBJCOPY:-llvm-objcopy-18}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
"$MC" -triple=amdgcn-amd-amdhsa -mcpu=gfx942 -filetype=obj "$ROOT/gpu/amd/gfx942/ollm_train/kernels.s" -o "$T/k.o"
"$OC" -O binary --only-section=.text "$T/k.o" "$T/k.bin"
"$OMC" < "$DIR/hexblob.om" > "$T/hex"
chmod +x "$T/hex"
"$T/hex" < "$T/k.bin" > "$T/kernels.om"
mv "$T/kernels.om" "$DIR/kernels.om"
echo "WROTE $DIR/kernels.om ($(wc -c < "$T/k.bin") bytes of gfx942 machine code)"
