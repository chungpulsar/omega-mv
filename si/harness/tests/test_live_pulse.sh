#!/bin/sh
# Pure POSIX sh test gate for om/live_pulse.om.
set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$REPO_ROOT/om/live_pulse.om"
OMC="${OMC:-$HOME/.local/bin/omc}"
INSPECTOR="${OMEGA_INSPECTOR:-$HOME/.local/bin/omega-inspector}"
WANT_OMC_SHA="$(awk '$1=="omc_a64_sha256"{print $2}' "$REPO_ROOT/../release/CURRENT.tsv")"

TMPDIR_TEST="$(mktemp -d "${TMPDIR:-/tmp}/test-live-pulse.XXXXXX")"
STATE_DIR="$HOME/.local/state/omega-live-pulse"
TEST_CID1="test_lp_dedupe_a_$$"
TEST_CID2="test_lp_dedupe_b_$$"

MOCK_PID=""

cleanup() {
    if [ -n "${MOCK_PID:-}" ]; then
        kill "$MOCK_PID" 2>/dev/null || true
    fi
    rm -rf "$TMPDIR_TEST"
    rm -f "$STATE_DIR/seen_$TEST_CID1" "$STATE_DIR/seen_$TEST_CID2"
}
trap cleanup EXIT HUP INT TERM

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

echo "=== [1/17] Verify pinned omc SHA-256 ==="
GOT_OMC_SHA="$(sha256sum "$OMC" | cut -d' ' -f1)"
[ "$GOT_OMC_SHA" = "$WANT_OMC_SHA" ] || fail "omc sha256 mismatch: got=$GOT_OMC_SHA want=$WANT_OMC_SHA"
echo "PASS: pinned omc sha256=$GOT_OMC_SHA"

echo "=== [2/17] omega-inspector scan --strict ==="
INSP_JSON="$(timeout --kill-after=10s 60s "$INSPECTOR" scan --strict --json "$SRC")"
echo "$INSP_JSON"
echo "$INSP_JSON" | jq -e '
  .rc == 0 and
  .verdict == "CLEAN" and
  .reg_over == 0 and
  .decl_after_fn == 0 and
  .eager_bounds == 0 and
  .err16_syntax == 0 and
  .call_cycles == 0 and
  .unbounded_while == 0 and
  .nested_new == 0
' >/dev/null || fail "omega-inspector --strict failed"
echo "PASS: omega-inspector --strict CLEAN"

echo "=== [3/17] Compile om/live_pulse.om via pinned omc ==="
BIN="$TMPDIR_TEST/omega-live-pulse"
timeout --kill-after=10s 60s "$OMC" < "$SRC" > "$BIN" || fail "omc compilation failed"
chmod +x "$BIN"
echo "PASS: compiled $BIN ($(wc -c < "$BIN") bytes)"

echo "=== [4/17] POS-1: --raw speed, compact size (<= 1200B), and math breadcrumbs ==="
T0="$(date +%s%3N)"
RAW_OUT="$TMPDIR_TEST/raw.txt"
timeout --kill-after=10s 30s "$BIN" --raw > "$RAW_OUT" || fail "--raw non-zero exit"
T1="$(date +%s%3N)"
ELAPSED_MS=$((T1 - T0))
RAW_BYTES="$(wc -c < "$RAW_OUT")"
[ "$ELAPSED_MS" -lt 200 ] || fail "--raw too slow: ${ELAPSED_MS}ms >= 200ms"
[ "$RAW_BYTES" -le 1200 ] || fail "--raw too large: ${RAW_BYTES}B > 1200B"
[ "$RAW_BYTES" -gt 200 ] || fail "--raw unexpectedly short: ${RAW_BYTES}B"
grep -qE 'belief_hash=0x[0-9a-f]{16}' "$RAW_OUT" || fail "--raw missing FNV-64 belief_hash"
grep -qE 'root=0x[0-9a-f]{16}' "$RAW_OUT" || fail "--raw missing FNV-64 repo root"
grep -qE 'bare_mask=0x[0-9a-f]{2}' "$RAW_OUT" || fail "--raw missing bare_mask"
grep -qE 'port_mask=0x[0-9a-f]' "$RAW_OUT" || fail "--raw missing port_mask"
grep -q "CORE_BELIEFS.md" "$RAW_OUT" || fail "--raw missing CORE_BELIEFS.md"
grep -q "cortex:core-beliefs" "$RAW_OUT" || fail "--raw missing cortex:core-beliefs"
grep -q "omega-mind4d" "$RAW_OUT" || fail "--raw missing omega-mind4d"
grep -q "omega-verdant" "$RAW_OUT" || fail "--raw missing omega-verdant"
grep -qE '^FRESH: [0-6]/6 ' "$RAW_OUT" || fail "--raw missing FRESH line"
grep -qE '^AEGIS: omv=(ENABLED|HELD) patrol=(ok|MISSING)' "$RAW_OUT" || fail "--raw missing AEGIS line"
# Hermetic BARE-only detection check (omega-verdant bit 4 => bare_mask=0x10)
BARE_HOME="$TMPDIR_TEST/bare_home"
mkdir -p "$BARE_HOME/git/omega-verdant.git/refs/heads"
printf "8d71d0e1e0000000000000000000000000000000\n" > "$BARE_HOME/git/omega-verdant.git/refs/heads/main"
BARE_OUT="$TMPDIR_TEST/raw_bare.txt"
HOME="$BARE_HOME" timeout --kill-after=10s 30s "$BIN" --raw > "$BARE_OUT" || fail "--raw bare fixture non-zero"
grep -q "BARE:~/git/omega-verdant.git" "$BARE_OUT" || fail "--raw bare fixture missing BARE tag"
grep -q "omega-verdant@8d71d0e1e" "$BARE_OUT" || fail "--raw bare fixture missing sha"
grep -q ":18140(Mind4D/Artisan)=UP" "$RAW_OUT" || fail "--raw missing :18140 UP"
grep -q ":18080(Cortex)=UP" "$RAW_OUT" || fail "--raw missing :18080 UP"
grep -qE "disc=DISC-[0-9]{8}-[0-9]+" "$RAW_OUT" || fail "--raw missing live DISC entry"
echo "PASS: POS-1 --raw elapsed_ms=${ELAPSED_MS} bytes=${RAW_BYTES}"

echo "=== [5/17] POS-2: --claude-hook and --codex-hook SessionStart JSON ==="
CLAUDE_OUT="$TMPDIR_TEST/claude.json"
CODEX_OUT="$TMPDIR_TEST/codex.json"
printf '{}' | timeout --kill-after=10s 30s "$BIN" --claude-hook > "$CLAUDE_OUT" || fail "--claude-hook non-zero exit"
printf '{}' | timeout --kill-after=10s 30s "$BIN" --codex-hook > "$CODEX_OUT" || fail "--codex-hook non-zero exit"
for jout in "$CLAUDE_OUT" "$CODEX_OUT"; do
    jq -e '
      type == "object" and
      .hookSpecificOutput.hookEventName == "SessionStart" and
      (.hookSpecificOutput.additionalContext | type == "string") and
      (.hookSpecificOutput.additionalContext | contains("belief_hash=0x")) and
      (.hookSpecificOutput.additionalContext | contains("omega-mind4d")) and
      (.hookSpecificOutput.additionalContext | contains("omega-verdant")) and
      (.hookSpecificOutput.additionalContext | contains("18140"))
    ' "$jout" >/dev/null || fail "$jout invalid JSON or missing live fields"
done
echo "PASS: POS-2 --claude-hook=$(wc -c < "$CLAUDE_OUT")B --codex-hook=$(wc -c < "$CODEX_OUT")B"

echo "=== [6/17] POS-3: --agy-hook per-conversation dedupe ==="
rm -f "$STATE_DIR/seen_$TEST_CID1" "$STATE_DIR/seen_$TEST_CID2"
AGY1="$TMPDIR_TEST/agy1.json"
AGY2="$TMPDIR_TEST/agy2.json"
AGY3="$TMPDIR_TEST/agy3.json"
printf '{"conversationId":"%s"}' "$TEST_CID1" | timeout --kill-after=10s 30s "$BIN" --agy-hook > "$AGY1" || fail "--agy-hook turn1 failed"
jq -e '
  (.injectSteps | type == "array" and length == 1) and
  (.injectSteps[0].systemMessage.systemMessage | contains("belief_hash=0x")) and
  (.injectSteps[0].systemMessage.systemMessage | contains("omega-mind4d")) and
  (.injectSteps[0].systemMessage.systemMessage | contains("omega-verdant"))
' "$AGY1" >/dev/null || fail "--agy-hook turn1 invalid JSON"

printf '{"conversationId":"%s"}' "$TEST_CID1" | timeout --kill-after=10s 30s "$BIN" --agy-hook > "$AGY2" || fail "--agy-hook turn2 failed"
AGY2_BYTES="$(wc -c < "$AGY2")"
[ "$AGY2_BYTES" -eq 0 ] || fail "--agy-hook turn2 expected 0 bytes, got $AGY2_BYTES"

printf '{"conversation_id":"%s"}' "$TEST_CID2" | timeout --kill-after=10s 30s "$BIN" --agy-hook > "$AGY3" || fail "--agy-hook new cid failed"
jq -e '(.injectSteps[0].systemMessage.systemMessage | contains("omega-verdant"))' "$AGY3" >/dev/null || fail "--agy-hook new cid invalid JSON"
echo "PASS: POS-3 --agy-hook turn1=$(wc -c < "$AGY1")B turn2=${AGY2_BYTES}B new_cid=$(wc -c < "$AGY3")B"

echo "=== [7/17] POS-4: --stamp and --audit-file positive controls ==="
STAMP_LINE="$(OMEGA_PULSE_BELIEFS="$REPO_ROOT/rules/CORE_BELIEFS.md" timeout --kill-after=10s 30s "$BIN" --stamp)" || fail "--stamp failed"
echo "$STAMP_LINE" | grep -qE '^\[BREADCRUMB belief_hash=0x[0-9a-f]{16} ' || fail "bad --stamp format: $STAMP_LINE"
for cleanf in \
    "$REPO_ROOT/rules/CORE_BELIEFS.md" \
    "$REPO_ROOT/rules/rules.txt" \
    "$REPO_ROOT/skills/aien-repositories/SKILL.md"; do
    OUT="$(OMEGA_PULSE_BELIEFS="$REPO_ROOT/rules/CORE_BELIEFS.md" timeout --kill-after=10s 30s "$BIN" --audit-file "$cleanf")" || fail "POS-4 clean file flagged: $cleanf"
    echo "$OUT" | grep -q "^BELIEF_AUDIT_CLEAN " || fail "POS-4 unexpected output: $OUT"
done
MEM_FIX="$TMPDIR_TEST/clean_memory.md"
printf "%s\nClean memory note.\n" "$STAMP_LINE" > "$MEM_FIX"
OUT="$(OMEGA_PULSE_BELIEFS="$REPO_ROOT/rules/CORE_BELIEFS.md" timeout --kill-after=10s 30s "$BIN" --audit-file "$MEM_FIX")" || fail "POS-4 clean memory fixture flagged"
echo "$OUT" | grep -q "^BELIEF_AUDIT_CLEAN " || fail "POS-4 memory fixture unexpected output: $OUT"
echo "PASS: POS-4 all rules, skills, and Spark memories BELIEF_AUDIT_CLEAN"

echo "=== [8/17] NEG-1: --audit-file legacy retired-belief drift (rc=75) ==="
DRIFT_LEG="$TMPDIR_TEST/drift_legacy.md"
printf 'Old rule: Never push to a GitHub remote.\n' > "$DRIFT_LEG"
RC=0
OUT="$(timeout --kill-after=10s 30s "$BIN" --audit-file "$DRIFT_LEG")" || RC=$?
[ "$RC" -eq 75 ] || fail "NEG-1 expected rc=75, got rc=$RC ($OUT)"
echo "$OUT" | grep -q "^BELIEF_AUDIT_DRIFT_LEGACY " || fail "NEG-1 expected BELIEF_AUDIT_DRIFT_LEGACY, got: $OUT"
echo "PASS: NEG-1 legacy drift caught -> $OUT (rc=$RC)"

echo "=== [9/17] NEG-2: --audit-file mathematical FNV-64 hash drift (rc=75) ==="
DRIFT_HASH="$TMPDIR_TEST/drift_hash.md"
printf '%s\nSome doc.\n' "$STAMP_LINE" > "$DRIFT_HASH"
OUT_OK="$(OMEGA_PULSE_BELIEFS="$REPO_ROOT/rules/CORE_BELIEFS.md" timeout --kill-after=10s 30s "$BIN" --audit-file "$DRIFT_HASH")" || fail "NEG-2 baseline stamped file failed"
echo "$OUT_OK" | grep -q "^BELIEF_AUDIT_CLEAN " || fail "NEG-2 baseline expected CLEAN: $OUT_OK"
MUT_BELIEFS="$TMPDIR_TEST/mutated_beliefs.md"
cp "$REPO_ROOT/rules/CORE_BELIEFS.md" "$MUT_BELIEFS"
printf '\nIntent changed.\n' >> "$MUT_BELIEFS"
RC=0
OUT_MUT="$(OMEGA_PULSE_BELIEFS="$MUT_BELIEFS" timeout --kill-after=10s 30s "$BIN" --audit-file "$DRIFT_HASH")" || RC=$?
[ "$RC" -eq 75 ] || fail "NEG-2 expected rc=75 on mutated CORE_BELIEFS, got rc=$RC ($OUT_MUT)"
echo "$OUT_MUT" | grep -q "^BELIEF_AUDIT_DRIFT_HASH " || fail "NEG-2 expected BELIEF_AUDIT_DRIFT_HASH, got: $OUT_MUT"
echo "PASS: NEG-2 mutated CORE_BELIEFS auto-caught stale stamp -> $OUT_MUT (rc=$RC)"

echo "=== [10/17] NEG-3 & NEG-4: closed port + missing beliefs/boards ==="
PROBE_CLOSED="$(timeout --kill-after=10s 30s "$BIN" --probe-port 19999)" || fail "--probe-port 19999 non-zero exit"
echo "$PROBE_CLOSED" | grep -q "DOWN" || fail "NEG-3 expected DOWN for 19999, got: $PROBE_CLOSED"
echo "$PROBE_CLOSED" | grep -vq "UP" || fail "NEG-3 falsely reported UP for 19999: $PROBE_CLOSED"
echo "PASS: NEG-3 --probe-port 19999 -> $PROBE_CLOSED"

MISS_OUT="$TMPDIR_TEST/missing.json"
printf '' | OMEGA_PULSE_BELIEFS=/nonexistent/beliefs.md OMEGA_PULSE_BOARD=/nonexistent/board.md OMEGA_PULSE_DISCOVERY=/nonexistent/disc.md \
    timeout --kill-after=10s 30s "$BIN" --claude-hook > "$MISS_OUT" || fail "NEG-4 missing files crashed"
jq -e '
  .hookSpecificOutput.hookEventName == "SessionStart" and
  (.hookSpecificOutput.additionalContext | contains("BELIEFS: UNAVAILABLE")) and
  (.hookSpecificOutput.additionalContext | contains("board=\"UNAVAILABLE\"")) and
  (.hookSpecificOutput.additionalContext | contains("disc=UNAVAILABLE"))
' "$MISS_OUT" >/dev/null || fail "NEG-4 missing files invalid JSON or missing UNAVAILABLE"
echo "PASS: NEG-4 missing beliefs/boards -> rc=0, valid JSON with UNAVAILABLE"

echo "=== [11/17] NEG-5: JSON escaping of quotes and backslashes ==="
ESC_DISC="$TMPDIR_TEST/esc_disc.md"
printf '2026-12-13T14:25:00Z | NEW | DISC-TEST-ESC | tester | foundations | esc_probe | quote="hello" slash=C:\\tmp\\x\n' > "$ESC_DISC"
ESC_OUT="$TMPDIR_TEST/esc.json"
printf '{}' | OMEGA_PULSE_DISCOVERY="$ESC_DISC" \
    timeout --kill-after=10s 30s "$BIN" --claude-hook > "$ESC_OUT" || fail "NEG-5 escaping run failed"
jq -e '
  .hookSpecificOutput.hookEventName == "SessionStart" and
  (.hookSpecificOutput.additionalContext | contains("quote=\"hello\"")) and
  (.hookSpecificOutput.additionalContext | contains("slash=C:\\tmp\\x"))
' "$ESC_OUT" >/dev/null || fail "NEG-5 JSON escaping round-trip failed"
echo "PASS: NEG-5 JSON escaping valid and round-trips quotes + backslashes"

echo "=== [12/17] POS-5: dynamic OMEGA_HARNESS_ROOT & installed-vs-fallback resolution ==="
FAKE_HOME="$TMPDIR_TEST/fake_home"
mkdir -p "$FAKE_HOME/workspace/omega-harness/rules" "$FAKE_HOME/workspace/omega-harness-installed/rules" "$TMPDIR_TEST/custom_harness/rules"
printf "# Installed beliefs\n" > "$FAKE_HOME/workspace/omega-harness-installed/rules/CORE_BELIEFS.md"
printf "# Legacy beliefs\n" > "$FAKE_HOME/workspace/omega-harness/rules/CORE_BELIEFS.md"
printf "# Custom beliefs\n" > "$TMPDIR_TEST/custom_harness/rules/CORE_BELIEFS.md"
OUT_INST="$(HOME="$FAKE_HOME" timeout --kill-after=10s 30s "$BIN" --stamp)" || fail "POS-5 installed resolution failed"
echo "$OUT_INST" | grep -q "path=~/workspace/omega-harness-installed/rules/CORE_BELIEFS.md" || fail "POS-5 did not prefer omega-harness-installed: $OUT_INST"
OUT_ROOT="$(HOME="$FAKE_HOME" OMEGA_HARNESS_ROOT="$TMPDIR_TEST/custom_harness" timeout --kill-after=10s 30s "$BIN" --stamp)" || fail "POS-5 OMEGA_HARNESS_ROOT failed"
echo "$OUT_ROOT" | grep -q "path=$TMPDIR_TEST/custom_harness/rules/CORE_BELIEFS.md" || fail "POS-5 did not resolve OMEGA_HARNESS_ROOT: $OUT_ROOT"
rm -f "$FAKE_HOME/workspace/omega-harness-installed/rules/CORE_BELIEFS.md"
OUT_FALLBACK="$(HOME="$FAKE_HOME" timeout --kill-after=10s 30s "$BIN" --stamp)" || fail "POS-5 fallback resolution failed"
echo "$OUT_FALLBACK" | grep -q "path=~/workspace/omega-harness/rules/CORE_BELIEFS.md" || fail "POS-5 did not fall back to omega-harness: $OUT_FALLBACK"
rm -f "$FAKE_HOME/workspace/omega-harness/rules/CORE_BELIEFS.md"
RC=0
OUT_NONE="$(HOME="$FAKE_HOME" timeout --kill-after=10s 30s "$BIN" --stamp)" || RC=$?
[ "$RC" -eq 1 ] || fail "POS-5 missing both expected rc=1, got rc=$RC ($OUT_NONE)"
echo "$OUT_NONE" | grep -q "^BELIEFS: UNAVAILABLE path=~/workspace/omega-harness/rules/CORE_BELIEFS.md" || fail "POS-5 bad missing fallback output: $OUT_NONE"
echo "PASS: POS-5 dynamic resolution (installed -> fallback -> missing) and OMEGA_HARNESS_ROOT verified"

echo "=== [13/17] POS-6: macOS live_pulse_macos.om strict scan & cross-compile ==="
MAC_SRC="$REPO_ROOT/om/live_pulse_macos.om"
MAC_INSP_JSON="$(timeout --kill-after=10s 60s "$INSPECTOR" scan --strict --json "$MAC_SRC")"
echo "$MAC_INSP_JSON"
echo "$MAC_INSP_JSON" | jq -e '
  .rc == 0 and
  .verdict == "CLEAN" and
  .reg_over == 0 and
  .decl_after_fn == 0 and
  .eager_bounds == 0 and
  .err16_syntax == 0 and
  .call_cycles == 0 and
  .unbounded_while == 0 and
  .nested_new == 0
' >/dev/null || fail "POS-6 live_pulse_macos.om inspector --strict failed"
timeout --kill-after=10s 30s "$OMC" < "$MAC_SRC" > "$TMPDIR_TEST/live_pulse_macos.bin" || fail "POS-6 live_pulse_macos.om compile failed"
[ -s "$TMPDIR_TEST/live_pulse_macos.bin" ] || fail "POS-6 empty Mach-O output"
echo "PASS: POS-6 live_pulse_macos.om CLEAN & cross-compiled"

echo "=== [14/17] POS-7: exact FRESH drift droid/reason & pending= extraction ==="
FRESH_DIR="$TMPDIR_TEST/fresh_dir"
mkdir -p "$FRESH_DIR"
for ftsv in compiler-fresh harness-fresh mcp-fresh workspace-fresh services-sites; do
    printf '%s\tCURRENT\tok=1\t2026-12-26T19:00:00Z\t0000000000000000000000000000000000000000000000000000000000000000\n' "$ftsv" > "$FRESH_DIR/$ftsv.tsv"
done
printf 'aegis-mirrors\tCURRENT\tauto=1 synced=0 lag=0 standalone=2 pending=46\t2026-12-26T19:00:00Z\t0000000000000000000000000000000000000000000000000000000000000000\n' > "$FRESH_DIR/aegis-mirrors.tsv"
FR_OK_OUT="$TMPDIR_TEST/fr_ok.txt"
OMEGA_FRESH_DIR="$FRESH_DIR" timeout --kill-after=10s 30s "$BIN" --raw > "$FR_OK_OUT" || fail "POS-7 all-current failed"
grep -q '^FRESH: 6/6 ok$' "$FR_OK_OUT" || fail "POS-7 expected FRESH: 6/6 ok, got: $(grep '^FRESH:' "$FR_OK_OUT" || true)"
grep -q '^AEGIS: .* pending=46$' "$FR_OK_OUT" || fail "POS-7 expected pending=46 on AEGIS line, got: $(grep '^AEGIS:' "$FR_OK_OUT" || true)"

printf 'aegis-mirrors\tDRIFT\taegis_verify_fail\t2026-12-26T19:00:00Z\t0000000000000000000000000000000000000000000000000000000000000000\n' > "$FRESH_DIR/aegis-mirrors.tsv"
FR_DRF_OUT="$TMPDIR_TEST/fr_drf.txt"
OMEGA_FRESH_DIR="$FRESH_DIR" timeout --kill-after=10s 30s "$BIN" --raw > "$FR_DRF_OUT" || fail "POS-7 drift failed"
grep -q '^FRESH: 5/6 DRIFT(aegis-mirrors:aegis_verify_fail)$' "$FR_DRF_OUT" || fail "POS-7 expected FRESH: 5/6 DRIFT(aegis-mirrors:aegis_verify_fail), got: $(grep '^FRESH:' "$FR_DRF_OUT" || true)"

rm -f "$FRESH_DIR/compiler-fresh.tsv"
FR_MISS_OUT="$TMPDIR_TEST/fr_miss.txt"
OMEGA_FRESH_DIR="$FRESH_DIR" timeout --kill-after=10s 30s "$BIN" --raw > "$FR_MISS_OUT" || fail "POS-7 missing TSV failed"
grep -q '^FRESH: 4/6 DRIFT(compiler-fresh:missing,aegis-mirrors:aegis_verify_fail)$' "$FR_MISS_OUT" || fail "POS-7 expected missing+drift, got: $(grep '^FRESH:' "$FR_MISS_OUT" || true)"
echo "PASS: POS-7 exact FRESH drift naming, missing detection, and pending=46 verified"

echo "=== [15/17] POS-8: AEGIS route/patrol state via OMEGA_AEGIS_DIR ==="
AEGIS_DIR="$TMPDIR_TEST/aegis_dir"
mkdir -p "$AEGIS_DIR/routes/omega-mv"
AG_HELD_OUT="$TMPDIR_TEST/ag_held.txt"
OMEGA_AEGIS_DIR="$AEGIS_DIR" OMEGA_FRESH_DIR="$FRESH_DIR" timeout --kill-after=10s 30s "$BIN" --raw > "$AG_HELD_OUT" || fail "POS-8 held failed"
grep -q '^AEGIS: omv=HELD patrol=MISSING$' "$AG_HELD_OUT" || fail "POS-8 expected AEGIS: omv=HELD patrol=MISSING, got: $(grep '^AEGIS:' "$AG_HELD_OUT" || true)"

printf '1\n' > "$AEGIS_DIR/routes/omega-mv/enabled"
printf '## AEGIS 5\n' > "$AEGIS_DIR/PATROL.md"
printf 'aegis-mirrors\tCURRENT\tauto=1 pending=12\t2026-12-26T19:00:00Z\t0000000000000000000000000000000000000000000000000000000000000000\n' > "$FRESH_DIR/aegis-mirrors.tsv"
AG_EN_OUT="$TMPDIR_TEST/ag_en.txt"
OMEGA_AEGIS_DIR="$AEGIS_DIR" OMEGA_FRESH_DIR="$FRESH_DIR" timeout --kill-after=10s 30s "$BIN" --raw > "$AG_EN_OUT" || fail "POS-8 enabled failed"
grep -q '^AEGIS: omv=ENABLED patrol=ok pending=12$' "$AG_EN_OUT" || fail "POS-8 expected AEGIS: omv=ENABLED patrol=ok pending=12, got: $(grep '^AEGIS:' "$AG_EN_OUT" || true)"
echo "PASS: POS-8 AEGIS omv=HELD/patrol=MISSING vs omv=ENABLED/patrol=ok verified"

echo "=== [16/17] POS-9: dynamic SUPERSEDED extraction & fallback ==="
BEL_CUSTOM="$TMPDIR_TEST/bel_custom.md"
cat > "$BEL_CUSTOM" <<'EOF'
# Custom Core Beliefs
Updated: 2026-12-26 | Space: cortex:core-beliefs

1. Pure Seeded OM-2 always.

SUPERSEDED: old-alpha, old-beta, srcl-1.3-default (parenthetical note ignored).
EOF
SUP_OUT="$TMPDIR_TEST/sup_custom.txt"
OMEGA_PULSE_BELIEFS="$BEL_CUSTOM" timeout --kill-after=10s 30s "$BIN" --raw > "$SUP_OUT" || fail "POS-9 custom superseded failed"
grep -q 'superseded=old-alpha,old-beta,srcl-1.3-default$' "$SUP_OUT" || fail "POS-9 wrong custom superseded: $(grep '^BELIEFS:' "$SUP_OUT" || true)"
grep -vq 'parenthetical' "$SUP_OUT" || fail "POS-9 leaked parenthetical note into superseded"

BEL_NOSUP="$TMPDIR_TEST/bel_nosup.md"
printf '# Minimal Beliefs\nUpdated: 2026-12-26\n' > "$BEL_NOSUP"
SUP_FB_OUT="$TMPDIR_TEST/sup_fb.txt"
OMEGA_PULSE_BELIEFS="$BEL_NOSUP" timeout --kill-after=10s 30s "$BIN" --raw > "$SUP_FB_OUT" || fail "POS-9 fallback superseded failed"
grep -q 'superseded=github-ban,radicle-only,cuda++,mandatory-lean,py-c-scaffold,srcl-1.3-default$' "$SUP_FB_OUT" || fail "POS-9 wrong fallback superseded: $(grep '^BELIEFS:' "$SUP_FB_OUT" || true)"
echo "PASS: POS-9 dynamic SUPERSEDED extraction & fallback verified"

echo "=== [17/17] POS-10 & NEG-6/NEG-7: --sync-cortex flat JSON, dynamic Updated, targetId & read-back via Pure-OM-2 mock ==="
MOCK_SRC="$TMPDIR_TEST/mock_cortex.om"
cat > "$MOCK_SRC" <<'OMEOF'
om2
const AF_INET int 2
const SOCK_STREAM int 1
const POLLIN int 1
const O_RDONLY int 0
const O_WRONLY int 1
const O_CREAT int 64
const O_TRUNC int 512
const MODE_FILE int 420
const BUF_CAP ulong 16384

text t_s404 "HTTP/1.1 404 Not Found"
text t_s201 "HTTP/1.1 201 Created"
text t_s200 "HTTP/1.1 200 OK"
text t_hct "Content-Type: application/json"
text t_hcl2 "Content-Length: 2"
text t_hcc "Connection: close"
text t_b404 "{}"
text t_b201_ok "{\"recorded\":true,\"receipt\":{\"id\":\"core-beliefs:current\",\"operation\":\"entity.upsert\",\"targetType\":\"entity\",\"targetId\":\"core-beliefs:current\"}}"
text t_b201_bad "{\"recorded\":true,\"receipt\":{\"id\":\"rz-99999\",\"operation\":\"entity.upsert\",\"targetType\":\"entity\",\"targetId\":\"rz-99999\"}}"
text t_b200_stale "{\"id\":\"core-beliefs:current\",\"metadata\":{\"belief_hash\":\"0x0000000000000000\"}}"
text t_cl_pat "Content-Length: "

global g_sa uchar 16
global g_sa2 uchar 16
global g_crlf uchar 2
global g_arg1 uchar 16
global g_pfile uchar 512
global g_pfile_len ulong 1
global g_dfile uchar 512
global g_dfile_len ulong 1
global g_rbuf uchar 16384
global g_rbuf_len ulong 1
global g_body uchar 16384
global g_body_len ulong 1
global g_pbuf uchar 32
global g_digs uchar 24

fn send_all fd int buf view uchar * off ulong n ulong to void
  sent = ulong 0
  while lt sent n bound 256
    k = write int fd buf add off sent sub n sent
    if le k long 0
      break
    end
    sent = add sent bitcast ulong k
  end
end

fn send_crlf fd int to void
  put g_crlf ulong 0 uchar 13
  put g_crlf ulong 1 uchar 10
  w = write int fd g_crlf ulong 0 ulong 2
end

fn send_hdr fd int status view uchar * is_404 bool to void
  send_all fd status ulong 0 len status
  send_crlf fd
  send_all fd t_hct ulong 0 len t_hct
  send_crlf fd
  if is_404
    send_all fd t_hcl2 ulong 0 len t_hcl2
    send_crlf fd
  end
  send_all fd t_hcc ulong 0 len t_hcc
  send_crlf fd
  send_crlf fd
end

fn send_body fd int to void
  n = get g_body_len ulong 0
  sent = ulong 0
  while lt sent n bound 256
    k = write int fd g_body sent sub n sent
    if le k long 0
      break
    end
    sent = add sent bitcast ulong k
  end
end

fn find_hdr_end n ulong to ulong
  if lt n ulong 4
    ret n
  end
  lim = sub n ulong 4
  pos = ulong 0
  while le pos lim bound 16384
    if eq get g_rbuf pos uchar 13
      if eq get g_rbuf add pos ulong 1 uchar 10
        if eq get g_rbuf add pos ulong 2 uchar 13
          if eq get g_rbuf add pos ulong 3 uchar 10
            ret add pos ulong 4
          end
        end
      end
    end
    pos = add pos ulong 1
  end
  ret n
end

fn parse_cl n ulong to ulong
  pl = len t_cl_pat
  if lt n pl
    ret ulong 0
  end
  lim = sub n pl
  pos = ulong 0
  while le pos lim bound 16384
    ok = true
    for i ulong pl bound 32
      idx = add pos i
      if ge idx BUF_CAP
        ok = false
        break
      end
      if ne get g_rbuf idx get t_cl_pat i
        ok = false
        break
      end
    end
    if ok
      p = add pos pl
      v = ulong 0
      while lt p n bound 16
        if ge p BUF_CAP
          break
        end
        c = get g_rbuf p
        if lt c uchar 48
          break
        end
        if gt c uchar 57
          break
        end
        v = add mul v ulong 10 ulong sub c uchar 48
        p = add p ulong 1
      end
      ret v
    end
    pos = add pos ulong 1
  end
  ret ulong 0
end

fn read_http_req cfd int to void
  got = ulong 0
  hdr_end = ulong 0
  need_tot = ulong 0
  while lt got BUF_CAP bound 256
    k = read int cfd g_rbuf got sub BUF_CAP got
    if le k long 0
      break
    end
    got = add got bitcast ulong k
    if eq hdr_end ulong 0
      he = find_hdr_end got
      if lt he got
        hdr_end = he
        need_tot = add hdr_end parse_cl hdr_end
      else
        if eq he got
          if ge got ulong 4
            if eq get g_rbuf sub got ulong 4 uchar 13
              if eq get g_rbuf sub got ulong 1 uchar 10
                hdr_end = got
                need_tot = add hdr_end parse_cl hdr_end
              end
            end
          end
        end
      end
    end
    if gt hdr_end ulong 0
      if ge got need_tot
        break
      end
    end
  end
  put g_rbuf_len ulong 0 got
end

fn save_post_body to void
  n = get g_rbuf_len ulong 0
  he = find_hdr_end n
  blen = ulong 0
  if lt he n
    blen = sub n he
    for i ulong blen bound 16384
      idx = add he i
      if lt idx BUF_CAP
        put g_body i get g_rbuf idx
      end
    end
  end
  put g_body_len ulong 0 blen
  dl = get g_dfile_len ulong 0
  if gt dl ulong 0
    flags = or O_WRONLY or O_CREAT O_TRUNC
    fd = fopen g_dfile ulong 0 dl flags MODE_FILE
    if ge fd long 0
      send_body int fd
      fc = fclose int fd
    end
  end
end

fn load_dump_body to void
  put g_body_len ulong 0 ulong 0
  dl = get g_dfile_len ulong 0
  if eq dl ulong 0
    ret
  end
  fd = fopen g_dfile ulong 0 dl O_RDONLY int 0
  if lt fd long 0
    ret
  end
  got = ulong 0
  while lt got BUF_CAP bound 64
    k = read int fd g_body got sub BUF_CAP got
    if le k long 0
      break
    end
    got = add got bitcast ulong k
  end
  fc = fclose int fd
  put g_body_len ulong 0 got
end

fn write_port_file port ulong to void
  cnt = ulong 0
  cur = port
  while gt cur ulong 0 bound 24
    put g_digs cnt uchar add ulong 48 rem cur ulong 10
    cnt = add cnt ulong 1
    cur = div cur ulong 10
  end
  plen = ulong 0
  while gt cnt ulong 0 bound 24
    cnt = sub cnt ulong 1
    put g_pbuf plen get g_digs cnt
    plen = add plen ulong 1
  end
  put g_pbuf plen uchar 10
  plen = add plen ulong 1
  flags = or O_WRONLY or O_CREAT O_TRUNC
  fd = fopen g_pfile ulong 0 get g_pfile_len ulong 0 flags MODE_FILE
  if ge fd long 0
    w = write int fd g_pbuf ulong 0 plen
    fc = fclose int fd
  end
end

fn main to int
  if lt argcnt long 4
    ret 1
  end
  r1 = argread ulong 1 g_arg1 ulong 0 ulong 8
  r2 = argread ulong 2 g_pfile ulong 0 ulong 511
  r3 = argread ulong 3 g_dfile ulong 0 ulong 511
  if le r1 long 0
    ret 1
  end
  if le r2 long 0
    ret 1
  end
  if le r3 long 0
    ret 1
  end
  put g_pfile_len ulong 0 bitcast ulong r2
  put g_dfile_len ulong 0 bitcast ulong r3
  mode = get g_arg1 ulong 0
  if eq mode uchar 52
    load_dump_body
  end
  for i ulong 16
    put g_sa i uchar 0
  end
  put g_sa ulong 0 uchar 2
  put g_sa ulong 4 uchar 127
  put g_sa ulong 7 uchar 1
  sfd = socknew AF_INET SOCK_STREAM int 0
  if lt sfd long 0
    ret 2
  end
  if lt bind int sfd g_sa ulong 0 ulong 16 long 0
    fc0 = fclose int sfd
    ret 3
  end
  if lt listen int sfd int 8 long 0
    fc1 = fclose int sfd
    ret 4
  end
  if lt sockname int sfd g_sa2 ulong 0 ulong 16 long 0
    fc2 = fclose int sfd
    ret 5
  end
  port = add shl ulong get g_sa2 ulong 2 ulong 8 ulong get g_sa2 ulong 3
  write_port_file port
  max_req = ulong 3
  if eq mode uchar 50
    max_req = ulong 2
  end
  if eq mode uchar 52
    max_req = ulong 1
  end
  for req_i ulong max_req bound 4
    wr = waitio int sfd POLLIN long 5000000000
    if le wr long 0
      break
    end
    cfd = accept int sfd int 0
    if lt cfd long 0
      break
    end
    read_http_req int cfd
    if eq mode uchar 52
      send_hdr int cfd t_s200 false
      send_body int cfd
    else
      if eq req_i ulong 0
        send_hdr int cfd t_s404 true
        send_all int cfd t_b404 ulong 0 len t_b404
      else
        if eq req_i ulong 1
          save_post_body
          send_hdr int cfd t_s201 false
          if eq mode uchar 50
            send_all int cfd t_b201_bad ulong 0 len t_b201_bad
          else
            send_all int cfd t_b201_ok ulong 0 len t_b201_ok
          end
        else
          send_hdr int cfd t_s200 false
          if eq mode uchar 51
            send_all int cfd t_b200_stale ulong 0 len t_b200_stale
          else
            send_body int cfd
          end
        end
      end
    end
    fcc = fclose int cfd
  end
  fcs = fclose int sfd
  ret 0
end
OMEOF
MOCK_BIN="$TMPDIR_TEST/mock_cortex"
timeout --kill-after=10s 30s "$OMC" < "$MOCK_SRC" > "$MOCK_BIN" || fail "mock_cortex compile failed"
chmod +x "$MOCK_BIN"

wait_for_port() {
    _pf="$1"
    _tries=0
    while [ "$_tries" -lt 100 ]; do
        if [ -s "$_pf" ]; then
            cat "$_pf"
            return 0
        fi
        sleep 0.02
        _tries=$((_tries + 1))
    done
    return 1
}

WANT_BEL_HASH="$(OMEGA_PULSE_BELIEFS="$BEL_CUSTOM" timeout --kill-after=10s 30s "$BIN" --stamp | sed -n 's/.*belief_hash=0x\([0-9a-f]\{16\}\).*/\1/p')"
[ -n "$WANT_BEL_HASH" ] || fail "POS-10 failed to compute BEL_CUSTOM hash"

# POS-10a: Good flat write + read-back verification (mode 1)
PORT_F1="$TMPDIR_TEST/mock1.port"
DUMP_F1="$TMPDIR_TEST/mock1_post.json"
"$MOCK_BIN" 1 "$PORT_F1" "$DUMP_F1" &
MOCK_PID=$!
M1_PORT="$(wait_for_port "$PORT_F1")" || fail "POS-10a mock1 did not publish port"
SYNC_OUT1="$(OMEGA_PULSE_BELIEFS="$BEL_CUSTOM" OMEGA_CORTEX_PORT="$M1_PORT" CORTEX_TOKEN="test-sync-tok" timeout --kill-after=10s 30s "$BIN" --sync-cortex)" || fail "POS-10a --sync-cortex failed: $SYNC_OUT1"
wait "$MOCK_PID" || true
MOCK_PID=""
echo "$SYNC_OUT1" | grep -q "^CORTEX_SYNC_WRITTEN belief_hash=0x${WANT_BEL_HASH} delta=+1$" || fail "POS-10a unexpected output: $SYNC_OUT1"
jq -e --arg bh "0x${WANT_BEL_HASH}" '
  .id == "core-beliefs:current" and
  .space == "core-beliefs" and
  .entityType == "core_beliefs" and
  .canonicalName == "Core Beliefs (Canonical)" and
  (has("kind") | not) and
  (has("value") | not) and
  (.content | contains("Custom Core Beliefs")) and
  .metadata.belief_hash == $bh and
  .metadata.source == "omega-mv/si/harness/rules/CORE_BELIEFS.md" and
  .metadata.updated == "2026-12-26"
' "$DUMP_F1" >/dev/null || fail "POS-10a flat JSON payload verification failed: $(cat "$DUMP_F1")"

# POS-10b: Idempotent GET already matches hash (mode 4)
PORT_F4="$TMPDIR_TEST/mock4.port"
"$MOCK_BIN" 4 "$PORT_F4" "$DUMP_F1" &
MOCK_PID=$!
M4_PORT="$(wait_for_port "$PORT_F4")" || fail "POS-10b mock4 did not publish port"
SYNC_OUT4="$(OMEGA_PULSE_BELIEFS="$BEL_CUSTOM" OMEGA_CORTEX_PORT="$M4_PORT" CORTEX_TOKEN="test-sync-tok" timeout --kill-after=10s 30s "$BIN" --sync-cortex)" || fail "POS-10b idempotent sync failed: $SYNC_OUT4"
wait "$MOCK_PID" || true
MOCK_PID=""
echo "$SYNC_OUT4" | grep -q "^CORTEX_SYNC_IDEMPOTENT belief_hash=0x${WANT_BEL_HASH} delta=+0$" || fail "POS-10b unexpected idempotent output: $SYNC_OUT4"

# NEG-6: Broken responder returning rz-99999 MUST fail closed with rc=9 (mode 2)
PORT_F2="$TMPDIR_TEST/mock2.port"
DUMP_F2="$TMPDIR_TEST/mock2_post.json"
"$MOCK_BIN" 2 "$PORT_F2" "$DUMP_F2" &
MOCK_PID=$!
M2_PORT="$(wait_for_port "$PORT_F2")" || fail "NEG-6 mock2 did not publish port"
RC=0
SYNC_OUT2="$(OMEGA_PULSE_BELIEFS="$BEL_CUSTOM" OMEGA_CORTEX_PORT="$M2_PORT" CORTEX_TOKEN="test-sync-tok" timeout --kill-after=10s 30s "$BIN" --sync-cortex)" || RC=$?
wait "$MOCK_PID" || true
MOCK_PID=""
[ "$RC" -eq 9 ] || fail "NEG-6 rz-99999 expected rc=9, got rc=$RC ($SYNC_OUT2)"
echo "$SYNC_OUT2" | grep -q "^CORTEX_SYNC_ERR target_id_mismatch$" || fail "NEG-6 expected target_id_mismatch, got: $SYNC_OUT2"

# NEG-7: Good POST targetId but stale read-back GET MUST fail closed with rc=9 (mode 3)
PORT_F3="$TMPDIR_TEST/mock3.port"
DUMP_F3="$TMPDIR_TEST/mock3_post.json"
"$MOCK_BIN" 3 "$PORT_F3" "$DUMP_F3" &
MOCK_PID=$!
M3_PORT="$(wait_for_port "$PORT_F3")" || fail "NEG-7 mock3 did not publish port"
RC=0
SYNC_OUT3="$(OMEGA_PULSE_BELIEFS="$BEL_CUSTOM" OMEGA_CORTEX_PORT="$M3_PORT" CORTEX_TOKEN="test-sync-tok" timeout --kill-after=10s 30s "$BIN" --sync-cortex)" || RC=$?
wait "$MOCK_PID" || true
MOCK_PID=""
[ "$RC" -eq 9 ] || fail "NEG-7 stale readback expected rc=9, got rc=$RC ($SYNC_OUT3)"
echo "$SYNC_OUT3" | grep -q "^CORTEX_SYNC_ERR readback_mismatch$" || fail "NEG-7 expected readback_mismatch, got: $SYNC_OUT3"
echo "PASS: POS-10 & NEG-6/NEG-7 --sync-cortex flat JSON, dynamic Updated, rz-99999 refusal, and read-back verified"

echo "LIVE_PULSE_GATE PASS (elapsed_ms=${ELAPSED_MS}, raw_bytes=${RAW_BYTES}, pos=10/10, neg=7/7)"
