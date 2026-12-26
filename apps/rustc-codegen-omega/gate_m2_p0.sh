#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/rustc-codegen-omega/gate_m2_p0.sh -- Full M2-P0 qualification gate for
# Pure-OM-2 rustc_codegen_omega (differential parity vs LLVM across standalone +
# all 5 W0 Tern crates, 6 fail-closed negative controls, Mach-O object check,
# omega-inspector --strict CLEAN, and 5/5 mutation self-checks).
# Usage: sh apps/rustc-codegen-omega/gate_m2_p0.sh [OMC] [KESTREL_DIR]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OMC="${1:-$ROOT/seed/out/omc}"
KESTREL_DIR="${2:-$HOME/workspace/omega-kestrel}"
TOOLCHAIN="${OMEGA_RUST_TOOLCHAIN:-+nightly-2026-12-13}"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/omega-cg-gate.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

fail() {
  echo "GATE_M2_P0 FAIL: $*" >&2
  exit 1
}

export RUSTC_ICE=0
BIN_DIR="$TMP/bin"
BIN_DIR2="$TMP/bin2"
SHIM_TGT="$TMP/shim-target"
mkdir -p "$BIN_DIR" "$BIN_DIR2" "$TMP/work"

echo "[1/6] Building Pure-OM-2 omega-cg (2x deterministic) + rustc shim..."
OMEGA_SHIM_TARGET="$SHIM_TGT" sh apps/rustc-codegen-omega/build.sh "$OMC" "$BIN_DIR"
OMEGA_CG_OM_ONLY=1 sh apps/rustc-codegen-omega/build.sh "$OMC" "$BIN_DIR2"
cmp -s "$BIN_DIR/omega-cg" "$BIN_DIR2/omega-cg" || fail "omega-cg (a64linux) non-deterministic build"
cmp -s "$BIN_DIR/omega-cg-macos" "$BIN_DIR2/omega-cg-macos" || fail "omega-cg-macos (a64macos) non-deterministic build"

if command -v omega-inspector >/dev/null 2>&1; then
  "$OMC" --target a64linux --out "$TMP/omc_compose" < seed/omc/uni/omc_compose.om
  chmod 755 "$TMP/omc_compose"
  "$TMP/omc_compose" --manifest apps/rustc-codegen-omega/om/omega-cg-linux.units --target a64linux --out "$TMP/omega-cg-composed.om"
  omega-inspector scan --strict "$TMP/omega-cg-composed.om" > "$TMP/inspect.json" || fail "omega-inspector --strict failed"
  grep -q '"verdict":"CLEAN"' "$TMP/inspect.json" || fail "omega-inspector verdict not CLEAN"
  echo "  omega-inspector: CLEAN"
fi

CG_BIN="$BIN_DIR/omega-cg"
SHIM_SO="$BIN_DIR/librustc_codegen_omega.so"

echo "[2/6] Standalone differential parity (omega-cg vs LLVM rustc)..."
OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN \
  -Z codegen-backend="$SHIM_SO" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs \
  -o "$TMP/work/standalone_omega" || fail "standalone_diff omega compile failed"
rustc $TOOLCHAIN -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs \
  -o "$TMP/work/standalone_llvm" || fail "standalone_diff llvm compile failed"
"$TMP/work/standalone_omega" > "$TMP/work/standalone_omega.out" || fail "standalone_omega exec failed"
"$TMP/work/standalone_llvm" > "$TMP/work/standalone_llvm.out" || fail "standalone_llvm exec failed"
cmp -s "$TMP/work/standalone_omega.out" "$TMP/work/standalone_llvm.out" || {
  diff -u "$TMP/work/standalone_llvm.out" "$TMP/work/standalone_omega.out" >&2
  fail "standalone_diff stdout mismatch vs LLVM"
}
echo "  standalone_diff: BIT_EXACT ($(cat "$TMP/work/standalone_omega.out"))"

echo "[3/6] Compiling & testing all 5 W0 Tern crates via omega-cg vs LLVM..."
[ -d "$KESTREL_DIR" ] || fail "Kestrel workspace not found at $KESTREL_DIR"
W0_CRATES="stencil-fonts-symbols stencil-cfg stencil-hash stencil-checkout tern-docs"
for pkg in $W0_CRATES; do
  (
    cd "$KESTREL_DIR"
    OMEGA_CG_BIN="$CG_BIN" \
    RUSTFLAGS="-Z codegen-backend=$SHIM_SO -C panic=abort -Z panic_abort_tests" \
    CARGO_TARGET_DIR="$TMP/w0-omega" \
    timeout 120 cargo $TOOLCHAIN test --lib -j 8 -p "$pkg" > "$TMP/work/test_${pkg}_omega.log" 2>&1
  ) || {
    tail -n 30 "$TMP/work/test_${pkg}_omega.log" >&2
    fail "W0 crate $pkg failed under rustc_codegen_omega"
  }
  (
    cd "$KESTREL_DIR"
    RUSTFLAGS="-C panic=abort -Z panic_abort_tests" \
    CARGO_TARGET_DIR="$TMP/w0-llvm" \
    timeout 120 cargo $TOOLCHAIN test --lib -j 8 -p "$pkg" > "$TMP/work/test_${pkg}_llvm.log" 2>&1
  ) || fail "W0 crate $pkg failed under LLVM oracle"
  OM_RES=$(grep "test result:" "$TMP/work/test_${pkg}_omega.log" | tail -n 1 | sed 's/; finished in .*//')
  LL_RES=$(grep "test result:" "$TMP/work/test_${pkg}_llvm.log" | tail -n 1 | sed 's/; finished in .*//')
  [ "$OM_RES" = "$LL_RES" ] || fail "W0 crate $pkg test summary mismatch: omega=[$OM_RES] llvm=[$LL_RES]"
  echo "  W0 $pkg: PASS ($OM_RES)"
done

# Cross-crate differential parity executable linking all 5 omega-compiled W0 crates vs LLVM!
cat > "$TMP/work/w0_parity.rs" << 'EOF'
extern crate stencil_cfg;
extern crate stencil_checkout;
extern crate stencil_fonts_symbols;
extern crate stencil_hash;
extern crate tern_docs;

fn main() {
    let sym_len = stencil_fonts_symbols::SYMBOLS.len();
    let sym_fnv64 = stencil_hash::fnv1a_64(stencil_fonts_symbols::SYMBOLS);
    let sym_fnv128 = stencil_hash::fnv1a_128(stencil_fonts_symbols::SYMBOLS);
    let mut buf = Vec::with_capacity(2048);
    for i in 0..2048usize {
        buf.push(((i * 37 + 13) & 0xff) as u8);
    }
    let fnv32 = stencil_hash::fnv1a_32(&buf);
    let fold_h = stencil_hash::hash(&buf);
    let xxh3_small = stencil_hash::stable_hash(b"kestrel-xxh3");
    let xxh3_large = stencil_hash::stable_hash(&buf);
    let xxh3_fonts = stencil_hash::stable_hash(stencil_fonts_symbols::SYMBOLS);
    let cfg_flags = (stencil_cfg::is_wasm(), stencil_cfg::is_hosts(), stencil_cfg::is_desktop());
    let pages_n = tern_docs::pages().len();
    let idx_ok = tern_docs::page("index").is_some();
    let hits = tern_docs::search("protocol", 5);
    let first_hit = hits.first().map(|h| h.page.path).unwrap_or("none");
    println!(
        "W0_PARITY sym=({},{:016x},{:032x}) fnv32={:08x} fold={:016x} xxh3=({:016x},{:016x},{:016x}) cfg={:?} docs=({},{},{},{})",
        sym_len, sym_fnv64, sym_fnv128, fnv32, fold_h, xxh3_small, xxh3_large, xxh3_fonts, cfg_flags, pages_n, idx_ok, hits.len(), first_hit
    );
}
EOF
find_rlib() {
  dir="$1"; name="$2"
  find "$dir/debug" \( -name "lib${name}.rlib" -o -name "lib${name}-*.rlib" \) -type f 2>/dev/null | head -n 1
}
for mode in omega llvm; do
  TDIR="$TMP/w0-lib-$mode"
  if [ "$mode" = "omega" ]; then
    (
      cd "$KESTREL_DIR"
      OMEGA_CG_BIN="$CG_BIN" \
      RUSTFLAGS="-Z codegen-backend=$SHIM_SO -C panic=abort -Z embed-metadata=yes" \
      CARGO_TARGET_DIR="$TDIR" \
      timeout 120 cargo $TOOLCHAIN build --lib -j 8 -p stencil-fonts-symbols -p stencil-cfg -p stencil-hash -p stencil-checkout -p tern-docs >/dev/null 2>&1
    ) || fail "W0 rlib build ($mode) failed"
  else
    (
      cd "$KESTREL_DIR"
      RUSTFLAGS="-C panic=abort -Z embed-metadata=yes" \
      CARGO_TARGET_DIR="$TDIR" \
      timeout 120 cargo $TOOLCHAIN build --lib -j 8 -p stencil-fonts-symbols -p stencil-cfg -p stencil-hash -p stencil-checkout -p tern-docs >/dev/null 2>&1
    ) || fail "W0 rlib build ($mode) failed"
  fi
  R_FONTS=$(find_rlib "$TDIR" stencil_fonts_symbols)
  R_CFG=$(find_rlib "$TDIR" stencil_cfg)
  R_HASH=$(find_rlib "$TDIR" stencil_hash)
  R_CHK=$(find_rlib "$TDIR" stencil_checkout)
  R_DOCS=$(find_rlib "$TDIR" tern_docs)
  LDIRS=""
  for d in $(find "$TDIR/debug/build" -name "out" -type d 2>/dev/null); do
    LDIRS="$LDIRS -L dependency=$d"
  done
  if [ "$mode" = "omega" ]; then
    OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN -Z codegen-backend="$SHIM_SO" -C panic=abort \
      --edition=2024 "$TMP/work/w0_parity.rs" \
      --extern stencil_fonts_symbols="$R_FONTS" \
      --extern stencil_cfg="$R_CFG" \
      --extern stencil_hash="$R_HASH" \
      --extern stencil_checkout="$R_CHK" \
      --extern tern_docs="$R_DOCS" \
      -L dependency="$TDIR/debug/deps" $LDIRS \
      -o "$TMP/work/w0_parity_$mode" || fail "w0_parity $mode link failed"
  else
    rustc $TOOLCHAIN -C panic=abort \
      --edition=2024 "$TMP/work/w0_parity.rs" \
      --extern stencil_fonts_symbols="$R_FONTS" \
      --extern stencil_cfg="$R_CFG" \
      --extern stencil_hash="$R_HASH" \
      --extern stencil_checkout="$R_CHK" \
      --extern tern_docs="$R_DOCS" \
      -L dependency="$TDIR/debug/deps" $LDIRS \
      -o "$TMP/work/w0_parity_$mode" || fail "w0_parity $mode link failed"
  fi
  "$TMP/work/w0_parity_$mode" > "$TMP/work/w0_parity_${mode}.out" || fail "w0_parity $mode exec failed"
done
cmp -s "$TMP/work/w0_parity_omega.out" "$TMP/work/w0_parity_llvm.out" || {
  diff -u "$TMP/work/w0_parity_llvm.out" "$TMP/work/w0_parity_omega.out" >&2
  fail "W0 cross-crate parity mismatch vs LLVM"
}
echo "  W0_CROSS_CRATE_PARITY: BIT_EXACT ($(cat "$TMP/work/w0_parity_omega.out"))"

echo "[4/6] Running 6 fail-closed negative controls..."
# NC1: bad magic
printf 'BADMAG\000\000\000\000\000\000\000\000\000\000\000\000\000\000' > "$TMP/work/nc1.omir"
if "$CG_BIN" "$TMP/work/nc1.omir" "$TMP/work/nc1.o" 2>/dev/null; then fail "NC1 bad magic accepted"; fi
[ ! -f "$TMP/work/nc1.o" ] || fail "NC1 created output file on failure"
# NC2: invalid target format (99)
printf 'ORCG01\143\000\000\000\000\000\000\000\000\000\000\000\000\000' > "$TMP/work/nc2.omir"
if "$CG_BIN" "$TMP/work/nc2.omir" "$TMP/work/nc2.o" 2>/dev/null; then fail "NC2 bad target format accepted"; fi
# NC3: truncated ORCG01
printf 'ORCG01\000\000\001\000' > "$TMP/work/nc3.omir"
if "$CG_BIN" "$TMP/work/nc3.omir" "$TMP/work/nc3.o" 2>/dev/null; then fail "NC3 truncated input accepted"; fi
# NC4: unsupported opcode 0xEE inside valid 1-sym 1-fn ORCG01
printf 'ORCG01\000\000\001\000\000\000\000\000\000\000\001\000\000\000\001\001\001\000\000\000f\000\000\000\000\001\000\000\000\000\000\000\000\001\000\000\000\000\000\000\000\000\001\000\000\000\001\000\000\000\356' > "$TMP/work/nc4.omir"
if "$CG_BIN" "$TMP/work/nc4.omir" "$TMP/work/nc4.o" 2>/dev/null; then fail "NC4 unsupported opcode 0xEE accepted"; fi
# NC5: invalid symbol index (99) in function header
printf 'ORCG01\000\000\001\000\000\000\000\000\000\000\001\000\000\000\001\001\001\000\000\000f\143\000\000\000' > "$TMP/work/nc5.omir"
if "$CG_BIN" "$TMP/work/nc5.omir" "$TMP/work/nc5.o" 2>/dev/null; then fail "NC5 invalid sym idx accepted"; fi
# NC6: Rust global_asm! fail-closed
cat > "$TMP/work/nc6_gasm.rs" << 'EOF'
core::arch::global_asm!("nop");
pub fn ok() -> u32 { 1 }
EOF
if OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN --crate-type lib -Z codegen-backend="$SHIM_SO" -C panic=abort "$TMP/work/nc6_gasm.rs" -o "$TMP/work/libnc6.rlib" 2>"$TMP/work/nc6.err"; then
  fail "NC6 global_asm! was accepted"
fi
grep -q "global_asm! is not supported" "$TMP/work/nc6.err" || fail "NC6 missing expected global_asm diagnostic"
echo "  negative_controls: 6/6 PASS"

echo "[5/6] Verifying Mach-O 64-bit MH_OBJECT emission from real Rust ORCG01..."
OMEGA_CG_KEEP_OMIR=1 OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN \
  -Z codegen-backend="$SHIM_SO" -C panic=abort -C codegen-units=1 --emit=obj \
  apps/rustc-codegen-omega/tests/standalone_diff.rs --out-dir "$TMP/work" >/dev/null 2>&1 || fail "OMIR capture failed"
OMIR_SAMPLE=$(ls "$TMP/work"/standalone_diff.*.rcgu.omir | head -n 1)
[ -f "$OMIR_SAMPLE" ] || fail "missing captured .omir file"
"$CG_BIN" --target macho "$OMIR_SAMPLE" "$TMP/work/standalone_macho.o" || fail "Mach-O emission failed"
file "$TMP/work/standalone_macho.o" | grep -q "Mach-O 64-bit.*arm64" || fail "Mach-O header validation failed"
echo "  macho_emit: PASS ($(file -b "$TMP/work/standalone_macho.o"))"

echo "[6/6] Running 5/5 mutation self-checks (3 Pure-OM-2 + 2 Rust shim)..."
MUT_CAUGHT=0

# Helper: build mutated omega-cg from $TMP/mut_om
build_mut_om() {
  mdir="$1"; mbin="$2"
  "$OMC" --target a64linux --out "$TMP/omc_compose_mut" < seed/omc/uni/omc_compose.om
  chmod 755 "$TMP/omc_compose_mut"
  cat > "$mdir/m.units" << EOF
raw $mdir/om_buf.om
raw $mdir/om_a64_enc.om
raw $mdir/om_lower_abi.om
raw $mdir/om_neon.om
raw $mdir/om_lower_ops.om
raw $mdir/om_obj.om
raw $mdir/om_main.om
EOF
  "$TMP/omc_compose_mut" --manifest "$mdir/m.units" --target a64linux --out "$mdir/m.om"
  "$OMC" < "$mdir/m.om" > "$mbin"
  chmod 755 "$mbin"
}

# M1: Bypass ORCG01 magic header check in om_main.om -> NC1 must catch it
mkdir -p "$TMP/m1" && cp apps/rustc-codegen-omega/om/*.om "$TMP/m1/"
sed 's/oc_die oc_e_magic/c_fl = ulong 0/' "$TMP/m1/om_main.om" > "$TMP/m1/om_main.om.new" && mv "$TMP/m1/om_main.om.new" "$TMP/m1/om_main.om"
build_mut_om "$TMP/m1" "$TMP/m1/omega-cg"
if "$TMP/m1/omega-cg" "$TMP/work/nc1.omir" "$TMP/m1/nc1.o" 2>/dev/null; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M1_OMCG_MAGIC_BYPASS: CAUGHT (accepted bad magic when guard mutated)"
else
  fail "M1_OMCG_MAGIC_BYPASS survived"
fi

# M2: Break 128-bit wrapping mul in om_lower_ops.om (drop a6_umulh high product) -> standalone_diff must catch it
mkdir -p "$TMP/m2" && cp apps/rustc-codegen-omega/om/*.om "$TMP/m2/"
sed 's/a6_umulh 13 9 11/a6_mov_imm 13 0/' "$TMP/m2/om_lower_ops.om" > "$TMP/m2/om_lower_ops.om.new" && mv "$TMP/m2/om_lower_ops.om.new" "$TMP/m2/om_lower_ops.om"
build_mut_om "$TMP/m2" "$TMP/m2/omega-cg"
OMEGA_CG_BIN="$TMP/m2/omega-cg" rustc $TOOLCHAIN -Z codegen-backend="$SHIM_SO" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m2/s" >/dev/null 2>&1 || fail "M2 failed to compile"
"$TMP/m2/s" > "$TMP/m2/s.out" || true
if ! cmp -s "$TMP/m2/s.out" "$TMP/work/standalone_llvm.out"; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M2_OMCG_U128_MUL_LO_ONLY: CAUGHT (u128 FNV-1a diff mismatch)"
else
  fail "M2_OMCG_U128_MUL_LO_ONLY survived"
fi

# M3: Flip atomic_rmw add -> sub in om_lower_ops.om -> standalone_diff must catch it
mkdir -p "$TMP/m3" && cp apps/rustc-codegen-omega/om/*.om "$TMP/m3/"
awk 'BEGIN{hit=0} /if eq c_kind 1/{in1=1} in1 && /a6_add c_sf 12 11 10/{sub(/a6_add/,"a6_sub"); in1=0; hit=1} {print}' "$TMP/m3/om_lower_ops.om" > "$TMP/m3/om_lower_ops.om.new" && mv "$TMP/m3/om_lower_ops.om.new" "$TMP/m3/om_lower_ops.om"
build_mut_om "$TMP/m3" "$TMP/m3/omega-cg"
OMEGA_CG_BIN="$TMP/m3/omega-cg" rustc $TOOLCHAIN -Z codegen-backend="$SHIM_SO" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m3/s" >/dev/null 2>&1 || fail "M3 failed to compile"
"$TMP/m3/s" > "$TMP/m3/s.out" || true
if ! cmp -s "$TMP/m3/s.out" "$TMP/work/standalone_llvm.out"; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M3_OMCG_ATOMIC_ADD_SUB: CAUGHT (atomic fetch_add diff mismatch)"
else
  fail "M3_OMCG_ATOMIC_ADD_SUB survived"
fi

SYSROOT=$(rustc $TOOLCHAIN --print sysroot)

# M4: Allow global_asm! silently in shim/src/lib.rs -> NC6 must catch it
mkdir -p "$TMP/m4" && cp -R apps/rustc-codegen-omega/shim/* "$TMP/m4/"
sed 's/tcx.dcx().fatal("omega-cg: global_asm! is not supported in M2-P0 (fail-closed)");/let _ = tcx;/' "$TMP/m4/src/lib.rs" > "$TMP/m4/src/lib.rs.new" && mv "$TMP/m4/src/lib.rs.new" "$TMP/m4/src/lib.rs"
(cd "$TMP/m4" && RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$TMP/m4-tgt" cargo $TOOLCHAIN build --release >/dev/null 2>&1) || fail "M4 build failed"
if OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN --crate-type lib -Z codegen-backend="$TMP/m4-tgt/release/librustc_codegen_omega.so" -C panic=abort "$TMP/work/nc6_gasm.rs" -o "$TMP/m4/libnc6.rlib" 2>/dev/null; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M4_SHIM_SKIP_GLOBAL_ASM_REJECT: CAUGHT (global_asm! slipped past guard)"
else
  fail "M4_SHIM_SKIP_GLOBAL_ASM_REJECT survived"
fi

# M5: Corrupt bitop cttz sub-opcode (2 -> 1 ctlz) in shim/src/intrinsics.rs -> standalone_diff must catch it
mkdir -p "$TMP/m5" && cp -R apps/rustc-codegen-omega/shim/* "$TMP/m5/"
sed 's/"cttz" | "cttz_nonzero" => 2,/"cttz" | "cttz_nonzero" => 1,/' "$TMP/m5/src/intrinsics.rs" > "$TMP/m5/src/intrinsics.rs.new" && mv "$TMP/m5/src/intrinsics.rs.new" "$TMP/m5/src/intrinsics.rs"
(cd "$TMP/m5" && RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$TMP/m5-tgt" cargo $TOOLCHAIN build --release >/dev/null 2>&1) || fail "M5 build failed"
OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN -Z codegen-backend="$TMP/m5-tgt/release/librustc_codegen_omega.so" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m5/s" >/dev/null 2>&1 || fail "M5 compile failed"
"$TMP/m5/s" > "$TMP/m5/s.out" || true
if ! cmp -s "$TMP/m5/s.out" "$TMP/work/standalone_llvm.out"; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M5_SHIM_CTTZ_TO_CTLZ: CAUGHT (bitop diff mismatch)"
else
  fail "M5_SHIM_CTTZ_TO_CTLZ survived"
fi

[ "$MUT_CAUGHT" -eq 5 ] || fail "expected 5/5 mutants caught, got $MUT_CAUGHT"
echo "GATE_M2_P0 PASS crates=5/5 standalone=BIT_EXACT w0_cross_crate=BIT_EXACT negative_controls=6/6 macho=PASS mutants=5/5"
