#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Builds omega-gpu-stack for x86-64 with the RTX 4090 engine from gpu/nvidia/ada and checks `check --ada`.
#   sh apps/omega-gpu-stack/rtx4090_gate.sh          no GPU opened
#   sh apps/omega-gpu-stack/rtx4090_gate.sh --live   also runs the kernels; needs an RTX 4090 on x86-64 Linux
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
APP="$ROOT/apps/omega-gpu-stack"
ADA="$ROOT/gpu/nvidia/ada"
OUT="$APP/build"
HOST_ARCH=$(uname -m)
if [ -z "${OMC:-}" ]; then
  if [ "$HOST_ARCH" = x86_64 ]; then OMC="$ROOT/seed/out/omc-x86_64"; else OMC="$ROOT/seed/out/omc"; fi
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/ada-cli.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$OUT"
fail() { echo "FAIL $*" >&2; exit 1; }
run_x86() { if [ "$HOST_ARCH" = x86_64 ]; then "$@"; else qemu-x86_64 "$@"; fi; }

# The bring-up unit without its own main. Its stage lines move to stderr, so stdout carries only the verdict.
awk '/^fn main /{exit} {print}' "$ADA/rtx4090_bringup.om" | sed 's/^r = write 1 /r = write 2 /' > "$TMP/engine.om"
grep -q '^fn rb_live ' "$TMP/engine.om" || fail "rb_live missing from the engine"
grep -q 'write 1 ' "$TMP/engine.om" && fail "engine still writes to stdout"

# The SM121 encoder in this binary has a function named rb; the SM89 encoder uses rb as a parameter name.
sed 's/\brb\b/sm89_rb/g' "$ADA/sm89_enc.om" > "$TMP/enc.om"

# build NAME ENGINE_FILE...
build() {
  name=$1; shift
  { printf 'target x86linux\n'
    cat "$ROOT/si/directives/om2.om" "$ROOT/om/encoder/bw_enc_sm121.om" \
        "$ROOT/gpu/nvidia/native/nvrm/context.om" "$ROOT/gpu/nvidia/native/blackwell/vector.om" \
        "$ROOT/gpu/nvidia/native/blackwell/launch.om" "$ROOT/gpu/nvidia/native/blackwell/batch.om" \
        "$APP/common.om" "$APP/gb10_exec.om" "$APP/stack_cells_core.om" "$APP/stack_cells_libs.om" \
        "$@" "$APP/ada_cli.om" "$APP/stack_cli.om"
  } > "$TMP/$name.om"
  "$OMC" < "$TMP/$name.om" > "$TMP/$name" || fail "compile $name"
  chmod 755 "$TMP/$name"
}

# expect NAME EXIT STATUS: `check --ada --json` must exit EXIT and print exactly one line with STATUS.
expect() {
  rc=0; run_x86 "$TMP/$1" check --ada --json > "$TMP/o" 2> "$TMP/e" || rc=$?
  [ "$rc" = "$2" ] || fail "$1: exit $rc, expected $2"
  [ "$(wc -l < "$TMP/o" | tr -d ' ')" = 1 ] || fail "$1: stdout is not one JSON line"
  grep -q "\"status\":\"$3\"}\$" "$TMP/o" || fail "$1: $(cat "$TMP/o")"
  echo "ok   $1: exit $rc, $3"
}

echo "[1/4] build with the RTX 4090 engine, twice"
build cli "$ADA/context.om" "$ADA/qmd.om" "$TMP/enc.om" "$TMP/engine.om"
cp "$TMP/cli" "$TMP/cli1"
build cli "$ADA/context.om" "$ADA/qmd.om" "$TMP/enc.om" "$TMP/engine.om"
cmp "$TMP/cli" "$TMP/cli1" || fail "two builds differ"

echo "[2/4] verdicts, with stand-ins for the engine's result"
for r in 0:0:PASS 1:30:BLOCKED_HARDWARE 7:1:FAIL 95:95:MISSING_IMPLEMENTATION; do
  n=${r%%:*}; x=${r#*:}
  printf 'fn rb_live to int\n  ret %s\nend\n' "$n" > "$TMP/s$n.om"
  build "engine$n" "$TMP/s$n.om"
  expect "engine$n" "${x%%:*}" "${x#*:}"
done
build stub "$APP/ada_stub.om"
expect stub 95 MISSING_IMPLEMENTATION

echo "[3/4] refused flag mixes; the 20 host cells"
for a in --mutant --gb10 blas; do
  rc=0; run_x86 "$TMP/cli" check --ada $a > "$TMP/o" 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "--ada $a: exit $rc, expected 2"
done
run_x86 "$TMP/cli" check --host-only > "$TMP/o" || fail "host cells"
grep -q 'TOTAL: 20/20 PASS' "$TMP/o" || fail "host cells"
rc=0; run_x86 "$TMP/cli" check --host-only --mutant > "$TMP/o" || rc=$?
[ "$rc" = 1 ] || fail "host mutant not caught"

cp "$TMP/cli" "$OUT/omega-gpu-stack-x86_64"
echo "OMEGA_GPU_STACK_ADA_OFFLINE=PASS $(sha256sum "$OUT/omega-gpu-stack-x86_64" | cut -d' ' -f1)"

if [ "${1:-}" = --live ]; then
  echo "[4/4] live run on the RTX 4090"
  rc=0; run_x86 "$OUT/omega-gpu-stack-x86_64" check --ada > "$TMP/o" 2> "$TMP/e" || rc=$?
  cat "$TMP/e" "$TMP/o"
  [ "$rc" = 0 ] || fail "live run: exit $rc"
  # The verdict must rest on the engine's own stage lines, not on the exit code alone.
  for s in STAGE_A0_HOST_SEM STAGE_A1_SYSMEM STAGE_A1_VRAM STAGE_A1_QMD_CHAIN STAGE_A2_VRAM_COPY STAGE_A3_GEMM_256 RTX4090_LIVE_GATE; do
    grep -q "^$s=PASS" "$TMP/e" || fail "live run: no $s=PASS"
  done
  echo "OMEGA_GPU_STACK_ADA_LIVE=PASS"
else
  echo "[4/4] live run on the RTX 4090: NOT_RUN (add --live)"
fi
