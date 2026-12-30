#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-ensures-result.sh [OMC]: an `ensures` rule may calculate with `result` and must not change it. On x86-64 up to
# 2.1.4 the rule's own arithmetic was written over the value being returned: half of 84 came back as 84.
set -u
cd "$(dirname "$0")/../.."
case $(uname -m) in x86_64) d=seed/out/omc-x86_64 a=x86linux ;; *) d=seed/out/omc a=a64linux ;; esac
omc=${1:-$d}
w=$(mktemp -d "${TMPDIR:-/tmp}/ensures.XXXXXX"); trap 'rm -rf "$w"' EXIT
rc=0
# x86linux always runs, on an Arm machine through qemu-x86_64; a64linux only where Arm programs run.
one() { # target, runner, rule
  printf 'target %s\nom2\nfn half x uint to uint\n  ensures %s\n  ret div x 2\nend\nfn main to int\n  ret int half 84\nend\n' "$1" "$3" > "$w/p.om"
  "$omc" < "$w/p.om" > "$w/p" 2> "$w/err" && chmod +x "$w/p" || { echo "FAIL $1 ensures $3: does not compile"; rc=1; return; }
  $2 "$w/p"; r=$?
  [ $r = 42 ] || { echo "FAIL $1 ensures $3: half of 84 gave $r"; rc=1; }; }
x= q=
[ $a = x86linux ] || x=qemu-x86_64
[ $a = a64linux ] || q=$(command -v qemu-aarch64)
while IFS= read -r e; do
  one x86linux "$x" "$e"
  [ $a = x86linux ] && [ -z "$q" ] || one a64linux "$q" "$e"
done <<'O'
eq mul result 2 x
eq shl result 1 x
eq add result result x
eq sub x result result
eq x mul result 2
eq xor result 7 45
le add result 1 x
eq rem result 5 2
ne neg int result 5
eq div result 2 21
eq and result 255 42
eq add mul result 1 result x
gt add result x result
O
[ $rc = 0 ] && echo "ENSURES RESULT PASS" || echo "ENSURES RESULT FAIL"
exit $rc
