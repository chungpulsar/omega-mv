#!/bin/sh
# SPDX-License-Identifier: MIT
# Positive and negative gate for AEGIS/Interplane state protection in si/harness/om/execution_guard.om.
set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)"
OMC="${OMC:-$REPO_ROOT/seed/out/omc}"
INSPECTOR="${INSPECTOR:-$HOME/.local/bin/omega-inspector}"
TDIR="$(mktemp -d "${TMPDIR:-/tmp}/test-exec-guard-aegis.XXXXXX")"
trap 'rm -rf "$TDIR"' EXIT HUP INT TERM

fail() { echo "FAIL: $1" >&2; exit 1; }

echo "=== [1/4] omega-inspector strict scan on execution_guard.om and execution_guard_macos.om ==="
if [ -x "$INSPECTOR" ]; then
  for src in si/harness/om/execution_guard.om si/harness/om/execution_guard_macos.om; do
    "$INSPECTOR" scan --strict --json "$REPO_ROOT/$src" > "$TDIR/insp.json"
    grep -q '"verdict":"CLEAN"' "$TDIR/insp.json" || fail "inspector non-CLEAN on $src: $(cat "$TDIR/insp.json")"
    grep -q '"reg_over":0' "$TDIR/insp.json" || fail "inspector reg_over!=0 on $src: $(cat "$TDIR/insp.json")"
    grep -q '"call_cycles":0' "$TDIR/insp.json" || fail "inspector call_cycles!=0 on $src: $(cat "$TDIR/insp.json")"
    echo "PASS: $src $(cat "$TDIR/insp.json")"
  done
else
  echo "SKIP: inspector binary absent at $INSPECTOR"
fi

echo "=== [2/4] compile execution_guard.om ==="
"$OMC" < "$REPO_ROOT/si/harness/om/execution_guard.om" > "$TDIR/execution_guard"
chmod +x "$TDIR/execution_guard"

run_cmd_check() {
  cmd="$1"
  expect="$2"
  label="$3"
  out="$(printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"%s"}}}\n' "$cmd" | "$TDIR/execution_guard")"
  case "$expect" in
    DENY)
      echo "$out" | grep -q '"decision":"deny"' || fail "$label expected deny got: $out"
      echo "$out" | grep -q 'AEGIS STATE GUARD' || fail "$label expected AEGIS STATE GUARD reason got: $out"
      ;;
    ALLOW)
      echo "$out" | grep -q '"decision":"allow"' || fail "$label expected allow got: $out"
      ;;
  esac
}

echo "=== [3/4] positive block controls (8 destructive commands on AEGIS/Interplane state) ==="
run_cmd_check "rm -rf ~/.local/state/interplane-rollout/20261220" DENY "rm rollout"
run_cmd_check "/bin/rm -rf ~/interplane-store-owner" DENY "rm store owner"
run_cmd_check "rmdir ~/.local/state/aegis-rejections/old" DENY "rmdir rejections"
run_cmd_check "mv ~/.local/state/interplane-rollout/20261220 /tmp/backup" DENY "mv rollout"
run_cmd_check "unlink ~/.local/state/interplane-rollout/20261220/network/routes/omega-mv/engine" DENY "unlink route key"
run_cmd_check "find ~/.local/state/interplane-rollout -delete" DENY "find -delete rollout"
run_cmd_check "rsync -a --delete /tmp/empty/ ~/.local/state/interplane-rollout/20261220/" DENY "rsync --delete rollout"
run_cmd_check "RM -RF ~/.LOCAL/STATE/INTERPLANE-ROLLOUT/20261220" DENY "uppercase RM rollout"
echo "PASS: positive block controls 8/8"

echo "=== [4/4] negative allow controls (7 safe read-only or unrelated commands) ==="
run_cmd_check "ls ~/.local/state/interplane-rollout/20261220" ALLOW "ls rollout"
run_cmd_check "ls -la ~/.local/state/interplane-rollout/20261220/network/routes/omega-mv" ALLOW "ls route omega-mv (must not false-match mv)"
run_cmd_check "tail -n 4 ~/interplane-store-owner/projects/omega-mv/chain.tsv" ALLOW "tail chain.tsv in omega-mv"
run_cmd_check "cat ~/.local/state/aegis-rejections/latest.log" ALLOW "cat rejections"
run_cmd_check "rm -rf /tmp/foo" ALLOW "rm /tmp/foo"
run_cmd_check "mv /tmp/foo /tmp/bar" ALLOW "mv /tmp"
run_cmd_check "find /tmp/foo -delete" ALLOW "find -delete /tmp"
echo "PASS: negative allow controls 7/7"

echo "EXECUTION_GUARD_AEGIS_GATE PASS (block=8/8 allow=7/7)"
