#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Offline verification suite for Pure Seeded OM-2 Bazinga <-> Testing Contracts Bridge
# (omega-tc-bazinga): grant/revoke/quarantine projection, >4 dynamic nodes, omitted-node
# tombstone preservation, preflight zero-partial-commit mirroring, OMRC01/OMZA01/blobs/
# tamper detection, and higher-MDL substitution defense. Runs strictly in $TMPDIR.

set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../../.." && pwd)"
INSPECTOR="${INSPECTOR:-$HOME/.local/bin/omega-inspector}"
ZINGA="${ZINGA:-$(command -v zinga || true)}"

if [ -z "$ZINGA" ] || [ ! -x "$ZINGA" ]; then
  printf 'FAIL: zinga binary not found\n' >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/omega-tc-bz.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

PASS_CNT=0
FAIL_CNT=0

pass() {
  PASS_CNT=$((PASS_CNT + 1))
  printf 'PASS: %s\n' "$1"
}

fail() {
  FAIL_CNT=$((FAIL_CNT + 1))
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

expect_rc() {
  want="$1"; desc="$2"; shift 2
  set +e
  "$@" >/dev/null 2>&1
  got=$?
  set -e
  if [ "$got" -eq "$want" ]; then
    pass "$desc (rc=$got)"
  else
    fail "$desc: expected rc=$want got rc=$got"
  fi
}

expect_fail() {
  desc="$1"; shift
  set +e
  "$@" >/dev/null 2>&1
  got=$?
  set -e
  if [ "$got" -ne 0 ]; then
    pass "$desc (rc=$got)"
  else
    fail "$desc: expected non-zero rc, got 0"
  fi
}

flip_byte() {
  file="$1"; off="$2"
  b="$(od -An -tx1 -j "$off" -N 1 "$file" | tr -d ' \n')"
  if [ "$b" = "00" ]; then nb='\x01'; else nb='\x00'; fi
  printf "$nb" | dd of="$file" bs=1 seek="$off" count=1 conv=notrunc 2>/dev/null
}

# 1. Build, 2x determinism, cross x86_64, selftest, strict inspector, zero-dit
B1_BIN="$TMP_ROOT/b1/bin"; B1_BLD="$TMP_ROOT/b1/build"
B2_BIN="$TMP_ROOT/b2/bin"; B2_BLD="$TMP_ROOT/b2/build"
BX_BIN="$TMP_ROOT/bx/bin"; BX_BLD="$TMP_ROOT/bx/build"

OUT_BIN_DIR="$B1_BIN" OUT_BUILD_DIR="$B1_BLD" sh "$REPO_ROOT/si/harness/om/build.sh" testing-contracts >/dev/null
OUT_BIN_DIR="$B2_BIN" OUT_BUILD_DIR="$B2_BLD" sh "$REPO_ROOT/si/harness/om/build.sh" testing-contracts >/dev/null
cmp -s "$B1_BIN/omega-tc-bazinga" "$B2_BIN/omega-tc-bazinga" \
  && pass "B01: build.sh testing-contracts 2x deterministic rebuild for omega-tc-bazinga" \
  || fail "B01: omega-tc-bazinga build nondeterministic"

OUT_BIN_DIR="$BX_BIN" OUT_BUILD_DIR="$BX_BLD" sh "$REPO_ROOT/si/harness/om/build.sh" testing-contracts-cross >/dev/null
[ -x "$BX_BIN/omega-tc-bazinga-a64linux" ] && [ -x "$BX_BIN/omega-tc-bazinga-x86linux" ] \
  && pass "B02: cross-compiled omega-tc-bazinga for a64linux and x86linux" \
  || fail "B02: cross-compiled omega-tc-bazinga missing"

TC_BIN="$B1_BIN/omega-tc"
BZ_BRIDGE="$B1_BIN/omega-tc-bazinga"

"$BZ_BRIDGE" selftest | grep -q '^OMEGA_TC_BAZINGA_SELFTEST PASS ' \
  && pass "B03: omega-tc-bazinga in-process selftest PASS" \
  || fail "B03: selftest failed"

if [ -x "$INSPECTOR" ]; then
  "$INSPECTOR" scan --strict "$REPO_ROOT/si/harness/om/contracts/tc_bazinga_bridge.om" >/dev/null \
    && pass "B04: omega-inspector scan --strict tc_bazinga_bridge.om CLEAN" \
    || fail "B04: omega-inspector strict scan failed"
fi

if command -v objdump >/dev/null 2>&1; then
  if objdump -d "$BZ_BRIDGE" 2>/dev/null | grep -qiE '\bdit\b'; then
    fail "B05: unconditional dit instruction found in omega-tc-bazinga"
  else
    pass "B05: zero unconditional dit instructions in omega-tc-bazinga (Pi 5 safe)"
  fi
fi

# 2. Initialize Dual-Root Bazinga store + 6 node keys (testing >4 dynamic slots)
RAWK="$TMP_ROOT/raw_keys"; HEXK="$TMP_ROOT/hex_keys"; BZ_DIR="$TMP_ROOT/bz-store"
PUBS="$TMP_ROOT/pubs"; STORE="$TMP_ROOT/tc-store"
mkdir -p "$RAWK" "$HEXK" "$PUBS" "$STORE"

"$ZINGA" keygen "$RAWK/hot.seed" "$RAWK/hot.pub" >/dev/null
"$ZINGA" keygen "$RAWK/cold.seed" "$RAWK/cold.pub" >/dev/null
"$ZINGA" init "$BZ_DIR" "$RAWK/hot.seed" "$RAWK/cold.pub" >/dev/null
# Enforce strict Constitutional Policy (flags=0 -> permissionless disabled, min_mdl=1)
"$ZINGA" policy "$BZ_DIR" 0 1 0 0 zero zero "$RAWK/hot.seed" >/dev/null
"$ZINGA" verify "$BZ_DIR" >/dev/null
pass "B06: initialized Bazinga Dual-Root store with strict Constitutional Policy (flags=0)"

for n in spark pi5 macbook cloud-x86 worker-05 gpu-06 ungranted-node; do
  "$ZINGA" keygen "$RAWK/$n.seed" "$RAWK/$n.pub" >/dev/null
  "$BZ_BRIDGE" key-hex "$RAWK/$n.seed" "$HEXK/$n.seed" >/dev/null
  "$BZ_BRIDGE" key-hex "$RAWK/$n.pub" "$HEXK/$n.pub" >/dev/null
done
expect_rc 69 "B07: key-hex refuses overwriting existing key file (O_EXCL)" \
  "$BZ_BRIDGE" key-hex "$RAWK/spark.seed" "$HEXK/spark.seed"

MAP_FULL="$TMP_ROOT/fleet_6.map"
: > "$MAP_FULL"
for n in spark pi5 macbook cloud-x86 worker-05 gpu-06; do
  printf '%s %s\n' "$n" "$(cat "$HEXK/$n.pub")" >> "$MAP_FULL"
done

# 3. Pre-grant projection: all 6 nodes ungranted -> no .pub files, omega-tc rejects submit
OUT_P0="$("$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_FULL" "$PUBS")"
printf '%s\n' "$OUT_P0" | grep -q '^BZ_KEYS_PROJECTED active=0 revoked=0 ungranted=6 ' \
  && [ ! -f "$PUBS/spark.pub" ] \
  && pass "B08: pre-grant project-keys yields active=0 ungranted=6 and no .pub files" \
  || fail "B08: unexpected pre-grant projection: $OUT_P0"

# Prepare disposable git repo & valid patches
REPO="$TMP_ROOT/repo"
mkdir -p "$REPO/si"
git -C "$REPO" init -q
git -C "$REPO" config user.email "bz@local.invalid"
git -C "$REPO" config user.name "BZ Test"
printf 'note base\nx = 1\n' > "$REPO/si/mod.om"
git -C "$REPO" add si/mod.om
git -C "$REPO" commit -q -m "base"
BASE_SHA="$(git -C "$REPO" rev-parse HEAD)"

P1="$TMP_ROOT/p1.patch"
printf 'diff --git a/si/mod.om b/si/mod.om\n--- a/si/mod.om\n+++ b/si/mod.om\n@@ -1,2 +1,2 @@\n note base\n-x = 1\n+x = 2\n' > "$P1"
RET1="$TMP_ROOT/ret1.patch"
printf 'diff --git a/si/mod.om b/si/mod.om\n--- a/si/mod.om\n+++ b/si/mod.om\n@@ -1,2 +1,2 @@\n note base\n-x = 2\n+x = 3\n' > "$RET1"
LOG1="$TMP_ROOT/res1.log"
printf 'gate=test-seed-x86\nresult=PASS\n' > "$LOG1"
NOW_TS=1767000000

C_UNGR="$TMP_ROOT/c_ungr.omtc"
"$TC_BIN" sign-contract "$C_UNGR" "$HEXK/spark.seed" "tc_bz_ungr" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$P1" "$NOW_TS" "n_ungr" >/dev/null
expect_rc 61 "B09: omega-tc submit rejects ungranted spark before zinga grant" \
  "$TC_BIN" submit "$STORE" "$C_UNGR" "$P1" "$PUBS" "$NOW_TS"

# 4. Grant all 6 nodes via HOT_ROOT -> project-keys -> verify >4 slots + full omega-tc flow
for n in spark pi5 macbook cloud-x86 worker-05 gpu-06; do
  "$ZINGA" grant "$BZ_DIR" "$RAWK/$n.pub" "$RAWK/hot.seed" >/dev/null
done
OUT_P1="$("$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_FULL" "$PUBS")"
printf '%s\n' "$OUT_P1" | grep -q '^BZ_KEYS_PROJECTED active=6 revoked=0 ungranted=0 ' \
  && [ -f "$PUBS/spark.pub" ] && [ -f "$PUBS/cloud-x86.pub" ] \
  && [ -f "$PUBS/worker-05.pub" ] && [ -f "$PUBS/gpu-06.pub" ] \
  && pass "B10: HOT_ROOT grant + project-keys activated all 6 nodes (lifted 4-slot cap)" \
  || fail "B10: unexpected 6-node projection: $OUT_P1"

C1="$TMP_ROOT/c1.omtc"
"$TC_BIN" sign-contract "$C1" "$HEXK/spark.seed" "tc_bz_01" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$P1" "$NOW_TS" "n_bz_01" >/dev/null
"$TC_BIN" submit "$STORE" "$C1" "$P1" "$PUBS" "$NOW_TS" >/dev/null
"$TC_BIN" submit-result "$STORE" "tc_bz_01" "$HEXK/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG1" "$RET1" >/dev/null
"$TC_BIN" verify-result "$STORE" "tc_bz_01" "$PUBS" >/dev/null \
  && pass "B11: omega-tc submit/submit-result/verify-result PASS with Bazinga-projected keys" \
  || fail "B11: omega-tc flow failed with projected keys"

# 5. HOT_ROOT revoke (pi5) + COLD_GUARDIAN revoke (cloud-x86) -> .revoked tombstones & RC 65
"$ZINGA" revoke "$BZ_DIR" "$RAWK/pi5.pub" "$RAWK/hot.seed" >/dev/null
"$ZINGA" revoke "$BZ_DIR" "$RAWK/cloud-x86.pub" "$RAWK/cold.seed" >/dev/null
OUT_P2="$("$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_FULL" "$PUBS")"
printf '%s\n' "$OUT_P2" | grep -q '^BZ_KEYS_PROJECTED active=4 revoked=2 ungranted=0 ' \
  && [ -f "$PUBS/pi5.revoked" ] && [ ! -f "$PUBS/pi5.pub" ] \
  && [ -f "$PUBS/cloud-x86.revoked" ] && [ ! -f "$PUBS/cloud-x86.pub" ] \
  && pass "B12: HOT_ROOT + COLD_GUARDIAN revokes projected .revoked tombstones and removed .pub" \
  || fail "B12: revoke projection failed: $OUT_P2"

C_PI="$TMP_ROOT/c_pi.omtc"
"$TC_BIN" sign-contract "$C_PI" "$HEXK/pi5.seed" "tc_bz_pi_rev" "pi5" "spark" "seed" "$BASE_SHA" "$P1" "$NOW_TS" "n_bz_pi" >/dev/null
expect_rc 65 "B13: omega-tc submit rejects HOT_ROOT-revoked pi5 (TC_ERR_REVOKED)" \
  "$TC_BIN" submit "$STORE" "$C_PI" "$P1" "$PUBS" "$NOW_TS"
expect_rc 65 "B14: omega-tc verify-result rejects COLD_GUARDIAN-revoked cloud-x86 (TC_ERR_REVOKED)" \
  "$TC_BIN" verify-result "$STORE" "tc_bz_01" "$PUBS"

# 6. Omitted-node & ungranted-node tombstone preservation
printf 'manual_tombstone=1\n' > "$PUBS/custom-node.revoked"
printf 'preexisting_tombstone=1\n' > "$PUBS/ungranted-node.revoked"
MAP_PARTIAL="$TMP_ROOT/partial.map"
{
  printf 'spark %s\n' "$(cat "$HEXK/spark.pub")"
  printf 'ungranted-node %s\n' "$(cat "$HEXK/ungranted-node.pub")"
} > "$MAP_PARTIAL"
OUT_P3="$("$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_PARTIAL" "$PUBS")"
printf '%s\n' "$OUT_P3" | grep -q '^BZ_KEYS_PROJECTED active=1 revoked=0 ungranted=1 ' \
  && [ -f "$PUBS/cloud-x86.revoked" ] && [ -f "$PUBS/pi5.revoked" ] \
  && [ -f "$PUBS/custom-node.revoked" ] && [ -f "$PUBS/ungranted-node.revoked" ] \
  && [ ! -f "$PUBS/ungranted-node.pub" ] \
  && pass "B15: partial project-keys preserved ALL omitted-node and ungranted-node .revoked tombstones" \
  || fail "B15: tombstone erasure detected: $OUT_P3"

# 7. Root re-grant restores cloud-x86 cleanly
"$ZINGA" grant "$BZ_DIR" "$RAWK/cloud-x86.pub" "$RAWK/hot.seed" >/dev/null
"$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_FULL" "$PUBS" >/dev/null
[ -f "$PUBS/cloud-x86.pub" ] && [ ! -f "$PUBS/cloud-x86.revoked" ] \
  && "$TC_BIN" verify-result "$STORE" "tc_bz_01" "$PUBS" >/dev/null \
  && pass "B16: root re-grant cleared cloud-x86.revoked, restored .pub, and verify-result PASS" \
  || fail "B16: root re-grant failed"

# 8. OMQT01 Quarantine -> projected as .revoked tombstone
QT_FILE="$TMP_ROOT/mac.omqt"
"$ZINGA" craft-omqt "$RAWK/macbook.pub" 1 "$RAWK/spark.seed" "$QT_FILE" >/dev/null
"$ZINGA" quarantine "$BZ_DIR" "$RAWK/macbook.pub" "$QT_FILE" 1 "$RAWK/spark.seed" >/dev/null
"$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_FULL" "$PUBS" >/dev/null
[ -f "$PUBS/macbook.revoked" ] && [ ! -f "$PUBS/macbook.pub" ] \
  && pass "B17: OMQT01 quarantine projected macbook.revoked and removed macbook.pub" \
  || fail "B17: OMQT01 quarantine projection failed"

C_MAC="$TMP_ROOT/c_mac.omtc"
"$TC_BIN" sign-contract "$C_MAC" "$HEXK/macbook.seed" "tc_bz_mac_q" "macbook" "spark" "seed" "$BASE_SHA" "$P1" "$NOW_TS" "n_bz_mac" >/dev/null
expect_rc 65 "B18: omega-tc submit rejects OMQT01-quarantined macbook (TC_ERR_REVOKED)" \
  "$TC_BIN" submit "$STORE" "$C_MAC" "$P1" "$PUBS" "$NOW_TS"

# 9. Negative controls on project-keys (malformed map, tampered zinga.seg, tampered frontier)
PUBS_NC="$TMP_ROOT/pubs_nc"; mkdir -p "$PUBS_NC"
printf 'sentinel\n' > "$PUBS_NC/keep.revoked"

MAP_BAD1="$TMP_ROOT/bad1.map"; printf '../evil %s\n' "$(cat "$HEXK/spark.pub")" > "$MAP_BAD1"
expect_rc 72 "B19a: project-keys rejects traversal node name in map" \
  "$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_BAD1" "$PUBS_NC"

MAP_BAD2="$TMP_ROOT/bad2.map"
printf 'spark %s\npi5 %s\n' "$(cat "$HEXK/spark.pub")" "$(cat "$HEXK/spark.pub")" > "$MAP_BAD2"
expect_rc 72 "B19b: project-keys rejects duplicate pubkey across two nodes" \
  "$BZ_BRIDGE" project-keys "$BZ_DIR" "$MAP_BAD2" "$PUBS_NC"

BZ_TSEG="$TMP_ROOT/bz_tseg"; cp -r "$BZ_DIR" "$BZ_TSEG"
flip_byte "$BZ_TSEG/zinga.seg" 200
expect_fail "B19c: project-keys fails closed on 1-byte tampered zinga.seg" \
  "$BZ_BRIDGE" project-keys "$BZ_TSEG" "$MAP_FULL" "$PUBS_NC"

BZ_TFR="$TMP_ROOT/bz_tfr"; cp -r "$BZ_DIR" "$BZ_TFR"
flip_byte "$BZ_TFR/frontier.sha256" 0
expect_rc 76 "B19d: project-keys fails closed on 1-byte tampered frontier.sha256" \
  "$BZ_BRIDGE" project-keys "$BZ_TFR" "$MAP_FULL" "$PUBS_NC"

# B19f: Forge signature byte in LAST 256B OMZG01 record AND recompute matching frontier.sha256
# so chain links & frontier match — ONLY Ed25519 signature verification can catch it (rc=73).
BZ_TSIG="$TMP_ROOT/bz_tsig"; cp -r "$BZ_DIR" "$BZ_TSIG"
"$ZINGA" grant "$BZ_TSIG" "$RAWK/ungranted-node.pub" "$RAWK/hot.seed" >/dev/null
SEG_SZ="$(wc -c < "$BZ_TSIG/zinga.seg")"
flip_byte "$BZ_TSIG/zinga.seg" "$((SEG_SZ - 10))"
tail -c 256 "$BZ_TSIG/zinga.seg" | sha256sum | awk '{print $1}' > "$BZ_TSIG/frontier.sha256"
expect_rc 73 "B19f: project-keys catches last-record Ed25519 sig tamper even with recomputed frontier (rc=73)" \
  "$BZ_BRIDGE" project-keys "$BZ_TSIG" "$MAP_FULL" "$PUBS_NC"

[ -f "$PUBS_NC/keep.revoked" ] && [ ! -f "$PUBS_NC/spark.pub" ] \
  && pass "B19e: failed project-keys runs wrote zero files and preserved pub_dir" \
  || fail "B19e: failed project-keys modified pub_dir"

# 10. Verified-artifact mirroring (4 atoms with return patch + 3 atoms without return patch)
OUT_M1="$("$BZ_BRIDGE" mirror-result "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed")"
printf '%s\n' "$OUT_M1" | grep -q '^BZ_MIRROR_OK id=tc_bz_01 atoms=4 ' \
  && pass "B20: mirror-result admitted 4 verified atoms (patch/log/return/receipt) into Bazinga" \
  || fail "B20: mirror-result failed: $OUT_M1"

OUT_V1="$("$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA")"
printf '%s\n' "$OUT_V1" | grep -q '^BZ_MIRROR_VERIFIED id=tc_bz_01 atoms=4 ' \
  && pass "B21: verify-mirror PASS on 4-atom mirrored contract" \
  || fail "B21: verify-mirror failed: $OUT_V1"

# 3-atom contract (no return patch)
C2="$TMP_ROOT/c2.omtc"
"$TC_BIN" sign-contract "$C2" "$HEXK/spark.seed" "tc_bz_02" "spark" "cloud-x86" "omc-x86-smoke" "$BASE_SHA" "$P1" "$NOW_TS" "n_bz_02" >/dev/null
"$TC_BIN" submit "$STORE" "$C2" "$P1" "$PUBS" "$NOW_TS" >/dev/null
"$TC_BIN" submit-result "$STORE" "tc_bz_02" "$HEXK/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG1" >/dev/null
OUT_M2="$("$BZ_BRIDGE" mirror-result "$STORE" "tc_bz_02" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed")"
printf '%s\n' "$OUT_M2" | grep -q '^BZ_MIRROR_OK id=tc_bz_02 atoms=3 .* return_patch_sha256=none$' \
  && "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_02" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null \
  && pass "B22: mirror-result + verify-mirror PASS on 3-atom contract (return_patch_sha256=none)" \
  || fail "B22: 3-atom mirror failed: $OUT_M2"

# 11. Unauthorized / revoked actor refusal on mirror-result
expect_rc 74 "B23a: mirror-result refuses ungranted actor key" \
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/ungranted-node.seed"
expect_rc 74 "B23b: mirror-result refuses revoked actor key (pi5)" \
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/pi5.seed"
expect_rc 74 "B23c: mirror-result refuses quarantined actor key (macbook)" \
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/macbook.seed"

# 12. Preflight zero-partial-commit negative control:
# Tamper contract .patch in a cloned tc-store AFTER submit-result (omega-tc verify-result
# only verifies .log and return .patch, so preflight MUST catch the tampered contract .patch
# BEFORE admitting a single atom or receipt to Bazinga!).
STORE_PF="$TMP_ROOT/store_pf"; cp -r "$STORE" "$STORE_PF"
BZ_PF="$TMP_ROOT/bz_pf"; cp -r "$BZ_DIR" "$BZ_PF"
P3="$TMP_ROOT/p3.patch"
printf 'diff --git a/si/mod.om b/si/mod.om\n--- a/si/mod.om\n+++ b/si/mod.om\n@@ -1,2 +1,2 @@\n note base\n-x = 1\n+x = 99\n' > "$P3"
C3="$TMP_ROOT/c3.omtc"
"$TC_BIN" sign-contract "$C3" "$HEXK/spark.seed" "tc_bz_pf_bad" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$P3" "$NOW_TS" "n_bz_03" >/dev/null
"$TC_BIN" submit "$STORE_PF" "$C3" "$P3" "$PUBS" "$NOW_TS" >/dev/null
"$TC_BIN" submit-result "$STORE_PF" "tc_bz_pf_bad" "$HEXK/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG1" "$RET1" >/dev/null
P3_SHA="$("$TC_BIN" hash "$P3")"
BEFORE_OMZA="$(ls -1 "$BZ_PF/lattice"/*.omza 2>/dev/null | wc -l)"
BEFORE_BLOBS="$(ls -1 "$BZ_PF/blobs" 2>/dev/null | wc -l)"
# Flip hunk payload byte (patch syntax stays valid, SHA-256 mismatches -> rc=76)
P3_SZ="$(wc -c < "$STORE_PF/artifacts/$P3_SHA.patch")"
flip_byte "$STORE_PF/artifacts/$P3_SHA.patch" "$((P3_SZ - 2))"
expect_rc 76 "B24a: mirror-result preflight rejects hash-tampered contract .patch (rc=76)" \
  "$BZ_BRIDGE" mirror-result "$STORE_PF" "tc_bz_pf_bad" "$PUBS" "$TC_BIN" "$BZ_PF" "$ZINGA" "$RAWK/spark.seed"
# Flip header byte (path firewall rejects -> rc=64)
flip_byte "$STORE_PF/artifacts/$P3_SHA.patch" 5
expect_rc 64 "B24b: mirror-result preflight rejects path/header-corrupted contract .patch (rc=64)" \
  "$BZ_BRIDGE" mirror-result "$STORE_PF" "tc_bz_pf_bad" "$PUBS" "$TC_BIN" "$BZ_PF" "$ZINGA" "$RAWK/spark.seed"
AFTER_OMZA="$(ls -1 "$BZ_PF/lattice"/*.omza 2>/dev/null | wc -l)"
AFTER_BLOBS="$(ls -1 "$BZ_PF/blobs" 2>/dev/null | wc -l)"
[ "$BEFORE_OMZA" -eq "$AFTER_OMZA" ] && [ "$BEFORE_BLOBS" -eq "$AFTER_BLOBS" ] \
  && pass "B24c: preflight failures left ZERO partial atoms or blobs in Bazinga (omza=$AFTER_OMZA blobs=$AFTER_BLOBS)" \
  || fail "B24c: partial mirror commit leaked! omza $BEFORE_OMZA->$AFTER_OMZA blobs $BEFORE_BLOBS->$AFTER_BLOBS"

# 13. Comprehensive tamper negative controls on mirrored Bazinga store (T1..T9)
R1_SHA="$(sha256sum "$STORE/results/tc_bz_01.omtr" | awk '{print $1}')"
P1_SHA="$("$TC_BIN" hash "$P1")"
L1_SHA="$("$TC_BIN" hash "$LOG1")"
RT1_SHA="$("$TC_BIN" hash "$RET1")"

RSI_TSV="$TMP_ROOT/rsi_check.tsv"
"$ZINGA" rsi-export "$BZ_DIR" "$RSI_TSV" >/dev/null
REC_ATOM_ID="$(awk -F'\t' '$7 == "tc/tc_bz_01/receipt.omtr" {print $3}' "$RSI_TSV" | head -n 1)"
[ -n "$REC_ATOM_ID" ] && [ -f "$BZ_DIR/lattice/$REC_ATOM_ID.omza" ] \
  && pass "B25: located mirrored receipt OMZA01 atom ($REC_ATOM_ID)" \
  || fail "B25: could not locate receipt OMZA01 atom"

# T1..T4: 1-byte tamper on each of the 4 mirrored blobs
for pair in "T1_receipt:$R1_SHA" "T2_patch:$P1_SHA" "T3_log:$L1_SHA" "T4_retpatch:$RT1_SHA"; do
  tag="${pair%%:*}"; h="${pair#*:}"
  BZT="$TMP_ROOT/bz_$tag"; cp -r "$BZ_DIR" "$BZT"
  flip_byte "$BZT/blobs/$h" 0
  expect_fail "B26_$tag: verify-mirror catches 1-byte tamper in Bazinga blobs/$h" \
    "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZT" "$ZINGA"
done

# T5: 1-byte tamper in mirrored lattice/<receipt_atom>.omza
BZT5="$TMP_ROOT/bz_T5"; cp -r "$BZ_DIR" "$BZT5"
flip_byte "$BZT5/lattice/$REC_ATOM_ID.omza" 300
expect_fail "B27_T5: verify-mirror catches 1-byte tamper in mirrored OMZA01/OMRC01 atom" \
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZT5" "$ZINGA"

# T6: deleted mirrored lattice/<receipt_atom>.omza (blob still intact)
BZT6="$TMP_ROOT/bz_T6"; cp -r "$BZ_DIR" "$BZT6"
rm -f "$BZT6/lattice/$REC_ATOM_ID.omza"
expect_fail "B28_T6: verify-mirror catches deleted receipt OMZA01 atom" \
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZT6" "$ZINGA"

# T7: deleted mirrored blobs/<receipt_sha>
BZT7="$TMP_ROOT/bz_T7"; cp -r "$BZ_DIR" "$BZT7"
rm -f "$BZT7/blobs/$R1_SHA"
expect_fail "B29_T7: verify-mirror catches deleted receipt blob" \
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZT7" "$ZINGA"

# T8: 1-byte tamper in zinga.seg
BZT8="$TMP_ROOT/bz_T8"; cp -r "$BZ_DIR" "$BZT8"
flip_byte "$BZT8/zinga.seg" 100
expect_fail "B30_T8: verify-mirror catches 1-byte tamper in zinga.seg" \
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZT8" "$ZINGA"

# T9: Higher-MDL valid substitution attack on tc/tc_bz_01/receipt.omtr
BZT9="$TMP_ROOT/bz_T9"; cp -r "$BZ_DIR" "$BZT9"
EXT_OMRC="$TMP_ROOT/ext.omrc"
dd if="$BZT9/lattice/$REC_ATOM_ID.omza" of="$EXT_OMRC" bs=1 skip=240 count=512 2>/dev/null
BOGUS_REC="$TMP_ROOT/bogus_rec.omtr"
printf 'OMTCR1\nforged_higher_mdl_winner\n' > "$BOGUS_REC"
"$ZINGA" admit-atom "$BZT9" code "tc/tc_bz_01/receipt.omtr" "$BOGUS_REC" "$EXT_OMRC" 1 1 999 100 zero "$RAWK/spark.seed" >/dev/null
"$ZINGA" project "$BZT9" >/dev/null
expect_rc 76 "B31_T9: verify-mirror catches higher-MDL valid substitution attack on mirrored receipt" \
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_bz_01" "$PUBS" "$TC_BIN" "$BZT9" "$ZINGA"

# 14. ADV 1b Regression: UNCERTAIN (mdl=64) -> reconcile terminal PASS (mdl=128) across 8 contracts
# Deterministic MDL tiering ensures reconciled terminal receipt & log ALWAYS beat prior UNCERTAIN
# atoms with zero 50/50 atom-ID tie-break, and mirror-result verifies projected winners before rc=0.
REC_OK=0
for idx in 1 2 3 4 5 6 7 8; do
  cid="tc_bz_rec_0${idx}"
  cf="$TMP_ROOT/${cid}.omtc"
  ulog="$TMP_ROOT/${cid}_unc.log"
  plog="$TMP_ROOT/${cid}_pass.log"
  printf 'uncertain_attempt=%s\nstatus=UNCERTAIN\n' "$idx" > "$ulog"
  printf 'reconciled_attempt=%s\nstatus=PASS\n' "$idx" > "$plog"
  "$TC_BIN" sign-contract "$cf" "$HEXK/spark.seed" "$cid" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$P1" "$NOW_TS" "n_rec_${idx}" >/dev/null
  "$TC_BIN" submit "$STORE" "$cf" "$P1" "$PUBS" "$NOW_TS" >/dev/null
  "$TC_BIN" submit-result "$STORE" "$cid" "$HEXK/cloud-x86.seed" "$PUBS" "UNCERTAIN" "-1" "$ulog" >/dev/null
  "$BZ_BRIDGE" mirror-result "$STORE" "$cid" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed" >/dev/null
  "$BZ_BRIDGE" verify-mirror "$STORE" "$cid" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null
  "$TC_BIN" submit-result "$STORE" "$cid" "$HEXK/cloud-x86.seed" "$PUBS" "PASS" "0" "$plog" "$RET1" >/dev/null
  "$BZ_BRIDGE" mirror-result "$STORE" "$cid" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed" >/dev/null
  "$BZ_BRIDGE" verify-mirror "$STORE" "$cid" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null
  REC_OK=$((REC_OK + 1))
done
[ "$REC_OK" -eq 8 ] \
  && pass "B32a: 8/8 UNCERTAIN -> mirror -> reconcile PASS -> re-mirror -> verify-mirror deterministic PASS (ADV 1b)" \
  || fail "B32a: reconciliation mirror failed ($REC_OK/8)"

RSI_REC="$TMP_ROOT/rsi_rec.tsv"
"$ZINGA" rsi-export "$BZ_DIR" "$RSI_REC" >/dev/null
awk -F'\t' '$7 == "tc/tc_bz_rec_01/receipt.omtr" {print $5}' "$RSI_REC" | grep -qx '64' \
  && awk -F'\t' '$7 == "tc/tc_bz_rec_01/receipt.omtr" {print $5}' "$RSI_REC" | grep -qx '128' \
  && awk -F'\t' '$7 == "tc/tc_bz_rec_01/result.log" {print $5}' "$RSI_REC" | grep -qx '64' \
  && awk -F'\t' '$7 == "tc/tc_bz_rec_01/result.log" {print $5}' "$RSI_REC" | grep -qx '128' \
  && pass "B32b: Bazinga lattice records strict MDL tiers (UNCERTAIN=64 < terminal=128) on receipt and log" \
  || fail "B32b: unexpected MDL tiers in rsi-export"

# B33: Negative control — mirror-result itself refuses rc=0 if a higher-MDL bogus atom already
# occupies tc/<id>/receipt.omtr so the newly mirrored receipt does not win Bazinga projection.
BZ_PRE="$TMP_ROOT/bz_pre_hi"; cp -r "$BZ_DIR" "$BZ_PRE"
C_HI="$TMP_ROOT/c_hi.omtc"
"$TC_BIN" sign-contract "$C_HI" "$HEXK/spark.seed" "tc_bz_hi_nc" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$P1" "$NOW_TS" "n_hi_nc" >/dev/null
"$TC_BIN" submit "$STORE" "$C_HI" "$P1" "$PUBS" "$NOW_TS" >/dev/null
"$TC_BIN" submit-result "$STORE" "tc_bz_hi_nc" "$HEXK/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG1" >/dev/null
"$ZINGA" admit-atom "$BZ_PRE" code "tc/tc_bz_hi_nc/receipt.omtr" "$BOGUS_REC" "$EXT_OMRC" 1 1 999 100 zero "$RAWK/spark.seed" >/dev/null
expect_rc 76 "B33: mirror-result fails closed (rc=76) when projected lattice winner does not match mirrored receipt" \
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_bz_hi_nc" "$PUBS" "$TC_BIN" "$BZ_PRE" "$ZINGA" "$RAWK/spark.seed"

printf '\nOMEGA_TC_BAZINGA_BRIDGE_SUITE PASS checks=%s fails=%s\n' "$PASS_CNT" "$FAIL_CNT"
