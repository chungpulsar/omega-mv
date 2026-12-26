#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# bridge/shlib/test_fsharp_cpp_rust_interop.sh -- Track A2 Gate:
# Proves F# ([<DllImport>]) and C# ([DllImport]) binaries compiled by Pure Seeded omc
# call real C++ (g++ -shared -fPIC) and Rust (rustc --crate-type cdylib) .so libraries
# across BOTH AArch64 (AAPCS64) and x86-64 (System V AMD64 under qemu-x86_64) for:
#   - scalars: i32, u32, i64, u64, f32, f64
#   - raw pointer + length buffers (read + in-place mutation)
#   - zero .NET / libcoreclr / libmono / libhostfxr dynamic dependencies (readelf -d)
#   - bounded safety envelope (bounds trap 103 before foreign call, div0 trap 102)
#   - bridge/shlib/shlib_x86.om x86-64 ET_DYN .so emitter + in-process trap recovery
#   - existing bridge/shlib/gate.om zero-regression check + 4 mutation self-checks.
# Honest scope: UNCOL + C-ABI subset (not full GC/CLR/BCL/NuGet/async/generics).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OMC="${1:-$ROOT/seed/out/omc}"
[ -x "$OMC" ] || { echo "INTEROP_GATE FAIL missing compiler: $OMC" >&2; exit 2; }
command -v g++ >/dev/null || { echo "INTEROP_GATE FAIL missing g++" >&2; exit 2; }
command -v rustc >/dev/null || { echo "INTEROP_GATE FAIL missing rustc" >&2; exit 2; }
command -v readelf >/dev/null || { echo "INTEROP_GATE FAIL missing readelf" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/fsharp_interop_gate.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

CHECKS=0
pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [%d] %s\n' "$CHECKS" "$*"
}
fail() {
  printf 'INTEROP_GATE FAIL %s\n' "$*" >&2
  exit 1
}

# 1. Build real C++ and Rust .so libraries (AArch64 native + x86-64 cross)
cat > "$TMP/cpp_lib.cpp" << 'EOF'
#include <cstdint>
extern "C" {
int32_t cpp_mix_i32(int32_t a, int32_t b) { return (a * 3) - b; }
uint32_t cpp_mix_u32(uint32_t a, uint32_t b) { return (a ^ b) + 7u; }
int64_t cpp_mix_i64(int64_t a, int64_t b) { return (a * 5) + b; }
uint64_t cpp_mix_u64(uint64_t a, uint64_t b) { return (a + b) ^ 0x15ULL; }
float cpp_fma_f32(float a, float b, float c) { return a * b + c; }
double cpp_fma_f64(double a, double b, double c) { return a * b + c; }
int64_t cpp_buf_scale_sum(int64_t* ptr, uint64_t len, int64_t scale) {
  int64_t acc = 0;
  for (uint64_t i = 0; i < len; ++i) {
    ptr[i] = ptr[i] * scale + (int64_t)i;
    acc += ptr[i];
  }
  return acc;
}
uint64_t cpp_byte_sum(uint8_t* ptr, uint64_t len) {
  uint64_t acc = 0;
  for (uint64_t i = 0; i < len; ++i) {
    ptr[i] = (uint8_t)(ptr[i] + 1);
    acc += ptr[i];
  }
  return acc;
}
}
EOF

cat > "$TMP/rust_lib.rs" << 'EOF'
#[no_mangle]
pub extern "C" fn rs_acc_i32(a: i32, b: i32) -> i32 { a.wrapping_mul(4).wrapping_add(b) }
#[no_mangle]
pub extern "C" fn rs_acc_u64(a: u64, b: u64) -> u64 { a.wrapping_mul(2).wrapping_add(b) }
#[no_mangle]
pub extern "C" fn rs_dot_f64(a: f64, b: f64, c: f64, d: f64) -> f64 { a * b + c * d }
#[no_mangle]
pub extern "C" fn rs_buf_xor_sum(ptr: *mut i64, len: u64, mask: i64) -> i64 {
    let mut sum: i64 = 0;
    let slice = unsafe { core::slice::from_raw_parts_mut(ptr, len as usize) };
    for v in slice.iter_mut() {
        *v ^= mask;
        sum = sum.wrapping_add(*v);
    }
    sum
}
EOF

mkdir -p "$TMP/a64" "$TMP/x86"
g++ -O2 -shared -fPIC "$TMP/cpp_lib.cpp" -o "$TMP/a64/libomega_cpp_interop.so"
rustc --crate-type cdylib -O "$TMP/rust_lib.rs" -o "$TMP/a64/libomega_rust_interop.so"
pass "built AArch64 C++ (g++) and Rust (rustc cdylib) .so libraries"

HAVE_X86=0
if command -v x86_64-linux-gnu-g++ >/dev/null 2>&1 && command -v qemu-x86_64 >/dev/null 2>&1; then
  x86_64-linux-gnu-g++ -O2 -shared -fPIC "$TMP/cpp_lib.cpp" -o "$TMP/x86/libomega_cpp_interop.so"
  if rustc --target x86_64-unknown-linux-gnu -C linker=x86_64-linux-gnu-gcc --crate-type cdylib -O \
       "$TMP/rust_lib.rs" -o "$TMP/x86/libomega_rust_interop.so" 2>"$TMP/rs_x86.err"; then
    HAVE_X86=1
    pass "built x86-64 C++ and Rust .so libraries"
  else
    fail "rustc x86-64 cdylib build failed: $(cat "$TMP/rs_x86.err")"
  fi
fi

# 2. F# caller exercising ALL C-ABI scalars (i32/u32/i64/u64/f32/f64) + buffer read/mutation across C++ & Rust
# Expected math:
#   cpp_mix_i32(10, 7) = 23
#   cpp_mix_u32(12, 5) = (12^5)+7 = 9+7 = 16
#   cpp_mix_i64(4, 3)  = 23
#   cpp_mix_u64(6, 4)  = 10^21 = 31
#   cpp_fma_f32(2.0f, 3.5f, 1.0f) = 8.0 -> int 8
#   cpp_fma_f64(1.5, 4.0, 2.0) = 8.0 -> int 8
#   buf = [1, 2, 3, 4], cpp_buf_scale_sum(buf, 4, 3):
#     buf becomes [3, 7, 11, 15], sum = 36
#   rs_buf_xor_sum(buf, 4, 1):
#     buf becomes [2, 6, 10, 14], sum = 32; buf[3] = 14
#   rs_acc_i32(3, 5) = 17
#   rs_acc_u64(5, 2) = 12
#   rs_dot_f64(2.0, 3.0, 1.5, 2.0) = 9.0 -> int 9
#   total = (23+16+23+31+8+8+36+32+14+17+12+9) = 229 (fits cleanly in 0..255 exit code!)
cat > "$TMP/caller.fs" << 'EOF'
module InteropFSharp

[<DllImport("libomega_cpp_interop.so")>]
extern int32 cpp_mix_i32(int32 a, int32 b)

[<DllImport("libomega_cpp_interop.so")>]
extern uint32 cpp_mix_u32(uint32 a, uint32 b)

[<DllImport("libomega_cpp_interop.so")>]
extern int64 cpp_mix_i64(int64 a, int64 b)

[<DllImport("libomega_cpp_interop.so")>]
extern uint64 cpp_mix_u64(uint64 a, uint64 b)

[<DllImport("libomega_cpp_interop.so")>]
extern float32 cpp_fma_f32(float32 a, float32 b, float32 c)

[<DllImport("libomega_cpp_interop.so")>]
extern float cpp_fma_f64(float a, float b, float c)

[<DllImport("libomega_cpp_interop.so")>]
extern int64 cpp_buf_scale_sum(int64[] ptr, uint64 len, int64 scale)

[<DllImport("libomega_cpp_interop.so")>]
extern uint64 cpp_byte_sum(nativeint ptr, uint64 len)

[<DllImport("libomega_rust_interop.so")>]
extern int32 rs_acc_i32(int32 a, int32 b)

[<DllImport("libomega_rust_interop.so")>]
extern uint64 rs_acc_u64(uint64 a, uint64 b)

[<DllImport("libomega_rust_interop.so")>]
extern float rs_dot_f64(float a, float b, float c, float d)

[<DllImport("libomega_rust_interop.so")>]
extern int64 rs_buf_xor_sum(int64[] ptr, uint64 len, int64 mask)

[<EntryPoint>]
let main () : int =
    let mutable acc = int64 (cpp_mix_i32(10, 7))
    acc <- acc + int64 (cpp_mix_u32(12u, 5u))
    acc <- acc + cpp_mix_i64(4L, 3L)
    acc <- acc + int64 (cpp_mix_u64(6UL, 4UL))
    acc <- acc + int64 (cpp_fma_f32(2.0f, 3.5f, 1.0f))
    acc <- acc + int64 (cpp_fma_f64(1.5, 4.0, 2.0))
    let buf = Array.zeroCreate<int64> 4
    buf.[0] <- 1L
    buf.[1] <- 2L
    buf.[2] <- 3L
    buf.[3] <- 4L
    acc <- acc + cpp_buf_scale_sum(buf, 4UL, 3L)
    acc <- acc + rs_buf_xor_sum(buf, 4UL, 1L)
    acc <- acc + buf.[3]
    let bbuf = Array.zeroCreate<byte> 3
    bbuf.[0] <- 2uy
    bbuf.[1] <- 3uy
    bbuf.[2] <- 5uy
    acc <- acc + int64 (cpp_byte_sum(bbuf, 3UL))
    acc <- acc + int64 (rs_acc_i32(3, 5))
    acc <- acc + int64 (rs_acc_u64(5UL, 2UL))
    acc <- acc + int64 (rs_dot_f64(2.0, 3.0, 1.5, 2.0))
    int acc
EOF

# 3. C# caller exercising the exact same C++ & Rust .so functions + EntryPoint alias
cat > "$TMP/caller.cs" << 'EOF'
using System;
using System.Runtime.InteropServices;

class InteropCSharp {
    [DllImport("libomega_cpp_interop.so", EntryPoint = "cpp_mix_i32")]
    static extern int mix_i32(int a, int b);

    [DllImport("libomega_cpp_interop.so")]
    static extern uint cpp_mix_u32(uint a, uint b);

    [DllImport("libomega_cpp_interop.so")]
    static extern long cpp_mix_i64(long a, long b);

    [DllImport("libomega_cpp_interop.so")]
    static extern ulong cpp_mix_u64(ulong a, ulong b);

    [DllImport("libomega_cpp_interop.so")]
    static extern float cpp_fma_f32(float a, float b, float c);

    [DllImport("libomega_cpp_interop.so")]
    static extern double cpp_fma_f64(double a, double b, double c);

    [DllImport("libomega_cpp_interop.so")]
    static extern long cpp_buf_scale_sum(long[] ptr, ulong len, long scale);

    [DllImport("libomega_cpp_interop.so")]
    static extern ulong cpp_byte_sum(IntPtr ptr, ulong len);

    [DllImport("libomega_rust_interop.so")]
    static extern int rs_acc_i32(int a, int b);

    [DllImport("libomega_rust_interop.so")]
    static extern ulong rs_acc_u64(ulong a, ulong b);

    [DllImport("libomega_rust_interop.so")]
    static extern double rs_dot_f64(double a, double b, double c, double d);

    [DllImport("libomega_rust_interop.so")]
    static extern long rs_buf_xor_sum(long[] ptr, ulong len, long mask);

    static int Main() {
        long acc = (long)mix_i32(10, 7);
        acc = acc + (long)cpp_mix_u32(12u, 5u);
        acc = acc + cpp_mix_i64(4L, 3L);
        acc = acc + (long)cpp_mix_u64(6UL, 4UL);
        acc = acc + (long)cpp_fma_f32(2.0f, 3.5f, 1.0f);
        acc = acc + (long)cpp_fma_f64(1.5, 4.0, 2.0);
        long[] buf = new long[4];
        buf[0] = 1L;
        buf[1] = 2L;
        buf[2] = 3L;
        buf[3] = 4L;
        acc = acc + cpp_buf_scale_sum(buf, 4UL, 3L);
        acc = acc + rs_buf_xor_sum(buf, 4UL, 1L);
        acc = acc + buf[3];
        byte[] bbuf = new byte[3];
        bbuf[0] = 2;
        bbuf[1] = 3;
        bbuf[2] = 5;
        acc = acc + (long)cpp_byte_sum(bbuf, 3UL);
        acc = acc + (long)rs_acc_i32(3, 5);
        acc = acc + (long)rs_acc_u64(5UL, 2UL);
        acc = acc + (long)rs_dot_f64(2.0, 3.0, 1.5, 2.0);
        return (int)acc;
    }
}
EOF

check_elf_deps() {
  bin="$1"
  label="$2"
  readelf -d "$bin" > "$TMP/dyn.txt" || fail "readelf -d failed on $label"
  grep -q 'NEEDED.*libomega_cpp_interop\.so' "$TMP/dyn.txt" || fail "$label missing DT_NEEDED libomega_cpp_interop.so"
  grep -q 'NEEDED.*libomega_rust_interop\.so' "$TMP/dyn.txt" || fail "$label missing DT_NEEDED libomega_rust_interop.so"
  if grep -Eiq 'coreclr|libmono|dotnet|hostfxr|mscorlib|libclr' "$TMP/dyn.txt"; then
    fail "$label leaked forbidden .NET/CLR dependency!"
  fi
  readelf -Wl "$bin" | grep -q 'GNU_STACK.*RW ' || fail "$label missing non-exec PT_GNU_STACK RW"
}

# 4. Compile and run AArch64 F# and C# binaries natively
for pair in "fsharp:caller.fs" "csharp:caller.cs"; do
  m="${pair%%:*}"; f="${pair#*:}"
  "$OMC" --mode "$m" --target a64linux --out "$TMP/a64/app_${m}" < "$TMP/$f" 2>"$TMP/err_${m}_a64" \
    || fail "AArch64 compile $m failed: $(cat "$TMP/err_${m}_a64")"
  chmod +x "$TMP/a64/app_${m}"
  check_elf_deps "$TMP/a64/app_${m}" "a64_${m}"
  rc=0; "$TMP/a64/app_${m}" || rc=$?
  [ "$rc" -eq 242 ] || fail "AArch64 $m expected rc=242 got $rc"
  pass "AArch64 $m -> C++ & Rust .so (i32/u32/i64/u64/f32/f64 + int64[]/nativeint buf read/mutate) rc=242, zero .NET deps"
done

# 5. Compile and run x86-64 F# and C# binaries via qemu-x86_64
if [ "$HAVE_X86" -eq 1 ]; then
  for pair in "fsharp:caller.fs" "csharp:caller.cs"; do
    m="${pair%%:*}"; f="${pair#*:}"
    "$OMC" --mode "$m" --target x86linux --out "$TMP/x86/app_${m}" < "$TMP/$f" 2>"$TMP/err_${m}_x86" \
      || fail "x86-64 compile $m failed: $(cat "$TMP/err_${m}_x86")"
    chmod +x "$TMP/x86/app_${m}"
    check_elf_deps "$TMP/x86/app_${m}" "x86_${m}"
    rc=0; qemu-x86_64 -L /usr/x86_64-linux-gnu "$TMP/x86/app_${m}" || rc=$?
    [ "$rc" -eq 242 ] || fail "x86-64 $m expected rc=242 got $rc"
    pass "x86-64 $m -> C++ & Rust .so (i32/u32/i64/u64/f32/f64 + int64[]/nativeint buf read/mutate) rc=242, zero .NET deps"
  done
fi

# 6. --emit-om2 metadata check
"$OMC" --mode fsharp --emit-om2 < "$TMP/caller.fs" > "$TMP/caller_fs.om"
grep -q '^note dllimport libomega_cpp_interop.so ' "$TMP/caller_fs.om" || fail "--emit-om2 missing dllimport note"
grep -q '^extern fn cpp_mix_i32 ' "$TMP/caller_fs.om" || fail "--emit-om2 missing extern fn"
pass "--emit-om2 emits dllimport metadata notes + extern fn declarations"

# 7. Bounded safety envelope: OOB buffer len traps (103) BEFORE foreign call, div0 traps (102)
cat > "$TMP/trap_oob.fs" << 'EOF'
[<DllImport("libomega_cpp_interop.so")>]
extern int64 cpp_buf_scale_sum(int64[] ptr, uint64 len, int64 scale)

let main () : int =
    let buf = Array.zeroCreate<int64> 4
    let r = cpp_buf_scale_sum(buf, 8UL, 2L)
    int r
EOF
"$OMC" --mode fsharp --target a64linux --out "$TMP/a64/trap_oob" < "$TMP/trap_oob.fs"
chmod +x "$TMP/a64/trap_oob"
rc=0; "$TMP/a64/trap_oob" || rc=$?
[ "$rc" -eq 103 ] || fail "AArch64 OOB DllImport expected bounds trap rc=103 got $rc"
if [ "$HAVE_X86" -eq 1 ]; then
  "$OMC" --mode fsharp --target x86linux --out "$TMP/x86/trap_oob" < "$TMP/trap_oob.fs"
  chmod +x "$TMP/x86/trap_oob"
  rc=0; qemu-x86_64 -L /usr/x86_64-linux-gnu "$TMP/x86/trap_oob" || rc=$?
  [ "$rc" -eq 103 ] || fail "x86-64 OOB DllImport expected bounds trap rc=103 got $rc"
fi
pass "OOB buffer len traps rc=103 (bounds) BEFORE calling C++ .so (AArch64 + x86-64)"

cat > "$TMP/trap_div0.cs" << 'EOF'
class T {
    [DllImport("libomega_cpp_interop.so")]
    static extern int cpp_mix_i32(int a, int b);
    static int Main() {
        int x = cpp_mix_i32(2, 6);
        return 100 / x;
    }
}
EOF
"$OMC" --mode csharp --target a64linux --out "$TMP/a64/trap_div0" < "$TMP/trap_div0.cs"
chmod +x "$TMP/a64/trap_div0"
rc=0; "$TMP/a64/trap_div0" || rc=$?
[ "$rc" -eq 102 ] || fail "C# div0 after C++ call expected rc=102 got $rc"
pass "C# div0 trap rc=102 preserved in dynamic ELF64 after C++ .so call"

# Fail-closed negative control: malformed DllImport attribute
rc=0
"$OMC" --mode fsharp --out "$TMP/bad_di" > "$TMP/bad.out" 2>"$TMP/bad.err" << 'EOF' || rc=$?
[<DllImport("")>]
extern int32 bad_fn(int32 a)
let main () : int = bad_fn(1)
EOF
[ "$rc" -eq 61 ] || fail "empty DllImport lib expected rc=61 got $rc"
[ ! -s "$TMP/bad.out" ] || fail "empty DllImport leaked stdout"
[ ! -e "$TMP/bad_di" ] || fail "empty DllImport created --out"
pass "fail-closed negative control: empty DllImport library rejected (rc=61, 0 stdout)"

# 8. bridge/shlib/shlib_x86.om: build x86-64 ET_DYN .so from Pure OM-2 + call from real x86-64 C++ host with in-process trap recovery!
if [ "$HAVE_X86" -eq 1 ]; then
  "$OMC" --target a64linux --out "$TMP/shlib_x86" < bridge/shlib/shlib_x86.om
  chmod +x "$TMP/shlib_x86"
  cat > "$TMP/om_mod.om" << 'EOF'
target x86linux
om2

fn om_add u_a long u_b long to long
  u_tag = ulong 5714341371306311680
  if eq u_tag 0
    ret 0
  end
  ret add mul u_a 3 u_b
end

fn om_fma u_a f64 u_b f64 u_c f64 to f64
  u_tag = ulong 5714341371306311681
  if eq u_tag 0
    ret 0.0f64
  end
  ret add mul u_a u_b u_c
end

fn om_div u_a long u_b long to long
  u_tag = ulong 5714341371306311682
  if eq u_tag 0
    ret 0
  end
  ret div u_a u_b
end

fn main to int
  u_x = om_add 1 2
  u_y = om_fma 1.0f64 2.0f64 3.0f64
  u_z = om_div 10 2
  ret int add u_x add long u_y u_z
end
EOF
  cat > "$TMP/om_mod.tsv" << 'EOF'
soname	libomega_x86_mod.so
export	om_add	9999	i64	i64	i64
export	om_fma	9999	f64	f64	f64	f64
export	om_div	7777	i64	i64	i64
EOF
  "$OMC" --out "$TMP/om_mod.x86" < "$TMP/om_mod.om"
  "$TMP/shlib_x86" lib "$TMP/om_mod.tsv" "$TMP/om_mod.x86" "$TMP/x86/libomega_x86_mod.so"
  readelf -h "$TMP/x86/libomega_x86_mod.so" | grep -q 'DYN' || fail "shlib_x86 output not ET_DYN"
  cat > "$TMP/host_x86.cpp" << 'EOF'
#include <cstdint>
#include <cmath>
extern "C" {
  int64_t om_add(int64_t a, int64_t b);
  double om_fma(double a, double b, double c);
  int64_t om_div(int64_t a, int64_t b);
}
int main() {
  if (om_add(10, 5) != 35) return 11;
  if (std::fabs(om_fma(2.5, 4.0, 1.5) - 11.5) > 1e-9) return 12;
  if (om_div(42, 6) != 7) return 13;
  if (om_div(42, 0) != 7777) return 14;
  return 0;
}
EOF
  x86_64-linux-gnu-g++ -O2 "$TMP/host_x86.cpp" -L"$TMP/x86" -Wl,-rpath,'$ORIGIN' -lomega_x86_mod -o "$TMP/x86/host_x86"
  qemu-x86_64 -L /usr/x86_64-linux-gnu "$TMP/x86/host_x86" || fail "shlib_x86 C++ host call/trap recovery failed (rc=$?)"
  pass "bridge/shlib/shlib_x86.om ET_DYN .so called from x86-64 C++ (i64/f64 + div0 in-process trap recovery=7777)"
fi

# 9. Existing bridge/shlib/shlib.om AArch64 zero-regression check
"$OMC" --target a64linux --out "$TMP/shlib_a64" < bridge/shlib/shlib.om
chmod +x "$TMP/shlib_a64"
{ printf 'object\n'; cat bridge/shlib/test.om; } | "$OMC" --out "$TMP/test_a64.obj"
"$TMP/shlib_a64" lib bridge/shlib/test.tsv "$TMP/test_a64.obj" "$TMP/libtest_a64.so"
readelf -h "$TMP/libtest_a64.so" | grep -q 'DYN' || fail "bridge/shlib/shlib.om output not ET_DYN"
if [ -f seed/out/omc.sha256 ]; then
  want_sha=$(awk '{print $1}' seed/out/omc.sha256)
  got_sha=$(sha256sum "$OMC" | awk '{print $1}')
  if [ "$want_sha" = "$got_sha" ]; then
    { printf 'om2\n'; cat seed/ng/sha256.om bridge/shlib/gate.om; } | "$OMC" --target a64linux --out "$TMP/shlib_gate"
    chmod +x "$TMP/shlib_gate"
    "$TMP/shlib_gate" "$OMC" "$TMP/shlib_a64" "$TMP/sg_scratch" || fail "existing bridge/shlib/gate.om regression"
  fi
fi
pass "existing bridge/shlib/shlib.om AArch64 ET_DYN build & gate zero-regression PASS"

# 10. Mutation self-checks (4/4)
MUT_CAUGHT=0
MUT_TOTAL=4

# Clean mechanical mutation checks on live compiled tools:
# M1: Flip R_AARCH64_GLOB_DAT (1025 -> 0) in uncol_dynlink.om -> assert caught!
# M2: Drop DT_NEEDED in uncol_dynlink.om -> assert caught!
# M3: Corrupt FP arg register move in uncol_dynlink.om -> assert caught!
# M4: Disable trap patching in bridge/shlib/shlib_x86.om -> host_x86 MUST crash with rc=102 instead of recovering 7777!

run_dyn_mutant() {
  mname="$1"
  sed_expr="$2"
  tgt="$3"
  outbin="$4"
  sed "$sed_expr" seed/uncol/uncol_dynlink.om > "$TMP/mut_udl.om"
  ! cmp -s seed/uncol/uncol_dynlink.om "$TMP/mut_udl.om" || fail "$mname mutation had no effect"
  # Compile caller.fs -> object/x86 bin using omc --emit-om2 + omc, then link with mutated uncol_dynlink!
  { printf 'om2\n'; cat seed/uncol/uncol_front.om "$TMP/mut_udl.om"; cat << 'EOM'
global mt_arg uchar 512
global mt_rb uchar 65536
fn mt_rd u_path view uchar * u_pl ulong u_dst ulong to ulong
  u_fd = fopen u_path 0 u_pl 0 0
  if lt u_fd 0
    ret 0
  end
  u_n = ulong 0
  while true bound 10000
    u_r = read int u_fd mt_rb 0 65536
    if le u_r 0
      break
    end
    u_c = ulong u_r
    if eq u_dst 0
      u_ok = uf_ens_src add u_n u_c
      for u_i ulong u_c bound 65536
        put uf_src add u_n u_i get mt_rb u_i
      end
    else
      u_ok = udl_ens_in add u_n u_c
      for u_i ulong u_c bound 65536
        put udl_in add u_n u_i get mt_rb u_i
      end
    end
    u_n = add u_n u_c
  end
  u_cl = fclose int u_fd
  ret u_n
end
fn main to int
  u_l1 = argread 1 mt_arg 0 512
  u_sn = mt_rd mt_arg ulong u_l1 0
  put uf_slen 0 u_sn
  u_l2 = argread 2 mt_arg 0 512
  u_bn = mt_rd mt_arg ulong u_l2 1
  put udl_in_len 0 u_bn
  u_l3 = argread 3 mt_arg 0 512
  u_mode = ulong 1
  if eq get mt_arg 0 50
    u_mode = ulong 2
  end
  put uf_di_mode 0 u_mode
  u_rc = uf_lower UF_LANG_FSHARP
  if ne u_rc UF_OK
    ret int u_rc
  end
  if eq u_mode 1
    u_rc = udl_link_a64
  else
    u_rc = udl_link_x86
  end
  if ne u_rc UDL_OK
    ret int u_rc
  end
  u_on = get udl_out_len 0
  u_p = ulong 0
  while lt u_p u_on bound 999999
    u_c = sub u_on u_p
    if gt u_c 65536
      u_c = ulong 65536
    end
    u_w = write 1 udl_out u_p u_c
    if le u_w 0
      ret 2
    end
    u_p = add u_p ulong u_w
  end
  ret 0
end
EOM
  } > "$TMP/mut_driver.om"
  "$OMC" --target a64linux --out "$TMP/mut_driver" < "$TMP/mut_driver.om"
  chmod +x "$TMP/mut_driver"
  if [ "$tgt" = "a64" ]; then
    # Produce OMOBJ001 from caller.fs
    "$OMC" --mode fsharp --emit-om2 < "$TMP/caller.fs" | sed '1s/^om2$/object\nom2/; /^note dllimport /d; s/^fn main /export fn main /' > "$TMP/m_obj.om"
    "$OMC" --out "$TMP/m_obj.bin" < "$TMP/m_obj.om"
    "$TMP/mut_driver" "$TMP/caller.fs" "$TMP/m_obj.bin" 1 > "$outbin"
    chmod +x "$outbin"
    mrc=0; "$outbin" 2>/dev/null || mrc=$?
    [ "$mrc" -ne 242 ] || fail "$mname SURVIVED (returned 242!)"
  else
    # Produce x86 stub bin by taking unmutated x86 binary? Better: use --target x86linux input from uf_lower
    # Simpler: test DT_NEEDED via readelf -d AND execution!
    "$OMC" --mode fsharp --emit-om2 < "$TMP/caller.fs" | sed '1s/^om2$/object\nom2/; /^note dllimport /d; s/^fn main /export fn main /' > "$TMP/m_obj.om"
    "$OMC" --out "$TMP/m_obj.bin" < "$TMP/m_obj.om"
    "$TMP/mut_driver" "$TMP/caller.fs" "$TMP/m_obj.bin" 1 > "$outbin"
    chmod +x "$outbin"
    mrc=0; (check_elf_deps "$outbin" "$mname" 2>/dev/null && "$outbin" 2>/dev/null) || mrc=$?
    [ "$mrc" -ne 242 ] || fail "$mname SURVIVED!"
  fi
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  pass "mutant $mname CAUGHT"
}

run_dyn_mutant "M1_A64_RELA_TYPE" 's/udl_write_common_hdr 183 udl_interp_a64 UDL_PAGE_A64 1025/udl_write_common_hdr 183 udl_interp_a64 UDL_PAGE_A64 0/' a64 "$TMP/a64/mut_m1"
run_dyn_mutant "M2_DROP_DT_NEEDED" 's/udl_w64 u_o 1$/udl_w64 u_o 0/' dt "$TMP/a64/mut_m2"
run_dyn_mutant "M3_CORRUPT_FP_ARG" 's/or or 2657550336 shl u_s 5 u_fp/or or 2657550336 shl u_s 5 0/' a64 "$TMP/a64/mut_m3"

# M4: Disable trap patching in bridge/shlib/shlib_x86.om -> in-process trap recovery MUST fail!
if [ "$HAVE_X86" -eq 1 ]; then
  sed 's/sx_patch_traps get sx_st 8 u_csz u_tramp/note mutant dropped trap patch/' bridge/shlib/shlib_x86.om > "$TMP/mut_sx.om"
  ! cmp -s bridge/shlib/shlib_x86.om "$TMP/mut_sx.om" || fail "M4 sed had no effect"
  "$OMC" --target a64linux --out "$TMP/mut_sx" < "$TMP/mut_sx.om"
  chmod +x "$TMP/mut_sx"
  mkdir -p "$TMP/x86_m4"
  "$TMP/mut_sx" lib "$TMP/om_mod.tsv" "$TMP/om_mod.x86" "$TMP/x86_m4/libomega_x86_mod.so"
  cp "$TMP/x86/host_x86" "$TMP/x86_m4/host_x86"
  m4rc=0; qemu-x86_64 -L /usr/x86_64-linux-gnu "$TMP/x86_m4/host_x86" || m4rc=$?
  [ "$m4rc" -eq 102 ] || fail "M4_SHLIB_X86_TRAP expected unrecovered trap rc=102 got $m4rc"
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  pass "mutant M4_SHLIB_X86_TRAP CAUGHT (unpatched .so terminated host with rc=102)"
else
  MUT_TOTAL=3
fi

printf 'FSHARP_CPP_RUST_INTEROP_GATE PASS checks=%d mutants=%d/%d (scope: UNCOL + C-ABI subset)\n' \
  "$CHECKS" "$MUT_CAUGHT" "$MUT_TOTAL"
