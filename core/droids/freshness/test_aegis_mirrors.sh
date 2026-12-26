#!/bin/sh
# SPDX-License-Identifier: MIT
# Positive and negative gate for core/droids/freshness/aegis_mirrors.om
# Verifies omega-inspector strict CLEAN, test_common.om, route-held DRIFT detection,
# explicit --route-enabled overrides, pending-dir derivation, aegis verify precedence,
# and --skip-aegis behavior.
set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)"
OMC="${OMC:-$REPO_ROOT/seed/out/omc}"
INSPECTOR="${INSPECTOR:-$HOME/.local/bin/omega-inspector}"
TDIR="$(mktemp -d "${TMPDIR:-/tmp}/test-aegis-mirrors.XXXXXX")"
trap 'rm -rf "$TDIR"' EXIT HUP INT TERM

fail() { echo "FAIL: $1" >&2; exit 1; }

echo "=== [1/4] omega-inspector strict scan on aegis_mirrors.om ==="
if [ -x "$INSPECTOR" ]; then
  "$INSPECTOR" scan --strict --json "$REPO_ROOT/core/droids/freshness/aegis_mirrors.om" > "$TDIR/insp.json"
  grep -q '"verdict":"CLEAN"' "$TDIR/insp.json" || fail "inspector non-CLEAN: $(cat "$TDIR/insp.json")"
  grep -q '"reg_over":0' "$TDIR/insp.json" || fail "inspector reg_over!=0: $(cat "$TDIR/insp.json")"
  grep -q '"call_cycles":0' "$TDIR/insp.json" || fail "inspector call_cycles!=0: $(cat "$TDIR/insp.json")"
  echo "PASS: inspector $(cat "$TDIR/insp.json")"
else
  echo "SKIP: inspector binary absent at $INSPECTOR"
fi

echo "=== [2/4] compile freshness_test_common and droid_aegis_mirrors ==="
cat \
  "$REPO_ROOT/si/directives/om2.om" \
  "$REPO_ROOT/seed/ng/sha256.om" \
  "$REPO_ROOT/core/droids/freshness/common.om" \
  "$REPO_ROOT/core/droids/freshness/test_common.om" \
  | "$OMC" > "$TDIR/test_common"
chmod +x "$TDIR/test_common"
"$TDIR/test_common" | grep -q "^FRESHNESS_COMMON_TEST PASS$" || fail "test_common failed"

cat \
  "$REPO_ROOT/si/directives/om2.om" \
  "$REPO_ROOT/seed/ng/sha256.om" \
  "$REPO_ROOT/core/droids/freshness/common.om" \
  "$REPO_ROOT/core/droids/freshness/ops.om" \
  "$REPO_ROOT/core/droids/freshness/aegis_mirrors.om" \
  | "$OMC" > "$TDIR/droid-aegis-mirrors"
chmod +x "$TDIR/droid-aegis-mirrors"
echo "PASS: compiled test_common and droid-aegis-mirrors"

echo "=== [3/4] isolated fixture checks (held, enabled, overrides, trailing slash, aegis fail, skip-aegis) ==="
STATE="$TDIR/state"
ROUTE="$TDIR/routes/omega-mv"
PEND="$ROUTE/pending"
mkdir -p "$STATE" "$PEND"
printf "p1\n" > "$PEND/item1"
printf "p2\n" > "$PEND/item2"

cat > "$TDIR/mirrors.tsv" << 'EOF'
repo	interplane_bare	interplane_url	github_url	mode
omega-compiler	~/git/omega-mv.git	https://interplane.io/drakestapleton/omega-mv	https://github.com/drakestapleton/omega-compiler.git	STANDALONE_SYNC
EOF

cat > "$TDIR/aegis-ok" << 'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TDIR/aegis-fail" << 'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$TDIR/aegis-ok" "$TDIR/aegis-fail"

# Case 1: derived route enabled missing -> DRIFT omv_route_held rc=10
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 10 ] || fail "Case 1 (route held) expected rc=10 got $RC"
grep -q "	DRIFT	omv_route_held	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 1 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 2: derived route enabled present (0-byte file, 0600) -> CURRENT rc=0
: > "$ROUTE/enabled"
chmod 600 "$ROUTE/enabled"
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 0 ] || fail "Case 2 (route enabled) expected rc=0 got $RC"
grep -q "	CURRENT	auto=0 synced=0 lag=0 standalone=1 pending=2 dry=1	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 2 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 3: explicit --route-enabled missing overrides present sibling enabled -> DRIFT omv_route_held rc=10
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --route-enabled "$TDIR/no-such-enabled" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 10 ] || fail "Case 3 (explicit missing route-enabled) expected rc=10 got $RC"
grep -q "	DRIFT	omv_route_held	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 3 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 4: explicit --route-enabled present overrides missing sibling enabled -> CURRENT rc=0
rm -f "$ROUTE/enabled"
: > "$TDIR/custom-enabled"
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --route-enabled "$TDIR/custom-enabled" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 0 ] || fail "Case 4 (explicit present route-enabled) expected rc=0 got $RC"
grep -q "	CURRENT	auto=0 synced=0 lag=0 standalone=1 pending=2 dry=1	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 4 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 5: --pending with trailing slash derives sibling enabled cleanly
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND/" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 10 ] || fail "Case 5a (trailing slash held) expected rc=10 got $RC"
grep -q "	DRIFT	omv_route_held	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 5a TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"
: > "$ROUTE/enabled"
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND/" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 0 ] || fail "Case 5b (trailing slash enabled) expected rc=0 got $RC"
grep -q "	CURRENT	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 5b TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 6: aegis verify failure takes precedence over enabled route -> DRIFT aegis_verify_fail rc=10
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --aegis-bin "$TDIR/aegis-fail" || RC=$?
[ "$RC" -eq 10 ] || fail "Case 6 (aegis verify fail) expected rc=10 got $RC"
grep -q "	DRIFT	aegis_verify_fail	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 6 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 7: --skip-aegis bypasses both aegis verify and route enabled -> CURRENT rc=0
rm -f "$ROUTE/enabled"
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --skip-aegis --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --aegis-bin "$TDIR/aegis-fail" || RC=$?
[ "$RC" -eq 0 ] || fail "Case 7 (--skip-aegis) expected rc=0 got $RC"
grep -q "	CURRENT	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 7 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

# Case 8: slashless relative --pending (no '/' in path, exercises slash==0 without trap) -> DRIFT omv_route_held rc=10
RC=0
(cd "$TDIR" && "$TDIR/droid-aegis-mirrors" --dry-run --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "relpend" --aegis-bin "$TDIR/aegis-ok") || RC=$?
[ "$RC" -eq 10 ] || fail "Case 8 (slashless pending held) expected rc=10 got $RC"
grep -q "	DRIFT	omv_route_held	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 8 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

echo "PASS: isolated fixture checks 8/8"

echo "=== [4/4] unauthorized mirror check still enforced when enabled ==="
: > "$ROUTE/enabled"
RC=0
"$TDIR/droid-aegis-mirrors" --dry-run --test-unauth --state "$STATE" --mirrors "$TDIR/mirrors.tsv" \
  --pending "$PEND" --aegis-bin "$TDIR/aegis-ok" || RC=$?
[ "$RC" -eq 10 ] || fail "Case 9 (--test-unauth) expected rc=10 got $RC"
grep -q "	DRIFT	refused_unauth_mirror	" "$STATE/aegis-mirrors.tsv" \
  || fail "Case 9 TSV mismatch: $(cat "$STATE/aegis-mirrors.tsv")"

echo "AEGIS_MIRRORS_GATE PASS (9/9)"
