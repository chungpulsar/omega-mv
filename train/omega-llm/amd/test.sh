#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Host + negative-control + ELF purity test suite for train/omega-llm/amd.
# Does not require a GPU; run ollm-amd check on an MI300X host for PHYSICAL GPU verification.
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
HOST_BIN=${HOST_BIN:-$DIR/ollm-amd-host}
X86_BIN=${X86_BIN:-$DIR/ollm-amd}

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

echo "[1/5] ELF purity check (static x86-64 Linux ELF, zero ROCm/HIP/RCCL/glibc)..."
file "$X86_BIN" | grep -q "ELF 64-bit LSB executable, x86-64"
! readelf -d "$X86_BIN" 2>/dev/null | grep -q "NEEDED"
echo "  PASS: static pure-Omega x86-64 ELF, zero dynamic libs"

echo "[2/5] CPU f64 reference oracle finite-difference gradient check..."
"$HOST_BIN" oracle | grep -q "HOST_ORACLE_PASS"
echo "  PASS: CPU f64 reference forward+backward matches finite differences"

echo "[3/5] Synthetic 8-GPU MI300X KFD sysfs topology discovery (HOST_ONLY)..."
SYS="$T/nodes"
mkdir -p "$SYS/0" "$SYS/9"
echo 0 > "$SYS/0/gpu_id"
printf 'gfx_target_version 0\n' > "$SYS/0/properties"
# Non-gfx942 GPU must be ignored
echo 99999 > "$SYS/9/gpu_id"
printf 'gfx_target_version 90010\ndrm_render_minor 199\n' > "$SYS/9/properties"
for i in 1 2 3 4 5 6 7 8; do
  mkdir -p "$SYS/$i/mem_banks/0" "$SYS/$i/io_links/0" "$SYS/$i/io_links/1" "$SYS/$i/io_links/2" "$SYS/$i/io_links/3" "$SYS/$i/io_links/4" "$SYS/$i/io_links/5" "$SYS/$i/io_links/6" "$SYS/$i/io_links/7"
  gid=$((40000 + i))
  ren=$((127 + i))
  echo "$gid" > "$SYS/$i/gpu_id"
  printf 'gfx_target_version 90402\ndrm_render_minor %d\nsimd_count 1216\nsimd_per_cu 4\narray_count 32\nsimd_arrays_per_engine 4\nnum_xcc 8\nmax_waves_per_simd 8\n' "$ren" > "$SYS/$i/properties"
  printf 'heap_type 1\nsize_in_bytes 206158430208\n' > "$SYS/$i/mem_banks/0/properties"
  for lk in 0 1 2 3 4 5 6; do
    printf 'type 11\n' > "$SYS/$i/io_links/$lk/properties"
  done
  printf 'type 2\n' > "$SYS/$i/io_links/7/properties"
done
"$HOST_BIN" discover "$SYS" > "$T/disc.tsv"
N_FOUND=$(awk 'NR>1{c++}END{print c+0}' "$T/disc.tsv")
[ "$N_FOUND" -eq 8 ]
grep -q "^7	8	40008	135	8	304	196608	7$" "$T/disc.tsv"
echo "  PASS: discovered 8x synthetic gfx942 GPUs (304 CUs, 196608 MiB, 7 XGMI links each; filtered CPU & non-gfx942)"

echo "[4/5] OLLMCK03 init, round-trip verify, and negative controls (magic, CRC, truncation)..."
"$HOST_BIN" init "$T/good.ck"
"$HOST_BIN" info "$T/good.ck"
# Corrupt magic
cp "$T/good.ck" "$T/bad_magic.ck"
printf 'XXXX' | dd of="$T/bad_magic.ck" bs=1 seek=0 conv=notrunc 2>/dev/null
if "$HOST_BIN" info "$T/bad_magic.ck" 2>/dev/null; then echo "FAIL: accepted bad magic"; exit 1; fi
# Corrupt payload byte (FNV-1a CRC must fail)
cp "$T/good.ck" "$T/bad_crc.ck"
printf '\377' | dd of="$T/bad_crc.ck" bs=1 seek=200 conv=notrunc 2>/dev/null
if "$HOST_BIN" info "$T/bad_crc.ck" 2>/dev/null; then echo "FAIL: accepted bad CRC"; exit 1; fi
# Truncated file
head -c 500 "$T/good.ck" > "$T/trunc.ck"
if "$HOST_BIN" info "$T/trunc.ck" 2>/dev/null; then echo "FAIL: accepted truncated ck"; exit 1; fi
# Trailing byte
cp "$T/good.ck" "$T/trail.ck"
printf 'Z' >> "$T/trail.ck"
if "$HOST_BIN" info "$T/trail.ck" 2>/dev/null; then echo "FAIL: accepted trailing bytes"; exit 1; fi
echo "  PASS: all 4 checkpoint negative controls rejected cleanly"

echo "[5/5] Token dataset validation & OOB negative control..."
# 20 valid tokens (0..19 < V=32)
printf '\000\000\001\000\002\000\003\000\004\000\005\000\006\000\007\000\010\000\011\000\012\000\013\000\014\000\015\000\016\000\017\000\020\000\021\000\022\000\023\000' > "$T/good.tok"
"$HOST_BIN" tokcheck "$T/good.tok"
# OOB token (token 32 >= V=32)
cp "$T/good.tok" "$T/oob.tok"
printf '\040\000' | dd of="$T/oob.tok" bs=1 seek=4 conv=notrunc 2>/dev/null
if "$HOST_BIN" tokcheck "$T/oob.tok" 2>/dev/null; then echo "FAIL: accepted OOB token"; exit 1; fi
# Too short (< T+1 = 17 tokens)
head -c 20 "$T/good.tok" > "$T/short.tok"
if "$HOST_BIN" tokcheck "$T/short.tok" 2>/dev/null; then echo "FAIL: accepted short tok"; exit 1; fi
echo "  PASS: token validation + OOB/short negative controls passed"
echo "OLLM_AMD_HOST_TEST_PASS"
