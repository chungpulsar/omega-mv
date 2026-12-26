#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Gate for tools/bazinga-coord/bazinga_claim.om and live Bazinga coordination on 127.0.0.1:8850.

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
OMC="${OMC:-$REPO_ROOT/seed/out/omc}"
ZINGA="${ZINGA:-/home/drakestapleton/.local/bin/zinga}"
BAZINGA_STORE="${BAZINGA_STORE:-/home/drakestapleton/.local/state/bazinga-coord/store}"
BAZINGA_PORT="${BAZINGA_PORT:-8850}"
SRC="$SCRIPT_DIR/bazinga_claim.om"

TMP_DIR=$(mktemp -d /tmp/bazinga-coord-gate.XXXXXX)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "[1/5] Compile bazinga_claim.om twice (2x byte-identical check)..."
timeout --kill-after=10s 60s "$OMC" --mode om2 --out "$TMP_DIR/claim1" < "$SRC"
timeout --kill-after=10s 60s "$OMC" --mode om2 --out "$TMP_DIR/claim2" < "$SRC"
chmod +x "$TMP_DIR/claim1" "$TMP_DIR/claim2"
H1=$(sha256sum "$TMP_DIR/claim1" | awk '{print $1}')
H2=$(sha256sum "$TMP_DIR/claim2" | awk '{print $1}')
if [ "$H1" != "$H2" ]; then
    echo "FAIL: non-deterministic omc output: $H1 != $H2"
    exit 1
fi
echo "PASS: 2x byte-identical sha256=$H1"

if command -v omega-inspector >/dev/null 2>&1; then
    echo "[1b/5] Run omega-inspector --strict..."
    timeout --kill-after=10s 60s omega-inspector --strict "$SRC" || {
        echo "FAIL: omega-inspector --strict failed"
        exit 1
    }
    echo "PASS: omega-inspector --strict"
else
    echo "[1b/5] SKIP: omega-inspector not installed"
fi

run_functional_suite() {
    BIN="$1"
    LEDGER="$2"
    rm -f "$LEDGER"

    # Empty check should be clear (rc=0)
    OUT=$("$BIN" check "$LEDGER" omega-mv bazinga-coord)
    echo "$OUT" | grep -q "^CLAIM_CLEAR" || { echo "FAIL: expected CLAIM_CLEAR, got: $OUT"; return 1; }

    # First claim should succeed (rc=0)
    OUT=$("$BIN" claim "$LEDGER" omega-mv bazinga-coord codex/lane-a codex 2026-12-26T17:40:00Z)
    echo "$OUT" | grep -q "^CLAIM_OK" || { echo "FAIL: expected CLAIM_OK, got: $OUT"; return 1; }

    # Duplicate check must conflict (rc=10)
    set +e
    OUT=$("$BIN" check "$LEDGER" omega-mv bazinga-coord)
    RC=$?
    set -e
    if [ "$RC" -ne 10 ]; then
        echo "FAIL: expected check conflict rc=10, got rc=$RC out=$OUT"
        return 1
    fi
    echo "$OUT" | grep -q "^CLAIM_CONFLICT" || { echo "FAIL: expected CLAIM_CONFLICT, got: $OUT"; return 1; }
    echo "$OUT" | grep -q "codex/lane-a" || { echo "FAIL: conflict output missing holder branch: $OUT"; return 1; }

    # Duplicate claim must also conflict (rc=10)
    set +e
    OUT=$("$BIN" claim "$LEDGER" omega-mv bazinga-coord agy/lane-b agy 2026-12-26T17:41:00Z)
    RC=$?
    set -e
    if [ "$RC" -ne 10 ]; then
        echo "FAIL: expected claim conflict rc=10, got rc=$RC out=$OUT"
        return 1
    fi

    # Non-overlapping subsystem must succeed (rc=0)
    OUT=$("$BIN" claim "$LEDGER" omega-mv gpu-tile agy/lane-c agy 2026-12-26T17:41:30Z)
    echo "$OUT" | grep -q "^CLAIM_OK" || { echo "FAIL: non-overlapping claim failed: $OUT"; return 1; }

    # List must show both active rows
    LIST_OUT=$("$BIN" list "$LEDGER")
    echo "$LIST_OUT" | grep -q "bazinga-coord" || { echo "FAIL: list missing bazinga-coord"; return 1; }
    echo "$LIST_OUT" | grep -q "gpu-tile" || { echo "FAIL: list missing gpu-tile"; return 1; }

    # Release wrong branch must miss (rc=11)
    set +e
    OUT=$("$BIN" release "$LEDGER" omega-mv bazinga-coord wrong/branch 2026-12-26T17:42:00Z)
    RC=$?
    set -e
    if [ "$RC" -ne 11 ]; then
        echo "FAIL: expected release miss rc=11, got rc=$RC out=$OUT"
        return 1
    fi

    # Release right branch must succeed (rc=0)
    OUT=$("$BIN" release "$LEDGER" omega-mv bazinga-coord codex/lane-a 2026-12-26T17:42:00Z)
    echo "$OUT" | grep -q "^RELEASE_OK" || { echo "FAIL: expected RELEASE_OK, got: $OUT"; return 1; }

    # Check released subsystem must now be clear (rc=0)
    OUT=$("$BIN" check "$LEDGER" omega-mv bazinga-coord)
    echo "$OUT" | grep -q "^CLAIM_CLEAR" || { echo "FAIL: expected CLAIM_CLEAR after release, got: $OUT"; return 1; }

    # Unrelated active subsystem must STILL conflict (rc=10)
    set +e
    OUT=$("$BIN" check "$LEDGER" omega-mv gpu-tile)
    RC=$?
    set -e
    if [ "$RC" -ne 10 ]; then
        echo "FAIL: expected gpu-tile still active rc=10, got rc=$RC out=$OUT"
        return 1
    fi
    return 0
}

echo "[2/5] Functional suite (claim -> check conflict -> list -> release -> check clear)..."
run_functional_suite "$TMP_DIR/claim1" "$TMP_DIR/ledger.tsv"
echo "PASS: functional suite"

echo "[3/5] Verify live Bazinga store & sync against 127.0.0.1:$BAZINGA_PORT..."
if [ ! -d "$BAZINGA_STORE" ]; then
    echo "FAIL: Bazinga store missing: $BAZINGA_STORE"
    exit 1
fi
timeout --kill-after=10s 30s "$ZINGA" verify "$BAZINGA_STORE"
mkdir -p "$TMP_DIR/cli/blobs"
cp "$BAZINGA_STORE/zinga.seg" "$TMP_DIR/cli/zinga.seg"
timeout --kill-after=10s 30s "$ZINGA" sync "$TMP_DIR/cli" 127.0.0.1 "$BAZINGA_PORT"
timeout --kill-after=10s 30s "$ZINGA" verify "$TMP_DIR/cli"
echo "PASS: live zinga verify + sync round-trip"

echo "[4/5] Mutation self-checks (>= 2 mutants)..."
# Mutant 1: disable active conflict check (always return false in find_active_conflict_to_obuf)
sed 's/if and row_is_active row_matches_target/if false/' "$SRC" > "$TMP_DIR/mut1.om"
if diff -q "$SRC" "$TMP_DIR/mut1.om" >/dev/null 2>&1; then
    echo "FAIL: mutant 1 substitution did not alter source"
    exit 1
fi
timeout --kill-after=10s 60s "$OMC" --mode om2 --out "$TMP_DIR/mut1" < "$TMP_DIR/mut1.om"
chmod +x "$TMP_DIR/mut1"
if run_functional_suite "$TMP_DIR/mut1" "$TMP_DIR/mut1.tsv" >/dev/null 2>&1; then
    echo "FAIL: mutant 1 (conflict check disabled) survived!"
    exit 1
fi
echo "PASS: mutant 1 killed (conflict check disabled)"

# Mutant 2: corrupt release branch matching (release matches any branch for repo+subsystem)
sed 's/if and row_is_active and row_matches_target row_matches_branch/if and row_is_active row_matches_target/' "$SRC" > "$TMP_DIR/mut2.om"
if diff -q "$SRC" "$TMP_DIR/mut2.om" >/dev/null 2>&1; then
    echo "FAIL: mutant 2 substitution did not alter source"
    exit 1
fi
timeout --kill-after=10s 60s "$OMC" --mode om2 --out "$TMP_DIR/mut2" < "$TMP_DIR/mut2.om"
chmod +x "$TMP_DIR/mut2"
if run_functional_suite "$TMP_DIR/mut2" "$TMP_DIR/mut2.tsv" >/dev/null 2>&1; then
    echo "FAIL: mutant 2 (release branch match removed) survived!"
    exit 1
fi
echo "PASS: mutant 2 killed (release branch match removed)"

echo "[5/5] Summary: BAZINGA_COORD_GATE_PASS sha256=$H1 mutants_killed=2/2"
