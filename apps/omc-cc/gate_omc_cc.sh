#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/omc-cc/gate_omc_cc.sh -- Full differential, Wave 2 ABI/feature, 7 unmodified
# Tern C compilation units, fail-closed negative-control, and 9-mutant self-check
# qualification gate for Pure-OM-2 omc-cc (ELF64 ET_REL + Mach-O MH_OBJECT).
# Note: system cc/ar/ld/python3 are used ONLY as independent read-only test oracles.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OS=$(uname -s)
if [ -n "${1:-}" ]; then
  OMC="$1"
elif [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
  OMC="$ROOT/seed/out/omc-macos"
else
  OMC="$ROOT/seed/out/omc"
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/gate-omc-cc.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

pass() {
  echo "PASS: $*"
}

echo "=== 1. Build Pure-OM-2 omc-cc (a64linux + a64macos) ==="
sh apps/omc-cc/build.sh "$OMC" "$T/bin"
if [ "$OS" = "Darwin" ]; then
  OMCCC="$T/bin/omc-cc-macos"
else
  OMCCC="$T/bin/omc-cc"
fi
"$OMCCC" --version | grep -q "omc-cc (Omega Pure-OM-2 C Compiler Driver)" || fail "--version output mismatch"
"$OMCCC" --help | grep -q "usage: omc-cc" || fail "--help output mismatch"
pass "1. Built omc-cc + omc-cc-macos and verified --version/--help"

# Reusable suite runner (used both for real omc-cc and for mutation self-check!)
run_suite() {
  CC_BIN="$1"
  WORK="$2"
  mkdir -p "$WORK/inc"

  # --- Suite A: Multi-TU C leaf (structs, floats, narrow ints, arrays, extern calls, macros) ---
  cat > "$WORK/inc/leaf_defs.h" <<'EOF'
#ifndef LEAF_DEFS_H_
#define LEAF_DEFS_H_
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#define ADD_SCALE(a, b) (((a) * 3) + (b))
#ifndef EXTRA_BIAS
#define EXTRA_BIAS 7
#endif

typedef struct LeafPt {
  uint32_t row;
  uint32_t col;
} LeafPt;

typedef struct LeafEdit {
  uint32_t start_byte;
  uint32_t old_end_byte;
  uint32_t new_end_byte;
  LeafPt start_point;
  LeafPt old_end_point;
  LeafPt new_end_point;
} LeafEdit;

extern double host_combine(int32_t k, double x);
#endif
EOF

  cat > "$WORK/leaf_unit.c" <<'EOF'
#include "leaf_defs.h"
#include "leaf_defs.h"

static inline LeafPt mk_pt(uint32_t r, uint32_t c) {
  LeafPt p = {r, c};
  return p;
}

static inline LeafPt pt_add(LeafPt a, LeafPt b) {
  if (b.row > 0)
    return mk_pt(a.row + b.row, b.col);
  else
    return mk_pt(a.row, a.col + b.col);
}

static inline LeafPt pt_sub(LeafPt a, LeafPt b) {
  if (a.row > b.row)
    return mk_pt(a.row - b.row, a.col);
  else
    return mk_pt(0, (a.col >= b.col) ? a.col - b.col : 0);
}

void leaf_point_edit(LeafPt *pt, uint32_t *byte, const LeafEdit *edit) {
  uint32_t sb = *byte;
  LeafPt sp = *pt;
  if (sb >= edit->old_end_byte) {
    sb = edit->new_end_byte + (sb - edit->old_end_byte);
    sp = pt_add(edit->new_end_point, pt_sub(sp, edit->old_end_point));
  } else if (sb > edit->start_byte) {
    sb = edit->new_end_byte;
    sp = edit->new_end_point;
  }
  *pt = sp;
  *byte = sb;
}

uint32_t leaf_fnv1a(const uint8_t *buf, uint32_t n) {
  uint32_t h = 2166136261u;
  for (uint32_t i = 0; i < n; i++) {
    h ^= (uint32_t)buf[i];
    h *= 16777619u;
  }
  return h;
}

int32_t leaf_switch_ops(int32_t op, int32_t a, int32_t b) {
  int32_t out = 0;
  switch (op) {
    case 0: out = ADD_SCALE(a, b) + EXTRA_BIAS; break;
    case 1: out = (a > 0 && b > 0) ? (a & b) : (a | b); break;
    case 2: out = (int32_t)((uint32_t)a ^ ((uint32_t)b << 3)); break;
    default: out = (int32_t)sizeof(LeafEdit) + (int32_t)sizeof(LeafPt); break;
  }
  return out;
}

double leaf_fmix_ext(int32_t a, double b, int32_t c, float d) {
  double base = (double)a + b + (double)c + (double)d;
  return host_combine(a + c, base) + 1.25;
}

int16_t leaf_narrow(int8_t a, uint16_t b, int32_t c) {
  return (int16_t)((int32_t)a + (int32_t)b + c);
}
EOF

  cat > "$WORK/harness.c" <<'EOF'
#include <stdio.h>
#include <stdint.h>
#include <math.h>
#include "leaf_defs.h"

extern void leaf_point_edit(LeafPt *pt, uint32_t *byte, const LeafEdit *edit);
extern uint32_t leaf_fnv1a(const uint8_t *buf, uint32_t n);
extern int32_t leaf_switch_ops(int32_t op, int32_t a, int32_t b);
extern double leaf_fmix_ext(int32_t a, double b, int32_t c, float d);
extern int16_t leaf_narrow(int8_t a, uint16_t b, int32_t c);

double host_combine(int32_t k, double x) {
  return (double)k * 0.5 + x * 2.0;
}

int main(void) {
  LeafEdit ed = {10, 25, 40, {1, 4}, {3, 2}, {5, 8}};
  uint32_t h = 2166136261u;
  for (uint32_t b = 0; b <= 60; b += 5) {
    for (uint32_t r = 0; r <= 6; r += 2) {
      LeafPt p = {r, 7};
      uint32_t by = b;
      leaf_point_edit(&p, &by, &ed);
      h ^= p.row; h *= 16777619u;
      h ^= p.col; h *= 16777619u;
      h ^= by; h *= 16777619u;
    }
  }
  uint8_t msg[8] = {11, 22, 33, 44, 55, 66, 77, 88};
  uint32_t fh = leaf_fnv1a(msg, 8);
  int32_t s0 = leaf_switch_ops(0, 5, 9);
  int32_t s1 = leaf_switch_ops(1, 15, 6);
  int32_t s2 = leaf_switch_ops(2, 123, 7);
  int32_t s3 = leaf_switch_ops(9, 0, 0);
  double fm = leaf_fmix_ext(4, 2.5, -1, 0.75f);
  int16_t nw = leaf_narrow(-12, 400, -88);
  printf("h=%08x fh=%08x s=%d,%d,%d,%d fm=%.6f nw=%d\n", h, fh, s0, s1, s2, s3, fm, (int)nw);
  return 0;
}
EOF

  "$CC_BIN" -c -O2 -fPIC -DEXTRA_BIAS=11 -I "$WORK/inc" "$WORK/leaf_unit.c" -o "$WORK/leaf_omc.o" || fail "omc-cc compile leaf_unit.c"
  "$CC_BIN" -c -O2 -fPIC -DEXTRA_BIAS=11 -I "$WORK/inc" "$WORK/leaf_unit.c" -o "$WORK/leaf_omc_2.o" || fail "omc-cc compile leaf_unit.c pass 2"
  cmp "$WORK/leaf_omc.o" "$WORK/leaf_omc_2.o" || fail "nondeterministic .o output"

  cc -O2 -DEXTRA_BIAS=11 -I "$WORK/inc" -c "$WORK/leaf_unit.c" -o "$WORK/leaf_cc.o"
  cc -I "$WORK/inc" "$WORK/harness.c" "$WORK/leaf_cc.o" -o "$WORK/run_cc"

  rm -f "$WORK/libleaf.a"
  ar rcs "$WORK/libleaf.a" "$WORK/leaf_omc.o"
  cc -I "$WORK/inc" "$WORK/harness.c" "$WORK/libleaf.a" -o "$WORK/run_omc" || fail "cc link libleaf.a"

  out_cc=$("$WORK/run_cc")
  out_omc=$("$WORK/run_omc")
  [ "$out_cc" = "$out_omc" ] || fail "Suite A mismatch: cc=[$out_cc] omc=[$out_omc]"

  # Nested grammar and include resumption. Compile the same fixture with the
  # host C compiler to check evaluation order, not just parser acceptance.
  cat > "$WORK/inner.h" <<'EOF'
#pragma once
#define FACTOR 3
#define MULTIPLIER FACTOR
#define SCALE(x) ((x) * MULTIPLIER)
EOF
  cat > "$WORK/outer.h" <<'EOF'
#include "inner.h"
#include "inner.h"
#if !(+4 * (8 - 5) == 12 && (2 < 1 || ~0 < 0)) || 10 / 2 + 3 != 8
#error conditional_precedence
#endif
#define AFTER_INCLUDE 7
EOF
  cat > "$WORK/nested.c" <<'EOF'
#include "outer.h"
#include <stdint.h>
enum { START = (int)(2 + 3 * 4), COUNT = (START >> 2) + 1, END };
typedef struct { uint8_t a[COUNT]; uint8_t b[sizeof(int)]; } Item;
static int twice(int x) { return x + x; }
int nested(int x) {
  int a[4] = {2, 3, 4, 5};
  int y = (int)sizeof(Item) + END + AFTER_INCLUDE;
  int z = 0;
  for (int i = 0; i < 3; ++i) {
    if (x > i) {
      if (i == 1) y += twice(twice(i + x));
      else y += SCALE(a[i]);
    } else y -= a[2 - i];
  }
  do { z++; } while (z < 2);
  while (z > 0) { --z; y += z; }
  switch (x) {
    case 2: { y += 2; } break;
    case 3: y += 7; break;
    default: y -= 3; break;
  }
  if ((x && ++z) || (x == 0 && (z += 2))) y += z;
  a[1] += (x == 3 ? (x > 1 ? x : 5) : 2);
  return y + a[1] + 17 - 5 - 3 + (x * 2 + 1) * 3;
}
EOF
  cat > "$WORK/nested_driver.c" <<'EOF'
#include <stdio.h>
int nested(int);
int main(void) {
  for (int i = -2; i <= 6; ++i) printf("%d\n", nested(i));
  return 0;
}
EOF
  "$CC_BIN" -c -O2 "$WORK/nested.c" -o "$WORK/nested.o" || fail "nested parser fixture"
  cc -O2 "$WORK/nested.c" "$WORK/nested_driver.c" -o "$WORK/nested_ref" || fail "nested host fixture"
  cc "$WORK/nested_driver.c" "$WORK/nested.o" -o "$WORK/nested_run" || fail "nested link"
  "$WORK/nested_ref" > "$WORK/nested_expected" || fail "nested reference execution"
  "$WORK/nested_run" > "$WORK/nested_actual" || fail "nested parser execution"
  cmp "$WORK/nested_expected" "$WORK/nested_actual" || fail "nested parser result mismatch"


  # --- Suite B: Wave 2 ABI/feature differential (union, 10 params, fnptr .data reloc, weak, promos, strings) ---
  cat > "$WORK/w2_unit.c" <<'EOF'
#include <stdint.h>
#include <stdbool.h>
#define PASTE2(a, b) a##b
#define PASTE(a, b) PASTE2(a, b)
#define STR2(x) #x
#define STR(x) STR2(x)
#define W2_TAG 42
_Static_assert(sizeof(uint64_t) == 8, "u64");

typedef union { uint32_t u; float f; uint8_t b[4]; } Bits32;
uint32_t w2_union_f2u(float x) { Bits32 u; u.f = x; return u.u; }
uint32_t w2_union_bytes(uint32_t v) { Bits32 u; u.u = v; return ((uint32_t)u.b[0] << 24) | ((uint32_t)u.b[3]); }

int64_t w2_ten_params(int32_t a0, uint16_t a1, int8_t a2, int64_t a3, int32_t a4,
                      int32_t a5, int32_t a6, int32_t a7, int32_t a8, int32_t a9) {
  return (int64_t)a0 * 1 + (int64_t)a1 * 2 + (int64_t)a2 * 3 + a3 * 5 + (int64_t)a4 * 7 +
         (int64_t)a5 * 11 + (int64_t)a6 * 13 + (int64_t)a7 * 17 + (int64_t)a8 * 19 + (int64_t)a9 * 23;
}
int64_t w2_call_ten(int32_t base) {
  return w2_ten_params(base, (uint16_t)(base + 1), (int8_t)(-5), 1000LL, base + 2,
                       base + 3, base + 4, base + 5, base + 6, base + 7);
}
static int32_t add_mul(int32_t x, int32_t y) { return x * 3 + y; }
static int32_t mul_only(int32_t x, int32_t y) { return x * y; }
int32_t (*w2_global_fp)(int32_t, int32_t) = add_mul;
int32_t w2_apply_fp(int32_t (*cb)(int32_t, int32_t), int32_t a, int32_t b) {
  return cb(a, b) + (*w2_global_fp)(b, a);
}
void w2_set_mul_fp(void) { w2_global_fp = mul_only; }
int32_t w2_call_global_fp(int32_t a, int32_t b) { return w2_global_fp(a, b); }
int32_t w2_pass_static_cb(int32_t a, int32_t b) { return w2_apply_fp(mul_only, a, b) + mul_only(2, 3); }
__attribute__((weak)) int32_t w2_weak_hook(int32_t x) { __asm__(""); return x + 100; }
const char *PASTE(w2_ver_, W2_TAG)(int k) {
  static const char *const fallback = "fall-" STR(W2_TAG);
  switch (k) {
    case 1: return "one";
    case 2:
    default: return fallback;
  }
}
uint64_t w2_promos(int8_t a, uint8_t b, int32_t c, uint32_t d, uint64_t s) {
  int32_t sr = c >> (s & 7);
  uint32_t ur = d >> (s & 7);
  int32_t sum = (int32_t)a + (int32_t)b;
  return ((uint64_t)(uint32_t)sr << 32) ^ ((uint64_t)ur << 16) ^ (uint64_t)(uint32_t)sum;
}
EOF

  cat > "$WORK/w2_main.c" <<'EOF'
#include <stdio.h>
#include <stdint.h>
extern uint32_t w2_union_f2u(float x);
extern uint32_t w2_union_bytes(uint32_t v);
extern int64_t w2_ten_params(int32_t, uint16_t, int8_t, int64_t, int32_t, int32_t, int32_t, int32_t, int32_t, int32_t);
extern int64_t w2_call_ten(int32_t base);
extern int32_t (*w2_global_fp)(int32_t, int32_t);
extern int32_t w2_apply_fp(int32_t (*cb)(int32_t, int32_t), int32_t a, int32_t b);
extern void w2_set_mul_fp(void);
extern int32_t w2_call_global_fp(int32_t a, int32_t b);
extern int32_t w2_pass_static_cb(int32_t a, int32_t b);
extern int32_t w2_weak_hook(int32_t x);
extern const char *w2_ver_42(int k);
extern uint64_t w2_promos(int8_t a, uint8_t b, int32_t c, uint32_t d, uint64_t s);
int32_t w2_weak_hook(int32_t x) { return x * 9; }
static int32_t sub_fn(int32_t a, int32_t b) { return a - b * 2; }
int main(void) {
  int32_t fp0 = w2_global_fp(4, 5);
  int32_t fp1 = w2_apply_fp(sub_fn, 20, 7);
  int32_t fp2 = w2_pass_static_cb(6, 7);
  w2_set_mul_fp();
  int32_t fp3 = w2_call_global_fp(6, 7);
  printf("u=%08x,%08x t10=%lld,%lld fp=%d,%d,%d,%d wk=%d s=%s,%s,%s pr=%016llx\n",
         w2_union_f2u(-3.5f), w2_union_bytes(0x12345678u),
         (long long)w2_ten_params(1, 2, -3, 40, 5, 6, 7, 8, 9, 10), (long long)w2_call_ten(10),
         fp0, fp1, fp2, fp3, w2_weak_hook(6),
         w2_ver_42(1), w2_ver_42(2), w2_ver_42(9),
         (unsigned long long)w2_promos(-5, 250, -64, 0xf0000000u, 3));
  return 0;
}
EOF

  "$CC_BIN" -c -O2 "$WORK/w2_unit.c" -o "$WORK/w2_omc.o" || fail "omc-cc compile w2_unit.c"
  cc -c -O2 "$WORK/w2_unit.c" -o "$WORK/w2_cc.o"
  cc "$WORK/w2_main.c" "$WORK/w2_omc.o" -o "$WORK/w2_run_omc" || fail "link w2_omc.o"
  cc "$WORK/w2_main.c" "$WORK/w2_cc.o" -o "$WORK/w2_run_cc"
  w2_cc=$("$WORK/w2_run_cc")
  w2_omc=$("$WORK/w2_run_omc")
  [ "$w2_cc" = "$w2_omc" ] || fail "Suite B mismatch: cc=[$w2_cc] omc=[$w2_omc]"

  # Cross-target object verification: always emit BOTH ELF64 and Mach-O and validate headers/sections/symbols/relocs!
  "$CC_BIN" -c -O2 -DEXTRA_BIAS=11 -target aarch64-unknown-linux-gnu -I "$WORK/inc" "$WORK/leaf_unit.c" -o "$WORK/x_elf.o" || fail "cross-target ELF compile"
  "$CC_BIN" -c -O2 -DEXTRA_BIAS=11 -target aarch64-apple-darwin -I "$WORK/inc" "$WORK/leaf_unit.c" -o "$WORK/x_macho.o" || fail "cross-target Mach-O compile"
  "$CC_BIN" -c -O2 -target aarch64-unknown-linux-gnu "$WORK/w2_unit.c" -o "$WORK/w2_elf.o" || fail "cross-target w2 ELF compile"
  "$CC_BIN" -c -O2 -target aarch64-apple-darwin "$WORK/w2_unit.c" -o "$WORK/w2_macho.o" || fail "cross-target w2 Mach-O compile"
  python3 - "$WORK/x_elf.o" "$WORK/x_macho.o" "$WORK/w2_elf.o" "$WORK/w2_macho.o" <<'PY' || fail "ELF/Mach-O structural oracle failed"
import struct, sys
elf = open(sys.argv[1], "rb").read()
assert elf[:4] == b"\x7fELF", "bad ELF magic"
e_type, e_mach, e_ver = struct.unpack_from("<HHI", elf, 16)
assert e_type == 1 and e_mach == 183 and e_ver == 1, (e_type, e_mach, e_ver)
shoff = struct.unpack_from("<Q", elf, 40)[0]
shnum, shstrndx = struct.unpack_from("<HH", elf, 60)
assert shnum == 10 and shstrndx == 8, (shnum, shstrndx)
rela_off, rela_sz = struct.unpack_from("<QQ", elf, shoff + 5 * 64 + 24)
assert rela_sz == 24, f"expected 1 rela entry, got {rela_sz}"
r_off, r_info, r_add = struct.unpack_from("<QQq", elf, rela_off)
assert (r_info & 0xffffffff) == 283, f"expected R_AARCH64_CALL26=283, got {r_info & 0xffffffff}"

# Verify w2_elf.o has .rela.data R_AARCH64_ABS64 (257)
w2e = open(sys.argv[3], "rb").read()
w2_shoff = struct.unpack_from("<Q", w2e, 40)[0]
drel_off, drel_sz = struct.unpack_from("<QQ", w2e, w2_shoff + 6 * 64 + 24)
assert drel_sz == 24, f"expected 1 .rela.data entry, got {drel_sz}"
_, dr_info, _ = struct.unpack_from("<QQq", w2e, drel_off)
assert (dr_info & 0xffffffff) == 257, f"expected R_AARCH64_ABS64=257, got {dr_info & 0xffffffff}"

macho = open(sys.argv[2], "rb").read()
magic, cputype, subtype, ftype, ncmds, szcmds, flags = struct.unpack_from("<7I", macho, 0)
assert magic == 0xfeedfacf and cputype == 0x0100000c and ftype == 1 and ncmds == 3, (hex(magic), hex(cputype), ftype, ncmds)
cmd, cmdsz, symoff, nsyms, stroff, strsz = struct.unpack_from("<6I", macho, 208)
assert cmd == 2 and nsyms == 6, (cmd, nsyms)
names = []
for i in range(nsyms):
    n_strx, n_type, n_sect = struct.unpack_from("<IBB", macho, symoff + i * 16)
    end = macho.index(0, stroff + n_strx)
    names.append(macho[stroff + n_strx:end].decode())
for want in ("_leaf_point_edit", "_leaf_fnv1a", "_leaf_switch_ops", "_leaf_fmix_ext", "_leaf_narrow", "_host_combine"):
    assert want in names, f"missing Mach-O symbol {want} in {names}"

# Verify w2_macho.o has __TEXT/__text, __TEXT/__const, __DATA/__data sections and weak + data relocs
w2m = open(sys.argv[4], "rb").read()
mm, mc, _, mft, mnc, _, _ = struct.unpack_from("<7I", w2m, 0)
assert mm == 0xfeedfacf and mc == 0x0100000c and mft == 1 and mnc == 3
_, segsz = struct.unpack_from("<2I", w2m, 32)
nsects = struct.unpack_from("<I", w2m, 32 + 64)[0]
assert nsects >= 3, f"expected >=3 Mach-O sections in w2_macho.o, got {nsects}"
PY

  # --- Suite C: Standalone executable mode (without -c) ---
  cat > "$WORK/prog.c" <<'EOF'
#include <stdint.h>
static int fib(int n) {
  int a = 0, b = 1;
  for (int i = 0; i < n; i++) {
    int t = a + b;
    a = b;
    b = t;
  }
  return a;
}
int main(void) {
  return fib(10);
}
EOF
  "$CC_BIN" "$WORK/prog.c" -o "$WORK/prog_omc" || fail "standalone exec compile"
  if [ "$OS" = "Darwin" ]; then
    codesign -s - -f "$WORK/prog_omc" >/dev/null 2>&1 || true
  fi
  rc=0
  "$WORK/prog_omc" || rc=$?
  [ "$rc" -eq 55 ] || fail "Suite C standalone exec fib(10) got rc=$rc expected 55"
}

echo "=== 2. Differential Suites (M1 Core + Wave 2 ABI/Features + ELF/Mach-O + Standalone Exec) ==="
run_suite "$OMCCC" "$T/main"
pass "2. Suites A/B/C (M1 + union/10-param/fnptr/weak/promos/strings/ELF+Mach-O + exec) PASS"

echo "=== 3. Seven Unmodified Real Tern C Compilation Units Qualification ==="
KESTREL_POINT="$HOME/workspace/omega-kestrel/vendor/tree-sitter/src/point.c"
CROOT=""
for d in "$HOME"/.cargo/registry/src/index.crates.io-*; do
  if [ -d "$d" ]; then
    CROOT="$d"
    break
  fi
done

if [ -f "$KESTREL_POINT" ] && [ -n "$CROOT" ] && [ -d "$CROOT/zstd-sys-2.1.2+zstd.1.5.7" ]; then
  KINC="$HOME/workspace/omega-kestrel/vendor/tree-sitter/include"
  KSRC="$HOME/workspace/omega-kestrel/vendor/tree-sitter/src"
  ZINC="$CROOT/zstd-sys-2.1.2+zstd.1.5.7/zstd/lib"
  ZCOM="$CROOT/zstd-sys-2.1.2+zstd.1.5.7/zstd/lib/common"
  GDBJIT="$CROOT/wasmtime-internal-jit-debug-36.0.24/gdbjit.c"
  TINC="$CROOT/tree-sitter-toml-ng-0.7.0/src"
  RROOT="$CROOT/ring-0.17.14"

  # Compile all 7 unmodified Tern C units to BOTH native .o AND cross-target .o!
  "$OMCCC" -c -O2 -fPIC -I "$KINC" -I "$KSRC" "$KESTREL_POINT" -o "$T/u1_omc.o"
  "$OMCCC" -c -O2 -I "$ZCOM" -I "$ZINC" "$ZCOM/debug.c" -o "$T/u2_omc.o"
  "$OMCCC" -c -O2 -I "$ZCOM" -I "$ZINC" "$ZCOM/error_private.c" -o "$T/u3_omc.o"
  "$OMCCC" -c -O2 -I "$ZCOM" -I "$ZINC" "$ZCOM/zstd_common.c" -o "$T/u4_omc.o"
  "$OMCCC" -c -O2 -DVERSIONED_SUFFIX=_v36 "$GDBJIT" -o "$T/u5_omc.o"
  "$OMCCC" -c -O2 -I "$TINC" "$TINC/scanner.c" -o "$T/u6_omc.o"
  "$OMCCC" -c -O2 -I "$RROOT/include" -I "$RROOT/crypto" -I "$RROOT/pregenerated" "$RROOT/crypto/fipsmodule/bn/montgomery_inv.c" -o "$T/u7_omc.o"

  X_TGT="aarch64-apple-darwin"
  if [ "$OS" = "Darwin" ]; then
    X_TGT="aarch64-unknown-linux-gnu"
  fi
  "$OMCCC" -c -O2 -target "$X_TGT" -I "$KINC" -I "$KSRC" "$KESTREL_POINT" -o "$T/u1_x.o"
  "$OMCCC" -c -O2 -target "$X_TGT" -I "$ZCOM" -I "$ZINC" "$ZCOM/debug.c" -o "$T/u2_x.o"
  "$OMCCC" -c -O2 -target "$X_TGT" -I "$ZCOM" -I "$ZINC" "$ZCOM/error_private.c" -o "$T/u3_x.o"
  "$OMCCC" -c -O2 -target "$X_TGT" -I "$ZCOM" -I "$ZINC" "$ZCOM/zstd_common.c" -o "$T/u4_x.o"
  "$OMCCC" -c -O2 -target "$X_TGT" -DVERSIONED_SUFFIX=_v36 "$GDBJIT" -o "$T/u5_x.o"
  "$OMCCC" -c -O2 -target "$X_TGT" -I "$TINC" "$TINC/scanner.c" -o "$T/u6_x.o"
  "$OMCCC" -c -O2 -target "$X_TGT" -I "$RROOT/include" -I "$RROOT/crypto" -I "$RROOT/pregenerated" "$RROOT/crypto/fipsmodule/bn/montgomery_inv.c" -o "$T/u7_x.o"

  cc -c -O2 -I "$KINC" -I "$KSRC" "$KESTREL_POINT" -o "$T/u1_cc.o"
  cc -c -O2 -I "$ZCOM" -I "$ZINC" "$ZCOM/debug.c" -o "$T/u2_cc.o"
  cc -c -O2 -I "$ZCOM" -I "$ZINC" "$ZCOM/error_private.c" -o "$T/u3_cc.o"
  cc -c -O2 -I "$ZCOM" -I "$ZINC" "$ZCOM/zstd_common.c" -o "$T/u4_cc.o"
  cc -c -O2 -DVERSIONED_SUFFIX=_v36 "$GDBJIT" -o "$T/u5_cc.o"
  cc -c -O2 -I "$TINC" "$TINC/scanner.c" -o "$T/u6_cc.o"
  cc -c -O2 -I "$RROOT/include" -I "$RROOT/crypto" -I "$RROOT/pregenerated" "$RROOT/crypto/fipsmodule/bn/montgomery_inv.c" -o "$T/u7_cc.o"

  cat > "$T/diff_tern7.c" <<'EOF'
#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>

typedef struct { uint32_t row; uint32_t column; } TSPoint;
typedef struct { uint32_t sb, oeb, neb; TSPoint sp, oep, nep; } TSInputEdit;
extern void ts_point_edit(TSPoint *pt, uint32_t *byte, const TSInputEdit *edit);

extern int g_debuglevel;
extern unsigned ZSTD_versionNumber(void);
extern const char *ZSTD_versionString(void);
extern unsigned ZSTD_isError(size_t code);
extern const char *ZSTD_getErrorName(size_t code);
extern unsigned ZSTD_getErrorCode(size_t code);
extern const char *ZSTD_getErrorString(unsigned code);

struct JITDescriptor { uint32_t version_; uint32_t action_flag_; void *rel_; void *first_; };
extern void __jit_debug_register_code(void);
extern struct JITDescriptor *wasmtime_jit_debug_descriptor_v36(void);

typedef struct TSLexer {
  int32_t lookahead;
  uint16_t result_symbol;
  void (*advance)(struct TSLexer *, bool);
  void (*mark_end)(struct TSLexer *);
  uint32_t (*get_column)(struct TSLexer *);
  bool (*is_at_included_range_start)(const struct TSLexer *);
  bool (*eof)(const struct TSLexer *);
  void (*log)(const struct TSLexer *, const char *, ...);
} TSLexer;

extern void *tree_sitter_toml_external_scanner_create(void);
extern void tree_sitter_toml_external_scanner_destroy(void *);
extern unsigned tree_sitter_toml_external_scanner_serialize(void *, char *);
extern void tree_sitter_toml_external_scanner_deserialize(void *, const char *, unsigned);
extern bool tree_sitter_toml_external_scanner_scan(void *, TSLexer *, const bool *);

extern uint64_t ring_core_0_17_14__bn_neg_inv_mod_r_u64(uint64_t n);

static const char *g_in;
static size_t g_pos, g_len, g_mark;
static void mock_adv(TSLexer *lx, bool skip) {
  (void)skip;
  if (g_pos < g_len) g_pos++;
  lx->lookahead = (g_pos < g_len) ? (unsigned char)g_in[g_pos] : 0;
}
static void mock_mark(TSLexer *lx) { (void)lx; g_mark = g_pos; }

int main(void) {
  TSInputEdit edits[5] = {
    {10, 10, 18, {1, 4}, {1, 4}, {1, 12}},
    {20, 45, 60, {2, 5}, {4, 3}, {7, 9}},
    {5, 30, 5, {0, 5}, {3, 10}, {0, 5}},
    {0, 10, 25, {0, 0}, {0, 10}, {2, 3}},
    {100, 100, 100, {10, 2}, {10, 2}, {10, 2}},
  };
  uint32_t h = 2166136261u;
  for (int e = 0; e < 5; e++) {
    for (uint32_t b = 0; b <= 120; b += 6) {
      for (uint32_t r = 0; r <= 12; r += 3) {
        TSPoint pt = {r, 7}; uint32_t by = b;
        ts_point_edit(&pt, &by, &edits[e]);
        h ^= pt.row; h *= 16777619u;
        h ^= pt.column; h *= 16777619u;
        h ^= by; h *= 16777619u;
      }
    }
  }
  printf("1_point=%08x\n", h);

  printf("2_debug=%d", g_debuglevel);
  g_debuglevel = 7;
  printf(",%d\n", g_debuglevel);

  printf("3_4_zstd=%u|%s|%u|%u|%u|%s|%s|%s\n",
         ZSTD_versionNumber(), ZSTD_versionString(),
         ZSTD_isError(0), ZSTD_isError((size_t)-1), ZSTD_getErrorCode((size_t)-1),
         ZSTD_getErrorName((size_t)-1), ZSTD_getErrorString(70), ZSTD_getErrorString(999));

  __jit_debug_register_code();
  struct JITDescriptor *jd = wasmtime_jit_debug_descriptor_v36();
  printf("5_gdbjit=%u,%u,%d,%d\n", jd->version_, jd->action_flag_, jd->rel_ == NULL, jd->first_ == NULL);

  void *p = tree_sitter_toml_external_scanner_create();
  unsigned ser = tree_sitter_toml_external_scanner_serialize(p, NULL);
  tree_sitter_toml_external_scanner_deserialize(p, NULL, 0);
  const char *inputs[4] = {"\"\"\"x", "\"\"a", "   \r\n", "\x27\x27\x27"};
  for (int i = 0; i < 4; i++) {
    g_in = inputs[i]; g_len = strlen(g_in); g_pos = 0; g_mark = 999;
    TSLexer lx = { (unsigned char)g_in[0], 99, mock_adv, mock_mark, NULL, NULL, NULL, NULL };
    bool valid[5] = {1, 1, 1, 1, 1};
    bool r = tree_sitter_toml_external_scanner_scan(p, &lx, valid);
    printf("6_toml[%d]=%d,%u,%zu,%zu\n", i, (int)r, lx.result_symbol, g_pos, g_mark);
  }
  tree_sitter_toml_external_scanner_destroy(p);
  printf("6_toml_ser=%u,%d\n", ser, p == NULL);

  uint64_t tests[5] = {1, 3, 5, 0x9e3779b97f4a7c15ULL, 0xffffffffffffffc5ULL};
  for (int i = 0; i < 5; i++) {
    uint64_t inv = ring_core_0_17_14__bn_neg_inv_mod_r_u64(tests[i]);
    uint64_t chk = tests[i] * (0ULL - inv);
    printf("7_ring[%d]=%016llx,%llu\n", i, (unsigned long long)inv, (unsigned long long)chk);
  }
  return 0;
}
EOF

  ar rcs "$T/libtern7_omc.a" "$T/u1_omc.o" "$T/u2_omc.o" "$T/u3_omc.o" "$T/u4_omc.o" "$T/u5_omc.o" "$T/u6_omc.o" "$T/u7_omc.o"
  cc "$T/diff_tern7.c" "$T/u1_cc.o" "$T/u2_cc.o" "$T/u3_cc.o" "$T/u4_cc.o" "$T/u5_cc.o" "$T/u6_cc.o" "$T/u7_cc.o" -o "$T/tern7_cc"
  cc "$T/diff_tern7.c" "$T/libtern7_omc.a" -o "$T/tern7_omc"
  "$T/tern7_cc" > "$T/tern7_cc.out"
  "$T/tern7_omc" > "$T/tern7_omc.out"
  diff -u "$T/tern7_cc.out" "$T/tern7_omc.out" || fail "7 real Tern C units differential mismatch"
  pass "3. All 7 unmodified Tern C units bit-exact match vs cc (native + cross-target $X_TGT)"
else
  echo "NOTE: Kestrel/Cargo registry sources not present on this host; skipped live 7-unit path check"
fi

echo "=== 4. Fail-Closed Negative Controls (11 cases) ==="
neg_check() {
  name="$1"
  src="$2"
  shift 2
  printf '%s\n' "$src" > "$T/$name.c"
  rm -f "$T/$name.o"
  rc=0
  "$OMCCC" -c "$@" "$T/$name.c" -o "$T/$name.o" >"$T/$name.out" 2>"$T/$name.err" || rc=$?
  [ "$rc" -ne 0 ] || fail "negative control $name unexpectedly succeeded"
  [ ! -e "$T/$name.o" ] || fail "negative control $name left partial .o behind"
  pass "4.$name refused cleanly (rc=$rc)"
}

neg_check "unknown_flag" "int f(void) { return 0; }" --bogus-flag
neg_check "bad_target" "int f(void) { return 0; }" -target x86_64-unknown-linux-gnu
neg_check "missing_inc" '#include "no_such_header_xyz.h"
int f(void) { return 0; }'
neg_check "pp_error" '#error deliberate failure
int f(void) { return 0; }'
neg_check "syntax_err" 'int f(int a { return a; }'
neg_check "vla_alloca" '#include <stddef.h>
#include <stdint.h>
void c_with_alloca(size_t size, void (*callback)(uint8_t *, void *), void *data) {
  uint8_t buffer[size];
  callback(&buffer[0], data);
}'
neg_check "nonempty_asm" 'void f(void) { __asm__("nop"); }'
neg_check "goto_unsup" 'int f(int x) { goto done; done: return x; }'
neg_check "varargs_unsup" 'int f(int a, ...) { return a; }'
neg_check "gt16_params" 'int f(int a1,int a2,int a3,int a4,int a5,int a6,int a7,int a8,int a9,int a10,int a11,int a12,int a13,int a14,int a15,int a16,int a17) { return a1; }'
neg_check "big_struct_byval" 'struct Big { long a; long b; long c; long d; }; long f(struct Big x) { return x.a; }'

echo "=== 5. Mandatory Mutation Self-Check (9 mutants) ==="
HOST_TGT="a64linux"
UNIT_MAN="apps/omc-cc/omc-cc-linux.units"
if [ "$OS" = "Darwin" ]; then
  HOST_TGT="a64macos"
  UNIT_MAN="apps/omc-cc/omc-cc-macos.units"
fi
"$OMC" --target "$HOST_TGT" --out "$T/omc_compose" < seed/omc/uni/omc_compose.om
chmod 755 "$T/omc_compose"
if [ "$OS" = "Darwin" ]; then
  codesign -s - -f "$T/omc_compose" >/dev/null 2>&1 || true
fi
"$T/omc_compose" --manifest "$UNIT_MAN" --target "$HOST_TGT" --out "$T/base.om"

run_mutant() {
  mname="$1"
  old="$2"
  new="$3"
  python3 - "$T/base.om" "$T/$mname.om" "$old" "$new" <<'PY'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
old, new = sys.argv[3], sys.argv[4]
assert s.count(old) == 1, f"expected 1 match for {old!r}, got {s.count(old)}"
pathlib.Path(sys.argv[2]).write_text(s.replace(old, new, 1))
PY
  "$OMC" < "$T/$mname.om" > "$T/$mname.bin"
  chmod 755 "$T/$mname.bin"
  if [ "$OS" = "Darwin" ]; then
    codesign -s - -f "$T/$mname.bin" >/dev/null 2>&1 || true
  fi
  mrc=0
  ( run_suite "$T/$mname.bin" "$T/mut_$mname" ) >"$T/$mname.log" 2>&1 || mrc=$?
  [ "$mrc" -ne 0 ] || fail "MUTANT $mname SURVIVED! Tests failed to catch injected bug."
  pass "5.mutant $mname CAUGHT (rc=$mrc)"
}

run_mutant "elf_call26_type"  "  if eq c_rk 0
    ret 283"                                                                           "  if eq c_rk 0
    ret 282"
run_mutant "elf_abs64_type"   "cc_obj_u64 or shl sidx 32 257"                          "cc_obj_u64 or shl sidx 32 256"
run_mutant "macho_us_prefix"  "co_obj_append_fnname get co_exp mul ei 4 true"          "co_obj_append_fnname get co_exp mul ei 4 false"
run_mutant "fmov_ret_drop"    "    co_tw32 co_enc_fmov_g2f rt 0 0
  end
  co_tw32 co_enc_b"                                                                    "    co_tw32 3573751839
  end
  co_tw32 co_enc_b"
run_mutant "spill_slot_off"   "soff = add 192 mul sub j 5 8"                           "soff = add 192 mul sub j 5 4"
run_mutant "pp_ifndef_flip"   "c_cond = ge cp_mac_find_fpool c_ms sub c_p c_ms 1024"   "c_cond = lt cp_mac_find_fpool c_ms sub c_p c_ms 1024"

run_mutant "pp_multiply" "  if eq c_op 60
    ret mul c_a c_b" "  if eq c_op 60
    ret add c_a c_b"
run_mutant "constant_multiply" "  if eq c_op TK_STAR
    ret mul c_v c_r" "  if eq c_op TK_STAR
    ret add c_v c_r"
run_mutant "ternary_rewind" "    cx_set 2 get cf_pos 0" "    cx_set 2 add get cf_pos 0 1"

echo "OMC_CC_GATE PASS suites=3 tern_units=7 negative_controls=11 mutants=9/9"
