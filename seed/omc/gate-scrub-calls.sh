#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# gate-scrub-calls.sh [OMC] -- a value held over a call survives a scrub in the called function. scrub clears
# X19..X26 and V0..V31, so a caller must save what it keeps there. Each program checks its own answer and exits 0.
# Control: the compiler rebuilt without the marks that say a call can reach a scrub must fail every program.
set -eu
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd); cd "$R"
OMC=${1:-${OMC:-seed/out/omc}}
[ "$(uname -s)-$(uname -m)" = Linux-aarch64 ] || { echo "NOT_RUN gate-scrub-calls: needs Linux aarch64"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
answer() { "$1" < "$2" > "$T/p" || return 9; chmod +x "$T/p"; rc=0; "$T/p" 2>/dev/null || rc=$?; return $rc; }
sed 's/^if or ne get crg_scr 0 0 ne and shr m 40 1 0$/if ne ulong 0 0/;s/^put crg_us 0 1$/put crg_us 0 0/' seed/omc/omc.om > "$T/mut.om"
cmp -s "$T/mut.om" seed/omc/omc.om && { echo "FAIL gate-scrub-calls: control was not planted"; exit 1; }
"$OMC" < "$T/mut.om" > "$T/mut"; chmod +x "$T/mut"
n=0
for f in seed/omc/tests/scrub-calls/*.om; do
  answer "$OMC" "$f" || { echo "FAIL $f: exit $?"; exit 1; }
  if (answer "$T/mut" "$f") 2>/dev/null; then echo "FAIL $f: the broken control passed"; exit 1; fi
  n=$((n+1)); echo "PASS $f (and the broken control fails it)"
done
[ "$n" -ge 3 ] || { echo "FAIL gate-scrub-calls: $n programs"; exit 1; }
echo "PASS gate-scrub-calls $n programs"
