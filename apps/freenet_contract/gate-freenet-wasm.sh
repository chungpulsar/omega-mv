#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/freenet_contract/gate-freenet-wasm.sh -- End-to-end verification gate for Pure-OM-2
# Freenet 1.0 WASM CRDT Contract + Rung-6 OSC1IR v7 linear memory & 63-byte exports.
# Host-only verification. Node is a read-only WebAssembly/guest_mem.rs oracle, never a generator.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OMC="${1:-$ROOT/seed/out/omc}"
[ -x "$OMC" ] || { echo "GATE_FREENET_WASM FAIL missing compiler: $OMC" >&2; exit 2; }
command -v node >/dev/null || { echo "GATE_FREENET_WASM NOT_RUN requires node" >&2; exit 3; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-freenet-wasm.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

fail() {
  printf 'GATE_FREENET_WASM FAIL %s\n' "$*" >&2
  exit 1
}

CHECKS=0
pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [%d] %s\n' "$CHECKS" "$*"
}

echo "=== 1. omega-inspector strict scan ==="
if command -v omega-inspector >/dev/null; then
  for f in seed/wasm/v7_front_lib.om seed/wasm/v7_wasm_cli.om \
           apps/freenet_contract/freenet_abi.om apps/freenet_contract/kv_lww_contract.om \
           apps/freenet_contract/gcounter_parity.om; do
    omega-inspector scan "$f" --strict --json > "$TMP/scan.json" || fail "omega-inspector $f"
  done
  pass "5/5 Pure-OM-2 files CLEAN under omega-inspector --strict"
fi

echo "=== 2. Build Rung-6 v7_wasm compiler ==="
{ printf 'om2\n'; cat seed/wasm/v7_front_lib.om seed/wasm/irwasm_lib.om seed/wasm/v7_wasm_cli.om; } > "$TMP/v7_wasm.om"
"$OMC" --out "$TMP/v7_wasm" < "$TMP/v7_wasm.om" 2> "$TMP/build.err" || fail "compile v7_wasm"
[ ! -s "$TMP/build.err" ] || fail "v7_wasm stderr non-empty"
chmod +x "$TMP/v7_wasm"
pass "compiled Rung-6 v7_wasm ($(wc -c < "$TMP/v7_wasm") bytes)"

echo "=== 3. Compile kv_lww_contract & gcounter_parity 2x and verify determinism ==="
{ printf 'om2\ntarget wasm\n'; cat apps/freenet_contract/freenet_abi.om apps/freenet_contract/kv_lww_contract.om; } > "$TMP/kv_lww.om"
"$TMP/v7_wasm" --emit-ir --out "$TMP/kv_lww.ir" "$TMP/kv_lww.om" || fail "emit kv_lww.ir"
node seed/wasm/v7/oracle.js check "$TMP/kv_lww.ir" | grep -qx 'ACCEPT v7' || fail "oracle check kv_lww.ir"
"$TMP/v7_wasm" --target wasm --out "$TMP/kv_lww_1.wasm" "$TMP/kv_lww.om" || fail "compile kv_lww 1"
"$TMP/v7_wasm" --target wasm --out "$TMP/kv_lww_2.wasm" "$TMP/kv_lww.om" || fail "compile kv_lww 2"
cmp "$TMP/kv_lww_1.wasm" "$TMP/kv_lww_2.wasm" || fail "kv_lww.wasm nondeterministic"
"$OMC" --target wasm --out "$TMP/unified.wasm" < "$TMP/kv_lww.om" || fail "unified compiler rejected v7 contract"
cmp "$TMP/kv_lww_1.wasm" "$TMP/unified.wasm" || fail "unified v7 contract differs from standalone frontend"

"$TMP/v7_wasm" --target wasm --out "$TMP/gc_1.wasm" apps/freenet_contract/gcounter_parity.om || fail "compile gcounter 1"
"$TMP/v7_wasm" --target wasm --out "$TMP/gc_2.wasm" apps/freenet_contract/gcounter_parity.om || fail "compile gcounter 2"
cmp "$TMP/gc_1.wasm" "$TMP/gc_2.wasm" || fail "gcounter.wasm nondeterministic"
pass "2x byte-identical kv_lww.wasm ($(wc -c < "$TMP/kv_lww_1.wasm") B) + gcounter.wasm ($(wc -c < "$TMP/gc_1.wasm") B) + oracle ACCEPT v7"

echo "=== 4. Freenet 1.0 guest_mem.rs + bincode 1.3 + CRDT laws + Kestrel 3-node sync ==="
node apps/freenet_contract/freenet_harness.js "$TMP/kv_lww_1.wasm" "$TMP/gc_1.wasm" || fail "freenet_harness.js"
pass "Freenet 1.0 ABI (6 exports, guest_mem.rs, bincode 1.3, monoid laws, minimal delta convergence, CodeHash)"

echo "=== 5. Check live engine availability (freenet-core / wasmtime) ==="
ENGINE_NOTE="node_webassembly_verified"
if command -v wasmtime >/dev/null 2>&1; then
  wasmtime --invoke __frnt__update_validates "$TMP/kv_lww_1.wasm" | grep -qx '1' || fail "wasmtime invoke"
  ENGINE_NOTE="$ENGINE_NOTE wasmtime=PASS"
else
  ENGINE_NOTE="$ENGINE_NOTE wasmtime=NOT_INSTALLED"
fi
if command -v freenet >/dev/null 2>&1 || command -v freenet-core >/dev/null 2>&1; then
  ENGINE_NOTE="$ENGINE_NOTE freenet_cli=PRESENT"
else
  ENGINE_NOTE="$ENGINE_NOTE freenet_core=NOT_INSTALLED"
fi
echo "ENGINE_CHECK $ENGINE_NOTE"
pass "live engine check reported honestly ($ENGINE_NOTE)"

echo "=== 6. Injected mutation self-checks (6 mutants across v7 lowering, ABI, and CRDT) ==="
# M1: v7_front_lib allows global count 0
sed 's/if or eq u_cnt 0 gt u_cnt W7_MAX_COUNT/if gt u_cnt W7_MAX_COUNT/' seed/wasm/v7_front_lib.om > "$TMP/m1_lib.om"
cmp -s seed/wasm/v7_front_lib.om "$TMP/m1_lib.om" && fail "M1 no-op"
{ printf 'om2\n'; cat "$TMP/m1_lib.om" seed/wasm/irwasm_lib.om seed/wasm/v7_wasm_cli.om; } > "$TMP/m1_cli.om"
"$OMC" --out "$TMP/m1_cli" < "$TMP/m1_cli.om" || fail "compile M1"
chmod +x "$TMP/m1_cli"
printf 'global z uchar 0\nfn f to void\n  ret\nend\n' > "$TMP/m1_in.om"
"$TMP/m1_cli" --emit-ir --out "$TMP/m1.ir" "$TMP/m1_in.om" || fail "M1 expected emit"
if node seed/wasm/v7/oracle.js check "$TMP/m1.ir" >/dev/null 2>&1; then
  fail "M1_V7_ZERO_COUNT not caught"
fi
pass "mutant M1_V7_ZERO_COUNT caught"

# Helper to test a contract mutant (expects freenet_harness.js to FAIL)
test_contract_mutant() {
  mid="$1"
  abi_f="$2"
  kv_f="$3"
  { printf 'om2\ntarget wasm\n'; cat "$abi_f" "$kv_f"; } > "$TMP/${mid}.om"
  "$TMP/v7_wasm" --target wasm --out "$TMP/${mid}.wasm" "$TMP/${mid}.om" || fail "compile mutant $mid"
  if node apps/freenet_contract/freenet_harness.js "$TMP/${mid}.wasm" > "$TMP/${mid}.log" 2>&1; then
    fail "mutant $mid SURVIVED harness!"
  fi
  pass "mutant $mid caught ($(head -n 1 "$TMP/${mid}.log"))"
}

# M2: ABI overlap (last_write counter overlaps BufferBuilder at b+24 instead of b+40)
sed 's/abi_wr64 add u_b 24 add u_b 40/abi_wr64 add u_b 24 add u_b 24/' apps/freenet_contract/freenet_abi.om > "$TMP/m2_abi.om"
cmp -s apps/freenet_contract/freenet_abi.om "$TMP/m2_abi.om" && fail "M2 no-op"
test_contract_mutant M2_ABI_OVERLAP_BUILDER "$TMP/m2_abi.om" apps/freenet_contract/kv_lww_contract.om

# M3: ABI wrong ResultKind discriminant for update_state (2 -> 3)
sed 's/const ABI_KIND_UPDATE uint 2/const ABI_KIND_UPDATE uint 3/' apps/freenet_contract/freenet_abi.om > "$TMP/m3_abi.om"
cmp -s apps/freenet_contract/freenet_abi.om "$TMP/m3_abi.om" && fail "M3 no-op"
test_contract_mutant M3_ABI_WRONG_KIND "$TMP/m3_abi.om" apps/freenet_contract/kv_lww_contract.om

# M4: CRDT drops equal-timestamp tie-break (breaks commutativity A U B != B U A)
sed 's/if gt u_a0 u_b0/if ge u_a0 0/' apps/freenet_contract/kv_lww_contract.om > "$TMP/m4_kv.om"
cmp -s apps/freenet_contract/kv_lww_contract.om "$TMP/m4_kv.om" && fail "M4 no-op"
test_contract_mutant M4_CRDT_BREAK_COMMUTATIVITY apps/freenet_contract/freenet_abi.om "$TMP/m4_kv.om"

# M5: CRDT accepts unsorted/duplicate keys in kv_valid_state
sed 's/if le u_k u_prev/if eq u_k 18446744073709551615/' apps/freenet_contract/kv_lww_contract.om > "$TMP/m5_kv.om"
cmp -s apps/freenet_contract/kv_lww_contract.om "$TMP/m5_kv.om" && fail "M5 no-op"
test_contract_mutant M5_CRDT_ACCEPT_UNSORTED apps/freenet_contract/freenet_abi.om "$TMP/m5_kv.om"

# M6: CRDT delta drops equal-timestamp fingerprint check (breaks concurrent tie-break delta convergence)
sed 's/if ne kv_fp abi_rd64 add u_e 16 abi_rd64 add u_e 24 abi_rd32 add u_m 16/if eq u_st 18446744073709551615/' apps/freenet_contract/kv_lww_contract.om > "$TMP/m6_kv.om"
cmp -s apps/freenet_contract/kv_lww_contract.om "$TMP/m6_kv.om" && fail "M6 no-op"
test_contract_mutant M6_CRDT_DROP_TIEBREAK_DELTA apps/freenet_contract/freenet_abi.om "$TMP/m6_kv.om"

printf 'GATE_FREENET_WASM PASS checks=%d\n' "$CHECKS"
