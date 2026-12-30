#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# mutate.sh -- each mutant in tools/<T>/mutants.txt (name|sed expression) must make tools/<T>/test.py fail.
# Run from anywhere:  sh tools/words/mutate.sh words|inst     The unchanged source is tested first.
# A kill is a finished run with failed checks; a mutant that does not apply, compile or finish is an error.
set -u
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd); cd "$R"
T=${1:-}
case $T in words|inst) ;; *) echo "usage: mutate.sh words|inst" >&2; exit 2 ;; esac
M=$(mktemp -d "${TMPDIR:-/tmp}/$T-mut.XXXXXX") || exit 2
trap 'rm -rf "$M"' EXIT
export TMPDIR="$M"
SRC0=tools/$T/$T.om
check() { # build directory -> survived | killed | error
  BIN=$1/$T GEN5=$1/gen5 python3 "tools/$T/test.py" > "$1/log" 2>&1; rc=$?
  tot=$(grep '^TOTAL ' "$1/log" | tail -1)
  case "$rc $tot" in
    "0 TOTAL pass="*" fail=0 skip=0") echo survived ;;
    "1 TOTAL pass="*) if grep -q '^FAIL ' "$1/log"; then echo killed; else echo error; fi ;;
    *) echo error ;;
  esac
}
B=$M/base sh "tools/$T/build.sh" > /dev/null || { echo "BASELINE does not build"; exit 5; }
[ "$(check "$M/base")" = survived ] || { echo "BASELINE does not pass"; tail -5 "$M/base/log"; exit 5; }
n=0; killed=0; err=0
while IFS='|' read -r name expr; do
  n=$((n+1)); d=$M/$n; mkdir "$d"
  sed "$expr" "$SRC0" > "$d/src.om"
  if cmp -s "$d/src.om" "$SRC0"; then echo "MUTANT $name: DID NOT APPLY"; err=$((err+1)); continue; fi
  if ! B=$d SRC=$d/src.om sh "tools/$T/build.sh" > "$d/build" 2>&1; then echo "MUTANT $name: DOES NOT BUILD ($(tail -1 "$d/build"))"; err=$((err+1)); continue; fi
  v=$(check "$d")
  [ "$v" != killed ] || killed=$((killed+1))
  [ "$v" != error ] || err=$((err+1))
  echo "MUTANT $name: $v"
done < "tools/$T/mutants.txt"
echo "MUTANTS $n KILLED $killed ERRORS $err"
[ "$n" -gt 0 ] && [ "$killed" = "$n" ]
