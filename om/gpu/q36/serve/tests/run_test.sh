#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Extract exact production parser functions from om/gpu/q36/serve/serve_run.om and test them.
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
SERVE_RUN="$DIR/../serve_run.om"
ROOT=$(CDPATH= cd -- "$DIR/../../../../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
OUT="${1:-/tmp/dory2-m3-q36-test}"
mkdir -p "$OUT"
SRC="$OUT/test_max_tokens_combined.om"
BIN="$OUT/test_max_tokens"

extract_fn() {
  awk -v pat="^fn $1 " '
    $0 ~ pat { in_fn = 1; d = 1 }
    in_fn {
      print
      if ($1 == "if" || $1 == "while" || $1 == "for") d++
      else if ($1 == "end") { d--; if (d == 0) in_fn = 0 }
    }
  ' "$SERVE_RUN"
}

{
  printf "om2\n"
  sed -n "/^global qsReqBuf /p" "$SERVE_RUN"
  sed -n "/^text qsJsonKeyMt /p;/^text qsJsonKeyMct /p;/^text qsJsonKeyStrm /p" "$SERVE_RUN"
  sed -n "/^note \[qs-json-top-begin\]/,/^note \[qs-json-top-end\]/p" "$SERVE_RUN"
  extract_fn qsIsTrueAt
  extract_fn qsFindStream
  extract_fn qsIsCrLf2
  extract_fn qsFindHdrEnd
  cat "$DIR/test_max_tokens.om"
} > "$SRC"

timeout --kill-after=10s 60s "$OMC" --out "$BIN" < "$SRC"
chmod 755 "$BIN"
timeout --kill-after=10s 30s "$BIN"
