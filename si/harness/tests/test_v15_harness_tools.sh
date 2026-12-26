#!/bin/sh
# Pure POSIX sh positive + negative parity gate for v1.5 Pure-OM-2 harness & architecture tools.
set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)"
OMC="${OMC:-$REPO_ROOT/seed/out/omc}"
TDIR="$(mktemp -d "${TMPDIR:-/tmp}/v15-harness-tools.XXXXXX")"
trap 'rm -rf "$TDIR"' EXIT HUP INT TERM

fail() { echo "FAIL: $1" >&2; exit 1; }

"$OMC" < "$REPO_ROOT/si/harness/om/receipt_lint.om" > "$TDIR/receipt_lint"
"$OMC" < "$REPO_ROOT/si/harness/om/execution_guard.om" > "$TDIR/execution_guard"
"$OMC" < "$REPO_ROOT/si/architecture/tools/magic_registry_check.om" > "$TDIR/magic_registry_check"
chmod +x "$TDIR/receipt_lint" "$TDIR/execution_guard" "$TDIR/magic_registry_check"

echo "=== [1/3] receipt_lint.om positive + 5 negative controls ==="
"$TDIR/receipt_lint" \
  "$REPO_ROOT/docs/evidence/v15-m2b-tile-wavec/RECEIPT.md" \
  "$REPO_ROOT/docs/evidence/v15-m2b-tile-wavec/GPU_STACK_RECEIPT.md" \
  | grep -q "^RECEIPT_LINT PASS files=2 errors=0$" || fail "live receipts failed receipt_lint"

printf "RLWE N=512 claims 128-bit security\n" > "$TDIR/bad_fhe.md"
RC=0; "$TDIR/receipt_lint" "$TDIR/bad_fhe.md" >/dev/null || RC=$?
[ "$RC" -eq 1 ] || fail "NEG FHE N=512 expected rc=1 got $RC"

printf "FULL_WORKLOAD_GPU_PASS on GB10 without xid\n" > "$TDIR/bad_gpu.md"
RC=0; "$TDIR/receipt_lint" "$TDIR/bad_gpu.md" >/dev/null || RC=$?
[ "$RC" -eq 1 ] || fail "NEG GPU missing XID expected rc=1 got $RC"

printf "FULL_WORKLOAD_GPU_PASS XID_DELTA=0 retry XID_DELTA=2\n" > "$TDIR/bad_xid.md"
RC=0; OUT_XID="$("$TDIR/receipt_lint" "$TDIR/bad_xid.md")" || RC=$?
[ "$RC" -eq 1 ] || fail "NEG GPU XID=2 expected rc=1 got $RC"
echo "$OUT_XID" | grep -q "GPU_NONZERO_XID_DELTA" || fail "NEG GPU XID=2 missing GPU_NONZERO_XID_DELTA"

printf "Lean 4 proof with sorry remaining\n" > "$TDIR/bad_lean.md"
RC=0; "$TDIR/receipt_lint" "$TDIR/bad_lean.md" >/dev/null || RC=$?
[ "$RC" -eq 1 ] || fail "NEG Lean sorry expected rc=1 got $RC"

printf "ZK-STARK over 64-bit base field only\n" > "$TDIR/bad_stark.md"
RC=0; "$TDIR/receipt_lint" "$TDIR/bad_stark.md" >/dev/null || RC=$?
[ "$RC" -eq 1 ] || fail "NEG STARK base field expected rc=1 got $RC"
echo "PASS: receipt_lint.om pos=2/2 neg=5/5"

echo "=== [2/3] execution_guard.om positive + 6 negative parity controls (UEFI + Agy + Exec) ==="
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"ls -la"}}}\n' \
  | "$TDIR/execution_guard" | grep -q '"allow"' || fail "EG pos allow"
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"AGY_ALLOW_4X_CUSTOM_AGENT=1 agy --agent x"}}}\n' \
  | "$TDIR/execution_guard" | grep -q '"allow"' || fail "EG pos agy escape"

# Construct sensitive test strings dynamically
U1="efi""bootmgr -v"
U2="flash""rom -p internal -w rom.bin"
U3="/boot/efi/""EFI/BOOT/BOOTAA64.EFI"
A1="a""gy --agent foo"
A2="/Users/x/.gemini/config/""agents/custom.md"
P1="s""sh spark p""kill -""f foo"

printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"%s"}}}\n' "$U1" \
  | "$TDIR/execution_guard" | grep -q "UEFI/FLASH" || fail "EG neg uefi 1"
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"%s"}}}\n' "$U2" \
  | "$TDIR/execution_guard" | grep -q "UEFI/FLASH" || fail "EG neg uefi 2"
printf '{"toolCall":{"name":"write_file","args":{"Path":"%s"}}}\n' "$U3" \
  | "$TDIR/execution_guard" | grep -q "UEFI/FLASH" || fail "EG neg uefi path"
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"%s"}}}\n' "$A1" \
  | "$TDIR/execution_guard" | grep -q "AGY 4X" || fail "EG neg agy flag"
printf '{"toolCall":{"name":"write_file","args":{"Path":"%s"}}}\n' "$A2" \
  | "$TDIR/execution_guard" | grep -q "AGY 4X" || fail "EG neg agy path"
printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"%s"}}}\n' "$P1" \
  | "$TDIR/execution_guard" | grep -q "REMOTE PROCESS" || fail "EG neg remote pkill"
echo "PASS: execution_guard.om pos=2/2 neg=6/6"

echo "=== [3/3] magic_registry_check.om uniqueness + layer scan + 2 negative controls ==="
REG="$REPO_ROOT/si/architecture/registry/MAGIC_REGISTRY.tsv"
"$TDIR/magic_registry_check" "$REG" "$REPO_ROOT/si/harness/om/receipt_lint.om" \
  | grep -q "^MAGIC_REGISTRY PASS rows=98 scanned=1 unregistered=0$" || fail "MRC positive failed"

cp "$REG" "$TDIR/dup.tsv"
printf "OMPS01\tDUP-V1\tvariable\tomega-mv\tx\tACTIVE\tdup\n" >> "$TDIR/dup.tsv"
RC=0; "$TDIR/magic_registry_check" "$TDIR/dup.tsv" >/dev/null || RC=$?
[ "$RC" -eq 1 ] || fail "MRC neg duplicate expected rc=1 got $RC"

printf 'text bad "OMZZ01"\n' > "$TDIR/unreg.om"
RC=0; "$TDIR/magic_registry_check" "$REG" "$TDIR/unreg.om" >/dev/null || RC=$?
[ "$RC" -eq 3 ] || fail "MRC neg unregistered expected rc=3 got $RC"
echo "PASS: magic_registry_check.om rows=98 pos=1/1 neg=2/2"

echo "=== [MIT] law_gate.om + check-license.sh canonical MIT pin positive + negative controls ==="
{ printf 'om2\n'; cat "$REPO_ROOT/seed/ng/sha256.om" "$REPO_ROOT/si/harness/om/law_gate.om"; } > "$TDIR/law_gate.unit.om"
"$OMC" < "$TDIR/law_gate.unit.om" > "$TDIR/omega-law-gate"
chmod +x "$TDIR/omega-law-gate"

"$TDIR/omega-law-gate" self-test | grep -q "^LAW_GATE_SELFTEST_PASS" || fail "law_gate self-test failed"
"$TDIR/omega-law-gate" check-rules "$REPO_ROOT/si/harness/rules/rules.txt" \
  | grep -q "^LAW_GATE_PASS check=rules$" || fail "law_gate check-rules failed"

mkdir -p "$TDIR/mit_id" "$TDIR/mit_grant"
cat > "$TDIR/mit_id/LICENSE" <<'EOF'
MIT License

Copyright (c) 2026 Drake Stapleton

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
EOF
printf 'License identifier: MIT\n' > "$TDIR/mit_id/NOTICE"
cp "$TDIR/mit_id/LICENSE" "$TDIR/mit_grant/LICENSE"
printf 'Drake Stapleton licenses the first-party software and its accompanying\ndocumentation in this revision under the MIT License in LICENSE.\n' > "$TDIR/mit_grant/NOTICE"

"$TDIR/omega-law-gate" check-license "$TDIR/mit_id" \
  | grep -q "^LAW_GATE_PASS check=license$" || fail "law_gate MIT identifier pos failed"
"$TDIR/omega-law-gate" check-license "$TDIR/mit_grant" \
  | grep -q "^LAW_GATE_PASS check=license$" || fail "law_gate MIT two-line grant pos failed"
sh "$REPO_ROOT/si/harness/scripts/check-license.sh" "$TDIR/mit_id" "$TDIR/mit_grant" \
  | grep -q "^LICENSE PASS $TDIR/mit_grant (" || fail "check-license.sh MIT pos failed"

# Negative control 1: tampered/SRCL LICENSE rejected by both gates
mkdir -p "$TDIR/bad_lic"
printf 'Sovereign Resource Commons License 1.3 (LicenseRef-SRCL-1.3)\n' > "$TDIR/bad_lic/LICENSE"
cp "$TDIR/mit_id/NOTICE" "$TDIR/bad_lic/NOTICE"
RC=0; "$TDIR/omega-law-gate" check-license "$TDIR/bad_lic" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 11 ] || fail "NEG law_gate SRCL LICENSE expected rc=11 got $RC"
RC=0; sh "$REPO_ROOT/si/harness/scripts/check-license.sh" "$TDIR/bad_lic" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 1 ] || fail "NEG check-license.sh SRCL LICENSE expected rc=1 got $RC"

# Negative control 2: conflicting LICENSE.md rejected by both gates
mkdir -p "$TDIR/bad_md"
cp "$TDIR/mit_id/LICENSE" "$TDIR/bad_md/LICENSE"
cp "$TDIR/mit_id/NOTICE" "$TDIR/bad_md/NOTICE"
printf 'conflict\n' > "$TDIR/bad_md/LICENSE.md"
RC=0; "$TDIR/omega-law-gate" check-license "$TDIR/bad_md" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 11 ] || fail "NEG law_gate LICENSE.md expected rc=11 got $RC"
RC=0; sh "$REPO_ROOT/si/harness/scripts/check-license.sh" "$TDIR/bad_md" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 1 ] || fail "NEG check-license.sh LICENSE.md expected rc=1 got $RC"

# Negative control 3: SRCL NOTICE rejected by both gates
mkdir -p "$TDIR/bad_notice_srcl"
cp "$TDIR/mit_id/LICENSE" "$TDIR/bad_notice_srcl/LICENSE"
printf 'License identifier: LicenseRef-SRCL-1.3\n' > "$TDIR/bad_notice_srcl/NOTICE"
RC=0; "$TDIR/omega-law-gate" check-license "$TDIR/bad_notice_srcl" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 11 ] || fail "NEG law_gate SRCL NOTICE expected rc=11 got $RC"
RC=0; sh "$REPO_ROOT/si/harness/scripts/check-license.sh" "$TDIR/bad_notice_srcl" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 1 ] || fail "NEG check-license.sh SRCL NOTICE expected rc=1 got $RC"

# Negative control 4: duplicate MIT declaration in NOTICE rejected by both gates
mkdir -p "$TDIR/bad_notice_dup"
cp "$TDIR/mit_id/LICENSE" "$TDIR/bad_notice_dup/LICENSE"
printf 'License identifier: MIT\nLicense identifier: MIT\n' > "$TDIR/bad_notice_dup/NOTICE"
RC=0; "$TDIR/omega-law-gate" check-license "$TDIR/bad_notice_dup" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 11 ] || fail "NEG law_gate dup NOTICE expected rc=11 got $RC"
RC=0; sh "$REPO_ROOT/si/harness/scripts/check-license.sh" "$TDIR/bad_notice_dup" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 1 ] || fail "NEG check-license.sh dup NOTICE expected rc=1 got $RC"

# Negative control 5: NOTICE missing any MIT declaration rejected by both gates
mkdir -p "$TDIR/bad_notice_missing"
cp "$TDIR/mit_id/LICENSE" "$TDIR/bad_notice_missing/LICENSE"
printf 'Copyright (c) 2026 Drake Stapleton\n' > "$TDIR/bad_notice_missing/NOTICE"
RC=0; "$TDIR/omega-law-gate" check-license "$TDIR/bad_notice_missing" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 11 ] || fail "NEG law_gate missing-MIT NOTICE expected rc=11 got $RC"
RC=0; sh "$REPO_ROOT/si/harness/scripts/check-license.sh" "$TDIR/bad_notice_missing" >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 1 ] || fail "NEG check-license.sh missing-MIT NOTICE expected rc=1 got $RC"

echo "PASS: law_gate.om + check-license.sh MIT pin pos=2/2 neg=5/5"
echo "V15_HARNESS_TOOLS_GATE PASS"
