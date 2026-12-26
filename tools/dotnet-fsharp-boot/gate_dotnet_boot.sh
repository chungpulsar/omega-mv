#!/usr/bin/env sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
#
# Verification gate for Track B (tools/dotnet-fsharp-boot/):
#   1. Pure-OM-2 lock.om build + omega-inspector scan --strict (CLEAN)
#   2. Positive checks: source pins, omega-tccgo seed pins, live mono + mcs + fsc.exe + verify_fsharp.fs
#   3. Negative controls (5 fail-closed controls): tampered mono/fsharp archives, missing OMEGA_CC,
#      strict --mode omega-cc refusal (no silent gcc fallback), Tier-2 --require-ready refusal
#   4. Mutation self-checks (5 injected mutants in disposable copies, all must be caught)

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
OMC_BIN="${1:-$REPO_ROOT/seed/out/omc}"
WORK_DIR="${WORK_DIR:-${HOME}/handoffs/dotnet-fsharp-boot-work}"
ARCHIVE_DIR="${ARCHIVE_DIR:-$WORK_DIR/src}"
PREFIX="${PREFIX:-$WORK_DIR/prefix}"
SEED_TCC_DIR="${OMEGA_SEED_TCC_DIR:-${HOME}/handoffs/omega-tccgo-20261226T152822Z.sO17BT}"

GATE_TMP=$(mktemp -d "${WORK_DIR}/gate-run.XXXXXX")
trap "rm -rf \"$GATE_TMP\"" EXIT

echo "=== [1/4] BUILD PURE-OM-2 lock.om & OMEGA-INSPECTOR STRICT SCAN ==="
arch=$(uname -m)
case "$arch" in
  aarch64|arm64) tgt="a64linux" ;;
  x86_64|amd64) tgt="x86linux" ;;
  *) echo "GATE FAIL: unsupported arch $arch" >&2; exit 1 ;;
esac

(
  cd "$REPO_ROOT"
  timeout 60 "$OMC_BIN" --target "$tgt" < seed/omc/uni/omc_compose.om > "$GATE_TMP/compose"
  chmod +x "$GATE_TMP/compose"
  timeout 60 "$GATE_TMP/compose" --manifest tools/dotnet-fsharp-boot/lock.units > "$GATE_TMP/lock.om"
  timeout 60 "$OMC_BIN" --target "$tgt" < "$GATE_TMP/lock.om" > "$GATE_TMP/dotnet-boot-lock"
  chmod +x "$GATE_TMP/dotnet-boot-lock"
)
LOCK_BIN="$GATE_TMP/dotnet-boot-lock"

if command -v omega-inspector >/dev/null 2>&1; then
  scan_out=$(timeout 60 omega-inspector scan --strict "$GATE_TMP/lock.om")
  echo "$scan_out"
  case "$scan_out" in
    *"\"verdict\":\"CLEAN\""*) ;;
    *) echo "GATE FAIL: omega-inspector not CLEAN" >&2; exit 1 ;;
  esac
else
  echo "GATE WARN: omega-inspector not in PATH" >&2
fi

echo "=== [2/4] POSITIVE CONTROLS ==="
"$LOCK_BIN" sources "$ARCHIVE_DIR"
"$LOCK_BIN" seed "$SEED_TCC_DIR"
"$LOCK_BIN" verify "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz" "527e4bad7a6d71668e905608c82db7c6eda44d9fd2ed9ce3c758e291e024cc4d"

POS_RECEIPT="$GATE_TMP/pos-receipt"
sh "$SCRIPT_DIR/tier1-mono-fsharp.sh" \
  --mode probe-and-referee \
  --only-verify \
  --work-dir "$WORK_DIR" \
  --archive-dir "$ARCHIVE_DIR" \
  --prefix "$PREFIX" \
  --seed-tcc-dir "$SEED_TCC_DIR" \
  --omc "$OMC_BIN" \
  --receipt-dir "$POS_RECEIPT"

grep -q "rung2_probe_mono_configure	omega-cc	FAIL_EXPECTED_CAPABILITY" "$POS_RECEIPT/receipt.tsv"
grep -q "rung5_fsharp_exec	probe-and-referee	PASS" "$POS_RECEIPT/receipt.tsv"

# Tier-2 non-strict check prints honest BLOCKED_PREREQ with rc=0
sh "$SCRIPT_DIR/tier2-vmr-handoff.sh" \
  --prefix "$PREFIX" \
  --lock-bin "$LOCK_BIN" \
  --receipt-dir "$GATE_TMP/t2-pos" > "$GATE_TMP/t2-pos.out"
grep -q "tier1_mono	PASS" "$GATE_TMP/t2-pos/tier2-handoff.tsv"
grep -q "tier1_fsc_exe	PASS" "$GATE_TMP/t2-pos/tier2-handoff.tsv"
grep -q "tier2_omega_cxx20	BLOCKED_PREREQ" "$GATE_TMP/t2-pos/tier2-handoff.tsv"

echo "=== [3/4] NEGATIVE CONTROLS (5/5 MUST FAIL CLOSED) ==="
NEG_PASS=0

# NC1: Tampered mono tarball (1 byte appended in disposable copy)
mkdir -p "$GATE_TMP/bad-mono"
ln -s "$ARCHIVE_DIR/fsharp-10.2.3.tar.gz" "$GATE_TMP/bad-mono/fsharp-10.2.3.tar.gz"
printf "tampered-mono-archive" > "$GATE_TMP/bad-mono/mono-6.12.0.199.tar.xz"
if "$LOCK_BIN" sources "$GATE_TMP/bad-mono" >/dev/null 2>&1; then
  echo "GATE FAIL: NC1 tampered mono tarball accepted!" >&2; exit 1
fi
NEG_PASS=$((NEG_PASS + 1))

# NC2: Tampered fsharp tarball
mkdir -p "$GATE_TMP/bad-fs"
ln -s "$ARCHIVE_DIR/mono-6.12.0.199.tar.xz" "$GATE_TMP/bad-fs/mono-6.12.0.199.tar.xz"
printf "tampered-fsharp-archive" > "$GATE_TMP/bad-fs/fsharp-10.2.3.tar.gz"
if "$LOCK_BIN" sources "$GATE_TMP/bad-fs" >/dev/null 2>&1; then
  echo "GATE FAIL: NC2 tampered fsharp tarball accepted!" >&2; exit 1
fi
NEG_PASS=$((NEG_PASS + 1))

# NC3: Missing/nonexistent OMEGA_CC
if sh "$SCRIPT_DIR/tier1-mono-fsharp.sh" \
    --mode omega-cc --only-probe \
    --omega-cc "$GATE_TMP/does-not-exist-tcc" \
    --work-dir "$WORK_DIR" --archive-dir "$ARCHIVE_DIR" \
    --omc "$OMC_BIN" --receipt-dir "$GATE_TMP/nc3" >/dev/null 2>&1; then
  echo "GATE FAIL: NC3 missing OMEGA_CC accepted!" >&2; exit 1
fi
NEG_PASS=$((NEG_PASS + 1))

# NC4: Strict --mode omega-cc with real omega-tccgo must refuse (never silently fall back to gcc)
if sh "$SCRIPT_DIR/tier1-mono-fsharp.sh" \
    --mode omega-cc --only-probe \
    --seed-tcc-dir "$SEED_TCC_DIR" \
    --work-dir "$WORK_DIR" --archive-dir "$ARCHIVE_DIR" \
    --omc "$OMC_BIN" --receipt-dir "$GATE_TMP/nc4" >/dev/null 2>&1; then
  echo "GATE FAIL: NC4 strict --mode omega-cc silently succeeded!" >&2; exit 1
fi
NEG_PASS=$((NEG_PASS + 1))

# NC5: Tier-2 VMR --require-ready without OMEGA_CXX must fail closed
if sh "$SCRIPT_DIR/tier2-vmr-handoff.sh" \
    --prefix "$PREFIX" --lock-bin "$LOCK_BIN" \
    --require-ready >/dev/null 2>&1; then
  echo "GATE FAIL: NC5 tier2 --require-ready passed without OMEGA_CXX!" >&2; exit 1
fi
NEG_PASS=$((NEG_PASS + 1))
echo "NEGATIVE_CONTROLS_PASS=$NEG_PASS/5"

echo "=== [4/4] MUTATION SELF-CHECKS (5/5 MUST BE CAUGHT) ==="
MUT_CAUGHT=0

# Helper: build mutated lock.om copy
build_mut_lock() {
  mfile="$1"
  mout="$2"
  munit="$GATE_TMP/mut.units"
  cat > "$munit" <<U
decls $mfile
raw seed/build/common.om
body $mfile
U
  (
    cd "$REPO_ROOT"
    "$GATE_TMP/compose" --manifest "$munit" > "$GATE_TMP/mut_composed.om"
    "$OMC_BIN" --target "$tgt" < "$GATE_TMP/mut_composed.om" > "$mout"
    chmod +x "$mout"
  )
}

# M1: Skip SHA-256 byte compare loop in lock.om (for i ulong 64 -> for i ulong 0)
sed "s/for i ulong 64/for i ulong 0/" "$SCRIPT_DIR/lock.om" > "$GATE_TMP/m1_lock.om"
build_mut_lock "$GATE_TMP/m1_lock.om" "$GATE_TMP/m1_lock"
if "$GATE_TMP/m1_lock" sources "$GATE_TMP/bad-mono" >/dev/null 2>&1; then
  echo "MUTANT CAUGHT [M1_LOCK_SKIP_HASH_LOOP]: accepted tampered mono archive (detected by NC1)"
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
else
  echo "GATE FAIL: M1 mutant did not alter behavior" >&2; exit 1
fi

# M2: Flip 1 hex digit of df_mono_sha pin in lock.om
sed "s/c0850d545353a6ba/d0850d545353a6ba/" "$SCRIPT_DIR/lock.om" > "$GATE_TMP/m2_lock.om"
build_mut_lock "$GATE_TMP/m2_lock.om" "$GATE_TMP/m2_lock"
if ! "$GATE_TMP/m2_lock" sources "$ARCHIVE_DIR" >/dev/null 2>&1; then
  echo "MUTANT CAUGHT [M2_LOCK_CORRUPTED_PIN]: rejected valid mono archive (detected by positive pin check)"
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
else
  echo "GATE FAIL: M2 mutant survived positive check!" >&2; exit 1
fi

# M3: Remove fail-closed exit 1 in --mode omega-cc
sed "/never silently falls back/{n;s/exit 1/true # MUTANT_M3/;}" "$SCRIPT_DIR/tier1-mono-fsharp.sh" > "$GATE_TMP/m3_tier1.sh"
chmod +x "$GATE_TMP/m3_tier1.sh"
if REPO_ROOT="$REPO_ROOT" sh "$GATE_TMP/m3_tier1.sh" \
    --mode omega-cc --only-probe \
    --seed-tcc-dir "$SEED_TCC_DIR" \
    --work-dir "$WORK_DIR" --archive-dir "$ARCHIVE_DIR" \
    --omc "$OMC_BIN" --receipt-dir "$GATE_TMP/m3_rec" >/dev/null 2>&1; then
  echo "MUTANT CAUGHT [M3_TIER1_SILENT_OMEGA_FALLBACK]: failed open in strict omega-cc mode (detected by NC4)"
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
else
  echo "GATE FAIL: M3 mutant did not trigger NC4" >&2; exit 1
fi

# M4: Corrupt expected output check in verify_fsharp.fs -> verify_live_fsharp must fail
cp "$SCRIPT_DIR/verify_fsharp.fs" "$GATE_TMP/m4_verify.fs"
sed "s/rExpr = 40L/rExpr = 41L/" "$GATE_TMP/m4_verify.fs" > "$GATE_TMP/m4_verify_bad.fs"
mkdir -p "$GATE_TMP/m4_out"
cp "$PREFIX/lib/mono/fsharp/FSharp.Core.dll" "$GATE_TMP/m4_out/FSharp.Core.dll"
timeout 60 "$PREFIX/bin/mono" "$PREFIX/lib/mono/fsharp/fsc.exe" \
  --nologo --simpleresolution --noframework \
  -r:"$PREFIX/lib/mono/4.5/mscorlib.dll" \
  -r:"$PREFIX/lib/mono/4.5/System.dll" \
  -r:"$PREFIX/lib/mono/4.5/System.Core.dll" \
  -r:"$PREFIX/lib/mono/fsharp/FSharp.Core.dll" \
  -o:"$GATE_TMP/m4_out/bad.exe" \
  "$GATE_TMP/m4_verify_bad.fs" >/dev/null 2>&1
if ! timeout 30 "$PREFIX/bin/mono" "$GATE_TMP/m4_out/bad.exe" >/dev/null 2>&1; then
  echo "MUTANT CAUGHT [M4_FSHARP_VERIFY_ARITH]: mutated F# verification program exited non-zero"
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
else
  echo "GATE FAIL: M4 mutant survived F# execution check!" >&2; exit 1
fi

# M5: Ignore missing OMEGA_CXX in tier2-vmr-handoff.sh
sed "s/BLOCKERS=\$((BLOCKERS + 1))/BLOCKERS=\$BLOCKERS # MUTANT_M5/" "$SCRIPT_DIR/tier2-vmr-handoff.sh" > "$GATE_TMP/m5_tier2.sh"
chmod +x "$GATE_TMP/m5_tier2.sh"
if sh "$GATE_TMP/m5_tier2.sh" --prefix "$PREFIX" --lock-bin "$LOCK_BIN" --require-ready >/dev/null 2>&1; then
  echo "MUTANT CAUGHT [M5_TIER2_IGNORE_BLOCKERS]: bypassed --require-ready gate (detected by NC5)"
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
else
  echo "GATE FAIL: M5 mutant did not trigger NC5" >&2; exit 1
fi

echo "DOTNET_BOOT_GATE PASS positive=OK negative_controls=${NEG_PASS}/5 mutants=${MUT_CAUGHT}/5"
