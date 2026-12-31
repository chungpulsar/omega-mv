#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Offline local-only fixture & regression suite for Pure Seeded OM-2 4-Node Testing Contracts
# (OMTC01/OMTCR1). Runs strictly inside a disposable $TMPDIR; never touches live stores,
# network, or persistent credentials.

set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../../.." && pwd)"
OMC="${OMC:-$HOME/.local/bin/omc}"
INSPECTOR="${INSPECTOR:-$HOME/.local/bin/omega-inspector}"
ZINGA="${ZINGA:-$(command -v zinga || true)}"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/omega-tc-test.XXXXXX")"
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
  want="$1"
  desc="$2"
  shift 2
  set +e
  out="$("$@" 2>&1)"
  got=$?
  set -e
  if [ "$got" -ne "$want" ]; then
    printf 'FAIL: %s (want rc=%s got rc=%s)\n%s\n' "$desc" "$want" "$got" "$out" >&2
    exit 1
  fi
  pass "$desc (rc=$got)"
}

expect_nonzero() {
  desc="$1"
  shift
  set +e
  out="$("$@" 2>&1)"
  got=$?
  set -e
  if [ "$got" -eq 0 ]; then
    printf 'FAIL: %s (want non-zero rc, got rc=0)\n%s\n' "$desc" "$out" >&2
    exit 1
  fi
  pass "$desc (rejected rc=$got)"
}

# 1. Static safety audit via omega-inspector (strict)
if [ -x "$INSPECTOR" ]; then
  "$INSPECTOR" scan --strict --json "$REPO_ROOT/si/harness/om/contracts/tc_policy.om" >/dev/null \
    && pass "omega-inspector strict CLEAN: tc_policy.om" \
    || fail "omega-inspector strict: tc_policy.om"
  "$INSPECTOR" scan --strict --json "$REPO_ROOT/si/harness/om/contracts/tc_cli.om" >/dev/null \
    && pass "omega-inspector strict CLEAN: tc_cli.om" \
    || fail "omega-inspector strict: tc_cli.om"
fi

# 2. Compose & compile Pure Seeded OM-2 omega-tc across all 3 host targets
SRC="$TMP_ROOT/omega_tc.om"
{
  printf 'om2\n'
  cat "$REPO_ROOT/protocol/edge/om/revtun/sha256.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/sha512.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/ed25519.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/ed_sign.om" \
      "$REPO_ROOT/si/harness/om/contracts/tc_policy.om" \
      "$REPO_ROOT/si/harness/om/contracts/tc_cli.om"
} > "$SRC"

# Pi 5 ARMv8.2-A safety: verify composed source uses zero unconditional 'dit' ops
if grep -Eq '(^|[[:space:]])dit[[:space:]]+[0-9]' "$SRC"; then
  fail "Pi 5 ARMv8.2 safety: composed source contains unconditional dit"
else
  pass "Pi 5 ARMv8.2 safety: zero unconditional dit ops in composed source"
fi

BIN_A64="$TMP_ROOT/omega-tc-a64"
BIN_X86="$TMP_ROOT/omega-tc-x86"
BIN_MAC="$TMP_ROOT/omega-tc-macos"

OMC_DIAGNOSTICS=2 "$OMC" --target a64linux --out "$BIN_A64" < "$SRC"
chmod +x "$BIN_A64"
pass "compile a64linux ($(wc -c < "$BIN_A64") B)"

OMC_DIAGNOSTICS=2 "$OMC" --target x86linux --out "$BIN_X86" < "$SRC"
chmod +x "$BIN_X86"
pass "compile x86linux ($(wc -c < "$BIN_X86") B)"

OMC_DIAGNOSTICS=2 "$OMC" --target a64macos --out "$BIN_MAC" < "$SRC"
pass "compile a64macos Mach-O ($(wc -c < "$BIN_MAC") B)"

# 3. Selftest (PHYSICAL Spark AArch64 + EMULATED qemu-x86_64)
expect_rc 0 "selftest a64linux (PHYSICAL Spark AArch64)" "$BIN_A64" selftest
if command -v qemu-x86_64 >/dev/null 2>&1; then
  expect_rc 0 "selftest x86linux (EMULATED qemu-x86_64)" qemu-x86_64 "$BIN_X86" selftest
fi

# 4. Generate ephemeral per-node Ed25519 keypairs (strictly in $TMP_ROOT, destroyed on exit)
KEYS="$TMP_ROOT/keys"
PUBS="$TMP_ROOT/pubs"
STORE="$TMP_ROOT/store"
mkdir -p "$KEYS" "$PUBS" "$STORE"

for node in spark pi5 macbook cloud-x86; do
  "$BIN_A64" keygen "$KEYS/$node.seed" "$PUBS/$node.pub"
done
pass "ephemeral Ed25519 keygen for 4 nodes (spark, pi5, macbook, cloud-x86)"

# Regression F11: keygen refuses to overwrite an existing keypair (O_EXCL)
ORIG_SEED="$(cat "$KEYS/spark.seed")"
expect_rc 69 "Reg F11: keygen refuses to overwrite existing keypair" \
  "$BIN_A64" keygen "$KEYS/spark.seed" "$PUBS/spark.pub"
[ "$(cat "$KEYS/spark.seed")" = "$ORIG_SEED" ] && pass "Reg F11: existing key bytes untouched" || fail "keygen overwrote seed"

# 5. Create disposable git repository with a clean base commit
REPO="$TMP_ROOT/repo"
mkdir -p "$REPO/si"
git -C "$REPO" init -q
git -C "$REPO" config user.email "fixture@local.invalid"
git -C "$REPO" config user.name "Fixture Bot"
printf 'note base module\nval = 1\n' > "$REPO/si/sample.om"
git -C "$REPO" add si/sample.om
git -C "$REPO" commit -q -m "base"
BASE_SHA="$(git -C "$REPO" rev-parse HEAD)"

# Helper: pack uncommitted tracked + untracked changes using a temporary GIT_INDEX_FILE
# without mutating the caller's real index or working tree.
pack_uncommitted_patch() {
  src_repo="$1"
  out_patch="$2"
  tmp_idx="$TMP_ROOT/tmp.index.$$"
  real_idx="$(git -C "$src_repo" rev-parse --git-path index)"
  cp "$real_idx" "$tmp_idx"
  GIT_INDEX_FILE="$tmp_idx" git -C "$src_repo" add -A
  GIT_INDEX_FILE="$tmp_idx" git -C "$src_repo" diff --cached --binary HEAD > "$out_patch"
  rm -f "$tmp_idx"
}

# 6. POSITIVE 1: Direction A (Cloud -> Spark pre-PR uncommitted tracked + untracked + no-trailing-newline)
CLOUD_WT="$TMP_ROOT/cloud-dev"
git -C "$REPO" worktree add -q --detach "$CLOUD_WT" "$BASE_SHA"
printf 'note cloud uncommitted fix\nval = 2\n' > "$CLOUD_WT/si/sample.om"
printf 'note new untracked file without trailing newline' > "$CLOUD_WT/si/untracked_new.om"

STAT_BEFORE="$(git -C "$CLOUD_WT" status --porcelain)"
PATCH_A="$TMP_ROOT/cloud_to_spark.patch"
pack_uncommitted_patch "$CLOUD_WT" "$PATCH_A"
STAT_AFTER="$(git -C "$CLOUD_WT" status --porcelain)"
[ "$STAT_BEFORE" = "$STAT_AFTER" ] && pass "Dir A: temp GIT_INDEX_FILE left caller working tree untouched" || fail "caller index mutated"

NOW_TS=1767000000
OMTC_A="$TMP_ROOT/c-a.omtc"
expect_rc 0 "Dir A: cloud-x86 signs OMTC01 contract for spark/seed" \
  "$BIN_A64" sign-contract "$OMTC_A" "$KEYS/cloud-x86.seed" "tc_cloud_spark_01" "cloud-x86" "spark" "seed" "$BASE_SHA" "$PATCH_A" "$NOW_TS" "nonce_a_001"
expect_rc 0 "Dir A: broker admits signed OMTC01 contract" \
  "$BIN_A64" submit "$STORE" "$OMTC_A" "$PATCH_A" "$PUBS" "$NOW_TS"

PATCH_A_SHA="$("$BIN_A64" hash "$PATCH_A")"
SPARK_FETCHED="$TMP_ROOT/spark_fetched.patch"
expect_rc 0 "Dir A: spark fetches scoped patch artifact (with SHA-256 re-verify)" \
  "$BIN_A64" fetch-artifact "$STORE" "spark" "$PATCH_A_SHA" "$SPARK_FETCHED"

SPARK_RUN_WT="$TMP_ROOT/spark-disposable-wt"
git -C "$REPO" worktree add -q --detach "$SPARK_RUN_WT" "$BASE_SHA"
git -C "$SPARK_RUN_WT" apply --check "$SPARK_FETCHED"
git -C "$SPARK_RUN_WT" apply "$SPARK_FETCHED"
grep -q 'val = 2' "$SPARK_RUN_WT/si/sample.om" && [ -f "$SPARK_RUN_WT/si/untracked_new.om" ] \
  && pass "Dir A: disposable Spark worktree applied tracked+untracked+no-NL patch" \
  || fail "Dir A patch apply verification failed"

LOG_A="$TMP_ROOT/spark_run_a.log"
printf 'gate=seed\nbase=%s\npatch_sha256=%s\nstatus=PASS\nfull_log_preserved=1\n' "$BASE_SHA" "$PATCH_A_SHA" > "$LOG_A"
git -C "$REPO" worktree remove --force "$SPARK_RUN_WT"

expect_rc 0 "Dir A: spark signs and records OMTCR1 result receipt + log blob" \
  "$BIN_A64" submit-result "$STORE" "tc_cloud_spark_01" "$KEYS/spark.seed" "$PUBS" "PASS" "0" "$LOG_A"
expect_rc 0 "Dir A: verify OMTCR1 signature, contract binding, and full log SHA-256" \
  "$BIN_A64" verify-result "$STORE" "tc_cloud_spark_01" "$PUBS"
[ -f "$STORE/inbox/cloud-x86/tc_cloud_spark_01.omtr" ] \
  && pass "Dir A: OMTCR1 receipt delivered to inbox/cloud-x86" \
  || fail "Dir A inbox delivery missing"

# 7. POSITIVE 2: Direction B (Spark -> Cloud x86-64 pre-PR uncommitted patch + result-only return fix patch)
SPARK_DEV="$TMP_ROOT/spark-dev"
git -C "$REPO" worktree add -q --detach "$SPARK_DEV" "$BASE_SHA"
printf 'note spark uncommitted work\nval = 3\n' > "$SPARK_DEV/si/sample.om"
PATCH_B="$TMP_ROOT/spark_to_cloud.patch"
pack_uncommitted_patch "$SPARK_DEV" "$PATCH_B"

OMTC_B="$TMP_ROOT/c-b.omtc"
expect_rc 0 "Dir B: spark signs OMTC01 contract for cloud-x86/test-seed-x86" \
  "$BIN_A64" sign-contract "$OMTC_B" "$KEYS/spark.seed" "tc_spark_cloud_02" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_b_002"
expect_rc 0 "Dir B: broker admits spark->cloud-x86 contract" \
  "$BIN_A64" submit "$STORE" "$OMTC_B" "$PATCH_B" "$PUBS" "$NOW_TS"

PATCH_B_SHA="$("$BIN_A64" hash "$PATCH_B")"
CLOUD_FETCHED="$TMP_ROOT/cloud_fetched.patch"
expect_rc 0 "Dir B: cloud-x86 fetches scoped patch artifact" \
  "$BIN_A64" fetch-artifact "$STORE" "cloud-x86" "$PATCH_B_SHA" "$CLOUD_FETCHED"

CLOUD_RUN_WT="$TMP_ROOT/cloud-disposable-wt"
git -C "$REPO" worktree add -q --detach "$CLOUD_RUN_WT" "$BASE_SHA"
git -C "$CLOUD_RUN_WT" apply "$CLOUD_FETCHED"
git -C "$CLOUD_RUN_WT" add -A
printf 'note spark uncommitted work\nval = 4\nnote cloud x86 fix\n' > "$CLOUD_RUN_WT/si/sample.om"
RET_PATCH="$TMP_ROOT/cloud_return_fix.patch"
git -C "$CLOUD_RUN_WT" diff --binary > "$RET_PATCH"
LOG_B="$TMP_ROOT/cloud_run_b.log"
printf 'gate=test-seed-x86\narch=x86_64\nresult=PASS\nreturn_patch_attached=1\n' > "$LOG_B"
git -C "$REPO" worktree remove --force "$CLOUD_RUN_WT"

expect_rc 0 "Dir B: cloud-x86 records signed OMTCR1 + verbatim log + return fix patch" \
  "$BIN_A64" submit-result "$STORE" "tc_spark_cloud_02" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B" "$RET_PATCH"
expect_rc 0 "Dir B: spark verifies cloud-x86 OMTCR1 receipt, log SHA-256, and return patch SHA-256" \
  "$BIN_A64" verify-result "$STORE" "tc_spark_cloud_02" "$PUBS"
[ -f "$STORE/inbox/spark/tc_spark_cloud_02.omtr" ] \
  && pass "Dir B: OMTCR1 receipt delivered to inbox/spark" \
  || fail "Dir B inbox delivery missing"

RET_SHA="$(awk -F= '/^return_patch_sha256=/{print $2}' "$STORE/inbox/spark/tc_spark_cloud_02.omtr")"
SPARK_GOT_RET="$TMP_ROOT/spark_got_ret.patch"
expect_rc 0 "Dir B: spark fetches scoped return fix patch from cloud-x86" \
  "$BIN_A64" fetch-artifact "$STORE" "spark" "$RET_SHA" "$SPARK_GOT_RET"
git -C "$SPARK_DEV" apply --check "$SPARK_GOT_RET"
git -C "$SPARK_DEV" apply "$SPARK_GOT_RET"
grep -q 'val = 4' "$SPARK_DEV/si/sample.om" \
  && pass "Dir B: spark applied result-only return fix patch cleanly (no PR)" \
  || fail "Dir B return patch failed"

# 8. POSITIVE 3: 4-Node Routing + UNCERTAIN -> PASS and UNCERTAIN -> FAIL reconciliation (F06)
OMTC_P="$TMP_ROOT/c-pi5.omtc"
expect_rc 0 "4-Node: spark -> pi5 (pi5-no-dit-check) signed" \
  "$BIN_A64" sign-contract "$OMTC_P" "$KEYS/spark.seed" "tc_spark_pi5_03" "spark" "pi5" "pi5-no-dit-check" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_p_003"
expect_rc 0 "4-Node: spark -> pi5 admitted" \
  "$BIN_A64" submit "$STORE" "$OMTC_P" "$PATCH_B" "$PUBS" "$NOW_TS"

OMTC_M="$TMP_ROOT/c-mac.omtc"
expect_rc 0 "4-Node: spark -> macbook (macos-fixpoint) signed" \
  "$BIN_A64" sign-contract "$OMTC_M" "$KEYS/spark.seed" "tc_spark_mac_04" "spark" "macbook" "macos-fixpoint" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_m_004"
expect_rc 0 "4-Node: spark -> macbook admitted" \
  "$BIN_A64" submit "$STORE" "$OMTC_M" "$PATCH_B" "$PUBS" "$NOW_TS"

OMTC_MC1="$TMP_ROOT/c-macc1.omtc"
expect_rc 0 "4-Node: macbook -> cloud-x86 (reconcile PASS case) signed" \
  "$BIN_A64" sign-contract "$OMTC_MC1" "$KEYS/macbook.seed" "tc_mac_cloud_05" "macbook" "cloud-x86" "omc-x86-smoke" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_mc_005"
expect_rc 0 "4-Node: macbook -> cloud-x86 admitted" \
  "$BIN_A64" submit "$STORE" "$OMTC_MC1" "$PATCH_B" "$PUBS" "$NOW_TS"

UNC_LOG="$TMP_ROOT/uncertain.log"
printf 'transport_timeout=1\nidempotency_key_verified=0\naction=hold_for_reconciliation\n' > "$UNC_LOG"
expect_rc 0 "Reg F06a: record initial UNCERTAIN receipt cleanly" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_05" "$KEYS/cloud-x86.seed" "$PUBS" "UNCERTAIN" "-1" "$UNC_LOG"
expect_rc 0 "Reg F06a: verify UNCERTAIN receipt integrity" \
  "$BIN_A64" verify-result "$STORE" "tc_mac_cloud_05" "$PUBS"
expect_rc 67 "Reg F06a: refuse UNCERTAIN -> UNCERTAIN overwrite" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_05" "$KEYS/cloud-x86.seed" "$PUBS" "UNCERTAIN" "-1" "$UNC_LOG"
expect_rc 0 "Reg F06a: reconcile UNCERTAIN -> PASS cleanly" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_05" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B"
[ -f "$STORE/results/tc_mac_cloud_05.uncertain.omtr" ] \
  && pass "Reg F06a: prior UNCERTAIN receipt archived append-only" \
  || fail "prior UNCERTAIN receipt archive missing"
expect_rc 0 "Reg F06a: verify reconciled PASS receipt" \
  "$BIN_A64" verify-result "$STORE" "tc_mac_cloud_05" "$PUBS"
expect_rc 67 "Reg F06a: terminal PASS receipt stays immutable (PASS -> FAIL refused)" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_05" "$KEYS/cloud-x86.seed" "$PUBS" "FAIL" "1" "$LOG_B"

OMTC_MC2="$TMP_ROOT/c-macc2.omtc"
expect_rc 0 "Reg F06b: macbook -> cloud-x86 (reconcile FAIL case) signed" \
  "$BIN_A64" sign-contract "$OMTC_MC2" "$KEYS/macbook.seed" "tc_mac_cloud_06" "macbook" "cloud-x86" "omc-x86-smoke" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_mc_006"
expect_rc 0 "Reg F06b: macbook -> cloud-x86 admitted" \
  "$BIN_A64" submit "$STORE" "$OMTC_MC2" "$PATCH_B" "$PUBS" "$NOW_TS"
expect_rc 0 "Reg F06b: record initial UNCERTAIN receipt" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_06" "$KEYS/cloud-x86.seed" "$PUBS" "UNCERTAIN" "-1" "$UNC_LOG"
expect_rc 0 "Reg F06b: reconcile UNCERTAIN -> FAIL cleanly" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_06" "$KEYS/cloud-x86.seed" "$PUBS" "FAIL" "1" "$LOG_B"
expect_rc 0 "Reg F06b: verify reconciled FAIL receipt" \
  "$BIN_A64" verify-result "$STORE" "tc_mac_cloud_06" "$PUBS"
expect_rc 67 "Reg F06b: terminal FAIL receipt stays immutable (FAIL -> PASS refused)" \
  "$BIN_A64" submit-result "$STORE" "tc_mac_cloud_06" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B"

# Ephemeral Bazinga Dual-Root coexistence check (strictly inside $TMP_ROOT, never touches live store)
if [ -n "$ZINGA" ]; then
  BZ_DIR="$TMP_ROOT/bazinga-ephemeral"
  "$ZINGA" keygen "$TMP_ROOT/bz_hot.seed" "$TMP_ROOT/bz_hot.pub" >/dev/null
  "$ZINGA" keygen "$TMP_ROOT/bz_cold.seed" "$TMP_ROOT/bz_cold.pub" >/dev/null
  "$ZINGA" init "$BZ_DIR" "$TMP_ROOT/bz_hot.seed" "$TMP_ROOT/bz_cold.pub" >/dev/null
  "$ZINGA" verify "$BZ_DIR" >/dev/null
  pass "Bazinga ephemeral Dual-Root store init+verify succeeded cleanly (live store untouched)"
fi

# 9. CORE NEGATIVE CONTROLS (NC1 .. NC10)

# NC1: Tampered Ed25519 signature -> rc=61
BAD_SIG="$TMP_ROOT/nc1_bad_sig.omtc"
sed 's/^sig=\(..\)/sig=ff/' "$OMTC_A" | sed 's/nonce_a_001/nonce_nc1_001/' | sed 's/tc_cloud_spark_01/tc_nc1_01/' > "$BAD_SIG"
expect_rc 61 "NC1: tampered Ed25519 signature rejected" \
  "$BIN_A64" submit "$STORE" "$BAD_SIG" "$PATCH_A" "$PUBS" "$NOW_TS"

# NC2: Revoked origin key -> rc=65
touch "$PUBS/pi5.revoked"
OMTC_REV="$TMP_ROOT/nc2_revoked.omtc"
"$BIN_A64" sign-contract "$OMTC_REV" "$KEYS/pi5.seed" "tc_nc2_rev" "pi5" "spark" "seed" "$BASE_SHA" "$PATCH_A" "$NOW_TS" "nonce_nc2_002" >/dev/null
expect_rc 65 "NC2: revoked origin key rejected" \
  "$BIN_A64" submit "$STORE" "$OMTC_REV" "$PATCH_A" "$PUBS" "$NOW_TS"
rm -f "$PUBS/pi5.revoked"

# NC3: Expired timestamp (>60s skew) -> rc=66
OMTC_EXP="$TMP_ROOT/nc3_expired.omtc"
"$BIN_A64" sign-contract "$OMTC_EXP" "$KEYS/cloud-x86.seed" "tc_nc3_exp" "cloud-x86" "spark" "seed" "$BASE_SHA" "$PATCH_A" "$((NOW_TS - 120))" "nonce_nc3_003" >/dev/null
expect_rc 66 "NC3: expired timestamp (>60s) rejected" \
  "$BIN_A64" submit "$STORE" "$OMTC_EXP" "$PATCH_A" "$PUBS" "$NOW_TS"

# NC4: Replayed nonce -> rc=67
OMTC_REP="$TMP_ROOT/nc4_replay.omtc"
"$BIN_A64" sign-contract "$OMTC_REP" "$KEYS/cloud-x86.seed" "tc_nc4_rep" "cloud-x86" "spark" "seed" "$BASE_SHA" "$PATCH_A" "$NOW_TS" "nonce_a_001" >/dev/null
expect_rc 67 "NC4: replayed nonce rejected" \
  "$BIN_A64" submit "$STORE" "$OMTC_REP" "$PATCH_A" "$PUBS" "$NOW_TS"

# NC5: Non-allowlisted / arbitrary-shell / operator gate -> rc=63 (at BOTH sign and submit)
expect_rc 63 "NC5 / Reg F09: sign-contract rejects non-allowlisted arbitrary-shell gate" \
  "$BIN_A64" sign-contract "$TMP_ROOT/nc5_gate.omtc" "$KEYS/cloud-x86.seed" "tc_nc5_gate" "cloud-x86" "spark" "rm;-rf;/" "$BASE_SHA" "$PATCH_A" "$NOW_TS" "nonce_nc5_005"
expect_rc 62 "Reg F09: sign-contract rejects malformed base40" \
  "$BIN_A64" sign-contract "$TMP_ROOT/nc5_base.omtc" "$KEYS/cloud-x86.seed" "tc_nc5_base" "cloud-x86" "spark" "seed" "not-a-sha40" "$PATCH_A" "$NOW_TS" "nonce_nc5_005b"
expect_rc 66 "Reg F09: sign-contract rejects non-numeric timestamp" \
  "$BIN_A64" sign-contract "$TMP_ROOT/nc5_ts.omtc" "$KEYS/cloud-x86.seed" "tc_nc5_ts" "cloud-x86" "spark" "seed" "$BASE_SHA" "$PATCH_A" "not-a-ts" "nonce_nc5_005c"

# NC6 + Reg F04: Protected paths, quoted paths, ./ paths, extra spaces, symlinks, gitlinks, headerless +++ -> rc=64
for pcase in \
  "prot_aien|diff --git a/.aien/always b/.aien/always\n--- a/.aien/always\n+++ b/.aien/always\n" \
  "prot_gates|diff --git a/tests/gates/x.gate b/tests/gates/x.gate\n--- a/tests/gates/x.gate\n+++ b/tests/gates/x.gate\n" \
  "prot_gh|diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml\n--- a/.github/workflows/ci.yml\n+++ b/.github/workflows/ci.yml\n" \
  "prot_evid|diff --git a/evidence/r.json b/evidence/r.json\n--- a/evidence/r.json\n+++ b/evidence/r.json\n" \
  "dotdot|diff --git a/../escape.om b/../escape.om\n--- a/../escape.om\n+++ b/../escape.om\n" \
  "symlink_new|diff --git a/si/link b/si/link\nnew file mode 120000\n--- /dev/null\n+++ b/si/link\n" \
  "symlink_old_idx|diff --git a/si/link b/si/link\nold mode 120000\nindex 1111111..2222222 120000\n--- a/si/link\n+++ b/si/link\n" \
  "symlink_del|diff --git a/si/link b/si/link\ndeleted file mode 120000\n--- a/si/link\n+++ /dev/null\n" \
  "gitlink_160000|diff --git a/sub b/sub\nnew file mode 160000\n--- /dev/null\n+++ b/sub\n" \
  "quoted_path|diff --git \"a/.aien/always\" \"b/.aien/always\"\n--- \"a/.aien/always\"\n+++ \"b/.aien/always\"\n" \
  "quoted_plus|diff --git a/si/ok.om b/si/ok.om\n--- a/si/ok.om\n+++ \"b/.aien/always\"\n" \
  "backslash_rename|diff --git a/si/ok.om b/si/ok.om\nrename from si/ok.om\nrename to si\\\\bad.om\n" \
  "dotslash_path|diff --git a/./.aien/always b/./.aien/always\n--- a/./.aien/always\n+++ b/./.aien/always\n" \
  "extra_space|diff --git a/ok.om  b/.aien/always\n---  a/.aien/always\n+++  b/.aien/always\n" \
  "mid_dblslash|diff --git a/si//.aien/always b/si//.aien/always\n--- a/si//.aien/always\n+++ b/si//.aien/always\n" \
  "headerless_plus|+++ a/fake_only.om\n"; do
  name="${pcase%%|*}"
  body="${pcase#*|}"
  pf="$TMP_ROOT/nc6_${name}.patch"
  printf '%b' "$body" > "$pf"
  expect_rc 64 "NC6/F04($name): disallowed patch rejected" "$BIN_A64" check-patch "$pf"
done

# NC7: Patch SHA-256 mismatch -> rc=62
OMTC_SHA="$TMP_ROOT/nc7_sha.omtc"
"$BIN_A64" sign-contract "$OMTC_SHA" "$KEYS/cloud-x86.seed" "tc_nc7_sha" "cloud-x86" "spark" "seed" "$BASE_SHA" "$PATCH_A" "$NOW_TS" "nonce_nc7_007" >/dev/null
expect_rc 62 "NC7: patch SHA-256 mismatch rejected" \
  "$BIN_A64" submit "$STORE" "$OMTC_SHA" "$PATCH_B" "$PUBS" "$NOW_TS"

# NC8: Unauthorized cross-node artifact fetch (pi5 trying to read spark-only PATCH_A) -> rc=68
expect_rc 68 "NC8: cross-node unauthorized fetch-artifact rejected" \
  "$BIN_A64" fetch-artifact "$STORE" "pi5" "$PATCH_A_SHA" "$TMP_ROOT/should_not_exist.patch"

# NC9: Target/gate mismatch (spark gate 'seed' routed to cloud-x86) -> rc=63
expect_rc 63 "NC9: target/gate mismatch rejected at sign-contract" \
  "$BIN_A64" sign-contract "$TMP_ROOT/nc9_mismatch.omtc" "$KEYS/spark.seed" "tc_nc9_mm" "spark" "cloud-x86" "seed" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_nc9_009"

# NC10: Conservative reconciliation — duplicate contract_id with a NEW nonce rejected -> rc=67
OMTC_DUP="$TMP_ROOT/nc10_dup_id.omtc"
"$BIN_A64" sign-contract "$OMTC_DUP" "$KEYS/macbook.seed" "tc_mac_cloud_05" "macbook" "cloud-x86" "omc-x86-smoke" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_nc10_new" >/dev/null
expect_rc 67 "NC10: duplicate contract_id blind retry rejected (conservative reconciliation)" \
  "$BIN_A64" submit "$STORE" "$OMTC_DUP" "$PATCH_B" "$PUBS" "$NOW_TS"

# 10. AUDIT REGRESSION CONTROLS (F01a/b/c, F02a/b, F03, F05, F07, F08a/b, F10, M01, M02)

# Reg F01a: PASS with non-zero exit_code rejected at submit-result
expect_rc 63 "Reg F01a: submit-result rejects PASS with exit_code=1" \
  "$BIN_A64" submit-result "$STORE" "tc_spark_pi5_03" "$KEYS/pi5.seed" "$PUBS" "PASS" "1" "$LOG_A"

# Reg F01b: Mismatched signer (valid pi5 PASS/0 result copied onto a cloud-x86 contract) -> rejected by verify-result
EVIL_STORE="$TMP_ROOT/evil_store"
mkdir -p "$EVIL_STORE"
OMTC_EVIL="$TMP_ROOT/evil_pi5.omtc"
"$BIN_A64" sign-contract "$OMTC_EVIL" "$KEYS/spark.seed" "tc_bind_test" "spark" "pi5" "pi5-a64-smoke" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_bind_evil" >/dev/null
"$BIN_A64" submit "$EVIL_STORE" "$OMTC_EVIL" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
"$BIN_A64" submit-result "$EVIL_STORE" "tc_bind_test" "$KEYS/pi5.seed" "$PUBS" "PASS" "0" "$LOG_A" >/dev/null

OMTC_REAL="$TMP_ROOT/real_cloud.omtc"
"$BIN_A64" sign-contract "$OMTC_REAL" "$KEYS/spark.seed" "tc_bind_test" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_bind_real" >/dev/null
"$BIN_A64" submit "$STORE" "$OMTC_REAL" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
cp "$EVIL_STORE/results/tc_bind_test.omtr" "$STORE/results/tc_bind_test.omtr"
cp "$EVIL_STORE/artifacts/"*.log "$STORE/artifacts/"
expect_rc 61 "Reg F01b: verify-result rejects pi5-signed PASS/0 result bound to cloud-x86 contract" \
  "$BIN_A64" verify-result "$STORE" "tc_bind_test" "$PUBS"

# Reg F01c: Renamed valid .omtr where filename id != result.id -> rejected by verify-result
cp "$STORE/results/tc_cloud_spark_01.omtr" "$STORE/results/tc_spark_mac_04.omtr"
expect_rc 61 "Reg F01c: verify-result rejects renamed .omtr (filename id != result.id)" \
  "$BIN_A64" verify-result "$STORE" "tc_spark_mac_04" "$PUBS"
rm -f "$STORE/results/tc_spark_mac_04.omtr"

# Reg F02a/b: Oversized (>4 MiB) file / patch with hidden .aien/always past 4 MiB fails closed
OVER4M="$TMP_ROOT/over4m.patch"
{
  printf 'diff --git a/si/ok.om b/si/ok.om\n--- a/si/ok.om\n+++ b/si/ok.om\n@@ -1 +1 @@\n'
  dd if=/dev/zero bs=65536 count=65 2>/dev/null | tr '\0' 'x' | fold -w 63 | sed 's/^/+/'
  printf '\ndiff --git a/.aien/always b/.aien/always\n--- a/.aien/always\n+++ b/.aien/always\n'
} > "$OVER4M"
expect_rc 69 "Reg F02a: hash fails closed on >4 MiB file (zero silent truncation)" \
  "$BIN_A64" hash "$OVER4M"
expect_rc 64 "Reg F02b: check-patch rejects >4 MiB patch with hidden .aien/always past 4 MiB" \
  "$BIN_A64" check-patch "$OVER4M"

# Reg F03: Nonce replay detection beyond 65,000 bytes in nonces.log
# Seed >80 KB of nonces directly into nonces.log (without .seen markers) to prove streaming scan works
awk 'BEGIN{for(i=0;i<1400;i++) printf "pad_%060d\n", i; print "nonce_past_65k_stream"}' >> "$STORE/nonces.log"
OMTC_65K="$TMP_ROOT/c_65k.omtc"
"$BIN_A64" sign-contract "$OMTC_65K" "$KEYS/spark.seed" "tc_65k_replay" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_past_65k_stream" >/dev/null
expect_rc 67 "Reg F03: submit rejects nonce present past 65 KB in nonces.log" \
  "$BIN_A64" submit "$STORE" "$OMTC_65K" "$PATCH_B" "$PUBS" "$NOW_TS"

# Reg F05: ID path traversal in submit-result and verify-result
cp "$STORE/results/tc_cloud_spark_01.omtr" "$TMP_ROOT/outside.omtr"
expect_rc 61 "Reg F05a: verify-result rejects ../../outside ID traversal" \
  "$BIN_A64" verify-result "$STORE" "../../outside" "$PUBS"
expect_rc 61 "Reg F05b: submit-result rejects ../../outside ID traversal" \
  "$BIN_A64" submit-result "$STORE" "../../outside" "$KEYS/spark.seed" "$PUBS" "PASS" "0" "$LOG_A"

# Reg F07: Corrupted artifact blob rejected by fetch-artifact
CORRUPT_STORE="$TMP_ROOT/corrupt_store"
mkdir -p "$CORRUPT_STORE"
"$BIN_A64" stage-artifact "$CORRUPT_STORE" "$PATCH_B" "cloud-x86" >/dev/null
printf 'CORRUPTED_BYTES\n' > "$CORRUPT_STORE/artifacts/$PATCH_B_SHA.patch"
expect_rc 62 "Reg F07: fetch-artifact rejects corrupted artifact (SHA-256 mismatch)" \
  "$BIN_A64" fetch-artifact "$CORRUPT_STORE" "cloud-x86" "$PATCH_B_SHA" "$TMP_ROOT/corrupt_out.patch"

# Reg F08a/b: Missing return_patch artifact, stripped OMTCR1 header, and legacy colliding OMTR01 header rejected
sed '1s/^OMTCR1$/OMTR01/' "$STORE/results/tc_cloud_spark_01.omtr" > "$STORE/results/legacy_omtr01.omtr"
expect_rc 69 "Reg F08-compat: legacy OMTR01 header with mismatched id rejected" \
  "$BIN_A64" verify-result "$STORE" "legacy_omtr01" "$PUBS"
cp "$STORE/results/tc_cloud_spark_01.omtr" "$TMP_ROOT/orig_cloud_spark_01.omtr"
sed '1s/^OMTCR1$/OMTR01/' "$TMP_ROOT/orig_cloud_spark_01.omtr" > "$STORE/results/tc_cloud_spark_01.omtr"
expect_rc 61 "Reg F08-compat: verify-result rejects colliding OMTR01 magic header on real contract" \
  "$BIN_A64" verify-result "$STORE" "tc_cloud_spark_01" "$PUBS"
cp "$TMP_ROOT/orig_cloud_spark_01.omtr" "$STORE/results/tc_cloud_spark_01.omtr"
if [ -x "$INSPECTOR" ]; then
  insp_out="$("$INSPECTOR" inspect "$STORE/results/tc_cloud_spark_01.omtr" --json 2>&1 || true)"
  case "$insp_out" in
    *OMTR01*|*FMT_OMTR01*|*trace_hall*)
      fail "omega-inspector misclassified OMTCR1 receipt as OMTR01: $insp_out" ;;
    *)
      pass "omega-inspector does not classify OMTCR1 receipt as OMTR01" ;;
  esac
fi
cp "$STORE/artifacts/$RET_SHA.patch" "$TMP_ROOT/ret_backup.patch"
rm -f "$STORE/artifacts/$RET_SHA.patch"
expect_rc 62 "Reg F08a: verify-result rejects missing return_patch_sha256 artifact" \
  "$BIN_A64" verify-result "$STORE" "tc_spark_cloud_02" "$PUBS"
cp "$TMP_ROOT/ret_backup.patch" "$STORE/artifacts/$RET_SHA.patch"

cp "$STORE/results/tc_cloud_spark_01.omtr" "$TMP_ROOT/orig_01.omtr"
sed '1d' "$TMP_ROOT/orig_01.omtr" > "$STORE/results/tc_cloud_spark_01.omtr"
expect_rc 61 "Reg F08b: verify-result rejects OMTCR1 missing magic header" \
  "$BIN_A64" verify-result "$STORE" "tc_cloud_spark_01" "$PUBS"
cp "$TMP_ROOT/orig_01.omtr" "$STORE/results/tc_cloud_spark_01.omtr"

# Reg F10: submit-result verifies stored contract signature (tampered zero-sig rejected)
printf 'OMTC01\nid=tc_tamp_10\norigin=spark\ntarget=cloud-x86\ngate=test-seed-x86\nbase=%s\npatch_sha256=%s\nts=%s\nnonce=n_tamp_10\nsig=%0128d\n' \
  "$BASE_SHA" "$PATCH_B_SHA" "$NOW_TS" 0 > "$STORE/contracts/tc_tamp_10.omtc"
expect_rc 61 "Reg F10: submit-result rejects tampered stored contract signature" \
  "$BIN_A64" submit-result "$STORE" "tc_tamp_10" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B"

# Reg D11b: Broker submit-result rejects executable (100755) return patch
EXEC_RET="$TMP_ROOT/exec_ret.patch"
printf 'diff --git a/si/run.sh b/si/run.sh\nnew file mode 100755\n--- /dev/null\n+++ b/si/run.sh\n@@ -0,0 +1 @@\n+#!/bin/sh\n' > "$EXEC_RET"
expect_rc 64 "Reg D11b: broker submit-result rejects 100755 executable return patch" \
  "$BIN_A64" submit-result "$STORE" "tc_spark_pi5_03" "$KEYS/pi5.seed" "$PUBS" "PASS" "0" "$LOG_A" "$EXEC_RET"

# Reg M02: Overlong CLI argument (>250 B) fails closed instead of silently truncating
LONG_ARG="$(awk 'BEGIN{for(i=0;i<260;i++) printf "a"}')"
expect_rc 69 "Reg M02: CLI argument >250 B fails closed (zero silent truncation)" \
  "$BIN_A64" hash "$LONG_ARG"

# 11. CONCURRENCY, ATOMICITY & CRASH-RECOVERY CONTROLS (C2, C3, C4, C6, C7, C8, C9)

# C2: 8x concurrent submit same-id distinct-nonces -> exactly 1 win, 1 burned nonce
SC2="$TMP_ROOT/sc2"
mkdir -p "$SC2"
C2_RCS="$TMP_ROOT/c2_rcs"
: > "$C2_RCS"
for i in 1 2 3 4 5 6 7 8; do
  "$BIN_A64" sign-contract "$TMP_ROOT/c2_${i}.omtc" "$KEYS/spark.seed" "tc_conc_c2" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "nonce_sc2_${i}" >/dev/null
done
pids=""
for i in 1 2 3 4 5 6 7 8; do
  ( set +e; "$BIN_A64" submit "$SC2" "$TMP_ROOT/c2_${i}.omtc" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null 2>&1; printf '%s\n' "$?" >> "$C2_RCS" ) &
  pids="$pids $!"
done
for p in $pids; do wait "$p"; done
C2_WINS="$(grep -c '^0$' "$C2_RCS" || true)"
C2_BURNED="$(ls -1 "$SC2/nonces/"*.seen 2>/dev/null | wc -l | tr -d ' ')"
[ "$C2_WINS" -eq 1 ] && [ "$C2_BURNED" -eq 1 ] \
  && pass "Reg C2: 8x same-id/distinct-nonce submit -> wins=1 nonces_burned=1 (zero leak)" \
  || fail "Reg C2 failed: wins=$C2_WINS burned=$C2_BURNED"

# C3 & C4: Racing PASS vs FAIL on fresh contract and on UNCERTAIN reconciliation (6 rounds each)
SC3="$TMP_ROOT/sc3"
mkdir -p "$SC3"
C3_DW=0; C3_DIV=0; C4_DW=0; C4_DIV=0
for r in 1 2 3 4 5 6; do
  id3="tc_sc3_${r}"
  "$BIN_A64" sign-contract "$TMP_ROOT/${id3}.omtc" "$KEYS/spark.seed" "$id3" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "n_sc3_${r}" >/dev/null
  "$BIN_A64" submit "$SC3" "$TMP_ROOT/${id3}.omtc" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
  ( set +e; "$BIN_A64" submit-result "$SC3" "$id3" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B" >/dev/null 2>&1; printf '%s' "$?" > "$TMP_ROOT/sc3_${r}_a" ) & pa=$!
  ( set +e; "$BIN_A64" submit-result "$SC3" "$id3" "$KEYS/cloud-x86.seed" "$PUBS" "FAIL" "1" "$LOG_A" >/dev/null 2>&1; printf '%s' "$?" > "$TMP_ROOT/sc3_${r}_b" ) & pb=$!
  wait "$pa" "$pb"
  [ "$(cat "$TMP_ROOT/sc3_${r}_a")" -eq 0 ] && [ "$(cat "$TMP_ROOT/sc3_${r}_b")" -eq 0 ] && C3_DW=$((C3_DW + 1))
  cmp -s "$SC3/results/${id3}.omtr" "$SC3/inbox/spark/${id3}.omtr" || C3_DIV=$((C3_DIV + 1))

  id4="tc_sc4_${r}"
  "$BIN_A64" sign-contract "$TMP_ROOT/${id4}.omtc" "$KEYS/spark.seed" "$id4" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "n_sc4_${r}" >/dev/null
  "$BIN_A64" submit "$SC3" "$TMP_ROOT/${id4}.omtc" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
  "$BIN_A64" submit-result "$SC3" "$id4" "$KEYS/cloud-x86.seed" "$PUBS" "UNCERTAIN" "-1" "$UNC_LOG" >/dev/null
  ( set +e; "$BIN_A64" submit-result "$SC3" "$id4" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B" >/dev/null 2>&1; printf '%s' "$?" > "$TMP_ROOT/sc4_${r}_a" ) & pa=$!
  ( set +e; "$BIN_A64" submit-result "$SC3" "$id4" "$KEYS/cloud-x86.seed" "$PUBS" "FAIL" "1" "$LOG_A" >/dev/null 2>&1; printf '%s' "$?" > "$TMP_ROOT/sc4_${r}_b" ) & pb=$!
  wait "$pa" "$pb"
  [ "$(cat "$TMP_ROOT/sc4_${r}_a")" -eq 0 ] && [ "$(cat "$TMP_ROOT/sc4_${r}_b")" -eq 0 ] && C4_DW=$((C4_DW + 1))
  cmp -s "$SC3/results/${id4}.omtr" "$SC3/inbox/spark/${id4}.omtr" || C4_DIV=$((C4_DIV + 1))
done
[ "$C3_DW" -eq 0 ] && [ "$C3_DIV" -eq 0 ] \
  && pass "Reg C3: 6x racing PASS vs FAIL -> double_win=0 diverged=0" \
  || fail "Reg C3 failed: double_win=$C3_DW diverged=$C3_DIV"
[ "$C4_DW" -eq 0 ] && [ "$C4_DIV" -eq 0 ] \
  && pass "Reg C4: 6x racing UNCERTAIN reconcile PASS vs FAIL -> double_win=0 diverged=0" \
  || fail "Reg C4 failed: double_win=$C4_DW diverged=$C4_DIV"

# C6: Missing queue/artifact/ACL fails closed on submit-result
SC6="$TMP_ROOT/sc6"
mkdir -p "$SC6"
"$BIN_A64" sign-contract "$TMP_ROOT/c6.omtc" "$KEYS/spark.seed" "tc_sc6" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "n_sc6" >/dev/null
"$BIN_A64" submit "$SC6" "$TMP_ROOT/c6.omtc" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
rm -f "$SC6/queues/cloud-x86/tc_sc6.omtc"
expect_rc 69 "Reg C6: submit-result refuses contract with missing queue entry" \
  "$BIN_A64" submit-result "$SC6" "tc_sc6" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B"

# C7: Unauthorized wrong-key submit-result on UNCERTAIN creates ZERO .uncertain.omtr archive
SC7="$TMP_ROOT/sc7"
mkdir -p "$SC7"
"$BIN_A64" sign-contract "$TMP_ROOT/c7.omtc" "$KEYS/spark.seed" "tc_sc7" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "n_sc7" >/dev/null
"$BIN_A64" submit "$SC7" "$TMP_ROOT/c7.omtc" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
"$BIN_A64" submit-result "$SC7" "tc_sc7" "$KEYS/cloud-x86.seed" "$PUBS" "UNCERTAIN" "-1" "$UNC_LOG" >/dev/null
expect_rc 61 "Reg C7: wrong-key submit-result on UNCERTAIN rejected" \
  "$BIN_A64" submit-result "$SC7" "tc_sc7" "$KEYS/pi5.seed" "$PUBS" "PASS" "0" "$LOG_B"
[ ! -f "$SC7/results/tc_sc7.uncertain.omtr" ] \
  && pass "Reg C7: unauthorized submit-result left zero .uncertain.omtr side effect" \
  || fail "Reg C7 created .uncertain.omtr before auth"

# C8: Missing inbox delivery detected by verify-result
SC8="$TMP_ROOT/sc8"
mkdir -p "$SC8"
"$BIN_A64" sign-contract "$TMP_ROOT/c8.omtc" "$KEYS/spark.seed" "tc_sc8" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH_B" "$NOW_TS" "n_sc8" >/dev/null
"$BIN_A64" submit "$SC8" "$TMP_ROOT/c8.omtc" "$PATCH_B" "$PUBS" "$NOW_TS" >/dev/null
"$BIN_A64" submit-result "$SC8" "tc_sc8" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$LOG_B" >/dev/null
rm -f "$SC8/inbox/spark/tc_sc8.omtr"
expect_rc 69 "Reg C8: verify-result rejects receipt with missing inbox delivery" \
  "$BIN_A64" verify-result "$SC8" "tc_sc8" "$PUBS"

# C9: Concurrent stage-artifact + fetch-artifact -> zero transient SHA-256 errors
SC9="$TMP_ROOT/sc9"
mkdir -p "$SC9"
"$BIN_A64" stage-artifact "$SC9" "$PATCH_B" "cloud-x86" >/dev/null
C9_ERRS="$TMP_ROOT/c9_errs"
: > "$C9_ERRS"
pids=""
for i in 1 2; do
  ( for j in 1 2 3 4 5 6 7 8 9 10; do "$BIN_A64" stage-artifact "$SC9" "$PATCH_B" "cloud-x86" >/dev/null 2>&1 || true; done ) &
  pids="$pids $!"
done
for i in 1 2; do
  ( for j in 1 2 3 4 5 6 7 8 9 10; do "$BIN_A64" fetch-artifact "$SC9" "cloud-x86" "$PATCH_B_SHA" "$TMP_ROOT/sc9_o_${i}_${j}" >/dev/null 2>&1 || printf '1\n' >> "$C9_ERRS"; done ) &
  pids="$pids $!"
done
for p in $pids; do wait "$p"; done
[ "$(wc -l < "$C9_ERRS" | tr -d ' ')" -eq 0 ] \
  && pass "Reg C9: concurrent stage-artifact + fetch-artifact -> zero transient errors" \
  || fail "Reg C9 had transient fetch errors"

git -C "$REPO" worktree remove --force "$CLOUD_WT"
git -C "$REPO" worktree remove --force "$SPARK_DEV"

printf '\nOMEGA_TC_SUITE PASS checks=%s fails=%s\n' "$PASS_CNT" "$FAIL_CNT"
