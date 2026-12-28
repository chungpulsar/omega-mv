#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Offline fixture & negative-control test suite for the Pure Seeded OM-2 replaceable
# `codex exec --cloud` transport adapter (omega-tc-cloud).
# Zero live Cloud jobs, zero downloads, zero settings/credential changes; runs in $TMPDIR.

set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../../.." && pwd)"
OMC="${OMC:-$HOME/.local/bin/omc}"
INSPECTOR="${INSPECTOR:-$HOME/.local/bin/omega-inspector}"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/omega-tc-cloud-test.XXXXXX")"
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

# 1. Read-only verification of Spark's installed codex CLI flags (NO live job submitted!)
if command -v codex >/dev/null 2>&1; then
  CVER="$(codex --version 2>&1 || true)"
  CHELP="$(codex exec --help 2>&1 || true)"
  printf '%s' "$CHELP" | grep -q -- '--cloud' \
    && printf '%s' "$CHELP" | grep -q -- '--env' \
    && printf '%s' "$CHELP" | grep -q -- '--skip-git-repo-check' \
    && printf '%s' "$CHELP" | grep -q -- '--json' \
    && printf '%s' "$CHELP" | grep -q -- '--output-last-message' \
    && pass "Spark installed CLI read-only check: $CVER supports exec --cloud/--env/--skip-git-repo-check/--json/-o/stdin (LIVE_CLOUD_SERVICE=NOT_RUN)" \
    || fail "Spark codex CLI missing expected exec --cloud flags"
fi

# 2. Static inspector + 2-arch compilation + selftest
if [ -x "$INSPECTOR" ]; then
  "$INSPECTOR" scan --strict --json "$REPO_ROOT/si/harness/om/contracts/tc_cloud_adapter.om" >/dev/null \
    && pass "omega-inspector strict CLEAN: tc_cloud_adapter.om" \
    || fail "omega-inspector strict: tc_cloud_adapter.om"
fi

SRC_TC="$TMP_ROOT/omega_tc.om"
SRC_AD="$TMP_ROOT/omega_tc_cloud.om"
{
  printf 'om2\n'
  cat "$REPO_ROOT/protocol/edge/om/revtun/sha256.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/sha512.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/ed25519.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/ed_sign.om" \
      "$REPO_ROOT/si/harness/om/contracts/tc_policy.om" \
      "$REPO_ROOT/si/harness/om/contracts/tc_cli.om"
} > "$SRC_TC"
{
  printf 'om2\n'
  cat "$REPO_ROOT/protocol/edge/om/revtun/sha256.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/sha512.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/ed25519.om" \
      "$REPO_ROOT/protocol/edge/om/revtun/ed_sign.om" \
      "$REPO_ROOT/si/harness/om/contracts/tc_policy.om" \
      "$REPO_ROOT/si/harness/om/contracts/tc_cloud_adapter.om"
} > "$SRC_AD"

if grep -Eq '(^|[[:space:]])dit[[:space:]]+[0-9]' "$SRC_AD"; then
  fail "Pi 5 ARMv8.2 safety: composed adapter contains unconditional dit"
else
  pass "Pi 5 ARMv8.2 safety: zero unconditional dit ops in composed adapter"
fi

TC_BIN="$TMP_ROOT/omega-tc"
AD_A64="$TMP_ROOT/omega-tc-cloud-a64"
AD_X86="$TMP_ROOT/omega-tc-cloud-x86"

OMC_DIAGNOSTICS=2 "$OMC" --target a64linux --out "$TC_BIN" < "$SRC_TC"
chmod +x "$TC_BIN"
OMC_DIAGNOSTICS=2 "$OMC" --target a64linux --out "$AD_A64" < "$SRC_AD"
chmod +x "$AD_A64"
pass "compile omega-tc-cloud a64linux ($(wc -c < "$AD_A64") B)"

OMC_DIAGNOSTICS=2 "$OMC" --target x86linux --out "$AD_X86" < "$SRC_AD"
chmod +x "$AD_X86"
pass "compile omega-tc-cloud x86linux ($(wc -c < "$AD_X86") B)"

expect_rc 0 "selftest omega-tc-cloud a64linux (PHYSICAL Spark AArch64)" "$AD_A64" selftest
if command -v qemu-x86_64 >/dev/null 2>&1; then
  expect_rc 0 "selftest omega-tc-cloud x86linux (EMULATED qemu-x86_64)" qemu-x86_64 "$AD_X86" selftest
fi

# 3. Ephemeral keys, disposable git repo, and store
KEYS="$TMP_ROOT/keys"
PUBS="$TMP_ROOT/pubs"
STORE="$TMP_ROOT/store"
MOCKS="$TMP_ROOT/mocks"
mkdir -p "$KEYS" "$PUBS" "$STORE" "$MOCKS"

for node in spark cloud-x86; do
  "$TC_BIN" keygen "$KEYS/$node.seed" "$PUBS/$node.pub"
done

REPO="$TMP_ROOT/repo"
mkdir -p "$REPO/si"
git -C "$REPO" init -q
git -C "$REPO" config user.email "fixture@local.invalid"
git -C "$REPO" config user.name "Fixture Bot"
printf 'note base\nval = 1\n' > "$REPO/si/mod.om"
git -C "$REPO" add si/mod.om
git -C "$REPO" commit -q -m "base"
BASE_SHA="$(git -C "$REPO" rev-parse HEAD)"

SPARK_WT="$TMP_ROOT/spark-wt"
git -C "$REPO" worktree add -q --detach "$SPARK_WT" "$BASE_SHA"
printf 'note base\nval = 2\n' > "$SPARK_WT/si/mod.om"
PATCH="$TMP_ROOT/uncommitted.patch"
git -C "$SPARK_WT" diff --binary HEAD > "$PATCH"
NOW_TS=1767000000

admit_contract() {
  cid="$1"
  nonce="$2"
  cf="$TMP_ROOT/${cid}.omtc"
  "$TC_BIN" sign-contract "$cf" "$KEYS/spark.seed" "$cid" "spark" "cloud-x86" "test-seed-x86" "$BASE_SHA" "$PATCH" "$NOW_TS" "$nonce" >/dev/null
  "$TC_BIN" submit "$STORE" "$cf" "$PATCH" "$PUBS" "$NOW_TS" >/dev/null
}

# Helper to create specialized offline mock executors implementing `exec --cloud [--env ID] --json -o FILE -`
make_mock() {
  path="$1"
  body="$2"
  cat > "$path" <<EOF
#!/bin/sh
set -eu
$body
EOF
  chmod +x "$path"
}

# 4. T1: Happy path with --env + verbatim stdin prompt + JSONL events + result-only return patch
M1="$MOCKS/mock_pass_ret"
M1_ARGS="$TMP_ROOT/m1_args.txt"
M1_STDIN="$TMP_ROOT/m1_stdin.txt"
make_mock "$M1" "
printf '%s\n' \"\$*\" > '$M1_ARGS'
cat > '$M1_STDIN'
[ \"\${DO_NOT_TRACK:-}\" = '1' ] || exit 91
[ \"\${DISABLE_TELEMETRY:-}\" = '1' ] || exit 92
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_01\"}\n'
printf '{\"type\":\"turn.started\"}\n'
printf '{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"phase\":\"final_answer\"}}\n'
printf '{\"type\":\"turn.completed\",\"usage\":{\"output_tokens\":42}}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_01
status=PASS
exit_code=0
BEGIN_LOG
cloud_x86_fixture=PASS
gate=test-seed-x86
END_LOG
BEGIN_RETURN_PATCH
diff --git a/si/mod.om b/si/mod.om
--- a/si/mod.om
+++ b/si/mod.om
@@ -1,2 +1,3 @@
 note base
-val = 2
+val = 3
+note cloud fix
END_RETURN_PATCH
RES
"

admit_contract "tc_ad_01" "n_ad_01"
expect_rc 0 "T1: dispatch happy path (--env, JSONL, result-only return patch)" \
  "$AD_A64" dispatch "$STORE" "tc_ad_01" "$TC_BIN" "$M1" "env_fixture_unverified" "$KEYS/cloud-x86.seed" "$PUBS"

grep -q '^exec --cloud --env env_fixture_unverified --skip-git-repo-check --json -o .* -$' "$M1_ARGS" \
  && pass "T1: exact codex exec --cloud --env --skip-git-repo-check --json -o - argv verified" \
  || fail "T1: unexpected argv: $(cat "$M1_ARGS")"
grep -q 'BEGIN_OMTC_PATCH' "$M1_STDIN" && grep -q 'val = 2' "$M1_STDIN" \
  && pass "T1: stdin prompt carried OMTC01 metadata and uncommitted patch" \
  || fail "T1: stdin prompt missing patch"
grep -q '^state=COMPLETED$' "$STORE/dispatches/tc_ad_01.omtd" && grep -q '^thread_id=thr_mock_01$' "$STORE/dispatches/tc_ad_01.omtd" \
  && pass "T1: dispatch journal recorded COMPLETED + thread_id=thr_mock_01" \
  || fail "T1: dispatch journal mismatch"
expect_rc 0 "T1: omega-tc verify-result confirms signed OMTCR1 + log + return patch" \
  "$TC_BIN" verify-result "$STORE" "tc_ad_01" "$PUBS"
[ "$(head -n 1 "$STORE/results/tc_ad_01.omtr")" = "OMTCR1" ] \
  && pass "T1: admitted receipt starts with OMTCR1 magic (no OMTR01 collision)" \
  || fail "T1: unexpected receipt header: $(head -n 1 "$STORE/results/tc_ad_01.omtr")"

RET_SHA="$(awk -F= '/^return_patch_sha256=/{print $2}' "$STORE/inbox/spark/tc_ad_01.omtr")"
"$TC_BIN" fetch-artifact "$STORE" "spark" "$RET_SHA" "$TMP_ROOT/t1_ret.patch" >/dev/null
git -C "$SPARK_WT" apply --check "$TMP_ROOT/t1_ret.patch"
git -C "$SPARK_WT" apply "$TMP_ROOT/t1_ret.patch"
grep -q 'val = 3' "$SPARK_WT/si/mod.om" \
  && pass "T1: Spark applied result-only return fix patch cleanly without PR" \
  || fail "T1: return patch apply failed"

# 5. T2: Happy path with env_id=none (--env omitted) + FAIL (exit_code=1) verdict
M2="$MOCKS/mock_fail_noenv"
M2_ARGS="$TMP_ROOT/m2_args.txt"
make_mock "$M2" "
printf '%s\n' \"\$*\" > '$M2_ARGS'
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_02\"}\n{\"type\":\"turn.completed\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_02
status=FAIL
exit_code=1
BEGIN_LOG
unit_test_failed=1
END_LOG
RES
"

admit_contract "tc_ad_02" "n_ad_02"
expect_rc 0 "T2: dispatch with env_id=none and FAIL/1 verdict" \
  "$AD_A64" dispatch "$STORE" "tc_ad_02" "$TC_BIN" "$M2" "none" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^exec --cloud --skip-git-repo-check --json -o .* -$' "$M2_ARGS" \
  && pass "T2: --env cleanly omitted when env_id=none (with --skip-git-repo-check)" \
  || fail "T2: unexpected argv: $(cat "$M2_ARGS")"
expect_rc 0 "T2: verify-result confirms signed FAIL receipt" \
  "$TC_BIN" verify-result "$STORE" "tc_ad_02" "$PUBS"

# 6. T3: Single-authority submission under 8x concurrent coordinator dispatch race
M3="$MOCKS/mock_race"
M3_CNT="$TMP_ROOT/m3_calls"
mkdir -p "$M3_CNT"
make_mock "$M3" "
cat >/dev/null
touch '$M3_CNT/call_'\$\$
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_03\"}\n{\"type\":\"turn.completed\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_03
status=PASS
exit_code=0
BEGIN_LOG
single_authority_ok=1
END_LOG
RES
"

admit_contract "tc_ad_03" "n_ad_03"
R3_RCS="$TMP_ROOT/r3_rcs"
: > "$R3_RCS"
pids=""
for i in 1 2 3 4 5 6 7 8; do
  ( set +e; "$AD_A64" dispatch "$STORE" "tc_ad_03" "$TC_BIN" "$M3" "env_test" "$KEYS/cloud-x86.seed" "$PUBS" >/dev/null 2>&1; printf '%s\n' "$?" >> "$R3_RCS" ) &
  pids="$pids $!"
done
for p in $pids; do wait "$p"; done
R3_WINS="$(grep -c '^0$' "$R3_RCS" || true)"
R3_67="$(grep -c '^67$' "$R3_RCS" || true)"
R3_CALLS="$(ls -1 "$M3_CNT" | wc -l | tr -d ' ')"
[ "$R3_WINS" -eq 1 ] && [ "$R3_67" -eq 7 ] && [ "$R3_CALLS" -eq 1 ] \
  && pass "T3: 8x concurrent coordinators -> wins=1 refused(rc=67)=7 remote_invocations=1 (zero duplication)" \
  || fail "T3 failed: wins=$R3_WINS rc67=$R3_67 calls=$R3_CALLS"

# 7. T4: Durable uncertainty (non-zero exec exit) -> UNCERTAIN (rc=75) -> blind retry refused (rc=67) -> reconcile PASS
M4="$MOCKS/mock_err"
M4_CNT="$TMP_ROOT/m4_calls"
mkdir -p "$M4_CNT"
make_mock "$M4" "
cat >/dev/null
touch '$M4_CNT/call_'\$\$
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_04\"}\n'
printf 'simulated transport disconnect\n' >&2
exit 1
"

admit_contract "tc_ad_04" "n_ad_04"
expect_rc 75 "T4: non-zero executor exit records durable UNCERTAIN receipt" \
  "$AD_A64" dispatch "$STORE" "tc_ad_04" "$TC_BIN" "$M4" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^state=UNCERTAIN$' "$STORE/dispatches/tc_ad_04.omtd" && grep -q '^thread_id=thr_mock_04$' "$STORE/dispatches/tc_ad_04.omtd" \
  && pass "T4: dispatch journal durably records UNCERTAIN + thread_id=thr_mock_04" \
  || fail "T4: dispatch journal wrong"
expect_rc 0 "T4: UNCERTAIN receipt passes omega-tc verify-result" \
  "$TC_BIN" verify-result "$STORE" "tc_ad_04" "$PUBS"
expect_rc 67 "T4: blind re-dispatch of UNCERTAIN contract refused (single-authority)" \
  "$AD_A64" dispatch "$STORE" "tc_ad_04" "$TC_BIN" "$M4" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
[ "$(ls -1 "$M4_CNT" | wc -l | tr -d ' ')" -eq 1 ] \
  && pass "T4: blind retry spawned ZERO second remote invocations" \
  || fail "T4: blind retry invoked remote executor"

REC_LOG4="$TMP_ROOT/rec4.log"
printf 'reconciled_from_thread=thr_mock_04\nstatus=PASS\n' > "$REC_LOG4"
expect_rc 0 "T4: explicit reconcile transitions UNCERTAIN -> PASS cleanly" \
  "$AD_A64" reconcile "$STORE" "tc_ad_04" "$TC_BIN" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$REC_LOG4"
[ -f "$STORE/results/tc_ad_04.uncertain.omtr" ] && grep -q '^state=RECONCILED$' "$STORE/dispatches/tc_ad_04.omtd" \
  && pass "T4: prior UNCERTAIN receipt archived & dispatch marked RECONCILED" \
  || fail "T4: reconcile artifacts incomplete"
expect_rc 67 "T4: second reconcile on already-RECONCILED contract refused" \
  "$AD_A64" reconcile "$STORE" "tc_ad_04" "$TC_BIN" "$KEYS/cloud-x86.seed" "$PUBS" "FAIL" "1" "$REC_LOG4"

# 8. T5: Truncated JSONL (missing turn.completed) -> UNCERTAIN (rc=75) -> reconcile FAIL
M5="$MOCKS/mock_trunc_jsonl"
make_mock "$M5" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_05\"}\n{\"type\":\"turn.started\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_05
status=PASS
exit_code=0
BEGIN_LOG
should_not_trust_without_turn_completed
END_LOG
RES
"
admit_contract "tc_ad_05" "n_ad_05"
expect_rc 75 "T5: truncated JSONL (no turn.completed) fails closed into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_05" "$TC_BIN" "$M5" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
expect_rc 0 "T5: reconcile UNCERTAIN -> FAIL (exit_code=2)" \
  "$AD_A64" reconcile "$STORE" "tc_ad_05" "$TC_BIN" "$KEYS/cloud-x86.seed" "$PUBS" "FAIL" "2" "$REC_LOG4"

# 9. T6: turn.failed JSONL event -> UNCERTAIN (rc=75)
M6="$MOCKS/mock_turn_failed"
make_mock "$M6" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_06\"}\n{\"type\":\"turn.failed\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_06\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nx\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_06" "n_ad_06"
expect_rc 75 "T6: turn.failed JSONL event fails closed into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_06" "$TC_BIN" "$M6" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

# 10. T7: Response ID mismatch & PASS with exit_code=1 -> UNCERTAIN (rc=75)
M7A="$MOCKS/mock_bad_id"
make_mock "$M7A" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_07a\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=wrong_id\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nx\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_07a" "n_ad_07a"
expect_rc 75 "T7a: response contract ID mismatch fails closed into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_07a" "$TC_BIN" "$M7A" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M7B="$MOCKS/mock_pass_rc1"
make_mock "$M7B" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_07b\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_07b\nstatus=PASS\nexit_code=1\nBEGIN_LOG\nx\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_07b" "n_ad_07b"
expect_rc 75 "T7b: PASS with exit_code=1 fails closed into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_07b" "$TC_BIN" "$M7B" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

# 11. T8: Malicious return patch touching .aien/always -> rejected into UNCERTAIN (rc=75)
M8="$MOCKS/mock_bad_ret"
make_mock "$M8" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_mock_08\"}\n{\"type\":\"turn.completed\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_08
status=PASS
exit_code=0
BEGIN_LOG
attempted_protected_edit=1
END_LOG
BEGIN_RETURN_PATCH
diff --git a/.aien/always b/.aien/always
--- a/.aien/always
+++ b/.aien/always
@@ -1 +1 @@
-x
+y
END_RETURN_PATCH
RES
"
admit_contract "tc_ad_08" "n_ad_08"
expect_rc 75 "T8: return patch touching .aien/always rejected into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_08" "$TC_BIN" "$M8" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^reason=return_patch_rejected_by_firewall$' "$STORE/dispatches/tc_ad_08.omtd" \
  && pass "T8: dispatch journal recorded reason=return_patch_rejected_by_firewall" \
  || fail "T8: expected firewall reason in .omtd"
grep -q '^return_patch_sha256=none$' "$STORE/results/tc_ad_08.omtr" \
  && pass "T8: malicious return patch never attached to OMTCR1 receipt" \
  || fail "T8: malicious return patch attached"

# 12. T9: Coordinator crash mid-flight (state=DISPATCHED, no result) -> dispatch refused, reconcile recovers
admit_contract "tc_ad_09" "n_ad_09"
mkdir -p "$STORE/dispatches"
printf 'OMTD01\nid=tc_ad_09\ntarget=cloud-x86\nenv=env_test\nstate=DISPATCHED\nthread_id=unknown\nreason=none\n' \
  > "$STORE/dispatches/tc_ad_09.omtd"
expect_rc 67 "T9: crashed DISPATCHED contract refuses blind re-dispatch" \
  "$AD_A64" dispatch "$STORE" "tc_ad_09" "$TC_BIN" "$M1" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
expect_rc 0 "T9: reconcile recovers crashed DISPATCHED contract into PASS" \
  "$AD_A64" reconcile "$STORE" "tc_ad_09" "$TC_BIN" "$KEYS/cloud-x86.seed" "$PUBS" "PASS" "0" "$REC_LOG4"
expect_rc 0 "T9: reconciled receipt passes omega-tc verify-result" \
  "$TC_BIN" verify-result "$STORE" "tc_ad_09" "$PUBS"

# 13. T10: Replaceable transport swap (alternate executor binary, same store/contracts)
M10="$MOCKS/mock_alt_transport"
make_mock "$M10" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"alt_carrier_10\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_10\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nalt_transport_ok=1\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_10" "n_ad_10"
expect_rc 0 "T10: replaceable alternate transport executor plugs in cleanly" \
  "$AD_A64" dispatch "$STORE" "tc_ad_10" "$TC_BIN" "$M10" "alt_env" "$KEYS/cloud-x86.seed" "$PUBS"
expect_rc 0 "T10: alternate transport receipt verified by omega-tc" \
  "$TC_BIN" verify-result "$STORE" "tc_ad_10" "$PUBS"

# 14. T11..T14: Adapter audit regressions (D6 malformed JSON, D11b 100755 return patch, D16 spaced JSON, D17 missing thread.started)
M11="$MOCKS/mock_d6_malformed"
make_mock "$M11" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_d6\"}\n{BROKEN_JSON\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_11\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_11" "n_ad_11"
expect_rc 75 "T11 (Reg D6): malformed JSONL line fails closed into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_11" "$TC_BIN" "$M11" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M12="$MOCKS/mock_d11b_exec"
make_mock "$M12" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_d11b\"}\n{\"type\":\"turn.completed\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_12
status=PASS
exit_code=0
BEGIN_LOG
ok
END_LOG
BEGIN_RETURN_PATCH
diff --git a/si/run.sh b/si/run.sh
new file mode 100755
--- /dev/null
+++ b/si/run.sh
@@ -0,0 +1 @@
+#!/bin/sh
END_RETURN_PATCH
RES
"
admit_contract "tc_ad_12" "n_ad_12"
expect_rc 75 "T12 (Reg D11b): executable 100755 return patch rejected into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_12" "$TC_BIN" "$M12" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M13="$MOCKS/mock_d16_spaced"
make_mock "$M13" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\": \"thread.started\", \"thread_id\": \"thr_d16_spaced\"}\n{\"type\": \"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_13\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nspaced_json_ok=1\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_13" "n_ad_13"
expect_rc 0 "T13 (Reg D16): valid spaced JSONL accepted cleanly" \
  "$AD_A64" dispatch "$STORE" "tc_ad_13" "$TC_BIN" "$M13" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^thread_id=thr_d16_spaced$' "$STORE/dispatches/tc_ad_13.omtd" \
  && pass "T13 (Reg D16): spaced JSONL thread_id extracted cleanly" \
  || fail "T13 (Reg D16): missing thread_id in .omtd"

M14="$MOCKS/mock_d17_no_thr"
make_mock "$M14" "
cat >/dev/null
out=''
while [ \$# -gt 0 ]; do
  if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi
done
printf '{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_14\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_14" "n_ad_14"
expect_rc 75 "T14 (Reg D17): missing thread.started fails closed into UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_14" "$TC_BIN" "$M14" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

# 15. T15..T21: Adversarial ordering, duplicate, depth-cap, and return-patch regressions (E7, O4..O6, P4, P7)
DEEP64="$(awk 'BEGIN{for(i=0;i<64;i++) printf "{\"a\":"; printf "1"; for(i=0;i<64;i++) printf "}"}')"
M15="$MOCKS/mock_e7_64"
make_mock "$M15" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_e7_64\"}\n{\"type\":\"item.completed\",\"item\":%s}\n{\"type\":\"turn.completed\"}\n' '$DEEP64'
printf 'OMTCR_RESULT_V1\nid=tc_ad_15\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_15" "n_ad_15"
expect_rc 0 "T15 (Reg E7): 64-level nested JSON payload accepted under 128-level cap" \
  "$AD_A64" dispatch "$STORE" "tc_ad_15" "$TC_BIN" "$M15" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

DEEP130="$(awk 'BEGIN{for(i=0;i<130;i++) printf "{\"a\":"; printf "1"; for(i=0;i<130;i++) printf "}"}')"
M15B="$MOCKS/mock_e7_130"
make_mock "$M15B" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"thr_e7_130\"}\n{\"type\":\"item.completed\",\"item\":%s}\n{\"type\":\"turn.completed\"}\n' '$DEEP130'
printf 'OMTCR_RESULT_V1\nid=tc_ad_15b\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_15b" "n_ad_15b"
expect_rc 75 "T15b (Depth Cap): 130-level nested JSON exceeds 128-level hard cap cleanly -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_15b" "$TC_BIN" "$M15B" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M16="$MOCKS/mock_o4_order"
make_mock "$M16" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"turn.completed\"}\n{\"type\":\"thread.started\",\"thread_id\":\"thr_o4\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_16\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_16" "n_ad_16"
expect_rc 75 "T16 (Reg O4): turn.completed before thread.started rejected -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_16" "$TC_BIN" "$M16" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M17="$MOCKS/mock_o5_dup_thr"
make_mock "$M17" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_a\"}\n{\"type\":\"thread.started\",\"thread_id\":\"t_b\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_17\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_17" "n_ad_17"
expect_rc 75 "T17 (Reg O5): duplicate thread.started with different ID rejected -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_17" "$TC_BIN" "$M17" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M18="$MOCKS/mock_o6_dup_turn"
make_mock "$M18" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_o6\"}\n{\"type\":\"turn.completed\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_18\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
admit_contract "tc_ad_18" "n_ad_18"
expect_rc 75 "T18 (Reg O6): duplicate turn.completed rejected -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_18" "$TC_BIN" "$M18" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M19="$MOCKS/mock_p4_del_exec"
make_mock "$M19" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_p4\"}\n{\"type\":\"turn.completed\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_19
status=PASS
exit_code=0
BEGIN_LOG
ok
END_LOG
BEGIN_RETURN_PATCH
diff --git a/si/a.sh b/si/a.sh
deleted file mode 100755
--- a/si/a.sh
+++ /dev/null
@@ -1 +0,0 @@
-a
END_RETURN_PATCH
RES
"
admit_contract "tc_ad_19" "n_ad_19"
expect_rc 75 "T19 (Reg P4): deleted file mode 100755 return patch rejected -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_19" "$TC_BIN" "$M19" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

M20="$MOCKS/mock_p7_dup_diff"
make_mock "$M20" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_p7\"}\n{\"type\":\"turn.completed\"}\n'
cat > \"\$out\" <<'RES'
OMTCR_RESULT_V1
id=tc_ad_20
status=PASS
exit_code=0
BEGIN_LOG
ok
END_LOG
BEGIN_RETURN_PATCH
diff --git a/si/mod.om b/si/mod.om
--- a/si/mod.om
+++ b/si/mod.om
@@ -1 +1 @@
-a
+b
diff --git a/si/mod.om b/si/mod.om
--- a/si/mod.om
+++ b/si/mod.om
@@ -1 +1 @@
-b
+c
END_RETURN_PATCH
RES
"
admit_contract "tc_ad_20" "n_ad_20"
expect_rc 75 "T20 (Reg P7): duplicate diff --git entry for same file rejected -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_20" "$TC_BIN" "$M20" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

# T21: BLOCKED_OPERATOR with empty BEGIN_RETURN_PATCH/END_RETURN_PATCH (no trailing LF)
M21="$MOCKS/mock_blocked_empty_ret"
make_mock "$M21" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_blk_empty\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_21\nstatus=BLOCKED_OPERATOR\nexit_code=1\nBEGIN_LOG\nRead-only file system\nEND_LOG\nBEGIN_RETURN_PATCH\nEND_RETURN_PATCH' > \"\$out\"
"
admit_contract "tc_ad_21" "n_ad_21"
expect_rc 0 "T21: BLOCKED_OPERATOR with empty return-patch block (no trailing LF) preserved" \
  "$AD_A64" dispatch "$STORE" "tc_ad_21" "$TC_BIN" "$M21" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^status=BLOCKED_OPERATOR$' "$STORE/results/tc_ad_21.omtr" \
  && grep -q '^return_patch_sha256=none$' "$STORE/results/tc_ad_21.omtr" \
  && pass "T21: receipt preserves BLOCKED_OPERATOR and return_patch_sha256=none" \
  || fail "T21: unexpected receipt contents"

# T22: Negative control — non-empty blank line inside BEGIN_RETURN_PATCH still fails closed
M22="$MOCKS/mock_blank_line_ret"
make_mock "$M22" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_blank_ret\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_22\nstatus=BLOCKED_OPERATOR\nexit_code=1\nBEGIN_LOG\nRead-only file system\nEND_LOG\nBEGIN_RETURN_PATCH\n\nEND_RETURN_PATCH\n' > \"\$out\"
"
admit_contract "tc_ad_22" "n_ad_22"
expect_rc 75 "T22: non-empty blank line inside return-patch block rejected -> UNCERTAIN" \
  "$AD_A64" dispatch "$STORE" "tc_ad_22" "$TC_BIN" "$M22" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"

# T23: PASS with empty BEGIN_RETURN_PATCH/END_RETURN_PATCH treated as no return patch
M23="$MOCKS/mock_pass_empty_ret"
make_mock "$M23" "
cat >/dev/null
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_pass_empty\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_23\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\nBEGIN_RETURN_PATCH\nEND_RETURN_PATCH\n' > \"\$out\"
"
admit_contract "tc_ad_23" "n_ad_23"
expect_rc 0 "T23: PASS with empty return-patch block treated as no return patch" \
  "$AD_A64" dispatch "$STORE" "tc_ad_23" "$TC_BIN" "$M23" "env_test" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^return_patch_sha256=none$' "$STORE/results/tc_ad_23.omtr" \
  && pass "T23: receipt records return_patch_sha256=none" \
  || fail "T23: unexpected return_patch_sha256"

# T24: Full composite configId (<uuid>~asenvcfg_<hex>) + gate_cmd prompt + --skip-git-repo-check
M24="$MOCKS/mock_composite_env"
M24_ARGS="$TMP_ROOT/m24_args.txt"
M24_STDIN="$TMP_ROOT/m24_stdin.txt"
make_mock "$M24" "
printf '%s\n' \"\$*\" > '$M24_ARGS'
cat > '$M24_STDIN'
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_comp_24\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_24\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
COMP_ENV="0ef39429-eadd-4a45-a397-c7bca7981d4f~asenvcfg_624836fc94548191a6261b505f991333"
admit_contract "tc_ad_24" "n_ad_24"
expect_rc 0 "T24: full composite configId with tilde accepted" \
  "$AD_A64" dispatch "$STORE" "tc_ad_24" "$TC_BIN" "$M24" "$COMP_ENV" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q "^exec --cloud --env ${COMP_ENV} --skip-git-repo-check --json -o .* -$" "$M24_ARGS" \
  && pass "T24: composite --env and --skip-git-repo-check passed verbatim" \
  || fail "T24: unexpected argv: $(cat "$M24_ARGS")"
grep -q '^gate_cmd=sh seed/challenge/test-seed-x86.sh$' "$M24_STDIN" \
  && pass "T24: prompt maps test-seed-x86 to exact allowlisted gate_cmd" \
  || fail "T24: prompt missing gate_cmd"

# T25: Negative control — newline/control-char env_id rejected fail-closed BEFORE dispatch claim
M25_CALLED="$TMP_ROOT/m25_called"
M25="$MOCKS/mock_env_inj"
make_mock "$M25" "touch '$M25_CALLED'; exit 0"
admit_contract "tc_ad_25" "n_ad_25"
BAD_ENV="$(printf 'env_bad\ninjected=1')"
expect_rc 61 "T25: env_id with newline rejected fail-closed (rc=61)" \
  "$AD_A64" dispatch "$STORE" "tc_ad_25" "$TC_BIN" "$M25" "$BAD_ENV" "$KEYS/cloud-x86.seed" "$PUBS"
[ ! -f "$M25_CALLED" ] && [ ! -f "$STORE/dispatches/tc_ad_25.omtd" ] \
  && pass "T25: rejected env_id neither claimed .omtd nor invoked exec_bin" \
  || fail "T25: rejected env_id leaked side effect"

# T26: Negative control — leading-dash env_id (CLI option injection) rejected fail-closed (rc=61)
M26_CALLED="$TMP_ROOT/m26_called"
M26="$MOCKS/mock_env_dash"
make_mock "$M26" "touch '$M26_CALLED'; exit 0"
admit_contract "tc_ad_26" "n_ad_26"
expect_rc 61 "T26a: leading-dash env_id (--sandbox) rejected fail-closed (rc=61)" \
  "$AD_A64" dispatch "$STORE" "tc_ad_26" "$TC_BIN" "$M26" "--sandbox" "$KEYS/cloud-x86.seed" "$PUBS"
expect_rc 61 "T26b: leading-dash env_id (-o) rejected fail-closed (rc=61)" \
  "$AD_A64" dispatch "$STORE" "tc_ad_26" "$TC_BIN" "$M26" "-o" "$KEYS/cloud-x86.seed" "$PUBS"
[ ! -f "$M26_CALLED" ] && [ ! -f "$STORE/dispatches/tc_ad_26.omtd" ] \
  && pass "T26c: rejected leading-dash env_id neither claimed .omtd nor invoked exec_bin" \
  || fail "T26c: rejected leading-dash env_id leaked side effect"

# T27: Negative control — malformed tilde / leading-underscore env_ids rejected fail-closed (rc=61)
M27_CALLED="$TMP_ROOT/m27_called"
M27="$MOCKS/mock_env_tilde"
make_mock "$M27" "touch '$M27_CALLED'; exit 0"
admit_contract "tc_ad_27" "n_ad_27"
for bad_env in "~bad" "abc~" "a~b~c" "a~-b" "_bad"; do
  expect_rc 61 "T27: malformed env_id ($bad_env) rejected fail-closed (rc=61)" \
    "$AD_A64" dispatch "$STORE" "tc_ad_27" "$TC_BIN" "$M27" "$bad_env" "$KEYS/cloud-x86.seed" "$PUBS"
done
[ ! -f "$M27_CALLED" ] && [ ! -f "$STORE/dispatches/tc_ad_27.omtd" ] \
  && pass "T27: malformed tilde/underscore env_ids neither claimed .omtd nor invoked exec_bin" \
  || fail "T27: malformed env_id leaked side effect"

# T28: omc-x86-smoke maps to real supported flag (--agent, not unsupported --version)
M28="$MOCKS/mock_x86_smoke"
M28_STDIN="$TMP_ROOT/m28_stdin.txt"
make_mock "$M28" "
cat > '$M28_STDIN'
out=''; while [ \$# -gt 0 ]; do if [ \"\$1\" = '-o' ]; then out=\"\$2\"; shift 2; else shift; fi; done
printf '{\"type\":\"thread.started\",\"thread_id\":\"t_smoke_28\"}\n{\"type\":\"turn.completed\"}\n'
printf 'OMTCR_RESULT_V1\nid=tc_ad_28\nstatus=PASS\nexit_code=0\nBEGIN_LOG\nok\nEND_LOG\n' > \"\$out\"
"
C28="$TMP_ROOT/tc_ad_28.omtc"
"$TC_BIN" sign-contract "$C28" "$KEYS/spark.seed" "tc_ad_28" "spark" "cloud-x86" "omc-x86-smoke" "$BASE_SHA" "$PATCH" "$NOW_TS" "n_ad_28" >/dev/null
"$TC_BIN" submit "$STORE" "$C28" "$PATCH" "$PUBS" "$NOW_TS" >/dev/null
expect_rc 0 "T28a: omc-x86-smoke dispatch succeeds" \
  "$AD_A64" dispatch "$STORE" "tc_ad_28" "$TC_BIN" "$M28" "$COMP_ENV" "$KEYS/cloud-x86.seed" "$PUBS"
grep -q '^gate_cmd=seed/out/omc-x86_64 --agent$' "$M28_STDIN" \
  && ! grep -q -- '--version' "$M28_STDIN" \
  && pass "T28b: omc-x86-smoke maps to supported gate_cmd=seed/out/omc-x86_64 --agent" \
  || fail "T28b: unexpected omc-x86-smoke gate_cmd: $(grep '^gate_cmd=' "$M28_STDIN" || true)"
"$OMC" --agent >/dev/null 2>&1 \
  && ! "$OMC" --version >/dev/null 2>&1 \
  && pass "T28c: live omc binary confirms --agent exits 0 and --version fails" \
  || fail "T28c: live omc --agent/--version expectation mismatch"

git -C "$REPO" worktree remove --force "$SPARK_WT"

printf '\nOMEGA_TC_CLOUD_ADAPTER_SUITE PASS checks=%s fails=%s\n' "$PASS_CNT" "$FAIL_CNT"
