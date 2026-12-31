#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-flag-loop.sh [OMC]: "while go" loops whose short side was moved behind the loop. On x86-64 omc 2.1.4 let the
# way that had just ended the loop run into the moved side (1 and 2), and moved bytes that still had a jump to fill in (3).
set -u
cd "$(dirname "$0")/../.."
case $(uname -m) in x86_64) d=seed/out/omc-x86_64 t=x86linux ;; *) d=seed/out/omc t=a64linux ;; esac
omc=${1:-$d}
w=$(mktemp -d "${TMPDIR:-/tmp}/flagloop.XXXXXX"); trap 'rm -rf "$w"' EXIT
rc=0
t() { # name, right exit status, program on stdin
  { echo "target $t"; cat; } | "$omc" > "$w/p" && chmod +x "$w/p" || { echo "FAIL $1: does not compile"; rc=1; return; }
  "$w/p" 2>/dev/null; r=$?
  [ $r = "$2" ] && echo "PASS $1" || { echo "FAIL $1: exit $r, $2 is right"; rc=1; }; }
t "1 the flag is known to be false" 7 <<'O'
om2
global qp ulong 2
global qt ulong 4
fn tok to void
  put qt 0 7
end
fn isn to bool
  ret eq get qt 0 9
end
fn lin to void
  go = true
  while go bound 10000000
    p = get qp 0
    if ge add p 1 get qp 1
      put qt 0 3
      go = false
    else
      tok
      if and ne get qt 0 0 not isn
        go = false
      end
    end
  end
end
fn main to int
  put qp 1 544
  lin
  ret int add get qt 0 get qp 0
end
O
t "2 the test at the end of the loop" 7 <<'O'
om2
global g ulong 4
fn odd to bool
ret eq and get g 0 1 1
end
fn lin to ulong
go = true
x = ulong 1
y = ulong 0
n = ulong 0
while go bound 1000
if eq rem x 4 0
else
go = false
end
if and ne get g 1 0 not odd
y = xor y x
go = false
else
end
end
ret add add mul x 7 y mul n 3
end
fn main to int
v = lin
ret int and xor v shr v 6 63
end
O
t "3 a jump inside the moved side" 21 <<'O'
om2
global g ulong 4
fn lin to ulong
go = true
x = ulong 3
y = ulong 0
n = ulong 0
while go bound 1000
if ge y x
if ge y x
go = false
end
else
put g 3 2
go = false
end
end
ret add add mul x 7 y mul n 3
end
fn main to int
v = lin
ret int and xor v shr v 6 63
end
O
[ $rc = 0 ] && echo "FLAG LOOP PASS" || echo "FLAG LOOP FAIL"
exit $rc
