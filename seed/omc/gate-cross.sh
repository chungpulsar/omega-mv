#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-cross.sh -- the same programs through the x86-64 and the Arm compiler must give the same, right answer.
#   1. tests/cross: one small program for each bug found on Dec 30, 2026, with its known exit code
#      and the programs in tests/cross/refused: a contract without om2 on the first line must stop the build
#   2. seed/host/tests: every host-word test, x86-64 result against Arm result
#   3. gate_cross.om: CROSS_COUNT random programs (default 600) from CROSS_SEED (default 1), each with a known answer
#   4. gate_vec.om: VEC_COUNT random programs (default 600) from VEC_SEED (default 1) that use the vector words, 128 and 256
#      bits, each with a known answer
#   5. gate_checks.om: CHECKS_COUNT random programs (default 400) from CHECKS_SEED (default 1) built twice, by the compiler
#      and by one that never removes a check, which must do the same, traps included; and as many with a lot of live values
#   6. tests/cross/errors: programs that must stop the build with a given error on both, and the effects of a program
# A wrong answer, a compiler crash, or a program that only the x86-64 side refuses fails the gate. A clean refusal that
# both sides give, or error 12 (out of registers) on the Arm side alone, is counted and printed, and must stay rare.
# In part 4 alone error 12 may also come from the x86-64 side alone.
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
  E12/*) v=refused-x86 ;;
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
  if grep -E "^BAD${2:-|^refused-x86}" "$T/$1.res" > "$T/badlist"; then head -20 "$T/badlist" >&2; bad "$1: $(wc -l < "$T/badlist") programs differ or are wrong"; fi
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

"$OMC" --target "$HT" --out "$T/vgen" < seed/omc/gate_vec.om || bad "the vector generator did not compile"
chmod 755 "$T/vgen"; mkdir "$T/vec.d"
N=${VEC_COUNT:-600}; S=${VEC_SEED:-1}
"$T/vgen" "$T/vec.d" "$S" "$N" || bad "the vector generator stopped"
while read -r s rc; do echo "$s $T/vec.d/c$s.om $rc $T/vec.d/c$s.want"; done < "$T/vec.d/list.$S" | run_list vector " "
ok=$(count ok vector); ra=$(count refused-arm vector); rx=$(count refused-x86 vector); rb=$(count refused-both vector)
[ "$ok" -ge $((N * 80 / 100)) ] || bad "only $ok of $N vector programs ran on both"
echo "PASS [cross] vectors: $ok of $N right on both from seed $S; out of registers: $ra on Arm only, $rx on x86-64 only; $rb refused on both"
# The compiler with every shortcut that rests on a proven range or fact switched off: each of these functions answers
# "not proven". A missing name fails here, so a renamed one can't leave the comparison empty.
PROOFS="rg_prvc rg_ebnd rg_ubnd rg_addok rg_uadd rg_mulok rg_umulok rg_convok rg_shok rg_divfl rg_nneg rg_andnoop rg_wbnd rg_fbnd en_prov rg_dblok rg_dblc"
awk -v names="$PROOFS" 'BEGIN { n = split(names, a, " "); for (i in a) want[a[i]] = 1 }
  { print } $1 == "fn" && ($2 in want) { print "if true\nret 0\nend"; got++ } END { exit got != n }' seed/omc/omc.om > "$T/kept.om" \
  || bad "a proof function of omc.om was renamed: update PROOFS"
"$OMC" --target "$HT" --out "$T/kept" < "$T/kept.om" || bad "the compiler that keeps its checks did not build"
chmod 755 "$T/kept"; : > "$T/kept.dir"
[ "$HT" = a64linux ] || cp si/directives/target-x86linux.om "$T/kept.dir"
"$OMC" --target "$HT" --out "$T/cgen" < seed/omc/gate_checks.om || bad "the checks generator did not compile"
chmod 755 "$T/cgen"
# one program: name file kind. It runs with 0 to 3 arguments, which choose its inputs.
cat > "$T/checks.sh" <<'EOF'
n=$1; f=$2; p="$T/run/$n"; c=0; v=ok; r=
all() { for a in "" 1 "1 2" "1 2 3"; do q=0; timeout 20 $2 "$1" $a < /dev/null 2> /dev/null || q=$?; echo "$q"; done > "$1.out"; }
for t in x86linux a64linux; do
  c=0; "$OMC" --target $t --out "$p.$t" < "$f" > /dev/null 2>&1 || c=$?
  if [ "$c" = 0 ]; then chmod 755 "$p.$t"; q=$A; [ $t = a64linux ] || q=$X; all "$p.$t" "$q"; r="$r $p.$t.out"
  elif [ "$c" = 12 ]; then v=refused-$t; else v=BAD; fi
done
if [ "$3" = 0 ]; then
  c=0; cat "$T/kept.dir" "$f" | "$T/kept" > "$p.kept" 2> /dev/null || c=$?
  if [ "$c" = 0 ]; then chmod 755 "$p.kept"; all "$p.kept" ""; r="$r $p.kept.out"; elif [ "$c" != 12 ]; then v=BAD; fi
fi
set -- $r; one=${1:-}
for o in "$@"; do cmp -s "$one" "$o" || v=BAD; done
echo "$v $n"; rm -f "$p".*
EOF
N=${CHECKS_COUNT:-400}; S=${CHECKS_SEED:-1}
for k in 0 1; do
  mkdir "$T/chk$k"; "$T/cgen" "$T/chk$k" "$S" "$N" $k || bad "the checks generator stopped"
  for f in "$T/chk$k"/*.om; do n=${f##*/}; echo "${n%.om} $f $k"; done \
    | xargs -P "${CROSS_JOBS:-4}" -L 1 sh "$T/checks.sh" > "$T/checks$k.res"
  if grep '^BAD ' "$T/checks$k.res" > "$T/badlist"; then
    head -20 "$T/badlist" >&2; bad "checks, kind $k: $(wc -l < "$T/badlist") programs differ (seed is the number after c)"
  fi
  ok=$(count ok checks$k); [ "$ok" -ge $((N * 99 / 100)) ] || bad "checks, kind $k: only $ok of $N built on both"
done
echo "PASS [cross] checks: $(count ok checks0) of $N the same with and without the checks removed; $(count ok checks1) of $N with many live values the same on both"

# Programs that must stop the build, with the same error on both.
while read -r n want; do
  for t in x86linux a64linux; do
    c=0; "$OMC" --target $t --out "$T/p" < "seed/omc/tests/cross/$n.om" > /dev/null 2>&1 || c=$?
    [ "$c" = "$want" ] || bad "$n: $t gave $c, expected error $want"
  done
done < seed/omc/tests/cross/errors
echo "PASS [cross] wrong programs: $(wc -l < seed/omc/tests/cross/errors | tr -d ' ') stopped with the right error on both"
# Only the Arm compiler builds these: the file number of a device call, the effects of a firmware call, and ir.
"$OMC" --target a64linux --out "$T/p" < seed/omc/tests/cross/arm_kfdctl.om > /dev/null || bad "arm_kfdctl: refused"
chmod 755 "$T/p"; c=0; timeout 20 $A "$T/p" < /dev/null || c=$?
[ "$c" = 25 ] || bad "arm_kfdctl: exit $c, expected 25"
# QEMU answers this request itself, whatever the file number: there, look at the number.
[ -z "$A" ] || { timeout 20 $A -strace "$T/p" < /dev/null 2>&1 || true; } | grep -q 'ioctl(0,' || bad "arm_kfdctl: wrong file number"
printf 'fn main to void\nx = fwcall 0 0 0 0 0 0 0\nend\n' > "$T/fw.om"
OMC_RECEIPT=1 "$OMC" --target a64efi --out "$T/p" < "$T/fw.om" > "$T/fw.txt" 2>&1 || bad "fwcall: refused"
grep -aq 'effects=128' "$T/fw.txt" || bad "fwcall: the receipt leaves out the firmware effect"
c=0; "$OMC" --target a64linux --out "$T/p" < seed/omc/tests/cross/arm_ir_trap.om > /dev/null 2>&1 || c=$?
[ "$c" = 5 ] || bad "arm_ir_trap: gave $c, expected error 5"
echo "PASS [cross] Arm only: device call, firmware receipt, and a word too many in ir"
echo "GATE_CROSS PASS"
