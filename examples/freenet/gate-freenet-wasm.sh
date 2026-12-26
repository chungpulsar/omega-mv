#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# examples/freenet/gate-freenet-wasm.sh -- Fail-closed verification gate for Pure-Omega Freenet 1.0 WASM Contract.
# Pure POSIX /bin/sh + Node read-only host oracle (zero Python/C/Rust codegen).
#
# Usage:
#   sh examples/freenet/gate-freenet-wasm.sh [path/to/omc]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-}"
if [ -z "$OMC" ]; then
  if [ -x "$ROOT/build/freenet-omc" ]; then
    OMC="$ROOT/build/freenet-omc"
  else
    OMC="$ROOT/seed/out/omc"
  fi
fi

case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

if [ ! -x "$OMC" ]; then
  echo "GATE_FREENET_WASM FAIL missing executable compiler: $OMC" >&2
  exit 2
fi

if ! command -v node >/dev/null 2>&1; then
  echo "GATE_FREENET_WASM FAIL missing node runtime" >&2
  exit 2
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-freenet-wasm.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

ABI="examples/freenet/freenet_abi.om"
CONTRACT="examples/freenet/kv_crdt_contract.om"
ORACLE="examples/freenet/freenet_oracle.js"

CHECKS=0

fail() {
  printf 'GATE_FREENET_WASM FAIL %s\n' "$*" >&2
  exit 1
}

pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [freenet-wasm] %s\n' "$*"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# 1. Compile contract twice via $OMC --target wasm and verify 2x byte-exact determinism.
cat "$ABI" "$CONTRACT" > "$TMP/combined.om"

"$OMC" --target wasm --out "$TMP/contract_1.wasm" < "$TMP/combined.om" > "$TMP/c1.out" 2>"$TMP/c1.err" \
  || fail "compile run 1 failed: $(cat "$TMP/c1.err")"
[ ! -s "$TMP/c1.out" ] || fail "compile --out wrote unexpected stdout"

"$OMC" --target wasm --out "$TMP/contract_2.wasm" < "$TMP/combined.om" > "$TMP/c2.out" 2>"$TMP/c2.err" \
  || fail "compile run 2 failed: $(cat "$TMP/c2.err")"

cmp -s "$TMP/contract_1.wasm" "$TMP/contract_2.wasm" \
  || fail "non-deterministic wasm output across 2 compiles"

WASM_SIZE=$(wc -c < "$TMP/contract_1.wasm" | tr -d ' \t\r\n')
WASM_SHA=$(sha256_file "$TMP/contract_1.wasm")
OMC_SHA=$(sha256_file "$OMC")
pass "2x deterministic pure-Omega compile size=${WASM_SIZE}B sha256=${WASM_SHA}"

# 2. Run Freenet 1.0 host oracle (zero imports, 7 exports, BLAKE3 CodeHash, BufferBuilder, bincode, CRDT laws, delta convergence).
ORACLE_OUT=$(node "$ORACLE" "$TMP/contract_1.wasm" 2>&1) \
  || fail "freenet_oracle failed: $ORACLE_OUT"
pass "$ORACLE_OUT"

# 3. Negative-control mutants: every mutant MUST compile and MUST be rejected by freenet_oracle.js.
run_mutant() {
  m_name="$1"
  m_sed="$2"
  m_expect="$3"
  sed "$m_sed" "$TMP/combined.om" > "$TMP/mut_${m_name}.om"
  if cmp -s "$TMP/combined.om" "$TMP/mut_${m_name}.om"; then
    fail "mutant $m_name did not modify source"
  fi
  "$OMC" --target wasm --out "$TMP/mut_${m_name}.wasm" < "$TMP/mut_${m_name}.om" 2>"$TMP/mut_${m_name}.err" \
    || fail "mutant $m_name failed to compile: $(cat "$TMP/mut_${m_name}.err")"
  if node "$ORACLE" "$TMP/mut_${m_name}.wasm" >"$TMP/mut_${m_name}.log" 2>&1; then
    fail "mutant $m_name ESCAPED oracle!"
  fi
  if ! grep -q "$m_expect" "$TMP/mut_${m_name}.log"; then
    fail "mutant $m_name failed for unexpected reason (expected '$m_expect'): $(cat "$TMP/mut_${m_name}.log")"
  fi
  pass "mutant caught: ${m_name} (${m_expect})"
}

run_mutant "wrong_result_kind" \
  's/^const FRNT_KIND_VALIDATE int 0$/const FRNT_KIND_VALIDATE int 2/' \
  "WrongResultKind"

run_mutant "corrupt_merge_min" \
  's/^      if gt vb vm$/      if lt vb vm/' \
  "AssertionError"

run_mutant "skip_validation" \
  's/^    frnt_w32 add pout 4 1$/    frnt_w32 add pout 4 0/' \
  "expected Invalid"

run_mutant "overlapping_buffer_builder" \
  's/^  frnt_w64 b add b 40$/  frnt_w64 b add b 32/' \
  "Overlap"

run_mutant "converged_nonempty_delta" \
  's/^  if eq diff_cnt 0$/  if eq diff_cnt 999/' \
  "converged delta"

run_mutant "allow_duplicate_keys" \
  's/^      if le k prev$/      if lt k prev/' \
  "duplicate-key"

run_mutant "wrong_err_discriminant" \
  's/^const FRNT_ERR_INVALID_UPDATE ulong 1$/const FRNT_ERR_INVALID_UPDATE ulong 3/' \
  "InvalidUpdate"

run_mutant "delta_emits_equal_entries" \
  's/^          if gt lv pv$/          if ge lv pv/' \
  "AssertionError"

printf 'GATE_FREENET_WASM PASS checks=%d wasm_bytes=%s omc_sha256=%s sha256=%s\n' \
  "$CHECKS" "$WASM_SIZE" "$OMC_SHA" "$WASM_SHA"
