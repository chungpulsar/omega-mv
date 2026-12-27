#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Self-test and tamper suite for Pure Seeded OM-2 omega-vault-seal.
set -eu

BIN="${1:-$HOME/.local/bin/omega-vault-seal}"
TMPDIR_T="$(mktemp -d "${TMPDIR:-/tmp}/omtv-test.XXXXXX")"
trap 'rm -rf "$TMPDIR_T"' EXIT INT TERM

KEY_A="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
KEY_B="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdee"

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1" >&2; }

# Flip 1 bit at byte offset $2 in file $1 -> write to $3 (POSIX dd + od/awk)
flip_byte() {
  src="$1"; off="$2"; dst="$3"
  cp "$src" "$dst"
  orig="$(dd if="$src" bs=1 skip="$off" count=1 2>/dev/null | od -An -tu1 | tr -d ' \n')"
  flipped=$(( orig ^ 1 ))
  oct="$(printf '%03o' "$flipped")"
  printf "\\$oct" | dd of="$dst" bs=1 seek="$off" count=1 conv=notrunc 2>/dev/null
}

check_roundtrip() {
  name="$1"; sz="$2"; exp_chunks="$3"
  in_f="$TMPDIR_T/in_${name}.bin"
  slab_f="$TMPDIR_T/slab_${name}.omtv"
  out_f="$TMPDIR_T/out_${name}.bin"
  if [ "$sz" -eq 0 ]; then
    : > "$in_f"
  else
    dd if=/dev/urandom of="$in_f" bs=1 count="$sz" 2>/dev/null || dd if=/dev/urandom of="$in_f" bs=65536 iflag=count_bytes count="$sz" 2>/dev/null
  fi
  exp_sha="$(sha256sum "$in_f" | awk '{print $1}')"
  exp_line="SHA256=${exp_sha} BYTES=${sz} CHUNKS=${exp_chunks}"

  s_out="$(CORTEX_TRACE_KEY="$KEY_A" "$BIN" seal "$in_f" "$slab_f")"
  if [ "$s_out" != "$exp_line" ]; then
    fail "roundtrip_${name}_seal_stdout (got '$s_out', exp '$exp_line')"
    return
  fi

  mode="$(stat -c '%a' "$slab_f")"
  if [ "$mode" != "600" ]; then
    fail "roundtrip_${name}_mode (got $mode, exp 600)"
    return
  fi

  magic_hex="$(dd if="$slab_f" bs=1 count=8 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  if [ "$magic_hex" != "4f4d545630310001" ]; then
    fail "roundtrip_${name}_magic (got $magic_hex)"
    return
  fi

  v_out="$(CORTEX_TRACE_KEY="$KEY_A" "$BIN" verify "$slab_f")"
  if [ "$v_out" != "$exp_line" ]; then
    fail "roundtrip_${name}_verify (got '$v_out', exp '$exp_line')"
    return
  fi

  o_out="$(CORTEX_TRACE_KEY="$KEY_A" "$BIN" open "$slab_f" "$out_f")"
  if [ "$o_out" != "$exp_line" ]; then
    fail "roundtrip_${name}_open_stdout (got '$o_out', exp '$exp_line')"
    return
  fi

  if cmp -s "$in_f" "$out_f"; then
    ok "roundtrip_${name} (${sz}B, ${exp_chunks} chunks, mode 0600, exact SHA256+cmp)"
  else
    fail "roundtrip_${name}_cmp"
  fi
}

# Fast random generator for larger test files
make_file() {
  dst="$1"; sz="$2"
  dd if=/dev/urandom of="$dst" bs=65536 count=$(( (sz + 65535) / 65536 )) 2>/dev/null
  truncate -s "$sz" "$dst"
}

check_roundtrip_fast() {
  name="$1"; sz="$2"; exp_chunks="$3"
  in_f="$TMPDIR_T/in_${name}.bin"
  slab_f="$TMPDIR_T/slab_${name}.omtv"
  out_f="$TMPDIR_T/out_${name}.bin"
  make_file "$in_f" "$sz"
  exp_sha="$(sha256sum "$in_f" | awk '{print $1}')"
  exp_line="SHA256=${exp_sha} BYTES=${sz} CHUNKS=${exp_chunks}"

  s_out="$(CORTEX_TRACE_KEY="$KEY_A" "$BIN" seal "$in_f" "$slab_f")"
  v_out="$(CORTEX_TRACE_KEY="$KEY_A" "$BIN" verify "$slab_f")"
  o_out="$(CORTEX_TRACE_KEY="$KEY_A" "$BIN" open "$slab_f" "$out_f")"
  mode="$(stat -c '%a' "$slab_f")"
  if [ "$s_out" = "$exp_line" ] && [ "$v_out" = "$exp_line" ] && [ "$o_out" = "$exp_line" ] && [ "$mode" = "600" ] && cmp -s "$in_f" "$out_f"; then
    ok "roundtrip_${name} (${sz}B, ${exp_chunks} chunks, mode 0600, exact SHA256+cmp)"
  else
    fail "roundtrip_${name} (s='$s_out' v='$v_out' o='$o_out' mode='$mode')"
  fi
}

expect_reject() {
  label="$1"; key="$2"; slab="$3"
  out_f="$TMPDIR_T/reject_out_${label}.bin"
  rm -f "$out_f"
  if CORTEX_TRACE_KEY="$key" "$BIN" verify "$slab" >/dev/null 2>&1; then
    fail "${label}_verify_should_fail"
    return
  fi
  if CORTEX_TRACE_KEY="$key" "$BIN" open "$slab" "$out_f" >/dev/null 2>&1; then
    fail "${label}_open_should_fail"
    return
  fi
  if [ -e "$out_f" ]; then
    fail "${label}_open_left_partial_file"
    return
  fi
  ok "reject_${label}"
}

echo "=== 1. Round-trip tests ==="
check_roundtrip "0B" 0 1
check_roundtrip "1B" 1 1
check_roundtrip_fast "1MiB_minus_1" 1048575 1
check_roundtrip_fast "1MiB" 1048576 1
check_roundtrip_fast "2_5MiB" 2621440 3

# Nonce uniqueness check: two seals of identical input must differ
SLAB2="$TMPDIR_T/slab_1B_second.omtv"
CORTEX_TRACE_KEY="$KEY_A" "$BIN" seal "$TMPDIR_T/in_1B.bin" "$SLAB2" >/dev/null
if cmp -s "$TMPDIR_T/slab_1B.omtv" "$SLAB2"; then
  fail "nonce_uniqueness (identical ciphertexts!)"
else
  ok "nonce_uniqueness (distinct random 8B nonce prefixes)"
fi

echo "=== 2. Tamper & negative control tests ==="
BASE="$TMPDIR_T/slab_2_5MiB.omtv"
# Layout of 2.5 MiB slab:
#   Header: 0..24 (magic 0..8, nonce_pfx 8..16, chunk_size 16..20, flags 20..24)
#   Chunk 0 frame: offset 24, size = 5 + 1048576 + 16 = 1048597 -> ends at 1048621
#   Chunk 1 frame: offset 1048621, size = 1048597 -> ends at 2097218
#   Chunk 2 frame: offset 2097218, size = 5 + 524288 + 16 = 524309 -> ends at 2621527

# 2a. 1-bit ciphertext flip (chunk 0 and chunk 1)
flip_byte "$BASE" 100 "$TMPDIR_T/flip_ct0.omtv"
expect_reject "1bit_ciphertext_chunk0" "$KEY_A" "$TMPDIR_T/flip_ct0.omtv"

flip_byte "$BASE" 1048700 "$TMPDIR_T/flip_ct1.omtv"
expect_reject "1bit_ciphertext_chunk1" "$KEY_A" "$TMPDIR_T/flip_ct1.omtv"

# 2b. 1-bit tag flip (chunk 0 tag at 1048605..1048621, chunk 2 tag at 2621511..2621527)
flip_byte "$BASE" 1048610 "$TMPDIR_T/flip_tag0.omtv"
expect_reject "1bit_tag_chunk0" "$KEY_A" "$TMPDIR_T/flip_tag0.omtv"

flip_byte "$BASE" 2621520 "$TMPDIR_T/flip_tag2.omtv"
expect_reject "1bit_tag_final" "$KEY_A" "$TMPDIR_T/flip_tag2.omtv"

# 2c. 1-bit header flips (magic, nonce prefix, chunk_size, flags)
flip_byte "$BASE" 0 "$TMPDIR_T/flip_hdr_magic.omtv"
expect_reject "1bit_hdr_magic" "$KEY_A" "$TMPDIR_T/flip_hdr_magic.omtv"

flip_byte "$BASE" 10 "$TMPDIR_T/flip_hdr_nonce.omtv"
expect_reject "1bit_hdr_nonce" "$KEY_A" "$TMPDIR_T/flip_hdr_nonce.omtv"

flip_byte "$BASE" 16 "$TMPDIR_T/flip_hdr_csize.omtv"
expect_reject "1bit_hdr_chunk_size" "$KEY_A" "$TMPDIR_T/flip_hdr_csize.omtv"

flip_byte "$BASE" 20 "$TMPDIR_T/flip_hdr_flags.omtv"
expect_reject "1bit_hdr_flags" "$KEY_A" "$TMPDIR_T/flip_hdr_flags.omtv"

# 2d. 1-bit frame header flip (is_final on chunk 0 at offset 28)
flip_byte "$BASE" 28 "$TMPDIR_T/flip_isfinal0.omtv"
expect_reject "1bit_frame_isfinal" "$KEY_A" "$TMPDIR_T/flip_isfinal0.omtv"

# 2e. Chunk truncation: drop chunk 2 cleanly at chunk boundary (2097218 B) AND mid-chunk
cp "$BASE" "$TMPDIR_T/trunc_boundary.omtv"
truncate -s 2097218 "$TMPDIR_T/trunc_boundary.omtv"
expect_reject "chunk_truncation_boundary" "$KEY_A" "$TMPDIR_T/trunc_boundary.omtv"

cp "$BASE" "$TMPDIR_T/trunc_mid.omtv"
truncate -s 2200000 "$TMPDIR_T/trunc_mid.omtv"
expect_reject "chunk_truncation_mid" "$KEY_A" "$TMPDIR_T/trunc_mid.omtv"

# 2f. Trailing garbage byte after final frame
cp "$BASE" "$TMPDIR_T/trailing.omtv"
printf 'X' >> "$TMPDIR_T/trailing.omtv"
expect_reject "trailing_garbage_after_final" "$KEY_A" "$TMPDIR_T/trailing.omtv"

# 2g. Chunk swap: swap chunk 0 (offset 24, len 1048597) and chunk 1 (offset 1048621, len 1048597)
{
  dd if="$BASE" bs=1 count=24 2>/dev/null
  dd if="$BASE" bs=1 skip=1048621 count=1048597 iflag=skip_bytes,count_bytes 2>/dev/null
  dd if="$BASE" bs=1 skip=24 count=1048597 iflag=skip_bytes,count_bytes 2>/dev/null
  dd if="$BASE" bs=1 skip=2097218 iflag=skip_bytes 2>/dev/null
} > "$TMPDIR_T/swapped.omtv"
expect_reject "chunk_swap_0_1" "$KEY_A" "$TMPDIR_T/swapped.omtv"

# 2h. Wrong key
expect_reject "wrong_key" "$KEY_B" "$BASE"

# 2i. Missing / malformed keys
if env -u CORTEX_TRACE_KEY "$BIN" verify "$BASE" >/dev/null 2>&1; then
  fail "missing_key_should_fail"
else
  ok "reject_missing_key"
fi

if CORTEX_TRACE_KEY="012345" "$BIN" verify "$BASE" >/dev/null 2>&1; then
  fail "short_key_should_fail"
else
  ok "reject_short_key"
fi

if CORTEX_TRACE_KEY="zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz" "$BIN" verify "$BASE" >/dev/null 2>&1; then
  fail "nonhex_key_should_fail"
else
  ok "reject_nonhex_key"
fi

# 2j. Same in/out path refusal (must NOT clobber input!)
cp "$TMPDIR_T/in_1B.bin" "$TMPDIR_T/same_guard.bin"
orig_sha="$(sha256sum "$TMPDIR_T/same_guard.bin" | awk '{print $1}')"
if CORTEX_TRACE_KEY="$KEY_A" "$BIN" seal "$TMPDIR_T/same_guard.bin" "$TMPDIR_T/same_guard.bin" >/dev/null 2>&1; then
  fail "same_path_should_fail"
else
  after_sha="$(sha256sum "$TMPDIR_T/same_guard.bin" | awk '{print $1}')"
  if [ "$orig_sha" = "$after_sha" ]; then
    ok "reject_same_in_out_path"
  else
    fail "same_path_clobbered_input"
  fi
fi

echo "=== SUMMARY: PASS=${PASS} FAIL=${FAIL} ==="
[ "$FAIL" -eq 0 ]
