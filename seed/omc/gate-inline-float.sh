#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# gate-inline-float.sh -- small f32/f64 leaves are expanded without a source `inline`.
# Each program is built three ways: the leaf as written, the leaf marked `inline`, and the leaf kept a
# call. All three must give the same exact result, and only the last may contain the extra call.
set -eu
OMC="${1:-seed/out/omc}"
T=$(mktemp -d "${TMPDIR:-/tmp}/gate-inline-float.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
HEAD=
if [ "$(uname -s)" = Darwin ]; then HEAD='target a64macos'; fi

build() { # out source
  rm -f "$1" # macOS kills a signed program whose file was rewritten in place
  { if [ -n "$HEAD" ]; then printf '%s\n' "$HEAD"; fi; cat "$2"; } | "$OMC" > "$1"
  chmod 755 "$1"
}
# BL words (top six bits 100101) in the a64linux image of the program. A Mach-O image is not counted: the
# hashes of its signature hold such words by chance.
calls() {
  "$OMC" < "$1.om" > "$1.elf"
  od -An -v -tx4 "$1.elf" | tr -s ' ' '\n' | grep -c '^9[4-7]' || true
}

# leaf_case name exit-code want(expand|call) source; the source marks the leaf's fn line with @
leaf_case() {
  name=$1 exp=$2 want=$3
  printf '%s\n' "$4" | sed 's/ @$//' > "$T/auto.om"
  printf '%s\n' "$4" | sed 's/ @$/ inline/' > "$T/mark.om"
  printf '%s\n' "$4" | awk '/ @$/{sub(/ @$/,"");print;w=1;next} w&&!/^  requires /{print "  while false bound 1";print "    break";print "  end";w=0} {print}' > "$T/call.om"
  for v in auto mark call; do
    build "$T/$v" "$T/$v.om"
    rc=0; "$T/$v" > /dev/null 2>&1 || rc=$?
    [ "$rc" = "$exp" ] || { echo "FAIL $name ($v): rc=$rc expected $exp" >&2; exit 1; }
  done
  a=$(calls "$T/auto"); m=$(calls "$T/mark"); c=$(calls "$T/call")
  if [ "$want" = expand ]; then
    [ "$a" -lt "$c" ] || { echo "FAIL $name: leaf stayed a call (auto=$a inline=$m call=$c)" >&2; exit 1; }
  else
    [ "$a" -ge "$c" ] || { echo "FAIL $name: leaf was expanded (auto=$a call=$c)" >&2; exit 1; }
  fi
  echo "PASS $name (rc=$exp, calls auto=$a inline=$m kept=$c)"
}

# 1. whole-number parameters, f64 result, float literal (the spectral-norm leaf)
leaf_case f64_result 31 expand 'om2
fn ev i ulong j ulong to f64 @
  s = add i j
  ret div f64 1.0 f64 add add shr mul s add s 1 1 i 1
end
fn main to int
  t = f64 0.0
  for i ulong 100
    t = add t ev i 3
  end
  ret int rem ulong mul t f64 1000000.0 251
end'

# 2. the same leaf where the caller has run out of registers and spills
leaf_case f64_result_spilling 176 expand 'om2
fn ev i ulong j ulong to f64 @
  s = add i j
  ret div f64 1.0 f64 add add shr mul s add s 1 1 i 1
end
fn mv n ulong src view f64 * dst edit f64 * to void
  for i ulong n bound 64
    s = f64 0.0
    for j ulong n bound 64
      s = add s mul ev i j get src j
    end
    put dst i s
  end
end
fn main to int
  a = new f64 8 f64 1.5
  b = new f64 8 f64 0.0
  mv 8 a b
  mv 8 b a
  ret int rem ulong mul get a 3 f64 1000000.0 251
end'

# 3. f64 parameters: argument order, one variable passed twice, a constant, and the variables afterwards
leaf_case f64_params 0 expand 'om2
fn md a f64 b f64 c f64 to f64 @
  d = sub a b
  ret add mul d c a
end
fn main to int
  x = f64 7.0
  y = f64 2.0
  if ne md x y f64 3.0 22.0
    ret 1
  end
  if ne md y x f64 3.0 neg f64 13.0
    ret 2
  end
  if ne md x x x 7.0
    ret 3
  end
  if or ne x 7.0 ne y 2.0
    ret 4
  end
  x = md y x x
  if ne x neg f64 33.0
    ret 5
  end
  ret 0
end'

# 4. f32 rounds as f32: 16777216 + 1 is 16777216
leaf_case f32_params 0 expand 'om2
fn ad a f32 b f32 to f32 @
  ret add a b
end
fn main to int
  x = f32 16777216.0
  for i ulong 4
    x = ad x f32 1.0
  end
  if ne x 16777216.0
    ret 1
  end
  ret 0
end'

# 5. two results, one from each branch, and the float functions
leaf_case f64_branches 0 expand 'om2
fn pk a f64 k ulong to f64 @
  if eq k 0
    ret fsqrt a
  end
  ret fabs neg fmax a f64 1.0
end
fn main to int
  t = f64 0.0
  for i ulong 4
    t = add t pk f64 9.0 rem i 2
  end
  if ne t 24.0
    ret 1
  end
  ret 0
end'

# 6. a requires on a whole-number parameter still traps after a leaf with a float result is expanded
leaf_case f64_requires 109 expand 'om2
fn hf i ulong to f64 @
  requires lt i 4
  ret mul f64 i f64 0.5
end
fn main to int
  t = f64 0.0
  for i ulong 5
    t = add t hf i
  end
  ret int ulong t
end'

# 7. a float leaf with a loop stays a call
leaf_case f64_loop 0 call 'om2
fn pw a f64 n ulong to f64 @
  r = f64 1.0
  i = ulong 0
  while lt i n bound 64
    r = mul r a
    i = add i 1
  end
  ret r
end
fn main to int
  if ne pw f64 2.0 10 1024.0
    ret 1
  end
  ret 0
end'

# 8. when the leaf does not fit in the registers left it stays a call; expanding it was error 12 (generated)
cat > "$T/full.om" << 'EOF'
om2
fn lf0 p0 f64 p1 ulong p2 ulong p3 f64 to f64
  q0 = f64 p2
  q1 = f64 p2
  if lt p0 f64 3.5
    ret fmin f64 p1 fmin f64 p2 f64 p2
  end
  ret sub f64 p1 q0
end
fn lf1 p0 ulong to f64
  ret fabs fmin fabs f64 p0 fabs f64 p0
end
fn work n ulong to f64
  i0 = add n 1
  i1 = add n 2
  i2 = add n 3
  i3 = add n 4
  i4 = add n 5
  i5 = add n 6
  f0 = add f64 n f64 0.25
  f1 = add f64 n f64 1.25
  f2 = add f64 n f64 2.25
  f3 = add f64 n f64 3.25
  f4 = add f64 n f64 4.25
  f5 = add f64 n f64 5.25
  f6 = add f64 n f64 6.25
  f7 = add f64 n f64 7.25
  f8 = add f64 n f64 8.25
  acc = f64 0.5
  for t ulong 6
    acc = fmin fmax add acc lf0 f6 i3 i3 acc f64 0.0 f64 100000.0
    acc = fmin fmax add acc lf1 t f64 0.0 f64 100000.0
    i1 = and add i1 t 1023
    i2 = and add i2 t 1023
    i3 = and add i3 t 1023
    i5 = and add i5 t 1023
  end
  acc = add mul acc f64 0.75 f0
  acc = add mul acc f64 0.75 f1
  acc = add mul acc f64 0.75 f2
  acc = add mul acc f64 0.75 f3
  acc = add mul acc f64 0.75 f4
  acc = add mul acc f64 0.75 f5
  acc = add mul acc f64 0.75 f6
  acc = add mul acc f64 0.75 f7
  acc = add mul acc f64 0.75 f8
  acc = add acc f64 i0
  acc = add acc f64 i1
  acc = add acc f64 i2
  acc = add acc f64 i3
  acc = add acc f64 i4
  acc = add acc f64 i5
  ret acc
end
fn main to int
  s = ulong 0
  for k ulong 5
    b = bitcast ulong work k
    s = xor rotl s 7 b
  end
  s = xor s shr s 32
  s = xor s shr s 16
  ret int and xor s shr s 8 127
end
EOF
build "$T/full" "$T/full.om"
rc=0; "$T/full" > /dev/null 2>&1 || rc=$?
[ "$rc" = 70 ] || { echo "FAIL full_pool: rc=$rc expected 70" >&2; exit 1; }
echo "PASS full_pool (rc=70)"

echo "GATE_INLINE_FLOAT PASS cases=8"
