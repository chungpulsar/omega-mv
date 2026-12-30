#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# check.sh NANO5_BINARY MODEL_DIR : greedy 40 words must match the recorded answer, and layer 0 must repeat exactly.
# Needs a GB10 with about 70 GB of free memory. Loading takes about two minutes.
set -u
BIN=$1; M=$2; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
WANT="13125 1046 3339 1460 1327 24996 11205 1320 10188 1413 2906 1398 1327 4633 39062 31052 1320 1327 7451 1046 13125 1460 10540 1476 3644 140680 182055 4078 1569 1327 208758 62802 1044 1327 180207 28203 1044 1413 49737 137597"
IDS=$(seq -s, 1000 7 2393)
for i in 1 2 3 4 5 6 7 8 9 10; do "$BIN" "$M" "$IDS" 0 trace 1 2>&1 | grep '^layer' > "$T/$i"; done
[ -s "$T/1" ] || { echo "FAIL repeat: no output"; bad=1; }
for i in 2 3 4 5 6 7 8 9 10; do cmp -s "$T/1" "$T/$i" || { echo "FAIL repeat: run $i differs from run 1"; bad=1; }; done
GOT=$("$BIN" "$M" 1,2599,9056,1398,10188,1460 40 2>"$T/err" | sed -n 's/^generated *//p' | sed 's/ *$//')
[ "$GOT" = "$WANT" ] || { echo "FAIL words: $GOT"; bad=1; }
cat "$T/err"
[ $bad = 0 ] && echo "PASS nano5: 40 of 40 words, 10 of 10 repeats"
exit $bad
