#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/omc-cc/gate_omc_cc.sh -- Full differential, negative-control, Mach-O/ELF structural,
# real Tern C-leaf, and 5-mutant self-check qualification gate for Pure-OM-2 omc-cc.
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

  # --- Suite A: Multi-TU C leaf with structs, nested structs, floats, narrow ints, arrays, extern calls, macros ---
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

  # Cross-target object verification: always emit BOTH ELF64 and Mach-O and validate binary headers/symbols/relocs!
  "$CC_BIN" -c -O2 -DEXTRA_BIAS=11 -target aarch64-unknown-linux-gnu -I "$WORK/inc" "$WORK/leaf_unit.c" -o "$WORK/x_elf.o" || fail "cross-target ELF compile"
  "$CC_BIN" -c -O2 -DEXTRA_BIAS=11 -target aarch64-apple-darwin -I "$WORK/inc" "$WORK/leaf_unit.c" -o "$WORK/x_macho.o" || fail "cross-target Mach-O compile"
  python3 - "$WORK/x_elf.o" "$WORK/x_macho.o" <<'PY' || fail "ELF/Mach-O structural oracle failed"
import struct, sys
elf = open(sys.argv[1], "rb").read()
assert elf[:4] == b"\x7fELF", "bad ELF magic"
e_type, e_mach, e_ver = struct.unpack_from("<HHI", elf, 16)
assert e_type == 1 and e_mach == 183 and e_ver == 1, (e_type, e_mach, e_ver)
shoff = struct.unpack_from("<Q", elf, 40)[0]
shnum, shstrndx = struct.unpack_from("<HH", elf, 60)
assert shnum == 6 and shstrndx == 4
# Verify .rela.text has R_AARCH64_CALL26 (283)
rela_off, rela_sz = struct.unpack_from("<QQ", elf, shoff + 2 * 64 + 24)
assert rela_sz == 24, f"expected 1 rela entry, got {rela_sz}"
r_off, r_info, r_add = struct.unpack_from("<QQq", elf, rela_off)
assert (r_info & 0xffffffff) == 283, f"expected R_AARCH64_CALL26=283, got {r_info & 0xffffffff}"

macho = open(sys.argv[2], "rb").read()
magic, cputype, subtype, ftype, ncmds, szcmds, flags = struct.unpack_from("<7I", macho, 0)
assert magic == 0xfeedfacf and cputype == 0x0100000c and ftype == 1 and ncmds == 3, (hex(magic), hex(cputype), ftype, ncmds)
# LC_SYMTAB at offset 208
cmd, cmdsz, symoff, nsyms, stroff, strsz = struct.unpack_from("<6I", macho, 208)
assert cmd == 2 and nsyms == 6, (cmd, nsyms)
names = []
for i in range(nsyms):
    n_strx, n_type, n_sect = struct.unpack_from("<IBB", macho, symoff + i * 16)
    end = macho.index(0, stroff + n_strx)
    names.append(macho[stroff + n_strx:end].decode())
for want in ("_leaf_point_edit", "_leaf_fnv1a", "_leaf_switch_ops", "_leaf_fmix_ext", "_leaf_narrow", "_host_combine"):
    assert want in names, f"missing Mach-O symbol {want} in {names}"
PY

  # --- Suite B: Standalone executable mode (without -c) ---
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
  [ "$rc" -eq 55 ] || fail "Suite B standalone exec fib(10) got rc=$rc expected 55"
}

echo "=== 2. Differential Suites (Multi-TU ELF/Mach-O + ar + standalone exec) ==="
run_suite "$OMCCC" "$T/main"
pass "2. Suite A (structs/floats/narrow/extern/macros/ar/ELF+Mach-O) & Suite B (standalone exec) PASS"

echo "=== 3. Real Tern Vendored C Leaf Qualification (vendor/tree-sitter/src/point.c) ==="
KESTREL_POINT="$HOME/workspace/omega-kestrel/vendor/tree-sitter/src/point.c"
if [ -f "$KESTREL_POINT" ]; then
  KINC="$HOME/workspace/omega-kestrel/vendor/tree-sitter/include"
  KSRC="$HOME/workspace/omega-kestrel/vendor/tree-sitter/src"
  "$OMCCC" -c -O2 -fPIC -I "$KINC" -I "$KSRC" "$KESTREL_POINT" -o "$T/ts_point_omc.o"
  cc -O2 -I "$KINC" -I "$KSRC" -c "$KESTREL_POINT" -o "$T/ts_point_cc.o"
  cat > "$T/diff_ts_point.c" <<'EOF'
#include <stdio.h>
#include <stdint.h>
#include "tree_sitter/api.h"
extern void ts_point_edit(TSPoint *point, uint32_t *byte, const TSInputEdit *edit);
int main(void) {
  TSInputEdit edits[5] = {
    {10, 10, 18, {1, 4}, {1, 4}, {1, 12}},
    {20, 45, 60, {2, 5}, {4, 3}, {7, 9}},
    {5, 30, 5, {0, 5}, {3, 10}, {0, 5}},
    {0, 10, 25, {0, 0}, {0, 10}, {2, 3}},
    {100, 100, 100, {10, 2}, {10, 2}, {10, 2}},
  };
  uint32_t h = 2166136261u;
  int n = 0;
  for (int e = 0; e < 5; e++) {
    for (uint32_t b = 0; b <= 120; b += 3) {
      for (uint32_t r = 0; r <= 12; r += 2) {
        for (uint32_t c = 0; c <= 20; c += 5) {
          TSPoint pt = {r, c};
          uint32_t by = b;
          ts_point_edit(&pt, &by, &edits[e]);
          h ^= pt.row; h *= 16777619u;
          h ^= pt.column; h *= 16777619u;
          h ^= by; h *= 16777619u;
          n++;
        }
      }
    }
  }
  printf("CASES=%d FNV32=%08x\n", n, h);
  return 0;
}
EOF
  ar rcs "$T/libts_point.a" "$T/ts_point_omc.o"
  cc -I "$KINC" "$T/diff_ts_point.c" "$T/ts_point_cc.o" -o "$T/ts_cc"
  cc -I "$KINC" "$T/diff_ts_point.c" "$T/libts_point.a" -o "$T/ts_omc"
  r_cc=$("$T/ts_cc")
  r_omc=$("$T/ts_omc")
  [ "$r_cc" = "$r_omc" ] || fail "Tern point.c differential mismatch: cc=[$r_cc] omc=[$r_omc]"
  pass "3. Unmodified Tern vendor/tree-sitter/src/point.c bit-exact match ($r_omc)"
else
  echo "NOTE: $KESTREL_POINT not present on this host; skipped live Kestrel path check"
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
neg_check "mut_global_zstd_debug" 'int g_debuglevel = 0;'
neg_check "union_unsup" 'union U { int a; float b; }; int f(void) { return 0; }'
neg_check "goto_unsup" 'int f(int x) { goto done; done: return x; }'
neg_check "varargs_unsup" 'int f(int a, ...) { return a; }'
neg_check "gt6_params" 'int f(int a, int b, int c, int d, int e, int g, int h) { return a; }'

echo "=== 5. Mandatory Mutation Self-Check (5 mutants) ==="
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

run_mutant "elf_reloc_type"   "cc_obj_u64 or shl sidx 32 283"                  "cc_obj_u64 or shl sidx 32 282"
run_mutant "macho_us_prefix"  "co_obj_append_fnname get co_exp mul ei 4 true"  "co_obj_append_fnname get co_exp mul ei 4 false"
run_mutant "fmov_ret_drop"    "co_tw32 co_enc_fmov_g2f rt 0 0"                 "co_tw32 3573751839"
run_mutant "nested_call_sp"   "put cg_ca_sp 0 add c_sp0 8"                     "put cg_ca_sp 0 c_sp0"
run_mutant "pp_ifndef_flip"   "c_cond = ge cp_mac_find_fpool c_ms sub c_p c_ms 1024" "c_cond = lt cp_mac_find_fpool c_ms sub c_p c_ms 1024"

echo "OMC_CC_GATE PASS suites=3 negative_controls=11 mutants=5/5"
