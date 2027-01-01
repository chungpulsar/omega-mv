#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Runs tok_long_run.om against the real tokenizer functions of qwen4_nvrm_unified.om. CPU only.
# Usage: sh tests/qwen4_nvrm/tok_long_run.sh   (OMC= and SRC= override the compiler and the source)
set -eu
cd "$(dirname "$0")/../.."
OMC=${OMC:-seed/out/omc}
SRC=${SRC:-om/gpu/engine/qwen4_nvrm_unified.om}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{ printf 'om2\n'
  sed -n '/^const Q36_VOCAB_MAX /,/^global q36TokNext /p' "$SRC"
  for f in q36TokFnvIn q36TokMatchPoolIn q36TokLookupIn q36MrgLookup q36BpeToLow q36BpeIsLetter \
    q36BpeIsDigit q36BpeIsNl q36BpeIsWs q36BpeIsPunct q36BpeNextPiece q36BpeEncodePiece q36BpeAppendBuf; do
    awk -v f="$f" '$1=="fn"{on=($2==f)} on{print}' "$SRC"
  done
  cat tests/qwen4_nvrm/tok_long_run.om; } > "$d/t.om"
cp "$d/t.om" "${KEEP:-/dev/null}"; "$OMC" < "$d/t.om" > "$d/t" || { cat "$d/t"; exit 2; }
chmod +x "$d/t"
rc=0; "$d/t" || rc=$?
[ $rc -eq 0 ] || echo "TOK_LONG_RUN FAIL status=$rc"
exit $rc
