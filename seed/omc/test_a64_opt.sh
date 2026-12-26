#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/test_a64_opt.sh -- Regression & negative-control gate for AArch64 optimizations:
#   1. bo_madd (MADD/MSUB fusion + signed overflow / non-commutative / named-tmp negative controls)
#   2. ga_hoist (loop-level global array base hoisting + OOB trap 103 negative control)
#   3. while countdown (bound 1 / bound 5 exact trap 104) & decreasing range (rg_wmon=5 + 4 wrap negative controls)
#   4. f2_scan3 (3-line fib recurrence + long overflow trap 101 + non-matching negative control)
#   5. cs_sh (callee-saved-first call pool across 0/4/8 params, nested calls, syscalls, mutual recursion stack trap 106)
set -eu

OMC="${1:-seed/out/omc}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-a64-opt.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

run_case() {
  name="$1"
  want_rc="$2"
  src="$TMP/$name.om"
  bin="$TMP/$name.bin"
  cat > "$src"
  if ! "$OMC" < "$src" > "$bin" 2> "$TMP/$name.err"; then
    echo "FAIL compile $name:" >&2
    cat "$TMP/$name.err" >&2
    exit 1
  fi
  chmod 755 "$bin"
  rc=0
  "$bin" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne "$want_rc" ]; then
    echo "FAIL runtime $name: got rc=$rc want $want_rc" >&2
    exit 1
  fi
  echo "PASS $name (rc=$rc)"
}

# 1A. MADD/MSUB positive: ulong add/sub, commuted add, uint32, non-clobbered named mul
run_case madd_pos 0 <<'EOF'
om2
fn main to int
a = ulong 7
b = ulong 11
acc = ulong 100
r1 = add acc mul a b
if ne r1 177
ret 1
end
r2 = add mul a b acc
if ne r2 177
ret 2
end
r3 = sub acc mul a b
if ne r3 23
ret 3
end
r4 = sub mul a b ulong 50
if ne r4 27
ret 4
end
t = mul a b
r5 = add acc t
if or ne t 77 ne r5 177
ret 5
end
u1 = uint 10
u2 = uint 20
u3 = uint 5
u4 = add u3 mul u1 u2
if ne u4 uint 205
ret 6
end
u5 = sub uint 250 mul u1 u2
if ne u5 uint 50
ret 7
end
ret 0
end
EOF

# Arithmetic alone cannot distinguish fusion from separate multiply and add.
objdump -D -b binary -m aarch64 "$TMP/madd_pos.bin" > "$TMP/madd.asm"
for insn in madd msub; do
  grep -Eq "[[:space:]]$insn[[:space:]]+x" "$TMP/madd.asm" || { echo "FAIL missing 64-bit $insn" >&2; exit 1; }
done
grep -Eq "[[:space:]]madd[[:space:]]+w" "$TMP/madd.asm" || { echo "FAIL missing 32-bit madd" >&2; exit 1; }
echo "PASS fused AArch64 MADD and MSUB instructions"

# 1B. MADD negative control: proven-safe mul + overflowing signed long add MUST trap 101
run_case madd_neg_ovf 101 <<'EOF'
om2
fn f acc long to long
s = acc
for i ulong 2
a = add long i long 1000000
b = long 1000000
s = add s mul a b
end
ret s
end
fn main to int
r = f long 9223372036854000000
ret int and ulong r 127
end
EOF

# 2A. ga_hoist positive + negative control: global declared after helper fn, hoisted in nested loop, OOB still traps 103
run_case gahoist_pos 0 <<'EOF'
om2
fn helper x ulong to ulong
ret add x 1
end
global ga ulong 64
global gb ulong 64
fn main to int
for i ulong 64
put ga i helper i
put gb i mul i 2
end
s = ulong 0
for j ulong 4
for i ulong 64
s = add s mul get ga i get gb i
end
end
if ne s 698880
ret 1
end
ret 0
end
EOF

run_case gahoist_neg_oob 103 <<'EOF'
om2
fn helper x ulong to ulong
ret x
end
global ga ulong 16
fn main to int
s = ulong 0
for i ulong 20
s = add s get ga i
end
ret int and s 127
end
EOF

# 3A. while countdown exact boundary: bound 5 passes 5 iterations, fails on 6th (rc=104); bound 1 fails on 2nd (rc=104)
run_case wh_bound_exact_pass 0 <<'EOF'
om2
fn main to int
i = ulong 0
flag = ulong 1
while and ne flag 0 lt i 5 bound 5
i = add i 1
end
if ne i 5
ret 1
end
j = ulong 0
while lt j 1 bound 1
j = add j 1
end
if ne j 1
ret 2
end
ret 0
end
EOF

run_case wh_bound5_trap 104 <<'EOF'
om2
fn main to int
i = ulong 0
while lt i 6 bound 5
i = add i 1
end
ret int i
end
EOF

run_case wh_bound1_trap 104 <<'EOF'
om2
fn main to int
i = ulong 0
while lt i 2 bound 1
i = add i 1
end
ret int i
end
EOF

# 3A2. Branch-to-branch threading with loop head check: if/else at end of while MUST re-evaluate loop cmp at addr
run_case back_thread_bound 0 <<'EOF'
om2
fn main to int
k = ulong 10
m = ulong 1
s = ulong 0
while and eq m 1 gt k 0 bound 20
if lt k 100
k = sub k 1
s = add s 1
else
m = 0
end
end
if ne s 10
ret 1
end
ret 0
end
EOF

# 3B. Decreasing range positive (isort-style): guarded gt k 0, single sub k 1
run_case dec_pos 0 <<'EOF'
om2
fn dummy to void
end
global arr ulong 100
fn main to int
for i ulong 100
put arr i sub 100 i
end
for j ulong 100
v = get arr j
k = j
mv = ulong 1
while and ne mv 0 gt k 0 bound 9223372036854775807
p = get arr sub k 1
if gt p v
put arr k p
k = sub k 1
else
mv = 0
end
end
put arr k v
end
if or ne get arr 0 1 ne get arr 99 100
ret 1
end
ret 0
end
EOF

# 3C. Decreasing range negative control 1: unguarded underflow wrap MUST trap 103
run_case dec_neg_unguarded 103 <<'EOF'
om2
global arr ulong 16
fn main to int
k = ulong 2
t = ulong 0
s = ulong 0
while lt t 5 bound 10
s = add s get arr k
k = sub k 1
t = add t 1
end
ret int and s 127
end
EOF

# 3D. Decreasing range negative control 2: OR condition (not AND) MUST NOT assume k > 0 -> trap 103
run_case dec_neg_or 103 <<'EOF'
om2
global arr ulong 16
fn main to int
k = ulong 1
t = ulong 0
s = ulong 0
while or lt t 5 gt k 0 bound 10
s = add s get arr k
k = sub k 1
t = add t 1
end
ret int and s 127
end
EOF

# 3E. Decreasing range negative control 3: TWO sub k 1 in same loop body -> wraps -> MUST trap 103
run_case dec_neg_two_sub 103 <<'EOF'
om2
global arr ulong 16
fn main to int
k = ulong 1
s = ulong 0
while gt k 0 bound 10
s = add s get arr k
k = sub k 1
k = sub k 1
end
ret int and s 127
end
EOF

# 3F. Decreasing range negative control 4: sub k 1 inside nested loop -> wraps -> MUST trap 103
run_case dec_neg_nested 103 <<'EOF'
om2
global arr ulong 16
fn main to int
k = ulong 1
s = ulong 0
while gt k 0 bound 10
s = add s get arr k
for z ulong 2
k = sub k 1
end
end
ret int and s 127
end
EOF

# 4A. f2_scan3 positive (both a+b and b+a order) + non-matching negative + long overflow trap 101
run_case f2_scan3_pos 0 <<'EOF'
om2
fn fiba n ulong to ulong
if lt n 2
ret n
end
a = fiba sub n 1
b = fiba sub n 2
ret add a b
end
fn fibb n ulong to ulong
if lt n 2
ret n
end
a = fibb sub n 1
b = fibb sub n 2
ret add b a
end
fn nonfib n ulong to ulong
if lt n 2
ret n
end
a = nonfib sub n 1
b = nonfib sub n 2
ret add a 1
end
fn nonfib2 n ulong to ulong
if lt n 2
ret n
end
a = nonfib2 sub n 1
b = nonfib2 sub n 2
ret add a a
end
fn main to int
if ne fiba 20 6765
ret 1
end
if ne fibb 20 6765
ret 2
end
if ne nonfib 5 5
ret 3
end
if ne nonfib2 5 16
ret 4
end
ret 0
end
EOF

run_case f2_scan3_neg_ovf 101 <<'EOF'
om2
fn fibs n long to long
if lt n 2
ret long 5000000000000000000
end
a = fibs sub n 1
b = fibs sub n 2
ret add a b
end
fn main to int
r = fibs 2
ret int and ulong r 127
end
EOF

# 5A. cs_sh positive: 0-param, 4-param, 8-param callers with real non-inlined calls & live params/locals across calls
run_case cssh_pos 0 <<'EOF'
om2
fn leaf a ulong b ulong to ulong
r = ulong 0
for t ulong 1
r = add r xor mul a b shr a 3
end
ret r
end
fn mix4 a ulong b ulong c ulong d ulong to ulong
r = ulong 0
for t ulong 1
r = add r add add a b add c d
end
ret r
end
fn sum8 a ulong b ulong c ulong d ulong e ulong f ulong g ulong h ulong to ulong
r = ulong 0
for t ulong 1
r = add r add add add a b add c d add add e f add g h
end
ret r
end
fn mid4 p0 ulong p1 ulong p2 ulong p3 ulong to ulong
l0 = add p0 1
l1 = ulong 0
for i ulong 5
l1 = add l1 leaf add l0 i add p1 p2
l1 = add l1 mix4 p3 p0 p1 p2
end
ret add add l1 l0 add add p0 p1 add p2 p3
end
fn main to int
s = ulong 0
for i ulong 10
s = add s leaf i 3
end
m = mid4 10 20 30 40
k = sum8 1 2 3 4 5 6 7 8
if ne k 36
ret 1
end
if ne m 3866
ret 2
end
if ne s 135
ret 3
end
ret 0
end
EOF

# 5B. cs_sh negative control: mutual recursion stack overflow MUST still trap 106
run_case cssh_neg_stk 106 <<'EOF'
om2
fn ping n ulong to ulong
if eq n 0
ret 0
end
ret add 1 pong sub n 1
end
fn pong n ulong to ulong
if eq n 0
ret 0
end
ret add 1 ping sub n 1
end
fn main to int
r = ping 2000000
ret int and r 127
end
EOF

echo "TEST_A64_OPT PASS cases=17"
