#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-cross.sh -- the same programs through the x86-64 and the Arm compiler must give the same, right answer.
#   1. tests/cross: one small program for each bug found on Dec 30, 2026, with its known exit code
#      and the programs in tests/cross/refused: a contract without om2 on the first line must stop the build
#   2. seed/host/tests: every host-word test, x86-64 result against Arm result
#   3. gate_cross.om: CROSS_COUNT random programs (default 600) from CROSS_SEED (default 1), each with a known answer
# A wrong answer, a compiler crash, or a program that only the x86-64 side refuses fails the gate. A clean refusal that
# both sides give, or error 12 (out of registers) on the Arm side alone, is counted and printed, and must stay rare.
# Usage: sh seed/omc/gate-cross.sh [path/to/omc]
# Needs Linux on x86-64 or Arm, and qemu-user for the other one (qemu-aarch64 or qemu-x86_64). CROSS_JOBS: default 4.
set -eu
cd "$(dirname "$0")/../.."
OMC="${1:-seed/out/omc}"
case "$OMC" in /*) ;; *) OMC="$PWD/$OMC" ;; esac
bad() { printf 'FAIL [cross] %s\n' "$*" >&2; exit 1; }
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) X=; A=qemu-aarch64; HT=x86linux ;;
  Linux-aarch64) X=qemu-x86_64; A=; HT=a64linux ;;
  *) echo "NOT_RUN gate-cross: needs Linux on x86-64 or Arm" >&2; exit 3 ;;
esac
command -v "$X$A" >/dev/null || bad "needs $X$A (package qemu-user)"
command -v timeout >/dev/null || bad "needs timeout"
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-cross.XXXXXX")"
trap 'rm -rf "$T"' EXIT INT TERM
export OMC X A T

# one side: compile $1 for target $2 into $3, run it with $4 (or directly); prints the exit code, E<code> when refused
cat > "$T/side.sh" <<'EOF'
c=0
"$OMC" --target "$2" --out "$3" < "$1" > /dev/null 2> "$3.err" || c=$?
if [ "$c" != 0 ]; then echo "E$c"; exit 0; fi
chmod 755 "$3"; mkdir -p "$3.d"; r=0
( cd "$3.d" && exec timeout 20 $4 "$3" < /dev/null > "$3.out" 2> /dev/null ) || r=$?
echo "$r"
EOF
# both sides of one program: name file [want-exit want-output]
cat > "$T/both.sh" <<'EOF'
n=$1; f=$2; p="$T/run/$n"
x=$(sh "$T/side.sh" "$f" x86linux "$p.x" "$X")
a=$(sh "$T/side.sh" "$f" a64linux "$p.a" "$A")
v=ok
case "$x/$a" in
  E*/E12) v=refused-both; [ "$x" = E12 ] || v=refused-both ;;
  E*/E*) v=refused-both; [ "$x" = "$a" ] || v=BAD ;;
  */E12) v=refused-arm ;;
  *E*) v=BAD ;;
esac
case "$x" in E1[0-9][0-9]|E2*[0-9][0-9]) v=BAD ;; esac
case "$a" in E1[0-9][0-9]|E2*[0-9][0-9]) v=BAD ;; esac
if [ $# -ge 3 ]; then
  case "$x" in E*) ;; *) [ "$x" = "$3" ] || v=BAD; [ $# -lt 4 ] || cmp -s "$p.x.out" "$4" || v=BAD ;; esac
  case "$a" in E*) ;; *) [ "$a" = "$3" ] || v=BAD; [ $# -lt 4 ] || cmp -s "$p.a.out" "$4" || v=BAD ;; esac
elif [ "$v" = ok ]; then
  [ "$x" = "$a" ] && cmp -s "$p.x.out" "$p.a.out" || v=BAD
fi
echo "$v $n x86-64=$x arm=$a want=${3:-same}"
rm -rf "$p".*
EOF
run_list() { # reads argument lines, runs them CROSS_JOBS at a time
  mkdir -p "$T/run"
  xargs -P "${CROSS_JOBS:-4}" -L 1 sh "$T/both.sh" > "$T/$1.res"
  if grep '^BAD' "$T/$1.res" > "$T/badlist"; then head -20 "$T/badlist" >&2; bad "$1: $(wc -l < "$T/badlist") programs differ or are wrong"; fi
}
count() { grep -c "^$1 " "$T/$2.res" || true; }

while read -r n want; do echo "$n $PWD/seed/omc/tests/cross/$n.om $want"; done < seed/omc/tests/cross/list | run_list known
[ "$(count ok known)" = "$(wc -l < seed/omc/tests/cross/list | tr -d ' ')" ] || { cat "$T/known.res" >&2; bad "a known case was refused"; }
echo "PASS [cross] known bugs: $(count ok known) programs right on both"

# A rule that would never be checked stops the build, and the message says why.
WHY="requires, ensures and invariant are checked only with om2 on the first line"
while read -r n line; do
  for t in x86linux a64linux a64macos; do
    c=0; "$OMC" --target $t --out "$T/p" < "seed/omc/tests/cross/$n.om" > /dev/null 2> "$T/p.err" || c=$?
    [ "$c" = 30 ] || bad "$n: $t gave $c, expected error 30"
    [ "$(cat "$T/p.err")" = "omc: line $line: error 30: $WHY" ] || { cat "$T/p.err" >&2; bad "$n: $t gave the wrong message"; }
  done
  # The same program with om2 on the first line builds, and the rule stops it.
  { echo om2; cat "seed/omc/tests/cross/$n.om"; } > "$T/om2.om"
  c=0; "$OMC" --target "$HT" --out "$T/p" < "$T/om2.om" > /dev/null || c=$?
  [ "$c" = 0 ] || bad "$n with om2: refused with $c"
  chmod 755 "$T/p"; c=0; timeout 20 "$T/p" 2> /dev/null || c=$?
  case "$n" in *requires) w=109 ;; *) w=110 ;; esac
  [ "$c" = "$w" ] || bad "$n with om2: exit $c, expected $w"
done < seed/omc/tests/cross/refused
echo "PASS [cross] a rule without om2: $(wc -l < seed/omc/tests/cross/refused | tr -d ' ') programs refused with the reason"

# Device words that only the Arm compiler has (seed/host/README.md): x86-64 must refuse them with error 25.
ARM_ONLY="eventfd genlimit irqnovfio vfio vfioirq"
for n in $ARM_ONLY; do
  c=0; "$OMC" --target x86linux --out "$T/p" < "seed/host/tests/$n.om" > /dev/null 2>&1 || c=$?
  [ "$c" = 25 ] || bad "host word test $n: x86-64 gave $c, expected its refusal 25 (if it works now, take it off ARM_ONLY)"
done
# Device requests that qemu-user answers itself instead of the kernel: these are compiled for both, not compared.
for n in devcall uvmctl; do
  for t in x86linux a64linux; do "$OMC" --target $t --out "$T/p" < "seed/host/tests/$n.om" > /dev/null || bad "$n: $t refused"; done
done
for f in seed/host/tests/*.om; do
  n=${f##*/}; n=${n%.om}
  case " $ARM_ONLY devcall uvmctl " in *" $n "*) ;; *) echo "$n $PWD/$f" ;; esac
done | run_list host
echo "PASS [cross] host words: $(count ok host) same on both, $(count refused-both host) refused on both, 5 on Arm only, 2 not compared"

"$OMC" --target "$HT" --out "$T/gen" < seed/omc/gate_cross.om || bad "the generator did not compile"
chmod 755 "$T/gen"; mkdir "$T/gen.d"
N=${CROSS_COUNT:-600}; S=${CROSS_SEED:-1}
"$T/gen" "$T/gen.d" "$S" "$N" || bad "the generator stopped"
while read -r s rc; do echo "$s $T/gen.d/c$s.om $rc $T/gen.d/c$s.want"; done < "$T/gen.d/list.$S" | run_list random
ok=$(count ok random); ra=$(count refused-arm random); rb=$(count refused-both random)
[ "$ok" -ge $((N * 85 / 100)) ] || bad "only $ok of $N random programs ran on both"
echo "PASS [cross] random: $ok of $N right on both from seed $S; $ra out of registers on Arm only; $rb refused on both"
echo "GATE_CROSS PASS"
