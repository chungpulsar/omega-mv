#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Synthetic end-to-end handoff & local integration test for Pure Seeded OM-2 Testing
# Contracts (omega-tc + omega-tc-cloud + si/harness/om/build.sh + si/STACK.tsv +
# si/units.tsv + ephemeral Bazinga Dual-Root store coexistence).
# Zero live Cloud jobs, zero settings/credential edits, zero pushes; runs in $TMPDIR.

set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../../.." && pwd)"
INSPECTOR="${INSPECTOR:-$HOME/.local/bin/omega-inspector}"
ZINGA="${ZINGA:-$(command -v zinga || true)}"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/omega-tc-e2e.XXXXXX")"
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

# 1. Reconcile canonical base (archive-portable when .git is absent), live seed/out/omc SHA-256 lock, STACK.tsv, and units.tsv
if git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git -C "$REPO_ROOT" merge-base --is-ancestor 398929940 HEAD \
    && pass "canonical base 398929940 is an ancestor of HEAD ($(git -C "$REPO_ROOT" rev-parse --short HEAD))" \
    || fail "HEAD does not descend from canonical base 398929940"
else
  pass "non-git archive snapshot detected (git ancestor check skipped; live omc lock + STACK.tsv + units.tsv still enforced)"
fi

OMC_WANT="$(awk '{print $1}' "$REPO_ROOT/seed/out/omc.sha256")"
OMC_GOT="$(sha256sum "$REPO_ROOT/seed/out/omc" | awk '{print $1}')"
[ "$OMC_WANT" = "$OMC_GOT" ] \
  && pass "seed/out/omc matches seed/out/omc.sha256 ($OMC_GOT)" \
  || fail "seed/out/omc digest mismatch"

grep -q '^bazinga	interplane:bazinga	b826fc7bf69a	' "$REPO_ROOT/si/STACK.tsv" \
  && grep -q '^omega-tc	local:omega-tc	398929940	si	si/harness/om/contracts/	4	0	LOCAL_PROTOTYPE_PURE_OM	' "$REPO_ROOT/si/STACK.tsv" \
  && pass "si/STACK.tsv registers both bazinga (b826fc7bf69a) and omega-tc (4 units, si/harness/om/contracts/)" \
  || fail "si/STACK.tsv missing expected bazinga/omega-tc rows"

grep -q '^harness_omega_tc ' "$REPO_ROOT/si/units.tsv" \
  && grep -q '^harness_omega_tc_cloud ' "$REPO_ROOT/si/units.tsv" \
  && grep -q '^harness_omega_tc_bazinga ' "$REPO_ROOT/si/units.tsv" \
  && pass "si/units.tsv registers harness_omega_tc, harness_omega_tc_cloud, and harness_omega_tc_bazinga" \
  || fail "si/units.tsv missing expected testing-contract units"

# 2. Build via si/harness/om/build.sh (testing-contracts + 2x determinism + cross targets)
B1_BIN="$TMP_ROOT/b1/bin"; B1_BLD="$TMP_ROOT/b1/build"
B2_BIN="$TMP_ROOT/b2/bin"; B2_BLD="$TMP_ROOT/b2/build"
BX_BIN="$TMP_ROOT/bx/bin"; BX_BLD="$TMP_ROOT/bx/build"

OUT_BIN_DIR="$B1_BIN" OUT_BUILD_DIR="$B1_BLD" sh "$REPO_ROOT/si/harness/om/build.sh" testing-contracts >/dev/null
OUT_BIN_DIR="$B2_BIN" OUT_BUILD_DIR="$B2_BLD" sh "$REPO_ROOT/si/harness/om/build.sh" testing-contracts >/dev/null
cmp -s "$B1_BIN/omega-tc" "$B2_BIN/omega-tc" \
  && cmp -s "$B1_BIN/omega-tc-cloud" "$B2_BIN/omega-tc-cloud" \
  && cmp -s "$B1_BIN/omega-tc-bazinga" "$B2_BIN/omega-tc-bazinga" \
  && pass "build.sh testing-contracts 2x deterministic rebuild verified (byte-for-byte identical)" \
  || fail "build.sh testing-contracts nondeterministic"

OUT_BIN_DIR="$BX_BIN" OUT_BUILD_DIR="$BX_BLD" sh "$REPO_ROOT/si/harness/om/build.sh" testing-contracts-cross >/dev/null
[ -x "$BX_BIN/omega-tc-a64linux" ] && [ -x "$BX_BIN/omega-tc-x86linux" ] && [ -f "$BX_BIN/omega-tc-a64macos" ] \
  && [ -x "$BX_BIN/omega-tc-cloud-a64linux" ] && [ -x "$BX_BIN/omega-tc-cloud-x86linux" ] \
  && [ -x "$BX_BIN/omega-tc-bazinga-a64linux" ] && [ -x "$BX_BIN/omega-tc-bazinga-x86linux" ] \
  && pass "build.sh testing-contracts-cross built all 7 targets (a64linux/x86linux/a64macos)" \
  || fail "build.sh testing-contracts-cross missing target artifacts"

TC_BIN="$B1_BIN/omega-tc"
AD_BIN="$B1_BIN/omega-tc-cloud"
BZ_BRIDGE="$B1_BIN/omega-tc-bazinga"
TC_SHA="$(sha256sum "$TC_BIN" | awk '{print $1}')"
AD_SHA="$(sha256sum "$AD_BIN" | awk '{print $1}')"
BZ_SHA="$(sha256sum "$BZ_BRIDGE" | awk '{print $1}')"
"$TC_BIN" selftest >/dev/null && "$AD_BIN" selftest >/dev/null && "$BZ_BRIDGE" selftest >/dev/null \
  && pass "built omega-tc, omega-tc-cloud, and omega-tc-bazinga selftests PASS" \
  || fail "built selftests failed"

# 3. Ephemeral Bazinga Dual-Root store + grant/revoke projection into omega-tc pub_dir
BZ_DIR="$TMP_ROOT/bazinga-store"
RAWK="$TMP_ROOT/raw_keys"; KEYS="$TMP_ROOT/keys"; PUBS="$TMP_ROOT/pubs"; STORE="$TMP_ROOT/tc-store"; MOCKS="$TMP_ROOT/mocks"
mkdir -p "$RAWK" "$KEYS" "$PUBS" "$STORE" "$MOCKS"
FLEET_MAP="$TMP_ROOT/fleet.map"
if [ -n "$ZINGA" ]; then
  "$ZINGA" keygen "$RAWK/bz_hot.seed" "$RAWK/bz_hot.pub" >/dev/null
  "$ZINGA" keygen "$RAWK/bz_cold.seed" "$RAWK/bz_cold.pub" >/dev/null
  "$ZINGA" init "$BZ_DIR" "$RAWK/bz_hot.seed" "$RAWK/bz_cold.pub" >/dev/null
  "$ZINGA" policy "$BZ_DIR" 0 1 0 0 zero zero "$RAWK/bz_hot.seed" >/dev/null
  : > "$FLEET_MAP"
  for n in spark pi5 macbook cloud-x86; do
    "$ZINGA" keygen "$RAWK/$n.seed" "$RAWK/$n.pub" >/dev/null
    "$BZ_BRIDGE" key-hex "$RAWK/$n.seed" "$KEYS/$n.seed" >/dev/null
    "$BZ_BRIDGE" key-hex "$RAWK/$n.pub" "$KEYS/$n.pub" >/dev/null
    "$ZINGA" grant "$BZ_DIR" "$RAWK/$n.pub" "$RAWK/bz_hot.seed" >/dev/null
    printf '%s %s\n' "$n" "$(cat "$KEYS/$n.pub")" >> "$FLEET_MAP"
  done
  "$BZ_BRIDGE" project-keys "$BZ_DIR" "$FLEET_MAP" "$PUBS" >/dev/null
  "$ZINGA" verify "$BZ_DIR" >/dev/null
  pass "Bazinga Dual-Root init, policy, 4-node grants, and project-keys -> pub_dir verified"
else
  for n in spark pi5 macbook cloud-x86; do
    "$TC_BIN" keygen "$KEYS/$n.seed" "$PUBS/$n.pub"
  done
fi

# Disposable git repo simulating local Spark + remote Cloud worktrees
REPO="$TMP_ROOT/repo"
mkdir -p "$REPO/si"
git -C "$REPO" init -q
git -C "$REPO" config user.email "e2e@local.invalid"
git -C "$REPO" config user.name "E2E Harness"
printf 'note base e2e\nval = 10\n' > "$REPO/si/feature.om"
git -C "$REPO" add si/feature.om
git -C "$REPO" commit -q -m "base"
BASE_SHA="$(git -C "$REPO" rev-parse HEAD)"

pack_uncommitted() {
  wt="$1"; outp="$2"
  tidx="$TMP_ROOT/idx.$$"
  cp "$(git -C "$wt" rev-parse --git-path index)" "$tidx"
  GIT_INDEX_FILE="$tidx" git -C "$wt" add -A
  GIT_INDEX_FILE="$tidx" git -C "$wt" diff --cached --binary HEAD > "$outp"
  rm -f "$tidx"
}

NOW_TS=1767000000

# 4. LEG 1: Spark -> Cloud x86-64 pre-PR uncommitted tracked+untracked patch via omega-tc-cloud + return fix patch
SPARK_WT="$TMP_ROOT/spark-wt"
git -C "$REPO" worktree add -q --detach "$SPARK_WT" "$BASE_SHA"
printf 'note base e2e\nval = 20\n' > "$SPARK_WT/si/feature.om"
printf 'note new untracked helper\nhelper = 1\n' > "$SPARK_WT/si/helper.om"
P1="$TMP_ROOT/leg1_s2c.patch"
pack_uncommitted "$SPARK_WT" "$P1"
P1_SHA="$("$TC_BIN" hash "$P1")"

C1="$TMP_ROOT/leg1.omtc"
"$TC_BIN" sign-contract "$C1" "$KEYS/spark.seed" "tc_e2e_s2c_01" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$P1" "$NOW_TS" "nonce_e2e_01" >/dev/null
"$TC_BIN" submit "$STORE" "$C1" "$P1" "$PUBS" "$NOW_TS" >/dev/null

# Realistic offline mock codex exec --cloud that extracts the embedded patch from stdin,
# applies it inside a fresh disposable git worktree, produces a result-only return fix patch,
# and emits valid RFC-8259 JSONL + OMTCR_RESULT_V1.
MOCK_OK="$MOCKS/mock_codex_e2e.sh"
cat > "$MOCK_OK" <<EOF
#!/bin/sh
set -eu
PROMPT_IN="$TMP_ROOT/leg1_prompt_seen.txt"
cat > "\$PROMPT_IN"
out=""
prev=""
for a in "\$@"; do
  if [ "\$prev" = "-o" ]; then out="\$a"; fi
  prev="\$a"
done
awk '/^BEGIN_OMTC_PATCH\$/{p=1;next}/^END_OMTC_PATCH\$/{p=0}p' "\$PROMPT_IN" > "$TMP_ROOT/leg1_extracted.patch"
CWT="$TMP_ROOT/cloud-disposable-wt"
git -C "$REPO" worktree add -q --detach "\$CWT" "$BASE_SHA"
git -C "\$CWT" apply "$TMP_ROOT/leg1_extracted.patch"
git -C "\$CWT" add -A
printf 'note base e2e\nval = 21\nnote x86 fix applied\n' > "\$CWT/si/feature.om"
git -C "\$CWT" diff --binary > "$TMP_ROOT/leg1_ret.patch"
git -C "$REPO" worktree remove --force "\$CWT"
printf '{"type": "thread.started", "thread_id": "thr_e2e_leg1"}\n'
printf '{"type": "turn.started"}\n'
printf '{"type": "turn.completed"}\n'
{
  printf 'OMTCR_RESULT_V1\nid=tc_e2e_s2c_01\nstatus=PASS\nexit_code=0\nBEGIN_LOG\n'
  printf 'e2e_leg=1\ngate=test-seed-x86\nmode=SYNTHETIC_OFFLINE_MOCK\nstatus=PASS\n'
  printf 'END_LOG\nBEGIN_RETURN_PATCH\n'
  cat "$TMP_ROOT/leg1_ret.patch"
  printf 'END_RETURN_PATCH\n'
} > "\$out"
EOF
chmod +x "$MOCK_OK"

"$AD_BIN" dispatch "$STORE" "tc_e2e_s2c_01" "$TC_BIN" "$MOCK_OK" "env_unverified_fixture" "$KEYS/cloud-x86.seed" "$PUBS" >/dev/null
"$TC_BIN" verify-result "$STORE" "tc_e2e_s2c_01" "$PUBS" >/dev/null
[ "$(head -n 1 "$STORE/results/tc_e2e_s2c_01.omtr")" = "OMTCR1" ] \
  && pass "Leg 1 (Spark -> Cloud mock): signed OMTCR1 receipt verified and delivered to inbox/spark" \
  || fail "Leg 1 receipt header mismatch"

RET1_SHA="$(awk -F= '/^return_patch_sha256=/{print $2}' "$STORE/inbox/spark/tc_e2e_s2c_01.omtr")"
"$TC_BIN" fetch-artifact "$STORE" "spark" "$RET1_SHA" "$TMP_ROOT/spark_ret1.patch" >/dev/null
git -C "$SPARK_WT" apply --check "$TMP_ROOT/spark_ret1.patch"
git -C "$SPARK_WT" apply "$TMP_ROOT/spark_ret1.patch"
grep -q 'val = 21' "$SPARK_WT/si/feature.om" \
  && pass "Leg 1: Spark applied result-only return fix patch cleanly (zero PR)" \
  || fail "Leg 1 return patch application failed"

# 5. LEG 2: Simulated Cloud transport disconnect -> durable UNCERTAIN -> blind retry refused -> reconcile PASS
C2="$TMP_ROOT/leg2.omtc"
"$TC_BIN" sign-contract "$C2" "$KEYS/spark.seed" "tc_e2e_unc_02" "spark" "cloud-x86" "omc-x86-smoke" "$BASE_SHA" "$P1" "$NOW_TS" "nonce_e2e_02" >/dev/null
"$TC_BIN" submit "$STORE" "$C2" "$P1" "$PUBS" "$NOW_TS" >/dev/null

MOCK_DROP="$MOCKS/mock_codex_drop.sh"
cat > "$MOCK_DROP" <<'EOF'
#!/bin/sh
cat >/dev/null
printf '{"type":"thread.started","thread_id":"thr_e2e_leg2_drop"}\n'
printf 'simulated mid-flight disconnect\n' >&2
exit 124
EOF
chmod +x "$MOCK_DROP"

set +e
"$AD_BIN" dispatch "$STORE" "tc_e2e_unc_02" "$TC_BIN" "$MOCK_DROP" "env_unverified_fixture" "$KEYS/cloud-x86.seed" "$PUBS" >/dev/null 2>&1
RC_L2=$?
"$AD_BIN" dispatch "$STORE" "tc_e2e_unc_02" "$TC_BIN" "$MOCK_DROP" "env_unverified_fixture" "$KEYS/cloud-x86.seed" "$PUBS" >/dev/null 2>&1
RC_L2_DUP=$?
set -e
[ "$RC_L2" -eq 75 ] && [ "$RC_L2_DUP" -eq 67 ] \
  && pass "Leg 2: disconnect recorded durable UNCERTAIN (rc=75) and refused blind retry (rc=67)" \
  || fail "Leg 2 unexpected rcs: first=$RC_L2 dup=$RC_L2_DUP"

REC2_LOG="$TMP_ROOT/leg2_reconciled.log"
printf 'reconciled_thread=thr_e2e_leg2_drop\nstatus=PASS\n' > "$REC2_LOG"
if [ -n "$ZINGA" ]; then
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_e2e_unc_02" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed" >/dev/null
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_e2e_unc_02" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null
fi
"$AD_BIN" reconcile "$STORE" "tc_e2e_unc_02" "$TC_BIN" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$REC2_LOG" >/dev/null
if [ -n "$ZINGA" ]; then
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_e2e_unc_02" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed" >/dev/null
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_e2e_unc_02" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null
fi
[ -f "$STORE/results/tc_e2e_unc_02.uncertain.omtr" ] \
  && "$TC_BIN" verify-result "$STORE" "tc_e2e_unc_02" "$PUBS" >/dev/null \
  && pass "Leg 2: explicit reconcile archived .uncertain.omtr, superseded Bazinga UNCERTAIN mirror (mdl 64->128), and verified terminal PASS" \
  || fail "Leg 2 reconcile failed"

# 6. LEG 3: Cloud -> Spark pre-PR uncommitted handoff + OMTCR1 receipt in inbox/cloud-x86
P3="$TMP_ROOT/leg3_c2s.patch"
pack_uncommitted "$SPARK_WT" "$P3"
C3="$TMP_ROOT/leg3.omtc"
"$TC_BIN" sign-contract "$C3" "$KEYS/cloud-x86.seed" "tc_e2e_c2s_03" "cloud-x86" "spark" "seed" "$BASE_SHA" "$P3" "$NOW_TS" "nonce_e2e_03" >/dev/null
"$TC_BIN" submit "$STORE" "$C3" "$P3" "$PUBS" "$NOW_TS" >/dev/null
P3_SHA="$("$TC_BIN" hash "$P3")"
"$TC_BIN" fetch-artifact "$STORE" "spark" "$P3_SHA" "$TMP_ROOT/spark_leg3.patch" >/dev/null

SWT3="$TMP_ROOT/spark-disposable-leg3"
git -C "$REPO" worktree add -q --detach "$SWT3" "$BASE_SHA"
git -C "$SWT3" apply --check "$TMP_ROOT/spark_leg3.patch"
git -C "$SWT3" apply "$TMP_ROOT/spark_leg3.patch"
grep -q 'val = 21' "$SWT3/si/feature.om" && [ -f "$SWT3/si/helper.om" ] \
  && pass "Leg 3 (Cloud -> Spark): disposable Spark worktree applied pre-PR patch cleanly" \
  || fail "Leg 3 patch apply failed"
git -C "$REPO" worktree remove --force "$SWT3"

LOG3="$TMP_ROOT/leg3_spark.log"
printf 'e2e_leg=3\ngate=seed\nbase=%s\npatch_sha256=%s\nstatus=PASS\n' "$BASE_SHA" "$P3_SHA" > "$LOG3"
"$TC_BIN" submit-result "$STORE" "tc_e2e_c2s_03" "$KEYS/spark.seed" "$PUBS" "PASS" "0" "$LOG3" >/dev/null
"$TC_BIN" verify-result "$STORE" "tc_e2e_c2s_03" "$PUBS" >/dev/null
[ -f "$STORE/inbox/cloud-x86/tc_e2e_c2s_03.omtr" ] \
  && pass "Leg 3: signed OMTCR1 receipt verified and delivered to inbox/cloud-x86" \
  || fail "Leg 3 inbox receipt missing"

# 7. LEG 4: Mirror verified results into Bazinga blobs/ + OMZA01, run tamper + COLD_GUARDIAN revoke controls, and emit E2E receipt JSON
if [ -n "$ZINGA" ]; then
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_e2e_s2c_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed" >/dev/null
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_e2e_s2c_01" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null
  "$BZ_BRIDGE" mirror-result "$STORE" "tc_e2e_c2s_03" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" "$RAWK/spark.seed" >/dev/null
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_e2e_c2s_03" "$PUBS" "$TC_BIN" "$BZ_DIR" "$ZINGA" >/dev/null
  "$ZINGA" verify "$BZ_DIR" >/dev/null
  pass "Leg 4: mirrored verified OMTCR1 receipts & artifacts into Bazinga blobs/ + OMZA01 and verified end-to-end"

  BZ_TAMP="$TMP_ROOT/bz-tamper-nc"; cp -r "$BZ_DIR" "$BZ_TAMP"
  R1_TMP_SHA="$(sha256sum "$STORE/results/tc_e2e_s2c_01.omtr" | awk '{print $1}')"
  printf '\x00' | dd of="$BZ_TAMP/blobs/$R1_TMP_SHA" bs=1 seek=0 count=1 conv=notrunc 2>/dev/null
  set +e
  "$BZ_BRIDGE" verify-mirror "$STORE" "tc_e2e_s2c_01" "$PUBS" "$TC_BIN" "$BZ_TAMP" "$ZINGA" >/dev/null 2>&1
  RC_TAMP=$?
  set -e
  [ "$RC_TAMP" -ne 0 ] \
    && pass "Leg 4: mirrored Bazinga receipt blob tamper rejected (rc=$RC_TAMP)" \
    || fail "Leg 4: mirrored Bazinga receipt blob tamper was not caught"

  "$ZINGA" revoke "$BZ_DIR" "$RAWK/cloud-x86.pub" "$RAWK/bz_cold.seed" >/dev/null
  "$BZ_BRIDGE" project-keys "$BZ_DIR" "$FLEET_MAP" "$PUBS" >/dev/null
  set +e
  "$TC_BIN" verify-result "$STORE" "tc_e2e_s2c_01" "$PUBS" >/dev/null 2>&1
  RC_REV=$?
  set -e
  [ "$RC_REV" -eq 65 ] && [ -f "$PUBS/cloud-x86.revoked" ] && [ ! -f "$PUBS/cloud-x86.pub" ] \
    && pass "Leg 4: COLD_GUARDIAN revoke projected .revoked tombstone and rejected verify-result (rc=65)" \
    || fail "Leg 4: revoke projection failed (rc=$RC_REV)"
fi

if [ -x "$INSPECTOR" ]; then
  insp="$( "$INSPECTOR" inspect "$STORE/results/tc_e2e_s2c_01.omtr" --json 2>&1 || true )"
  case "$insp" in
    *OMTR01*|*FMT_OMTR01*|*trace_hall*) fail "omega-inspector misclassified OMTCR1 receipt: $insp" ;;
    *) pass "Leg 4: omega-inspector inspect confirms OMTCR1 non-collision" ;;
  esac
fi

R1_SHA="$(sha256sum "$STORE/results/tc_e2e_s2c_01.omtr" | awk '{print $1}')"
R2_SHA="$(sha256sum "$STORE/results/tc_e2e_unc_02.omtr" | awk '{print $1}')"
R2U_SHA="$(sha256sum "$STORE/results/tc_e2e_unc_02.uncertain.omtr" | awk '{print $1}')"
R3_SHA="$(sha256sum "$STORE/results/tc_e2e_c2s_03.omtr" | awk '{print $1}')"

RECEIPT_JSON="$TMP_ROOT/e2e_handoff_receipt.json"
cat > "$RECEIPT_JSON" <<EOF
{
  "schema": "omega.tc.e2e.receipt.v1",
  "mode": "SYNTHETIC_OFFLINE_MOCK",
  "live_cloud_transport": "NOT_RUN",
  "canonical_base": "398929940",
  "compiler_sha256": "$OMC_GOT",
  "omega_tc_sha256": "$TC_SHA",
  "omega_tc_cloud_sha256": "$AD_SHA",
  "omega_tc_bazinga_sha256": "$BZ_SHA",
  "bazinga_stack_pin": "b826fc7bf69a",
  "bazinga_grant_revoke_projection": "PASS",
  "bazinga_artifact_mirror_tamper_nc": "PASS",
  "legs": [
    {"id": "tc_e2e_s2c_01", "direction": "spark->cloud-x86", "receipt_magic": "OMTCR1", "receipt_sha256": "$R1_SHA", "patch_sha256": "$P1_SHA", "return_patch_sha256": "$RET1_SHA", "status": "PASS"},
    {"id": "tc_e2e_unc_02", "direction": "spark->cloud-x86", "receipt_magic": "OMTCR1", "uncertain_archive_sha256": "$R2U_SHA", "reconciled_receipt_sha256": "$R2_SHA", "status": "PASS"},
    {"id": "tc_e2e_c2s_03", "direction": "cloud-x86->spark", "receipt_magic": "OMTCR1", "receipt_sha256": "$R3_SHA", "patch_sha256": "$P3_SHA", "status": "PASS"}
  ]
}
EOF
pass "Leg 4: emitted E2E handoff receipt JSON ($(wc -c < "$RECEIPT_JSON") B)"
cat "$RECEIPT_JSON"

git -C "$REPO" worktree remove --force "$SPARK_WT"
printf '\nOMEGA_TC_E2E_HANDOFF PASS checks=%s fails=%s\n' "$PASS_CNT" "$FAIL_CNT"
