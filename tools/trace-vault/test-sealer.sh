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
  orig="$(dd if="$src" bs=1 skip="$off" count=1 2>/dev/null | od -v -An -tu1 | tr -d ' \n')"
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

echo "=== 3. OMKV01 passphrase key-envelope tests & mutants ==="
KV_PASS="alpha-omega-passphrase-2026"
KV_ENV="$TMPDIR_T/key_explicit.omkv"
kv_wrap_out="$(OMEGA_VAULT_PASSPHRASE="$KV_PASS" CORTEX_TRACE_KEY="$KEY_A" "$BIN" wrap-key "$KV_ENV")"
kv_mode="$(stat -c '%a' "$KV_ENV")"
kv_sz="$(stat -c '%s' "$KV_ENV")"
kv_magic="$(dd if="$KV_ENV" bs=1 count=8 2>/dev/null | od -v -An -tx1 | tr -d ' \n')"
kv_iter_hex="$(dd if="$KV_ENV" bs=1 skip=8 count=4 2>/dev/null | od -v -An -tx1 | tr -d ' \n')"
kv_unwrapped="$(OMEGA_VAULT_PASSPHRASE="$KV_PASS" "$BIN" unwrap-key "$KV_ENV")"
if [ "$kv_wrap_out" = "OMKV01 ITER=200000 BYTES=88" ] && [ "$kv_mode" = "600" ] && [ "$kv_sz" = "88" ] && \
   [ "$kv_magic" = "4f4d4b5630310001" ] && [ "$kv_iter_hex" = "400d0300" ] && [ "$kv_unwrapped" = "$KEY_A" ]; then
  ok "omkv01_roundtrip_explicit_key (88B, mode 0600, PBKDF2 200000, exact key)"
else
  fail "omkv01_roundtrip_explicit_key (out='$kv_wrap_out' mode='$kv_mode' sz='$kv_sz' magic='$kv_magic' iter='$kv_iter_hex')"
fi

# Auto-generated random 32B key + stdin passphrase (when CORTEX_TRACE_KEY & OMEGA_VAULT_PASSPHRASE unset)
KV_GEN1="$TMPDIR_T/key_gen1.omkv"
KV_GEN2="$TMPDIR_T/key_gen2.omkv"
printf '%s\n' "$KV_PASS" | env -u CORTEX_TRACE_KEY -u OMEGA_VAULT_PASSPHRASE "$BIN" wrap-key "$KV_GEN1" >/dev/null
printf '%s\n' "$KV_PASS" | env -u CORTEX_TRACE_KEY -u OMEGA_VAULT_PASSPHRASE "$BIN" wrap-key "$KV_GEN2" >/dev/null
k_gen1="$(printf '%s\n' "$KV_PASS" | env -u OMEGA_VAULT_PASSPHRASE "$BIN" unwrap-key "$KV_GEN1")"
k_gen2="$(printf '%s\n' "$KV_PASS" | env -u OMEGA_VAULT_PASSPHRASE "$BIN" unwrap-key "$KV_GEN2")"
if [ "${#k_gen1}" -eq 64 ] && [ "${#k_gen2}" -eq 64 ] && [ "$k_gen1" != "$k_gen2" ] && ! cmp -s "$KV_GEN1" "$KV_GEN2"; then
  ok "omkv01_random_keygen_and_stdin_passphrase (distinct 64-hex keys + distinct salts/nonces)"
else
  fail "omkv01_random_keygen_and_stdin_passphrase"
fi

# Long passphrase (>64B, exercises RFC 2104 key-hashing branch)
KV_LONG_PASS="long-passphrase-beyond-one-sha256-block-sixty-four-bytes-rfc2104-key-hash-path-verified"
KV_LONG="$TMPDIR_T/key_long.omkv"
OMEGA_VAULT_PASSPHRASE="$KV_LONG_PASS" CORTEX_TRACE_KEY="$KEY_B" "$BIN" wrap-key "$KV_LONG" >/dev/null
k_long="$(OMEGA_VAULT_PASSPHRASE="$KV_LONG_PASS" "$BIN" unwrap-key "$KV_LONG")"
if [ "$k_long" = "$KEY_B" ]; then
  ok "omkv01_long_passphrase_gt64B"
else
  fail "omkv01_long_passphrase_gt64B"
fi

expect_kv_reject() {
  label="$1"; pass="$2"; env_file="$3"
  out=""
  if out="$(OMEGA_VAULT_PASSPHRASE="$pass" "$BIN" unwrap-key "$env_file" 2>/dev/null)"; then
    fail "omkv01_${label}_should_fail"
    return
  fi
  if [ -n "$out" ]; then
    fail "omkv01_${label}_leaked_stdout"
    return
  fi
  ok "omkv01_reject_${label}"
}

# Wrong passphrase
expect_kv_reject "wrong_passphrase" "wrong-passphrase-2026" "$KV_ENV"

# 1-bit flips across every OMKV01 field: magic(0), iterations(8), salt(14), nonce(30), ciphertext(45), tag(80)
flip_byte "$KV_ENV" 0 "$TMPDIR_T/kv_flip_magic.omkv"
expect_kv_reject "1bit_magic" "$KV_PASS" "$TMPDIR_T/kv_flip_magic.omkv"

flip_byte "$KV_ENV" 8 "$TMPDIR_T/kv_flip_iter.omkv"
expect_kv_reject "1bit_iterations" "$KV_PASS" "$TMPDIR_T/kv_flip_iter.omkv"

flip_byte "$KV_ENV" 14 "$TMPDIR_T/kv_flip_salt.omkv"
expect_kv_reject "1bit_salt" "$KV_PASS" "$TMPDIR_T/kv_flip_salt.omkv"

flip_byte "$KV_ENV" 30 "$TMPDIR_T/kv_flip_nonce.omkv"
expect_kv_reject "1bit_nonce" "$KV_PASS" "$TMPDIR_T/kv_flip_nonce.omkv"

flip_byte "$KV_ENV" 45 "$TMPDIR_T/kv_flip_ct.omkv"
expect_kv_reject "1bit_ciphertext" "$KV_PASS" "$TMPDIR_T/kv_flip_ct.omkv"

flip_byte "$KV_ENV" 80 "$TMPDIR_T/kv_flip_tag.omkv"
expect_kv_reject "1bit_tag" "$KV_PASS" "$TMPDIR_T/kv_flip_tag.omkv"

# Truncated envelope (87B and 16B) and trailing garbage (89B)
cp "$KV_ENV" "$TMPDIR_T/kv_trunc87.omkv"
truncate -s 87 "$TMPDIR_T/kv_trunc87.omkv"
expect_kv_reject "truncated_87B" "$KV_PASS" "$TMPDIR_T/kv_trunc87.omkv"

cp "$KV_ENV" "$TMPDIR_T/kv_trunc16.omkv"
truncate -s 16 "$TMPDIR_T/kv_trunc16.omkv"
expect_kv_reject "truncated_16B" "$KV_PASS" "$TMPDIR_T/kv_trunc16.omkv"

cp "$KV_ENV" "$TMPDIR_T/kv_trail89.omkv"
printf 'Z' >> "$TMPDIR_T/kv_trail89.omkv"
expect_kv_reject "trailing_garbage_89B" "$KV_PASS" "$TMPDIR_T/kv_trail89.omkv"

# Empty passphrase and malformed key in wrap-key
if OMEGA_VAULT_PASSPHRASE="" "$BIN" wrap-key "$TMPDIR_T/kv_empty_pass.omkv" >/dev/null 2>&1; then
  fail "omkv01_empty_pass_should_fail"
else
  ok "omkv01_reject_empty_passphrase"
fi

if OMEGA_VAULT_PASSPHRASE="$KV_PASS" CORTEX_TRACE_KEY="not-hex" "$BIN" wrap-key "$TMPDIR_T/kv_bad_key.omkv" >/dev/null 2>&1; then
  fail "omkv01_bad_key_should_fail"
else
  ok "omkv01_reject_malformed_key"
fi

# Known-answer RFC 8018 PBKDF2-HMAC-SHA256 (200000 iters) + RFC 8439 ChaCha20-Poly1305 OMKV01 vector
# Independently cross-verified against OpenSSL PBKDF2-HMAC-SHA256 (200000 iters) + ChaCha20
KV_KAT_HEX="4f4d4b5630310001400d03000e03202974dc95c7c06dabc35bfeec6d80fac0be3a484fa2ae82330652a00133c9ed6fd0fa9851534faff68edd60110211f85d99029c3e888c06ff894c61d8cf487bc989f1de87c77dfea358"
KV_KAT_FILE="$TMPDIR_T/key_kat.omkv"
perl -e 'binmode STDOUT; print pack("H*", $ARGV[0])' "$KV_KAT_HEX" > "$KV_KAT_FILE"
chmod 0600 "$KV_KAT_FILE"
kv_kat_out="$(OMEGA_VAULT_PASSPHRASE="rfc8018-known-answer-passphrase" "$BIN" unwrap-key "$KV_KAT_FILE" 2>/dev/null || true)"
if [ "$kv_kat_out" = "$KEY_A" ]; then
  ok "omkv01_rfc8018_pbkdf2_200k_kat (bit-exact PBKDF2-HMAC-SHA256 200000 iters)"
else
  fail "omkv01_rfc8018_pbkdf2_200k_kat (got '$kv_kat_out')"
fi

echo "=== SUMMARY: PASS=${PASS} FAIL=${FAIL} ==="
[ "$FAIL" -eq 0 ]
