#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Usage: sh examples/freenet/gate-bazinga-freenet.sh [path/to/freenet-omc]
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
omc=${1:-"$root/build/freenet-omc"}
case "$omc" in /*) ;; *) omc="$PWD/$omc" ;; esac
cd "$root"
src=examples/freenet
abi=$src/freenet_abi.om
contract=$src/bazinga_lattice_contract.om
oracle=$src/bazinga_freenet_oracle.js
packer=$src/bazinga_exports.om
rust=/tmp/freenet-verify-rs/target/release/freenet-verify-rs
mkdir -p build
work=$(mktemp -d "$root/build/bazinga-freenet.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
export TMPDIR="$work"

fail() { echo "GATE_BAZINGA_FREENET FAIL $*" >&2; exit 1; }
[ -x "$omc" ] || fail "missing staged WASM compiler $omc"
echo "BEGIN $(date -u +%FT%TZ) run=$(basename "$work") revision=$(git rev-parse HEAD) platform=$(uname -sm)"
node --version
sha256sum -c seed/out/omc.sha256
sha256sum "$omc" "$abi" "$contract" "$packer" "$oracle" "$src/freenet_oracle.js" "$src/gate-bazinga-freenet.sh" ||
  fail 'could not bind source inputs'

# Place all constants before the ABI functions for strict Inspector scans.
sed -n '/^const /p' "$contract" > "$work/combined.om"
cat "$abi" >> "$work/combined.om"
sed '/^const /d' "$contract" >> "$work/combined.om"
if command -v omega-inspector >/dev/null 2>&1; then
  omega-inspector scan "$work/combined.om" --strict --json
  omega-inspector scan "$packer" --strict --json
else
  echo "NOT_RUN omega-inspector unavailable"
fi
seed/out/omc < "$packer" > "$work/exports"
chmod +x "$work/exports"

compile() {
  "$omc" --target wasm --out "$2.raw" < "$1"
  "$work/exports" < "$2.raw" > "$2"
}

compile "$work/combined.om" "$work/first.wasm"
compile "$work/combined.om" "$work/second.wasm"
cmp "$work/first.wasm.raw" "$work/second.wasm.raw" || fail 'compiler output differs'
cmp "$work/first.wasm" "$work/second.wasm" || fail 'packaged WASM differs'
"$omc" --emit-ir < "$work/combined.om" > "$work/contract.ir"
"$omc" --target wasm --out "$work/from-ir.wasm" < "$work/contract.ir"
cmp "$work/from-ir.wasm" "$work/first.wasm.raw" || fail 'OSC1IR replay differs'
sha256sum "$work/combined.om" "$work/exports" "$work/contract.ir" "$work/first.wasm.raw" "$work/first.wasm"
echo "PASS deterministic 2x raw and packaged WASM, OSC1IR replay"
node "$oracle" "$work/first.wasm" "$work/contract.ir" > "$work/oracle.log" ||
  { cat "$work/oracle.log"; fail 'Node oracle'; }
cat "$work/oracle.log"
hash=$(sed -n 's/^PASS .* blake3=\([a-f0-9]*\) .*/\1/p' "$work/oracle.log")
[ "${#hash}" = 64 ] || fail 'missing BLAKE3'
if [ -e "$rust" ]; then
  sha256sum "$rust"
  "$rust" "$work/first.wasm" --abi-only > "$work/rust.log" ||
    { cat "$work/rust.log"; fail 'Rust verifier'; }
  cat "$work/rust.log"
  grep -Fq "blake3_code_hash=$hash" "$work/rust.log" || fail 'Rust BLAKE3 mismatch'
  grep -q '^PASS wasmparser+' "$work/rust.log" || fail 'missing wasmparser result'
  grep -q '^PASS wasmtime exports' "$work/rust.log" || fail 'missing Wasmtime result'
else
  echo "NOT_RUN optional Rust verifier absent at $rust"
fi

# Reject a control only for its intended observable failure. A build error,
# unchanged binary, generic assertion failure or runtime trap cannot count.
attempted=0
caught=0
mutant() {
  attempted=$((attempted + 1))
  name=$1
  expected=$3
  sed "$2" "$work/combined.om" > "$work/$name.om"
  compile "$work/$name.om" "$work/$name.wasm"
  if cmp -s "$work/first.wasm" "$work/$name.wasm"; then
    fail "$name unchanged"
  fi
  if node "$oracle" "$work/$name.wasm" > "$work/$name.log" 2>&1; then
    fail "$name survived"
  fi
  grep -Fq "$expected" "$work/$name.log" ||
    { cat "$work/$name.log"; fail "$name wrong failure"; }
  echo "PASS caught $name ($expected)"
  caught=$((caught + 1))
}

mutant revocation_min 's/if gt status frnt_r32/if lt status frnt_r32/' revocation-downgrade
mutant wrong_kind 's/^const FRNT_KIND_VALIDATE int 0$/const FRNT_KIND_VALIDATE int 2/' WrongResultKind
mutant unordered_ids 's/if ge za_cmp sub row step row 0/if gt za_cmp sub row step row 1/' key-order
mutant duplicate_id 's/if ge za_cmp sub row step row 0/if gt za_cmp sub row step row 0/' duplicate
mutant nonempty_delta 's/^  if eq cnt 0$/  if eq cnt 999/' nonempty-converged-delta
mutant overlap 's/^  frnt_w64 b add b 40$/  frnt_w64 b add b 32/' 'GuestMemoryError::Overlap'
mutant bad_status 's/gt st 3/gt st 4/' large-status
mutant gain_min 's/if gt gain frnt_r32/if lt gain frnt_r32/' independent-coordinate-maxima
mutant overflow_truncation '/if ge cnt ZA_CAP/{n;s/ret ZA_BAD/ret cnt/;}' 'expected InvalidUpdate'
mutant missing_gain_delta 's/gt frnt_r32 add src 44 frnt_r32 add peer 41/lt frnt_r32 add src 44 frnt_r32 add peer 41/' coordinate-delta
[ "$caught" -ge 5 ] || fail 'too few controls'
sha=$(sha256sum "$work/first.wasm" | cut -d' ' -f1)
artifact="build/bazinga-$sha.wasm"
if [ -e "$artifact" ]; then
  cmp "$work/first.wasm" "$artifact" || fail 'artifact hash collision'
else
  cp "$work/first.wasm" "$artifact"
fi
echo "GATE_BAZINGA_FREENET PASS mutants=$caught/$attempted wasm_bytes=$(wc -c < "$artifact") sha256=$sha artifact=$artifact end=$(date -u +%FT%TZ)"
