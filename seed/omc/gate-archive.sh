#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-archive.sh -- Fail-closed gate for built-in omc --archive
# (dedup/omarc, omds, crystal/omkc) and --build-app standalone binaries.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OS=$(uname -s)
if [ -n "${1:-}" ]; then
  OMC="$1"
elif [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
  OMC="$ROOT/seed/out/omc-macos"
else
  OMC="$ROOT/seed/out/omc"
fi
case "$OMC" in
  /*) ;;
  *) OMC="$(pwd)/$OMC" ;;
esac

[ -x "$OMC" ] || { echo "GATE_ARCHIVE FAIL missing compiler: $OMC" >&2; exit 2; }

HOST_TGT="a64linux"
if [ "$OS" = "Darwin" ]; then
  HOST_TGT="a64macos"
elif [ "$(uname -m)" = "x86_64" ] || [ "$(uname -m)" = "amd64" ]; then
  HOST_TGT="x86linux"
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/omc-gate-archive.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
EMPTY="$TMP/empty"
mkdir -p "$EMPTY"

fail() {
  echo "GATE_ARCHIVE FAIL: $*" >&2
  exit 1
}

neg_count=0
expect_rc() {
  want="$1"; label="$2"; shift 2
  set +e
  "$@" >"$TMP/neg.out" 2>"$TMP/neg.err"
  got=$?
  set -e
  if [ "$got" -ne "$want" ]; then
    fail "$label expected rc=$want got rc=$got (out=$(cat "$TMP/neg.out") err=$(cat "$TMP/neg.err"))"
  fi
  echo "PASS $label rc=$got"
  neg_count=$((neg_count + 1))
}

flip_byte() {
  # Pure POSIX dd/od byte flip at 0-based byte offset $2 in file $1
  f="$1"; off="$2"
  orig=$(dd if="$f" bs=1 skip="$off" count=1 2>/dev/null | od -An -tu1 | tr -d " \n")
  nv=$(( (orig ^ 255) & 255 ))
  oct=$(printf "%03o" "$nv")
  printf "\\$oct" | dd of="$f" bs=1 seek="$off" count=1 conv=notrunc 2>/dev/null
}

# 1. Help & usage negative controls
(cd "$EMPTY" && "$OMC" --archive help > "$TMP/help.txt") || fail "help failed"
grep -F -q "omc --archive dedup pack" "$TMP/help.txt" || fail "help missing dedup usage"
grep -F -q "omc --archive omds pack" "$TMP/help.txt" || fail "help missing omds usage"
grep -F -q "omc --archive crystal pack" "$TMP/help.txt" || fail "help missing crystal usage"

expect_rc 2 "missing_engine" "$OMC" --archive
expect_rc 2 "unknown_engine" "$OMC" --archive unknown-engine

# 2. Build deterministic test payloads (>64 KiB for multi-chunk dedup & multi-block OMDS)
awk 'BEGIN {
  for (i = 0; i < 6000; i++) printf "OMEGA_ARCHIVE_ROW_%05d_ALPHA_BETA_GAMMA_0123456789\n", i;
}' > "$TMP/data_a.bin"
cat "$TMP/data_a.bin" > "$TMP/data_b.bin"
printf "TRAILING_DELTA_PAYLOAD_UNIQUE_20261226\n" >> "$TMP/data_b.bin"

# 3. dedup / omarc positive controls + cross-archive deduplication
STORE="$TMP/store"
(cd "$EMPTY" && "$OMC" --archive dedup pack "$STORE" item_a < "$TMP/data_a.bin" > "$TMP/pk_a.out") || fail "dedup pack item_a failed"
grep -F -q "PACK OK name=item_a" "$TMP/pk_a.out" || fail "dedup pack item_a missing banner"
(cd "$EMPTY" && "$OMC" --archive omarc pack "$STORE" item_b < "$TMP/data_b.bin" > "$TMP/pk_b.out") || fail "omarc alias pack item_b failed"
grep -F -q "PACK OK name=item_b" "$TMP/pk_b.out" || fail "omarc alias pack item_b missing banner"

# Verify cross-archive deduplication occurred on overlapping item_b
CHUNKS_B=$(sed -n 's/.* chunks=\([0-9]*\).*/\1/p' "$TMP/pk_b.out")
NEWC_B=$(sed -n 's/.*new_chunks=\([0-9]*\).*/\1/p' "$TMP/pk_b.out")
[ -n "$CHUNKS_B" ] && [ -n "$NEWC_B" ] || fail "missing chunk counts in pk_b.out"
[ "$CHUNKS_B" -gt 1 ] && [ "$NEWC_B" -lt "$CHUNKS_B" ] || fail "expected dedup on overlapping item_b (chunks=$CHUNKS_B new_chunks=$NEWC_B)"

(cd "$EMPTY" && "$OMC" --archive dedup verify "$STORE" item_a > "$TMP/vf_a.out") || fail "dedup verify item_a failed"
grep -F -q "VERIFY OK name=item_a" "$TMP/vf_a.out" || fail "dedup verify banner missing"
(cd "$EMPTY" && "$OMC" --archive dedup unpack "$STORE" item_b > "$TMP/unp_b.bin") || fail "dedup unpack item_b failed"
cmp -s "$TMP/data_b.bin" "$TMP/unp_b.bin" || fail "dedup unpack bit-exact mismatch"
(cd "$EMPTY" && "$OMC" --archive dedup stats "$STORE" > "$TMP/st.out") || fail "dedup stats failed"
grep -F -q "STATS chunks=" "$TMP/st.out" || fail "dedup stats banner missing"

# 4. dedup negative controls (path traversal, chunk tamper, manifest tamper)
expect_rc 1 "dedup_path_traversal" "$OMC" --archive dedup pack "$STORE" "../escape"
cp -R "$STORE" "$TMP/store_bad_chunk"
flip_byte "$TMP/store_bad_chunk/chunks.ompk" 50
expect_rc 3 "dedup_corrupt_chunk_verify" "$OMC" --archive dedup verify "$TMP/store_bad_chunk" item_a
expect_rc 3 "dedup_corrupt_chunk_unpack" "$OMC" --archive dedup unpack "$TMP/store_bad_chunk" item_a

cp -R "$STORE" "$TMP/store_bad_manifest"
flip_byte "$TMP/store_bad_manifest/manifests/item_a.omarc" 30
expect_rc 3 "dedup_corrupt_manifest" "$OMC" --archive dedup verify "$TMP/store_bad_manifest" item_a

# Strengthened chunk-SHA256 control: codec=0 (raw) chunk tamper must abort BEFORE emitting bytes to stdout
RAW_STORE="$TMP/store_raw_chunk"
(cd "$EMPTY" && printf "0123456789" | "$OMC" --archive dedup pack "$RAW_STORE" tiny > "$TMP/pk_tiny.out") || fail "dedup pack tiny failed"
flip_byte "$RAW_STORE/chunks.ompk" 50
expect_rc 3 "dedup_raw_chunk_unpack_fail" "$OMC" --archive dedup unpack "$RAW_STORE" tiny
[ ! -s "$TMP/neg.out" ] || fail "dedup_raw_chunk_unpack leaked tampered bytes to stdout before chunk SHA-256 check"

# 5. omds positive controls
(cd "$EMPTY" && "$OMC" --archive omds pack 1 256 "$TMP/data_a.bin" "$TMP/data_a.omds" > "$TMP/ds_pk.out") || fail "omds pack failed"
grep -F -q "OMDS_PACK kind=1 vocab=256" "$TMP/ds_pk.out" || fail "omds pack banner missing"
(cd "$EMPTY" && "$OMC" --archive omds inspect "$TMP/data_a.omds" > "$TMP/ds_ins.out") || fail "omds inspect failed"
grep -F -q "OMDS_INSPECT kind=1 vocab=256" "$TMP/ds_ins.out" || fail "omds inspect banner missing"
(cd "$EMPTY" && "$OMC" --archive omds verify "$TMP/data_a.omds" > "$TMP/ds_vf.out") || fail "omds verify failed"
grep -F -q "OMDS_VERIFY PASS" "$TMP/ds_vf.out" || fail "omds verify banner missing"
(cd "$EMPTY" && "$OMC" --archive omds unpack "$TMP/data_a.omds" "$TMP/ds_unp.bin" > "$TMP/ds_unp.out") || fail "omds unpack failed"
cmp -s "$TMP/data_a.bin" "$TMP/ds_unp.bin" || fail "omds unpack mismatch"
(cd "$EMPTY" && "$OMC" --archive omds stream "$TMP/data_a.omds" > "$TMP/ds_stm.bin") || fail "omds stream failed"
cmp -s "$TMP/data_a.bin" "$TMP/ds_stm.bin" || fail "omds stream mismatch"

# 6. omds negative controls (magic rc=31, trailing rc=32, payload rc=33/34, root chain rc=35)
cp "$TMP/data_a.omds" "$TMP/ds_bad_magic.omds"
flip_byte "$TMP/ds_bad_magic.omds" 0
expect_rc 31 "omds_bad_magic" "$OMC" --archive omds verify "$TMP/ds_bad_magic.omds"

cp "$TMP/data_a.omds" "$TMP/ds_trailing.omds"
printf "X" >> "$TMP/ds_trailing.omds"
expect_rc 32 "omds_trailing_byte" "$OMC" --archive omds verify "$TMP/ds_trailing.omds"

cp "$TMP/data_a.omds" "$TMP/ds_bad_root.omds"
flip_byte "$TMP/ds_bad_root.omds" 70
expect_rc 35 "omds_bad_chain_root" "$OMC" --archive omds verify "$TMP/ds_bad_root.omds"

cp "$TMP/data_a.omds" "$TMP/ds_bad_blkhash.omds"
flip_byte "$TMP/ds_bad_blkhash.omds" 112
expect_rc 34 "omds_bad_block_sha256" "$OMC" --archive omds verify "$TMP/ds_bad_blkhash.omds"

# 7. crystal / omkc positive controls
(cd "$EMPTY" && "$OMC" --archive crystal direct > "$TMP/kc_dir.out") || fail "crystal direct failed"
grep -F -q "OMKC_DIRECT PASS gate64_neg_ctrls=3/3" "$TMP/kc_dir.out" || fail "crystal direct banner missing"
head -c 4096 "$TMP/data_a.bin" > "$TMP/kc_in.bin"
(cd "$EMPTY" && "$OMC" --archive crystal pack "$TMP/kc_in.bin" "$TMP/kc.omk" > "$TMP/kc_pk.out") || fail "crystal pack failed"
grep -F -q "OMKC_PACK PASS" "$TMP/kc_pk.out" || fail "crystal pack banner missing"
(cd "$EMPTY" && "$OMC" --archive omkc verify "$TMP/kc_in.bin" "$TMP/kc.omk" > "$TMP/kc_vf.out") || fail "omkc alias verify failed"
grep -F -q "OMKC_VERIFY PASS bit_exact=1 bytes=4096" "$TMP/kc_vf.out" || fail "crystal verify banner missing"
(cd "$EMPTY" && "$OMC" --archive crystal unpack "$TMP/kc.omk" "$TMP/kc_out.bin" > "$TMP/kc_up.out") || fail "crystal unpack failed"
cmp -s "$TMP/kc_in.bin" "$TMP/kc_out.bin" || fail "crystal unpack mismatch"
(cd "$EMPTY" && "$OMC" --archive crystal frame "$TMP/kc.omk" "$TMP/kc.omkp" > "$TMP/kc_fr.out") || fail "crystal frame failed"
grep -F -q "OMKP_FRAME PASS" "$TMP/kc_fr.out" || fail "crystal frame banner missing"
(cd "$EMPTY" && "$OMC" --archive crystal gate "$TMP/kc.omk" "$TMP/kc.omkp" > "$TMP/kc_gt.out") || fail "crystal gate failed"
grep -F -q "OMKP_GATE PASS" "$TMP/kc_gt.out" || fail "crystal gate banner missing"

# 8. crystal negative controls (tamper rc=61, wrong basis_hash rc=62, invalid verb rc=63)
cp "$TMP/kc.omk" "$TMP/kc_tamper.omk"
flip_byte "$TMP/kc_tamper.omk" 24
expect_rc 61 "crystal_tamper_verify" "$OMC" --archive crystal verify "$TMP/kc_in.bin" "$TMP/kc_tamper.omk"

cp "$TMP/kc.omkp" "$TMP/kc_bad_basis.omkp"
flip_byte "$TMP/kc_bad_basis.omkp" 10
expect_rc 62 "crystal_gate_bad_basis" "$OMC" --archive crystal gate "$TMP/kc.omk" "$TMP/kc_bad_basis.omkp"

cp "$TMP/kc.omkp" "$TMP/kc_bad_verb.omkp"
printf "\011" | dd of="$TMP/kc_bad_verb.omkp" bs=1 seek=4 count=1 conv=notrunc 2>/dev/null
expect_rc 63 "crystal_gate_bad_verb" "$OMC" --archive crystal gate "$TMP/kc.omk" "$TMP/kc_bad_verb.omkp"

# 9. Standalone --build-app cross-interoperability from empty dir
for app in omarc omds omkc; do
  (cd "$EMPTY" && "$OMC" --build-app "$app" --target "$HOST_TGT" --out "$TMP/${app}_bin") || fail "--build-app $app failed"
  chmod 755 "$TMP/${app}_bin"
  if [ "$OS" = "Darwin" ]; then
    codesign -s - -f "$TMP/${app}_bin" >/dev/null 2>&1 || true
  fi
done
"$TMP/omarc_bin" verify "$STORE" item_b > "$TMP/app_ar.out" || fail "standalone omarc verify failed"
"$TMP/omds_bin" verify "$TMP/data_a.omds" > "$TMP/app_ds.out" || fail "standalone omds verify failed"
"$TMP/omkc_bin" verify "$TMP/kc_in.bin" "$TMP/kc.omk" > "$TMP/app_kc.out" || fail "standalone omkc verify failed"

echo "GATE_ARCHIVE PASS dedup=PASS(chunks=${CHUNKS_B},new=${NEWC_B}) omds=PASS crystal=PASS neg_ctrls=$neg_count build_app=3/3"
