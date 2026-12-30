#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-inline-cond.sh -- a condition whose value calls an inline function that has `and` or `or`
# conditions of its own. Until Dec 30, 2026 the jumps and facts of the inlined conditions leaked into the outer block:
#   1. jumps landed four bytes short, inside an instruction (crash), and
#   2. a bounds check in the outer block was dropped because of a fact that only held inside the inlined one.
#   3. on Arm, the limit of a loop inside the inlined body was used for the loop outside (exit 104).
# Usage: sh seed/omc/gate-inline-cond.sh [path/to/omc]        needs a machine that runs x86-64 Linux programs, or qemu-x86_64
set -eu
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-$R/seed/out/omc}"
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-inline-cond.XXXXXX")"
trap 'rm -rf "$T"' EXIT INT TERM
bad() { printf 'FAIL [inline-cond] %s\n' "$*" >&2; exit 1; }
run() {
  if [ "$(uname -m)" = x86_64 ]; then "$1"; else qemu-x86_64 "$1"; fi
}
want() {
  "$OMC" --target x86linux --out "$T/p" < "$T/p.om" 2> "$T/err" || bad "$1: did not compile: $(cat "$T/err")"
  chmod 755 "$T/p"
  rc=0
  run "$T/p" || rc=$?
  [ "$rc" = "$2" ] || bad "$1: exit $rc, expected $2"
  printf 'PASS [inline-cond] %s (exit %s)\n' "$1" "$2"
}
for form in "or or eq c 32 eq c 10 or eq c 9 eq c 13" "or eq c 32 or eq c 10 or eq c 9 eq c 13"; do
  for test in "if eq is_ws c 0" "if ne is_ws c 1"; do
    cat > "$T/p.om" <<EOF
om2
global g_state ulong 8
global ibuf uchar 64
fn is_ws c uchar to ulong inline
  if $form
    ret ulong 1
  end
  ret ulong 0
end
fn next to ulong
  n = get g_state 0
  pos = get g_state 1
  while lt pos n bound 1048576
    c = get ibuf pos
    $test
      break
    end
    pos = add pos 1
  end
  ret pos
end
fn main to int
  put g_state 0 64
  put ibuf 0 32
  put ibuf 1 10
  put ibuf 2 9
  put ibuf 3 13
  put ibuf 4 65
  ret int next
end
EOF
    want "jumps: $form / $test" 4
  done
done
cat > "$T/p.om" <<'EOF'
om2
global g ulong 8
fn small i ulong n ulong to ulong inline
  if and lt i 8 lt n 4
    ret 1
  end
  ret 0
end
fn probe i ulong n ulong to ulong
  if eq small i n 0
    ret get g i
  end
  ret 7
end
fn main to int
  x = probe 2 9
  z = probe 100000000 9
  ret 3
end
EOF
want "bounds check kept after an inlined condition" 103
cat > "$T/p.om" <<'EOF'
om2
fn few to bool inline
  for i ulong 1 bound 1000
  end
  ret true
end
fn main to int
  k = ulong 0
  while and few lt k 8 bound 100
    k = add k 1
  end
  ret int k
end
EOF
want "loop limit of the inlined body not used outside" 8
# The same on Arm, where that loop stopped with exit 104.
if [ "$(uname -m)" = aarch64 ] || command -v qemu-aarch64 > /dev/null 2>&1; then
  "$OMC" --target a64linux --out "$T/p" < "$T/p.om" || bad "Arm: did not compile"
  chmod 755 "$T/p"; rc=0
  if [ "$(uname -m)" = aarch64 ]; then "$T/p" || rc=$?; else qemu-aarch64 "$T/p" || rc=$?; fi
  [ "$rc" = 8 ] || bad "Arm: exit $rc, expected 8"
  echo "PASS [inline-cond] the same on Arm (exit 8)"
else
  echo "NOT_RUN [inline-cond] the same on Arm: no qemu-aarch64"
fi
echo "INLINE_COND_GATE PASS"
