#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# SIMD Tier-1 gate: bitwise, comparisons, select, mask, math, conversions, reductions
# Covers all 10 vector types (128-bit & 256-bit) on AArch64 NEON and x86-64 SSE2/AVX2.
# Usage: sh seed/omc/gate-simd-tier1.sh [path/to/omc] [x86linux|a64macos]
set -eu

OMC="${1:-seed/out/omc}"
TGT="${2:-}"
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-simd-tier1.XXXXXX")"
trap 'rm -rf "$T"' EXIT

run_case() {
  name="$1"
  want_rc="$2"
  src="$3"
  if [ -n "$TGT" ]; then
    printf 'target %s\n%s\n' "$TGT" "$src" > "$T/$name.om"
  else
    printf '%s\n' "$src" > "$T/$name.om"
  fi
  if ! "$OMC" < "$T/$name.om" > "$T/$name.bin" 2>"$T/$name.err"; then
    echo "FAIL $name: compile failed: $(cat "$T/$name.err")" >&2
    exit 1
  fi
  chmod +x "$T/$name.bin"
  if [ "$TGT" = "a64macos" ]; then
    echo "PASS $name (compiled a64macos)"
    return
  fi
  set +e
  if [ "$TGT" = "x86linux" ]; then
    if command -v qemu-x86_64 >/dev/null 2>&1; then
      qemu-x86_64 -cpu Haswell "$T/$name.bin"
      rc=$?
    else
      echo "SKIP $name (no qemu-x86_64)"
      set -e
      return
    fi
  else
    "$T/$name.bin"
    rc=$?
  fi
  set -e
  if [ "$rc" -ne "$want_rc" ]; then
    echo "FAIL $name: expected exit $want_rc, got $rc" >&2
    exit 1
  fi
  echo "PASS $name (rc=$rc)"
}

refuse_case() {
  name="$1"
  want_err="$2"
  src="$3"
  if [ -n "$TGT" ]; then
    printf 'target %s\n%s\n' "$TGT" "$src" > "$T/$name.om"
  else
    printf '%s\n' "$src" > "$T/$name.om"
  fi
  set +e
  "$OMC" < "$T/$name.om" > "$T/$name.bin" 2>"$T/$name.err"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    echo "FAIL $name: compiled unexpectedly (wanted error $want_err)" >&2
    exit 1
  fi
  if ! grep -q "error $want_err" "$T/$name.err"; then
    echo "FAIL $name: expected error $want_err, got: $(cat "$T/$name.err")" >&2
    exit 1
  fi
  echo "PASS $name (compile error $want_err)"
}

# 1. Bitwise ops (vand, vor, vxor, vnot) + vsel (incl. aliasing dst==m/a/b) on 128-bit & 256-bit
run_case "pos_t1_bitwise_sel" 0 'om2
global b1 uchar 32
global b2 uchar 32
global u1 uint 8
global u2 uint 8
global f1 f32 8
global f2 f32 8
fn main to int
  for i ulong 32
    put b1 i uchar and add mul i 17 5 255
    put b2 i uchar and add mul i 9 170 255
  end
  a16 = vload v16u8 b1 0
  b16 = vload v16u8 b2 0
  xa = vand a16 b16
  xo = vor a16 b16
  xx = vxor a16 b16
  xn = vnot a16
  if ne vext xa 0 and get b1 0 get b2 0
    ret 1
  end
  if ne vext xo 3 or get b1 3 get b2 3
    ret 2
  end
  if ne vext xx 15 xor get b1 15 get b2 15
    ret 3
  end
  if ne vext xn 7 not get b1 7
    ret 4
  end
  note Bitwise select with partial bitmask (tests BSL == (A & M) | (B & ~M) bit-exactness)
  m16 = vsplat v16u8 uchar 15
  s16 = vsel m16 a16 b16
  if ne vext s16 4 or and get b1 4 uchar 15 and get b2 4 uchar 240
    ret 5
  end
  note Aliasing: dst == m, dst == a, dst == b
  m16 = vsel m16 a16 b16
  if ne vext m16 4 vext s16 4
    ret 6
  end
  m2 = vsplat v16u8 uchar 240
  a16 = vsel m2 a16 b16
  if ne vext a16 2 or and get b1 2 uchar 240 and get b2 2 uchar 15
    ret 7
  end
  b16 = vsel m2 a16 b16
  if ne vext b16 2 vext a16 2
    ret 8
  end
  note 256-bit bitwise + vsel
  a32 = vload v32u8 b1 0
  b32 = vload v32u8 b2 0
  s32 = vsel vsplat v32u8 uchar 85 a32 b32
  if ne vext s32 31 or and get b1 31 uchar 85 and get b2 31 uchar 170
    ret 9
  end
  if ne vext vnot a32 29 not get b1 29
    ret 10
  end
  if ne vext vxor a32 b32 20 xor get b1 20 get b2 20
    ret 11
  end
  note Float bitwise sign-flip check via vxor + vbitcast
  put f1 0 f32 3.5
  put f1 1 f32 -2.25
  put f1 2 f32 0.0
  put f1 3 f32 12.0
  vf = vload v4f32 f1 0
  sgn = vbitcast v4f32 vsplat v4u32 uint 2147483648
  vf2 = vxor vf sgn
  if ne bitcast uint vext vf2 0 bitcast uint f32 -3.5
    ret 12
  end
  if ne bitcast uint vext vf2 1 bitcast uint f32 2.25
    ret 13
  end
  if ne bitcast uint vext vf2 2 uint 2147483648
    ret 14
  end
  ret 0
end'

# 2. Unsigned int comparisons (vcmpeq/lt/le/gt/ge) + vmask across u8, u16, u32 (128 & 256-bit, incl. MSB boundary!)
run_case "pos_t1_cmp_int_mask" 0 'om2
global ba uchar 32
global bb uchar 32
global wa ushort 16
global wb ushort 16
global ua uint 8
global ub uint 8
fn main to int
  note u8: test 0, 127, 128, 255 boundaries (16 lanes + 32 lanes)
  for i ulong 32
    put ba i uchar 100
    put bb i uchar 100
  end
  put ba 0 uchar 0
  put bb 0 uchar 255
  put ba 1 uchar 255
  put bb 1 uchar 0
  put ba 2 uchar 127
  put bb 2 uchar 128
  put ba 3 uchar 128
  put bb 3 uchar 127
  put ba 15 uchar 200
  put bb 15 uchar 201
  put ba 31 uchar 250
  put bb 31 uchar 10
  va16 = vload v16u8 ba 0
  vb16 = vload v16u8 bb 0
  note lt true at lanes 0 (0<255), 2 (127<128), 15 (200<201) -> mask = 1 + 4 + 32768 = 32773
  if ne vmask vcmplt va16 vb16 32773
    ret 1
  end
  note gt true at lanes 1 (255>0), 3 (128>127) -> mask = 2 + 8 = 10
  if ne vmask vcmpgt va16 vb16 10
    ret 2
  end
  note eq true at lanes 4..14 -> mask = 65535 - (1+2+4+8+32768) = 32752
  if ne vmask vcmpeq va16 vb16 32752
    ret 3
  end
  note le true at 0,2,4..15 -> 65535 - 10 = 65525
  if ne vmask vcmple va16 vb16 65525
    ret 4
  end
  note ge true at 1,3,4..14 -> 65535 - 32773 = 32762
  if ne vmask vcmpge va16 vb16 32762
    ret 5
  end
  note 256-bit v32u8: lane 31 has 250 > 10 -> gt mask = 10 + (1<<31) = 2147483658
  va32 = vload v32u8 ba 0
  vb32 = vload v32u8 bb 0
  if ne vmask vcmpgt va32 vb32 2147483658
    ret 6
  end
  if ne vmask vcmplt va32 vb32 32773
    ret 7
  end

  note u16: sign-bit boundary 32767 vs 32768, 0 vs 65535
  for i ulong 16
    put wa i ushort 500
    put wb i ushort 500
  end
  put wa 0 ushort 32767
  put wb 0 ushort 32768
  put wa 1 ushort 65535
  put wb 1 ushort 0
  put wa 7 ushort 10
  put wb 7 ushort 65535
  put wa 8 ushort 65535
  put wb 8 ushort 32768
  put wa 15 ushort 0
  put wb 15 ushort 32768
  w1 = vload v8u16 wa 0
  w2 = vload v8u16 wb 0
  note lt at 0, 7 -> 1 + 128 = 129
  if ne vmask vcmplt w1 w2 129
    ret 8
  end
  note gt at 1 -> 2
  if ne vmask vcmpgt w1 w2 2
    ret 9
  end
  note le at 0,2,3,4,5,6,7 -> 255 - 2 = 253
  if ne vmask vcmple w1 w2 253
    ret 10
  end
  note ge at 1,2,3,4,5,6 -> 255 - 129 = 126
  if ne vmask vcmpge w1 w2 126
    ret 11
  end
  note 256-bit v16u16: lt at 0, 7, 15 -> 1 + 128 + 32768 = 32897; gt at 1, 8 -> 2 + 256 = 258
  w1b = vload v16u16 wa 0
  w2b = vload v16u16 wb 0
  if ne vmask vcmplt w1b w2b 32897
    ret 12
  end
  if ne vmask vcmpgt w1b w2b 258
    ret 13
  end

  note u32: sign-bit boundary 2147483647 vs 2147483648, 0 vs 4294967295
  put ua 0 uint 2147483647
  put ub 0 uint 2147483648
  put ua 1 uint 4294967295
  put ub 1 uint 0
  put ua 2 uint 42
  put ub 2 uint 42
  put ua 3 uint 0
  put ub 3 uint 4294967295
  put ua 4 uint 4000000000
  put ub 4 uint 3000000000
  put ua 5 uint 3000000000
  put ub 5 uint 4000000000
  put ua 6 uint 10
  put ub 6 uint 10
  put ua 7 uint 2147483648
  put ub 7 uint 2147483647
  d1 = vload v4u32 ua 0
  d2 = vload v4u32 ub 0
  if ne vmask vcmplt d1 d2 9
    ret 14
  end
  if ne vmask vcmpgt d1 d2 2
    ret 15
  end
  if ne vmask vcmpeq d1 d2 4
    ret 16
  end
  if ne vmask vcmple d1 d2 13
    ret 17
  end
  if ne vmask vcmpge d1 d2 6
    ret 18
  end
  d1b = vload v8u32 ua 0
  d2b = vload v8u32 ub 0
  note lt at 0,3,5 -> 1+8+32 = 41; gt at 1,4,7 -> 2+16+128 = 146; eq at 2,6 -> 4+64 = 68
  if ne vmask vcmplt d1b d2b 41
    ret 19
  end
  if ne vmask vcmpgt d1b d2b 146
    ret 20
  end
  if ne vmask vcmpeq d1b d2b 68
    ret 21
  end
  ret 0
end'

# 3. Float comparisons (incl. NaN ordered false + -0.0 == +0.0) & vmask across v4f32, v2f64, v8f32, v4f64
run_case "pos_t1_cmp_float_nan" 0 'om2
global fa f32 8
global fb f32 8
global da f64 4
global db f64 4
fn main to int
  qnan32 = bitcast f32 uint 2143289344
  neg0_32 = bitcast f32 uint 2147483648
  qnan64 = bitcast f64 ulong 9221120237041090560
  neg0_64 = bitcast f64 ulong 9223372036854775808
  note Lanes: 0=(-1<2), 1=(5>3), 2=(-0.0==+0.0), 3=(NaN vs 1.0 -> ALL FALSE!)
  put fa 0 f32 -1.0
  put fb 0 f32 2.0
  put fa 1 f32 5.0
  put fb 1 f32 3.0
  put fa 2 neg0_32
  put fb 2 f32 0.0
  put fa 3 qnan32
  put fb 3 f32 1.0
  put fa 4 f32 1.0
  put fb 4 qnan32
  put fa 5 f32 -4.0
  put fb 5 f32 -2.0
  put fa 6 f32 7.0
  put fb 6 f32 7.0
  put fa 7 f32 9.0
  put fb 7 f32 8.0
  a4 = vload v4f32 fa 0
  b4 = vload v4f32 fb 0
  if ne vmask vcmpeq a4 b4 4
    ret 1
  end
  if ne vmask vcmplt a4 b4 1
    ret 2
  end
  if ne vmask vcmple a4 b4 5
    ret 3
  end
  if ne vmask vcmpgt a4 b4 2
    ret 4
  end
  if ne vmask vcmpge a4 b4 6
    ret 5
  end
  note 256-bit v8f32: lanes 3 and 4 have NaN -> MUST BE FALSE in all 5 compares!
  a8 = vload v8f32 fa 0
  b8 = vload v8f32 fb 0
  if ne vmask vcmpeq a8 b8 68
    ret 6
  end
  if ne vmask vcmplt a8 b8 33
    ret 7
  end
  if ne vmask vcmple a8 b8 101
    ret 8
  end
  if ne vmask vcmpgt a8 b8 130
    ret 9
  end
  if ne vmask vcmpge a8 b8 198
    ret 10
  end
  note f64: 0=(-0.0==+0.0), 1=(NaN vs 2.0), 2=(-3.0 < 1.0), 3=(4.0 > -1.0)
  put da 0 neg0_64
  put db 0 f64 0.0
  put da 1 qnan64
  put db 1 f64 2.0
  put da 2 f64 -3.0
  put db 2 f64 1.0
  put da 3 f64 4.0
  put db 3 f64 -1.0
  x2 = vload v2f64 da 0
  y2 = vload v2f64 db 0
  if ne vmask vcmpeq x2 y2 1
    ret 11
  end
  if ne vmask vcmplt x2 y2 0
    ret 12
  end
  if ne vmask vcmpgt x2 y2 0
    ret 13
  end
  if ne vmask vcmple x2 y2 1
    ret 14
  end
  if ne vmask vcmpge x2 y2 1
    ret 15
  end
  x4 = vload v4f64 da 0
  y4 = vload v4f64 db 0
  if ne vmask vcmpeq x4 y4 1
    ret 16
  end
  if ne vmask vcmplt x4 y4 4
    ret 17
  end
  if ne vmask vcmpgt x4 y4 8
    ret 18
  end
  if ne vmask vcmple x4 y4 5
    ret 19
  end
  if ne vmask vcmpge x4 y4 9
    ret 20
  end
  ret 0
end'

# 4. Math ops: vmin, vmax (incl. IEEE minNum/maxNum NaN & -0.0/+0.0!), vabs, vneg, vdiv, vsqrt across all 10 types
run_case "pos_t1_math" 0 'om2
global fa f32 8
global fb f32 8
global da f64 4
global db f64 4
global ba uchar 32
global bb uchar 32
global wa ushort 16
global wb ushort 16
global ua uint 8
global ub uint 8
fn main to int
  qnan32 = bitcast f32 uint 2143289344
  neg0_32 = bitcast f32 uint 2147483648
  qnan64 = bitcast f64 ulong 9221120237041090560
  neg0_64 = bitcast f64 ulong 9223372036854775808

  note Float vmin/vmax NaN + signed zero exactness (v4f32 & v8f32)
  put fa 0 neg0_32
  put fb 0 f32 0.0
  put fa 1 qnan32
  put fb 1 f32 3.5
  put fa 2 f32 -4.0
  put fb 2 qnan32
  put fa 3 f32 9.0
  put fb 3 f32 2.0
  put fa 4 f32 0.0
  put fb 4 neg0_32
  put fa 5 f32 16.0
  put fb 5 f32 4.0
  put fa 6 f32 -25.0
  put fb 6 f32 5.0
  put fa 7 f32 100.0
  put fb 7 f32 10.0

  a4 = vload v4f32 fa 0
  b4 = vload v4f32 fb 0
  mn4 = vmin a4 b4
  mx4 = vmax a4 b4
  if ne bitcast uint vext mn4 0 uint 2147483648
    ret 1
  end
  if ne bitcast uint vext mx4 0 uint 0
    ret 2
  end
  if ne bitcast uint vext mn4 1 bitcast uint f32 3.5
    ret 3
  end
  if ne bitcast uint vext mx4 1 bitcast uint f32 3.5
    ret 4
  end
  if ne bitcast uint vext mn4 2 bitcast uint f32 -4.0
    ret 5
  end
  if ne bitcast uint vext mx4 2 bitcast uint f32 -4.0
    ret 6
  end
  if ne bitcast uint vext mn4 3 bitcast uint f32 2.0
    ret 7
  end
  if ne bitcast uint vext mx4 3 bitcast uint f32 9.0
    ret 8
  end

  a8 = vload v8f32 fa 0
  b8 = vload v8f32 fb 0
  mn8 = vmin a8 b8
  mx8 = vmax a8 b8
  if ne bitcast uint vext mn8 4 uint 2147483648
    ret 9
  end
  if ne bitcast uint vext mx8 4 uint 0
    ret 10
  end
  if ne bitcast uint vext mn8 1 bitcast uint f32 3.5
    ret 11
  end
  if ne bitcast uint vext mx8 2 bitcast uint f32 -4.0
    ret 12
  end

  note vabs, vneg, vdiv, vsqrt on v4f32 & v8f32
  ab8 = vabs a8
  if ne bitcast uint vext ab8 0 uint 0
    ret 13
  end
  if ne bitcast uint vext ab8 2 bitcast uint f32 4.0
    ret 14
  end
  if ne bitcast uint vext ab8 6 bitcast uint f32 25.0
    ret 15
  end
  ng4 = vneg a4
  if ne bitcast uint vext ng4 0 uint 0
    ret 16
  end
  if ne bitcast uint vext ng4 2 bitcast uint f32 4.0
    ret 17
  end
  if ne bitcast uint vext ng4 3 bitcast uint f32 -9.0
    ret 18
  end
  dv8 = vdiv a8 b8
  if ne bitcast uint vext dv8 3 bitcast uint f32 4.5
    ret 19
  end
  if ne bitcast uint vext dv8 5 bitcast uint f32 4.0
    ret 20
  end
  if ne bitcast uint vext dv8 6 bitcast uint f32 -5.0
    ret 21
  end
  if ne bitcast uint vext dv8 7 bitcast uint f32 10.0
    ret 22
  end
  sq8 = vsqrt ab8
  if ne bitcast uint vext sq8 3 bitcast uint f32 3.0
    ret 23
  end
  if ne bitcast uint vext sq8 5 bitcast uint f32 4.0
    ret 24
  end
  if ne bitcast uint vext sq8 6 bitcast uint f32 5.0
    ret 25
  end
  if ne bitcast uint vext sq8 7 bitcast uint f32 10.0
    ret 26
  end

  note f64 (v2f64 & v4f64): vmin/vmax NaN + -0.0, vabs, vneg, vdiv, vsqrt
  put da 0 neg0_64
  put db 0 f64 0.0
  put da 1 qnan64
  put db 1 f64 -9.0
  put da 2 f64 -16.0
  put db 2 f64 4.0
  put da 3 f64 81.0
  put db 3 f64 9.0
  d2a = vload v2f64 da 0
  d2b = vload v2f64 db 0
  if ne bitcast ulong vext vmin d2a d2b 0 ulong 9223372036854775808
    ret 27
  end
  if ne bitcast ulong vext vmax d2a d2b 0 ulong 0
    ret 28
  end
  if ne bitcast ulong vext vmin d2a d2b 1 bitcast ulong f64 -9.0
    ret 29
  end
  d4a = vload v4f64 da 0
  d4b = vload v4f64 db 0
  if ne bitcast ulong vext vdiv d4a d4b 2 bitcast ulong f64 -4.0
    ret 30
  end
  if ne bitcast ulong vext vsqrt vabs d4a 3 bitcast ulong f64 9.0
    ret 31
  end
  if ne bitcast ulong vext vneg d4a 2 bitcast ulong f64 16.0
    ret 32
  end

  note Unsigned int vmin/vmax/vneg across u8, u16, u32 (128 & 256-bit, MSB boundaries!)
  put ba 0 uchar 10
  put bb 0 uchar 250
  put ba 31 uchar 200
  put bb 31 uchar 15
  if ne vext vmin vload v16u8 ba 0 vload v16u8 bb 0 0 uchar 10
    ret 33
  end
  if ne vext vmax vload v32u8 ba 0 vload v32u8 bb 0 31 uchar 200
    ret 34
  end
  if ne vext vneg vload v16u8 ba 0 0 uchar 246
    ret 35
  end
  put wa 0 ushort 32767
  put wb 0 ushort 32768
  put wa 15 ushort 65535
  put wb 15 ushort 1
  if ne vext vmin vload v8u16 wa 0 vload v8u16 wb 0 0 ushort 32767
    ret 36
  end
  if ne vext vmax vload v8u16 wa 0 vload v8u16 wb 0 0 ushort 32768
    ret 37
  end
  if ne vext vmin vload v16u16 wa 0 vload v16u16 wb 0 15 ushort 1
    ret 38
  end
  if ne vext vneg vload v16u16 wb 0 15 ushort 65535
    ret 39
  end
  put ua 0 uint 2147483647
  put ub 0 uint 2147483648
  put ua 7 uint 4294967295
  put ub 7 uint 5
  if ne vext vmin vload v4u32 ua 0 vload v4u32 ub 0 0 uint 2147483647
    ret 40
  end
  if ne vext vmax vload v4u32 ua 0 vload v4u32 ub 0 0 uint 2147483648
    ret 41
  end
  if ne vext vmax vload v8u32 ua 0 vload v8u32 ub 0 7 uint 4294967295
    ret 42
  end
  if ne vext vneg vload v8u32 ub 0 7 uint 4294967291
    ret 43
  end
  ret 0
end'

# 5. Vector conversions (vcvt all 14 cross-type pairs + identity) & vbitcast
run_case "pos_t1_cvt_bitcast" 0 'om2
global fa f32 8
global da f64 4
global ba uchar 16
global wa ushort 16
global ua uint 8
fn main to int
  note u32 <-> f32 (incl. > 2^31 unsigned values, negatives, NaN, overflow saturation!)
  put ua 0 uint 0
  put ua 1 uint 42
  put ua 2 uint 2147483648
  put ua 3 uint 4294967040
  put ua 4 uint 16777216
  put ua 5 uint 3000000000
  put ua 6 uint 4294967295
  put ua 7 uint 65537
  u4 = vload v4u32 ua 0
  f4 = vcvt v4f32 u4
  if ne bitcast uint vext f4 0 bitcast uint f32 0.0
    ret 1
  end
  if ne bitcast uint vext f4 1 bitcast uint f32 42.0
    ret 2
  end
  if ne bitcast uint vext f4 2 bitcast uint f32 2147483648.0
    ret 3
  end
  if ne bitcast uint vext f4 3 bitcast uint f32 4294967040.0
    ret 4
  end
  uv8 = vload v8u32 ua 0
  f8 = vcvt v8f32 uv8
  if ne bitcast uint vext f8 5 bitcast uint f32 3000000000.0
    ret 5
  end
  if ne bitcast uint vext f8 7 bitcast uint f32 65537.0
    ret 6
  end

  note f32 -> u32 edge cases: negative, NaN, 2^31, >=2^32 saturation, +Inf
  qnan32 = bitcast f32 uint 2143289344
  pinf32 = bitcast f32 uint 2139095040
  put fa 0 f32 -5.5
  put fa 1 qnan32
  put fa 2 f32 2147483648.0
  put fa 3 f32 4294967296.0
  put fa 4 f32 42.9
  put fa 5 f32 4294967040.0
  put fa 6 pinf32
  put fa 7 f32 0.0
  c4 = vcvt v4u32 vload v4f32 fa 0
  if ne vext c4 0 uint 0
    ret 7
  end
  if ne vext c4 1 uint 0
    ret 8
  end
  if ne vext c4 2 uint 2147483648
    ret 9
  end
  if ne vext c4 3 uint 4294967295
    ret 10
  end
  c8 = vcvt v8u32 vload v8f32 fa 0
  if ne vext c8 4 uint 42
    ret 11
  end
  if ne vext c8 5 uint 4294967040
    ret 12
  end
  if ne vext c8 6 uint 4294967295
    ret 13
  end

  note v4f32 <-> v4f64
  d4 = vcvt v4f64 f4
  if ne bitcast ulong vext d4 2 bitcast ulong f64 2147483648.0
    ret 14
  end
  if ne bitcast ulong vext d4 3 bitcast ulong f64 4294967040.0
    ret 15
  end
  f4b = vcvt v4f32 d4
  if ne bitcast uint vext f4b 3 bitcast uint f32 4294967040.0
    ret 16
  end

  note v4u32 <-> v4f64 (exact for all 32-bit unsigned ints incl. 4294967295!)
  put ua 3 uint 4294967295
  u4x = vload v4u32 ua 0
  d4u = vcvt v4f64 u4x
  if ne bitcast ulong vext d4u 2 bitcast ulong f64 2147483648.0
    ret 17
  end
  if ne bitcast ulong vext d4u 3 bitcast ulong f64 4294967295.0
    ret 18
  end
  qnan64 = bitcast f64 ulong 9221120237041090560
  put da 0 f64 -10.0
  put da 1 qnan64
  put da 2 f64 3000000000.75
  put da 3 f64 5000000000.0
  u4back = vcvt v4u32 vload v4f64 da 0
  if ne vext u4back 0 uint 0
    ret 19
  end
  if ne vext u4back 1 uint 0
    ret 20
  end
  if ne vext u4back 2 uint 3000000000
    ret 21
  end
  if ne vext u4back 3 uint 4294967295
    ret 22
  end

  note v16u8 <-> v16u16, v8u16 <-> v8u32, v8u16 <-> v8f32
  for i ulong 16
    put ba i uchar add mul i 13 7
    put wa i ushort add mul i 4000 100
  end
  w16 = vcvt v16u16 vload v16u8 ba 0
  if ne vext w16 0 ushort 7
    ret 23
  end
  if ne vext w16 15 ushort 202
    ret 24
  end
  b16 = vcvt v16u8 w16
  if ne vext b16 15 uchar 202
    ret 25
  end
  note Truncation on v16u16 -> v16u8
  b16t = vcvt v16u8 vload v16u16 wa 0
  if ne vext b16t 1 uchar and ulong 4100 255
    ret 26
  end
  u8w = vcvt v8u32 vload v8u16 wa 0
  if ne vext u8w 7 uint 28100
    ret 27
  end
  w8back = vcvt v8u16 u8w
  if ne vext w8back 7 ushort 28100
    ret 28
  end
  f8w = vcvt v8f32 vload v8u16 wa 0
  if ne bitcast uint vext f8w 7 bitcast uint f32 28100.0
    ret 29
  end
  w8f = vcvt v8u16 f8w
  if ne vext w8f 7 ushort 28100
    ret 30
  end

  note Identity vcvt + 256-bit vbitcast
  if ne vext vcvt v4u32 u4x 3 uint 4294967295
    ret 31
  end
  bc8 = vbitcast v8u32 f8w
  if ne vext bc8 7 bitcast uint f32 28100.0
    ret 32
  end
  ret 0
end'

# 6. Horizontal reductions: float vaddv, vminv, vmaxv + int vminv, vmaxv across all 10 types + ReLU/RMSNorm kernel
run_case "pos_t1_reductions_kernel" 0 'om2
global fa f32 8
global da f64 4
global ba uchar 32
global wa ushort 16
global ua uint 8
fn main to int
  qnan32 = bitcast f32 uint 2143289344
  put fa 0 f32 1.5
  put fa 1 f32 -2.0
  put fa 2 f32 4.5
  put fa 3 f32 8.0
  put fa 4 f32 -10.0
  put fa 5 f32 3.0
  put fa 6 f32 7.0
  put fa 7 f32 0.5
  a4 = vload v4f32 fa 0
  a8 = vload v8f32 fa 0
  if ne bitcast uint vaddv a4 bitcast uint f32 12.0
    ret 1
  end
  if ne bitcast uint vaddv a8 bitcast uint f32 12.5
    ret 2
  end
  if ne bitcast uint vminv a4 bitcast uint f32 -2.0
    ret 3
  end
  if ne bitcast uint vmaxv a4 bitcast uint f32 8.0
    ret 4
  end
  if ne bitcast uint vminv a8 bitcast uint f32 -10.0
    ret 5
  end
  if ne bitcast uint vmaxv a8 bitcast uint f32 8.0
    ret 6
  end

  note NaN ignored in float vminv/vmaxv (minNum/maxNum parity!)
  put fa 1 qnan32
  a4n = vload v4f32 fa 0
  if ne bitcast uint vminv a4n bitcast uint f32 1.5
    ret 7
  end
  if ne bitcast uint vmaxv a4n bitcast uint f32 8.0
    ret 8
  end

  note f64 horizontal reductions (v2f64 & v4f64)
  put da 0 f64 2.5
  put da 1 f64 -7.5
  put da 2 f64 10.0
  put da 3 f64 3.0
  d2 = vload v2f64 da 0
  d4 = vload v4f64 da 0
  if ne bitcast ulong vaddv d2 bitcast ulong f64 -5.0
    ret 9
  end
  if ne bitcast ulong vaddv d4 bitcast ulong f64 8.0
    ret 10
  end
  if ne bitcast ulong vminv d4 bitcast ulong f64 -7.5
    ret 11
  end
  if ne bitcast ulong vmaxv d4 bitcast ulong f64 10.0
    ret 12
  end

  note Int vminv/vmaxv across u8, u16, u32 (128 & 256-bit)
  for i ulong 32
    put ba i uchar 100
  end
  put ba 3 uchar 7
  put ba 12 uchar 240
  put ba 29 uchar 2
  put ba 30 uchar 255
  if ne vminv vload v16u8 ba 0 uchar 7
    ret 13
  end
  if ne vmaxv vload v16u8 ba 0 uchar 240
    ret 14
  end
  if ne vminv vload v32u8 ba 0 uchar 2
    ret 15
  end
  if ne vmaxv vload v32u8 ba 0 uchar 255
    ret 16
  end
  for i ulong 16
    put wa i ushort 40000
  end
  put wa 2 ushort 12
  put wa 14 ushort 65000
  if ne vminv vload v8u16 wa 0 ushort 12
    ret 17
  end
  if ne vmaxv vload v16u16 wa 0 ushort 65000
    ret 18
  end
  for i ulong 8
    put ua i uint 3000000000
  end
  put ua 1 uint 55
  put ua 6 uint 4294967295
  if ne vminv vload v4u32 ua 0 uint 55
    ret 19
  end
  if ne vmaxv vload v8u32 ua 0 uint 4294967295
    ret 20
  end

  note Real composed kernel: branchless ReLU + L2 norm + normalize on v4f32
  put fa 0 f32 -5.0
  put fa 1 f32 3.0
  put fa 2 f32 -1.0
  put fa 3 f32 4.0
  x = vload v4f32 fa 0
  z = vsplat v4f32 f32 0.0
  relu = vsel vcmpgt x z x z
  nrm = fsqrt vaddv vmul relu relu
  inv = vdiv relu vsplat v4f32 nrm
  note relu = [0, 3, 0, 4], norm = 5.0, inv = [0.0, 0.6, 0.0, 0.8]
  if ne bitcast uint vext inv 0 bitcast uint f32 0.0
    ret 21
  end
  if ne bitcast uint vext inv 1 bitcast uint f32 0.6
    ret 22
  end
  if ne bitcast uint vext inv 3 bitcast uint f32 0.8
    ret 23
  end
  ret 0
end'

# 7. vaddp: pairs of X, then pairs of Y, within each 128-bit half, on all 10 types. Every lane is checked against an
#    ordinary scalar addition. Integer inputs wrap and carry the top bit; dst aliases each operand.
#    Row: vector type, lane type, lanes, lanes per 128-bit half, bit type, fill for X and Y.
while read -r V S N H U FA FB; do
  half=$((H / 2))
  run_case "pos_t1_vaddp_$V" 0 "om2
global a $S $N
global b $S $N
global r $S $N

fn same v view $S * to int
  for i ulong $N bound 64
    base = mul div i $H $H
    j = rem i $H
    q = ulong 0
    d = $S 0
    if lt j $half
      q = add base mul 2 j
      d = add get a q get a add q 1
    else
      q = add base mul 2 sub j $half
      d = add get b q get b add q 1
    end
    if ne bitcast $U get v i bitcast $U d
      ret 1
    end
  end
  ret 0
end

fn main to int
  for i ulong $N bound 64
    put a i $(echo "$FA" | tr _ ' ')
    put b i $(echo "$FB" | tr _ ' ')
  end
  x = vload $V a 0
  y = vload $V b 0
  vstore r 0 vaddp x y
  if ne same r 0
    ret 1
  end
  x2 = x
  x2 = vaddp x2 y
  vstore r 0 x2
  if ne same r 0
    ret 2
  end
  y2 = y
  y2 = vaddp x y2
  vstore r 0 y2
  if ne same r 0
    ret 3
  end
  k = vaddp vadd x x vadd y y
  if ne bitcast $U vext k 0 bitcast $U add add get a 0 get a 0 add get a 1 get a 1
    ret 4
  end
  if ne bitcast $U vext k $half bitcast $U add add get b 0 get b 0 add get b 1 get b 1
    ret 5
  end
  ret 0
end"
done <<'ROWS'
v16u8 uchar 16 16 uchar uchar_and_add_mul_i_2654435761_4026531967_255 uchar_and_add_mul_i_3266489917_2147516415_255
v8u16 ushort 8 8 ushort ushort_and_add_mul_i_2654435761_4026531967_65535 ushort_and_add_mul_i_3266489917_2147516415_65535
v4u32 uint 4 4 uint uint_and_add_mul_i_2654435761_4026531967_4294967295 uint_and_add_mul_i_3266489917_2147516415_4294967295
v32u8 uchar 32 16 uchar uchar_and_add_mul_i_2654435761_4026531967_255 uchar_and_add_mul_i_3266489917_2147516415_255
v16u16 ushort 16 8 ushort ushort_and_add_mul_i_2654435761_4026531967_65535 ushort_and_add_mul_i_3266489917_2147516415_65535
v8u32 uint 8 4 uint uint_and_add_mul_i_2654435761_4026531967_4294967295 uint_and_add_mul_i_3266489917_2147516415_4294967295
v4f32 f32 4 4 uint div_f32_add_i_1_f32_3.0 sub_f32_0.7_div_f32_i_f32_7.0
v2f64 f64 2 2 ulong div_f64_add_i_1_f64_3.0 sub_f64_0.7_div_f64_i_f64_7.0
v8f32 f32 8 4 uint div_f32_add_i_1_f32_3.0 sub_f32_0.7_div_f32_i_f32_7.0
v4f64 f64 4 2 ulong div_f64_add_i_1_f64_3.0 sub_f64_0.7_div_f64_i_f64_7.0
ROWS

# 8. vfmalo, vfmahi: lane 0 or 1 of X (in each 128-bit half) times Y plus Z with one rounding, dst aliasing each
#    operand, nested. The reference is vfma with that lane written out. v2f64 needs AArch64, like vfma (error 9 on x86).
lane_case() {
  V=$1 N=$2 W=$3 K=$4
  run_case "pos_t1_${W}_$V" 0 "om2
global a f64 $N
global b f64 $N
global c f64 $N
global l f64 $N
global r f64 $N
global s f64 $N

fn same to bool
  for i ulong $N bound 64
    if ne bitcast ulong get r i bitcast ulong get s i
      ret false
    end
  end
  ret true
end

fn main to int
  for i ulong $N bound 64
    put a i div f64 add i 1 f64 3.0
    put b i sub f64 0.7 div f64 i f64 7.0
    put c i div f64 add i 5 f64 -11.0
    put l i div f64 add mul div i 2 2 $K f64 3.0
  end
  x = vload $V a 0
  y = vload $V b 0
  z = vload $V c 0
  l1 = vload $V l 0
  vstore s 0 vfma l1 y z
  vstore r 0 $W x y z
  if eq same false
    ret 1
  end
  x2 = x
  x2 = $W x2 y z
  vstore r 0 x2
  if eq same false
    ret 2
  end
  y2 = y
  y2 = $W x y2 z
  vstore r 0 y2
  if eq same false
    ret 3
  end
  z2 = z
  z2 = $W x y z2
  vstore r 0 z2
  if eq same false
    ret 4
  end
  vstore s 0 vfma l1 x x
  vstore r 0 $W x x x
  if eq same false
    ret 5
  end
  t1 = vfma l1 y z
  t2 = vfma l1 t1 vsub y z
  vstore s 0 vadd t2 vmul t1 t2
  vstore r 0 vadd $W x $W x y z vsub y z vmul $W x y z $W x $W x y z vsub y z
  if eq same false
    ret 6
  end
  one = vsplat $V bitcast f64 ulong 4607182418800017409
  two = vsplat $V bitcast f64 ulong 4607182418800017406
  mone = vsplat $V f64 -1.0
  if ne bitcast ulong vext $W one two mone $((N - 1)) ulong 13362180094408261632
    ret 7
  end
  ret 0
end"
}
lane_case v4f64 4 vfmalo 1
lane_case v4f64 4 vfmahi 2
if [ "$TGT" = "x86linux" ]; then
  for w in vfmalo vfmahi; do
    refuse_case "neg_t1_x86_${w}_v2f64" 9 "om2
fn main to int
  a = vsplat v2f64 f64 1.0
  ret int vext $w a a a 0
end"
  done
else
  lane_case v2f64 2 vfmalo 1
  lane_case v2f64 2 vfmahi 2
fi

# 9. The new words are soft: a program's own name wins. Wrong types are refused.
run_case "pos_t1_lane_words_soft" 7 'om2
fn vaddp a int b int to int
  ret add a b
end
fn main to int
  vfmalo = int 3
  vfmahi = int 1
  ret add vfmalo add vfmahi vaddp 1 2
end'
for w in vfmalo vfmahi; do
  for ty in "v4f32 f32 1.0" "v8f32 f32 1.0" "v4u32 uint 1" "v32u8 uchar 1"; do
    refuse_case "neg_t1_${w}_${ty%% *}" 7 "om2
fn main to int
  a = vsplat $ty
  ret int vext $w a a a 0
end"
  done
  refuse_case "neg_t1_${w}_mixed" 7 "om2
fn main to int
  a = vsplat v4f64 f64 1.0
  b = vsplat v8f32 f32 1.0
  ret int vext $w a b a 0
end"
done
refuse_case "neg_t1_vaddp_mixed" 7 'om2
fn main to int
  a = vsplat v4u32 uint 1
  b = vsplat v4f32 f32 1.0
  ret int vext vaddp a b 0
end'
refuse_case "neg_t1_vaddp_scalar" 7 'om2
fn main to int
  a = uint 1
  ret int vaddp a a
end'
refuse_case "neg_t1_vaddp_om1" 3 'fn main to int
  a = ulong 1
  ret int vaddp a a
end'

# 7-15. Negative compile-error controls
refuse_case "neg_t1_vdiv_int" 7 'om2
fn main to int
  a = vsplat v4u32 uint 10
  b = vsplat v4u32 uint 2
  c = vdiv a b
  ret int vext c 0
end'

refuse_case "neg_t1_vabs_int" 7 'om2
fn main to int
  a = vsplat v16u8 uchar 1
  c = vabs a
  ret int vext c 0
end'

refuse_case "neg_t1_vsqrt_int" 7 'om2
fn main to int
  a = vsplat v8u16 ushort 4
  c = vsqrt a
  ret int vext c 0
end'

refuse_case "neg_t1_vbitcast_width" 7 'om2
fn main to int
  a = vsplat v4f32 f32 1.0
  b = vbitcast v8f32 a
  ret int vext b 0
end'

refuse_case "neg_t1_vcvt_lanes" 7 'om2
fn main to int
  a = vsplat v4f32 f32 1.0
  b = vcvt v2f64 a
  ret int vext b 0
end'

refuse_case "neg_t1_vsel_mismatch" 7 'om2
fn main to int
  m = vsplat v4f32 f32 0.0
  a = vsplat v4u32 uint 1
  b = vsplat v4u32 uint 2
  c = vsel m a b
  ret int vext c 0
end'

refuse_case "neg_t1_vmask_scalar" 7 'om2
fn main to int
  x = uint 1
  ret int vmask x
end'

refuse_case "neg_t1_vnot_om1" 3 'fn main to int
  x = ulong 1
  ret int vnot x
end'

refuse_case "neg_t1_vminv_scalar" 7 'om2
fn main to int
  x = f32 1.0
  ret int vminv x
end'

echo "GATE-SIMD-TIER1 PASS"
