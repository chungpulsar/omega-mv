#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/uncol/test_kestrel_m3_rust.sh -- Fail-closed verification gate for Kestrel M3:
# Direct Pure Seeded omc --mode rust on 5 real Tern leaf compute kernels
# (stencil-hash, stencil-color, stencil-math, stencil-encoding, stencil-textbuf)
# with ZERO rustc / ZERO LLVM on the Omega build path.
#
# Honest scope: Rust leaf compute subset (const, #[repr(C)] struct with <=64-bit returns,
# &[T]/&mut [T] slices + .len() + indexing, local arrays & byte literals, for.. / for..=,
# while/loop/if/else if/else, match with ranges/OR/guards/wildcard, wrapping_add/sub/mul,
# min/max/clamp/abs, short-circuit &&/||, #[no_mangle] pub extern "C" fn -> OMOBJ001).
# NOT full rustc borrow checker, traits, generics, enums with payloads, macros, or std/alloc.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc}"
case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

[ -x "$OMC" ] || { echo "KESTREL_M3_GATE FAIL missing compiler: $OMC" >&2; exit 2; }
command -v rustc >/dev/null 2>&1 || { echo "KESTREL_M3_GATE FAIL missing rustc referee" >&2; exit 2; }
command -v omega-inspector >/dev/null 2>&1 || { echo "KESTREL_M3_GATE FAIL missing omega-inspector" >&2; exit 2; }
command -v qemu-x86_64 >/dev/null 2>&1 || { echo "KESTREL_M3_GATE FAIL missing qemu-x86_64" >&2; exit 2; }
command -v readelf >/dev/null 2>&1 || { echo "KESTREL_M3_GATE FAIL missing readelf" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/kestrel-m3-gate.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

PASS_CNT=0
NEG_CNT=0
MUT_KILLED=0

fail() {
  printf 'KESTREL_M3_GATE FAIL %s\n' "$*" >&2
  exit 1
}

pass() {
  PASS_CNT=$((PASS_CNT + 1))
  printf 'PASS [kestrel-m3] %s\n' "$*"
}

# ---------------------------------------------------------------------------
# Stage 1: Static hygiene (omega-inspector --strict CLEAN)
# ---------------------------------------------------------------------------
INSP_UF=$(omega-inspector scan "$ROOT/seed/uncol/uncol_front.om" --strict --json) \
  || fail "omega-inspector failed on uncol_front.om: $INSP_UF"
case "$INSP_UF" in
  *'"verdict":"CLEAN"'*'"reg_over":0'*'"param_over6":0'*'"decl_after_fn":0'*'"call_cycles":0'*) ;;
  *) fail "uncol_front.om not strict CLEAN: $INSP_UF" ;;
esac
pass "omega-inspector --strict CLEAN on seed/uncol/uncol_front.om"

INSP_UU=$(omega-inspector scan "$ROOT/seed/omc/uni/uni_uncol.om" --strict --json) \
  || fail "omega-inspector failed on uni_uncol.om: $INSP_UU"
case "$INSP_UU" in
  *'"verdict":"CLEAN"'*'"reg_over":0'*'"param_over6":0'*'"decl_after_fn":0'*'"call_cycles":0'*) ;;
  *) fail "uni_uncol.om not strict CLEAN: $INSP_UU" ;;
esac
pass "omega-inspector --strict CLEAN on seed/omc/uni/uni_uncol.om"

# Build Pure-Omega bridge/shlib emitter (zero C compiler, zero linker)
"$OMC" < "$ROOT/bridge/shlib/shlib.om" > "$TMP/shlib" 2>"$TMP/shlib.err" \
  || fail "failed to build bridge/shlib/shlib.om: $(cat "$TMP/shlib.err")"
chmod +x "$TMP/shlib"
pass "built Pure-Omega bridge/shlib/shlib.om"

# ---------------------------------------------------------------------------
# Stage 2: All 5 real Tern leaf kernels -> OMOBJ001 -> Pure-Omega ET_DYN .so
#          vs rustc --crate-type=cdylib -O -D warnings (48 64-bit vectors!)
# ---------------------------------------------------------------------------
cat > "$TMP/hash.tsv" << 'EOF'
soname	libomc_kestrel_hash.so
export	kestrel_hash_fnv32_vec	999
export	kestrel_hash_fnv64_vec	999
export	kestrel_hash_checksum	999
EOF
cat > "$TMP/color.tsv" << 'EOF'
soname	libomc_kestrel_color.so
export	kestrel_color_rgb_roundtrip	999
export	kestrel_color_premul_pack	999
export	kestrel_color_scanline_sum	999
export	kestrel_color_srgb_low_x1e6	999
export	kestrel_color_checksum	999
EOF
cat > "$TMP/math.tsv" << 'EOF'
soname	libomc_kestrel_math.so
export	kestrel_math_perp_dot_x100	999
export	kestrel_math_batch_dot_x1000	999
export	kestrel_math_checksum	999
EOF
cat > "$TMP/encoding.tsv" << 'EOF'
soname	libomc_kestrel_encoding.so
export	kestrel_encoding_hex_nibble	999
export	kestrel_encoding_checksum	999
EOF
cat > "$TMP/textbuf.tsv" << 'EOF'
soname	libomc_kestrel_textbuf.so
export	kestrel_textbuf_point_pack	999
export	kestrel_textbuf_checksum	999
EOF

for spec in \
  "stencil_hash_leaf:hash:kestrel_hash_checksum" \
  "stencil_color_leaf:color:kestrel_color_checksum" \
  "stencil_math_leaf:math:kestrel_math_checksum" \
  "stencil_encoding_leaf:encoding:kestrel_encoding_checksum" \
  "stencil_textbuf_leaf:textbuf:kestrel_textbuf_checksum"; do
  k=$(printf '%s' "$spec" | cut -d: -f1)
  s=$(printf '%s' "$spec" | cut -d: -f2)
  fn=$(printf '%s' "$spec" | cut -d: -f3)
  src="$ROOT/examples/uncol/kestrel/${k}.rs"
  [ -f "$src" ] || fail "missing kernel source: $src"

  # Compile unmodified .rs with omc --mode rust -> OMOBJ001
  "$OMC" --mode rust < "$src" > "$TMP/omc_${s}.obj" 2>"$TMP/omc_${s}.err" \
    || fail "omc --mode rust failed on $k: $(cat "$TMP/omc_${s}.err")"
  MAGIC=$(dd if="$TMP/omc_${s}.obj" bs=8 count=1 2>/dev/null)
  [ "$MAGIC" = "OMOBJ001" ] || fail "$k did not emit OMOBJ001 (got $MAGIC)"

  # Link OMOBJ001 -> ELF64 ET_DYN .so using Pure-Omega shlib (zero ld/cc!)
  "$TMP/shlib" lib "$TMP/${s}.tsv" "$TMP/omc_${s}.obj" "$TMP/libomc_kestrel_${s}.so" \
    || fail "shlib lib failed for $k"
  readelf -h "$TMP/libomc_kestrel_${s}.so" | grep -q "DYN (Shared object file)" \
    || fail "$k .so is not ELF64 ET_DYN"
  if readelf -d "$TMP/libomc_kestrel_${s}.so" | grep -E "librustc|libstd|libcoreclr|libmono" >/dev/null 2>&1; then
    fail "$k .so unexpectedly links runtime libraries"
  fi

  # Compile exact same unmodified .rs with rustc --crate-type=cdylib -O -D warnings
  rustc --crate-type=cdylib -O -D warnings "$src" -o "$TMP/librustc_kestrel_${s}.so" 2>"$TMP/rc_${s}.err" \
    || fail "rustc -D warnings failed on $k: $(cat "$TMP/rc_${s}.err")"

  # Standalone 3-target native executables (a64linux, x86linux+QEMU, a64macos)
  { cat "$src"; printf '\nfn main() -> i32 {\n    let c = %s();\n    (((c ^ (c >> 32) ^ (c >> 16) ^ (c >> 8)) & 127) + 1) as i32\n}\n' "$fn"; } > "$TMP/bin_${s}.rs"
  { cat "$src"; printf '\nfn main() {\n    let c = %s();\n    let code = (((c ^ (c >> 32) ^ (c >> 16) ^ (c >> 8)) & 127) + 1) as i32;\n    std::process::exit(code);\n}\n' "$fn"; } > "$TMP/rbin_${s}.rs"
  rustc -O -D warnings "$TMP/rbin_${s}.rs" -o "$TMP/rbin_${s}"
  set +e; "$TMP/rbin_${s}"; R_RC=$?; set -e

  "$OMC" --mode rust < "$TMP/bin_${s}.rs" > "$TMP/obin_a64_${s}" 2>"$TMP/ba64_${s}.err" \
    || fail "omc a64linux standalone failed for $k: $(cat "$TMP/ba64_${s}.err")"
  chmod +x "$TMP/obin_a64_${s}"
  set +e; "$TMP/obin_a64_${s}"; A64_RC=$?; set -e
  [ "$A64_RC" -eq "$R_RC" ] || fail "$k a64linux rc mismatch: omc=$A64_RC rustc=$R_RC"

  "$OMC" --target x86linux --mode rust < "$TMP/bin_${s}.rs" > "$TMP/obin_x86_${s}" 2>"$TMP/bx86_${s}.err" \
    || fail "omc x86linux standalone failed for $k: $(cat "$TMP/bx86_${s}.err")"
  chmod +x "$TMP/obin_x86_${s}"
  set +e; qemu-x86_64 "$TMP/obin_x86_${s}"; X86_RC=$?; set -e
  [ "$X86_RC" -eq "$R_RC" ] || fail "$k x86linux rc mismatch: omc=$X86_RC rustc=$R_RC"

  "$OMC" --target a64macos --mode rust < "$TMP/bin_${s}.rs" > "$TMP/obin_mac_${s}" 2>"$TMP/bmac_${s}.err" \
    || fail "omc a64macos standalone failed for $k: $(cat "$TMP/bmac_${s}.err")"
  MAC_SZ=$(wc -c < "$TMP/obin_mac_${s}")
  [ "$MAC_SZ" -gt 1024 ] || fail "$k a64macos output too small: $MAC_SZ"

  pass "$k OMOBJ001 + ET_DYN .so + 3-target standalone parity (rc=$R_RC, a64linux=x86linux=rustc, a64macos=${MAC_SZ}B)"
done

# ---------------------------------------------------------------------------
# Stage 3: Pure-rustc FFI 64-bit differential referee across all 48 vectors
#          (links BOTH libomc_kestrel_*.so and librustc_kestrel_*.so -- zero gcc!)
# ---------------------------------------------------------------------------
cat > "$TMP/referee_omc.rs" << 'EOF'
#[link(name = "omc_kestrel_hash")]
extern "C" {
    fn kestrel_hash_fnv32_vec(w: u32) -> u32;
    fn kestrel_hash_fnv64_vec(w: u32) -> u64;
    fn kestrel_hash_checksum() -> u64;
}
#[link(name = "omc_kestrel_color")]
extern "C" {
    fn kestrel_color_rgb_roundtrip(rgb: u32) -> u32;
    fn kestrel_color_premul_pack(r: u8, g: u8, b: u8, a: u8) -> u32;
    fn kestrel_color_scanline_sum(alpha: u8) -> u32;
    fn kestrel_color_srgb_low_x1e6(milli: i32) -> i64;
    fn kestrel_color_checksum() -> u64;
}
#[link(name = "omc_kestrel_math")]
extern "C" {
    fn kestrel_math_perp_dot_x100(ax: i32, ay: i32, bx: i32, by: i32) -> i32;
    fn kestrel_math_batch_dot_x1000() -> i64;
    fn kestrel_math_checksum() -> u64;
}
#[link(name = "omc_kestrel_encoding")]
extern "C" {
    fn kestrel_encoding_hex_nibble(b: u8) -> u32;
    fn kestrel_encoding_checksum() -> u64;
}
#[link(name = "omc_kestrel_textbuf")]
extern "C" {
    fn kestrel_textbuf_point_pack(at: u64) -> u64;
    fn kestrel_textbuf_checksum() -> u64;
}
fn main() {
    unsafe {
        for i in 0..=4u32 {
            println!("hash.fnv32({})={:#018x}", i, kestrel_hash_fnv32_vec(i) as u64);
            println!("hash.fnv64({})={:#018x}", i, kestrel_hash_fnv64_vec(i));
        }
        println!("hash.checksum={:#018x}", kestrel_hash_checksum());
        println!("color.rgb={:#018x}", kestrel_color_rgb_roundtrip(0x0012ab34) as u64);
        println!("color.premul={:#018x}", kestrel_color_premul_pack(200, 100, 50, 128) as u64);
        println!("color.scan={:#018x}", kestrel_color_scanline_sum(96) as u64);
        println!("color.srgb(-25)={:#018x}", kestrel_color_srgb_low_x1e6(-25) as u64);
        println!("color.srgb(35)={:#018x}", kestrel_color_srgb_low_x1e6(35) as u64);
        println!("color.srgb(90)={:#018x}", kestrel_color_srgb_low_x1e6(90) as u64);
        println!("color.checksum={:#018x}", kestrel_color_checksum());
        println!("math.perp={:#018x}", kestrel_math_perp_dot_x100(35, -12, 24, 41) as i64 as u64);
        println!("math.batch={:#018x}", kestrel_math_batch_dot_x1000() as u64);
        println!("math.checksum={:#018x}", kestrel_math_checksum());
        for &b in &[0u8, 47, 48, 57, 58, 65, 70, 71, 97, 102, 103, 255] {
            println!("enc.nib({})={:#018x}", b, kestrel_encoding_hex_nibble(b) as u64);
        }
        println!("enc.checksum={:#018x}", kestrel_encoding_checksum());
        for at in 0..=12u64 {
            println!("tb.pt({})={:#018x}", at, kestrel_textbuf_point_pack(at));
        }
        println!("tb.checksum={:#018x}", kestrel_textbuf_checksum());
    }
}
EOF
sed 's/omc_kestrel_/rustc_kestrel_/g' "$TMP/referee_omc.rs" > "$TMP/referee_rustc.rs"
rustc -O -L "native=$TMP" "$TMP/referee_omc.rs" -o "$TMP/referee_omc"
rustc -O -L "native=$TMP" "$TMP/referee_rustc.rs" -o "$TMP/referee_rustc"
LD_LIBRARY_PATH="$TMP" "$TMP/referee_omc" > "$TMP/vec_omc.txt"
LD_LIBRARY_PATH="$TMP" "$TMP/referee_rustc" > "$TMP/vec_rustc.txt"
diff -u "$TMP/vec_rustc.txt" "$TMP/vec_omc.txt" || fail "64-bit vector mismatch between omc .so and rustc .so!"
VEC_CNT=$(wc -l < "$TMP/vec_omc.txt")
[ "$VEC_CNT" -eq 48 ] || fail "expected 48 64-bit vectors, got $VEC_CNT"
pass "48/48 64-bit vectors BIT-EXACT between Pure-Omega (omc+shlib .so) and rustc -O cdylib"

# ---------------------------------------------------------------------------
# Stage 4: 8 Fail-Closed Negative Controls (rc=61, 0 stdout, exact line #)
# ---------------------------------------------------------------------------
build_uncol_cli() {
  front="$1"
  out="$2"
  (printf 'om2\n'; cat "$front" "$ROOT/seed/uncol/uncol_cli_test.om") > "$TMP/ucomb.om"
  "$OMC" < "$TMP/ucomb.om" > "$out" 2>"$TMP/ucomb.err" \
    || fail "uncol_cli build failed: $(cat "$TMP/ucomb.err")"
  chmod +x "$out"
}

build_uncol_cli "$ROOT/seed/uncol/uncol_front.om" "$TMP/uncol_cli"

check_neg() {
  name="$1"
  code="$2"
  expect_line="$3"
  printf '%s\n' "$code" > "$TMP/neg_${name}.rs"
  set +e
  "$TMP/uncol_cli" --mode rust < "$TMP/neg_${name}.rs" > "$TMP/neg_${name}.out" 2> "$TMP/neg_${name}.err"
  rc=$?
  set -e
  [ "$rc" -eq 61 ] || fail "neg $name expected rc=61, got $rc (err=$(cat "$TMP/neg_${name}.err"))"
  [ ! -s "$TMP/neg_${name}.out" ] || fail "neg $name produced non-empty stdout"
  grep -q "line ${expect_line}:" "$TMP/neg_${name}.err" \
    || fail "neg $name missing line ${expect_line}: in $(cat "$TMP/neg_${name}.err")"
  NEG_CNT=$((NEG_CNT + 1))
}

# Execute both conditional paths, including an unselected division by zero.
for input in 0 3; do
  printf 'pub fn main() -> u8 { let n: u8 = %s; let k: u8 = if n == 0 { 11 } else { 18 / n }; return k; }\n' "$input" |
    "$OMC" --mode rust > "$TMP/arm" || fail "Rust conditional binding"
  chmod +x "$TMP/arm"
  rc=0
  "$TMP/arm" || rc=$?
  case "$input:$rc" in 0:11|3:6) ;; *) fail "Rust conditional result $input:$rc";; esac
done
for body in 'let n: u8 = if true { 7 } else { true }; return n;' \
            'let n: u8 = if false { 7 }; return n;' \
            'let a: [u8; 3] = [2,3,4]; return a[false];'; do
  rc=0
  printf 'pub fn main() -> u8 { %s }\n' "$body" | "$OMC" --mode rust > "$TMP/arm" 2>"$TMP/arm.err" || rc=$?
  [ "$rc" = 61 ] && [ ! -s "$TMP/arm" ] || fail "Rust invalid binding or index $body"
done
# Compare both Rust parsers and the shipped compiler, including slots, arguments
# and short-circuit operands. A constant declaration selects the extended parser.
for prelude in '' 'const LIMIT: u8 = 4;'; do
  for body in 'let v: u16 = false; return 0;' \
              'let mut v: i32 = 0; v = 3 < 5; return 0;' \
              'if 7 { return 1; } return 0;' \
              'while 9 { return 1; } return 0;' \
              'if true && 4 { return 1; } return 0;' \
              'let n: u32 = 8; return n;' \
              'let n: u8 = 8; return -n;' \
              'let n: u8 = 8; let m: i8 = 1; return (m + n) as u8;' \
              'return consume(2 != 3);'; do
    printf '%s pub fn main() -> u8 { %s } fn consume(v: u8) -> u8 { return v; }\n' "$prelude" "$body" > "$TMP/typed.rs"
    for compiler in "$TMP/uncol_cli" "$OMC"; do
      rc=0
      "$compiler" --mode rust < "$TMP/typed.rs" > "$TMP/typed.out" 2> "$TMP/typed.err" || rc=$?
      [ "$rc" = 61 ] && [ ! -s "$TMP/typed.out" ] && grep -q 'line 1:' "$TMP/typed.err" \
        || fail "Rust rejected-type control failed for $body"
    done
  done
  for body in 'let n: u16 = 17; return n as u8;' \
              'let flag: bool = 2 != 3; if flag { return 1; } return 0;' \
              'let n: i32 = -2; return (-n) as u8;'; do
    printf '%s pub fn main() -> u8 { %s }\n' "$prelude" "$body" > "$TMP/typed.rs"
    for compiler in "$TMP/uncol_cli" "$OMC"; do
      "$compiler" --mode rust < "$TMP/typed.rs" > "$TMP/typed.out" 2> "$TMP/typed.err" \
        && [ -s "$TMP/typed.out" ] || fail "Rust valid-type control failed for $body"
    done
  done
done
# Check the shipped compiler as well as the standalone frontend. Keep private
# reproductions outside the repository and vary the expression and destination.
for ty in u8 u16 i32 u64; do
  for expr in 'x == 27' 'x != 27' 'x < 27' 'true'; do
    printf 'pub fn main() -> %s { let x: u8 = 23; return %s; }\n' "$ty" "$expr" > "$TMP/typed.rs"
    rc=0
    "$OMC" --mode rust < "$TMP/typed.rs" > "$TMP/typed.out" 2> "$TMP/typed.err" || rc=$?
    [ "$rc" = 61 ] && [ ! -s "$TMP/typed.out" ] && grep -q 'Rust return type mismatch' "$TMP/typed.err" \
      || fail "Rust implicit bool to $ty accepted or wrong diagnostic for $expr"
  done
done
for code in 'pub fn main() -> u8 { return 23; }' \
            'pub fn main() -> bool { return 23 == 27; }' \
            'pub fn main() -> u8 { return (23 == 27) as u8; }'; do
  printf '%s\n' "$code" | "$OMC" --mode rust > "$TMP/typed.out" || fail "valid Rust return: $code"
  [ -s "$TMP/typed.out" ] || fail "empty valid Rust output"
done
check_neg rs_bool_return 'const K: u8 = 23; pub fn main() -> u8 { return K == 27; }' 1
check_neg rs_bool_tail 'const K: u8 = 23; pub fn main() -> u8 { K != 27 }' 1
check_neg rs_bool_match 'const K: u8 = 23; pub fn main() -> u8 { return match K { 23 => true, _ => false }; }' 1
for name in rs_bool_return rs_bool_tail rs_bool_match; do
  grep -q 'Rust return type mismatch' "$TMP/neg_$name.err" || fail "wrong diagnostic for $name"
done
pass "Rust return type checks, implicit conversions refused and explicit casts accepted"

check_neg "rs_ext_unsafe" "const K: u32 = 1;
fn main() -> i32 {
    unsafe { 1 }
}" 3

check_neg "rs_ext_mutref" "const K: u32 = 1;
fn bad(x: &mut u64) -> u64 {
    0
}" 2

check_neg "rs_ext_macro" "const K: u32 = 1;
fn main() -> i32 {
    println!(\"hi\");
    0
}" 3

check_neg "rs_ext_inner_attr" "#![no_std]
const K: u32 = 1;
fn main() -> i32 { 0 }" 1

check_neg "rs_ext_immut_slice_write" "const K: u32 = 1;
fn bad(s: &[u8]) -> u8 {
    s[0] = 7;
    s[0]
}" 3

check_neg "rs_ext_big_struct_ret" "#[repr(C)]
pub struct Big { pub a: u64, pub b: u64 }
fn mk() -> Big {
    Big { a: 1, b: 2 }
}" 3

check_neg "rs_ext_unknown_field" "#[repr(C)]
pub struct Pt { pub x: u32, pub y: u32 }
fn bad(p: Pt) -> u32 {
    p.z
}" 4

check_neg "rs_ext_immut_assign" "const K: u32 = 1;
fn main() -> i32 {
    let x: i32 = 1;
    x = 2;
    x
}" 4

pass "8/8 fail-closed negative controls refused (rc=61, 0 stdout, exact line #)"

# ---------------------------------------------------------------------------
# Stage 5: Rule 24 Mutation Self-Check (6 deliberate mutants in $TMP)
# ---------------------------------------------------------------------------
run_mutant() {
  mname="$1"
  pat="$2"
  rep="$3"
  probe_kind="$4"
  sed "s/${pat}/${rep}/" "$ROOT/seed/uncol/uncol_front.om" > "$TMP/mut_${mname}.om"
  if cmp -s "$ROOT/seed/uncol/uncol_front.om" "$TMP/mut_${mname}.om"; then
    fail "mutant $mname did not modify uncol_front.om (pattern missed: $pat)"
  fi
  build_uncol_cli "$TMP/mut_${mname}.om" "$TMP/uncol_${mname}"
  case "$probe_kind" in
    neg:*)
      nfile="${probe_kind#neg:}"
      set +e
      "$TMP/uncol_${mname}" --mode rust < "$TMP/neg_${nfile}.rs" > "$TMP/m_${mname}.out" 2>"$TMP/m_${mname}.err"
      mrc=$?
      set -e
      [ "$mrc" -ne 61 ] || fail "mutant $mname survived (still returned rc=61 on $nfile)"
      ;;
    run:*)
      spec="${probe_kind#run:}"
      s="${spec%%:*}"
      exp="${spec##*:}"
      set +e
      "$TMP/uncol_${mname}" --mode rust < "$TMP/bin_${s}.rs" > "$TMP/m_${mname}.om" 2>"$TMP/m_${mname}.err"
      urc=$?
      if [ "$urc" -eq 0 ]; then
        "$OMC" < "$TMP/m_${mname}.om" > "$TMP/m_${mname}.bin" 2>>"$TMP/m_${mname}.err"
        crc=$?
        if [ "$crc" -eq 0 ]; then
          chmod +x "$TMP/m_${mname}.bin"
          "$TMP/m_${mname}.bin"
          rrc=$?
        else
          rrc=999
        fi
      else
        rrc=998
      fi
      set -e
      [ "$rrc" -ne "$exp" ] || fail "mutant $mname survived (still returned expected rc=$exp on $s)"
      ;;
  esac
  MUT_KILLED=$((MUT_KILLED + 1))
  pass "mutant $mname CAUGHT ($probe_kind)"
}

run_mutant "M1_RS_ALLOW_BIG_STRUCT_RET" "if gt ulong get uf_rs_st_bits sub u_rt 128 64" "if false" "neg:rs_ext_big_struct_ret"
run_mutant "M2_RS_ALLOW_IMMUT_ASSIGN" "if eq ulong get uf_rs_var_mut u_sl 0" "if false" "neg:rs_ext_immut_assign"
run_mutant "M3_RS_ALLOW_IMMUT_SLICE_WRITE" "if not uf_rs_seq_mut u_vt" "if false" "neg:rs_ext_immut_slice_write"
run_mutant "M4_RS_BREAK_MATCH_RANGE" "uf_os uf_ro_le" "uf_os uf_ro_lt" "run:encoding:64"
run_mutant "M5_RS_BREAK_STRUCT_PACK" "if gt u_bo 0" "if false" "run:textbuf:27"
run_mutant "M6_RS_BREAK_SHORTCIRCUIT" "if or eq u_bop 2 eq u_bop 3" "if false" "run:textbuf:27"

printf 'KESTREL_M3_GATE PASS checks=%d neg=%d mutants=%d/6 vectors=48/48\n' "$PASS_CNT" "$NEG_CNT" "$MUT_KILLED"
