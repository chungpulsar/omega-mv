#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# build.sh -- compile tools/words/{words,gen5}.om with the seeded omc. Run from anywhere: sh tools/words/build.sh
# words.om follows the seeded SHA-256 core and tools/codebook/codebook.om, composed as tools/codebook/build.sh does.
set -eu
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$R"
OMC=${OMC:-seed/out/omc}
B=${B:-build/words}
SRC=${SRC:-tools/words/words.om}
mkdir -p "$B"
{ printf 'om2\n'; grep '^abstract ' tools/codebook/codebook.om; sed '/^fn sha256 /,$d' seed/trace/sha256.om; grep -v '^abstract ' tools/codebook/codebook.om; cat "$SRC"; } > "$B/words.full.om"
"$OMC" < "$B/words.full.om" > "$B/words"
"$OMC" < tools/words/gen5.om > "$B/gen5"
chmod +x "$B/words" "$B/gen5"
sha256sum "$OMC" "$SRC" tools/words/gen5.om tools/words/gen3.tsv tools/words/gen5.tsv "$B/words" "$B/gen5"
