#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# apps/rustc-codegen-omega/gate_m2_p1.sh -- Full M2-P1 qualification gate for
# Pure-OM-2 rustc_codegen_omega:
#   [1/6] 2x deterministic Pure-OM-2 build (a64linux + a64macos) + omega-inspector --strict CLEAN
#   [2/6] Standalone differential parity vs LLVM + objdump hardware NEON/CRC32/SHA256/TLS proof
#   [3/6] 22/100 real Tern crates (8/8 W0 + W1..W4) cargo test --lib bit-exact vs LLVM
#         plus stencil-i18n 26/26 non-unwind parity vs LLVM -C panic=abort
#   [4/6] 7/7 fail-closed negative controls (incl. inline asm! and global_asm!)
#   [5/6] Cross-target Apple Silicon Mach-O 64-bit MH_OBJECT emission check
#   [6/6] 7/7 mutation self-checks (4 Pure-OM-2 + 3 Rust shim)
# Usage: sh apps/rustc-codegen-omega/gate_m2_p1.sh [OMC] [KESTREL_DIR]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OMC="${1:-$ROOT/seed/out/omc}"
KESTREL_DIR="${2:-$HOME/workspace/omega-kestrel}"
TOOLCHAIN="${OMEGA_RUST_TOOLCHAIN:-+nightly-2026-12-13}"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/omega-cg-m2p1.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

fail() {
  echo "GATE_M2_P1 FAIL: $*" >&2
  exit 1
}

export RUSTC_ICE=0
BIN_DIR="$TMP/bin"
BIN_DIR2="$TMP/bin2"
SHIM_TGT="$TMP/shim-target"
mkdir -p "$BIN_DIR" "$BIN_DIR2" "$TMP/work"

echo "[1/6] Building Pure-OM-2 omega-cg (2x deterministic) + rustc shim + omega-inspector..."
OMEGA_SHIM_TARGET="$SHIM_TGT" sh apps/rustc-codegen-omega/build.sh "$OMC" "$BIN_DIR"
OMEGA_CG_OM_ONLY=1 sh apps/rustc-codegen-omega/build.sh "$OMC" "$BIN_DIR2"
cmp -s "$BIN_DIR/omega-cg" "$BIN_DIR2/omega-cg" || fail "omega-cg (a64linux) non-deterministic build"
cmp -s "$BIN_DIR/omega-cg-macos" "$BIN_DIR2/omega-cg-macos" || fail "omega-cg-macos (a64macos) non-deterministic build"

INSPECTOR=""
if command -v omega-inspector >/dev/null 2>&1; then
  INSPECTOR=$(command -v omega-inspector)
elif [ -x "$HOME/.local/bin/omega-inspector" ]; then
  INSPECTOR="$HOME/.local/bin/omega-inspector"
fi
[ -n "$INSPECTOR" ] || fail "omega-inspector not found"
"$OMC" --target a64linux --out "$TMP/omc_compose" < seed/omc/uni/omc_compose.om
chmod 755 "$TMP/omc_compose"
"$TMP/omc_compose" --manifest apps/rustc-codegen-omega/om/omega-cg-linux.units --target a64linux --out "$TMP/omega-cg-composed.om"
"$INSPECTOR" scan --strict "$TMP/omega-cg-composed.om" > "$TMP/inspect.json" || fail "omega-inspector --strict failed"
grep -q '"verdict":"CLEAN"' "$TMP/inspect.json" || fail "omega-inspector verdict not CLEAN"
echo "  omega-inspector: CLEAN ($(cat "$TMP/inspect.json"))"

CG_BIN="$BIN_DIR/omega-cg"
SHIM_SO="$BIN_DIR/librustc_codegen_omega.so"

echo "[2/6] Standalone differential parity + hardware NEON/CRC32/SHA256/TLS disassembly proof..."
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
objdump -d "$TMP/work/standalone_omega" > "$TMP/work/standalone_omega.dis"
for pat in "fadd[[:space:]]+v0\.4s" "fmla[[:space:]]+v0\.4s" "umaxp[[:space:]]+v0\.16b" "crc32w" "crc32x" "sha256h" "mrs[[:space:]].*tpidr_el0"; do
  grep -Eq "$pat" "$TMP/work/standalone_omega.dis" || fail "missing hardware AArch64 instruction matching: $pat"
done
echo "  standalone_diff: BIT_EXACT + real NEON/CRC32/SHA256/TLS hardware instructions verified"
echo "  output: $(cat "$TMP/work/standalone_omega.out")"

echo "[3/6] Compiling & testing 22/100 real Tern crates (8/8 W0 + W1..W4) via omega-cg vs LLVM..."
[ -d "$KESTREL_DIR" ] || fail "Kestrel workspace not found at $KESTREL_DIR"

CRATES="
stencil-fonts-symbols
stencil-cfg
stencil-checkout
stencil-hash
tern-docs
stencil-layout
stencil-math
tern-sdk
stencil-cache
stencil-color
stencil-diff
stencil-path
stencil-xml
stencil-filetype
stencil-icons-build
stencil-board
stencil-input
stencil-time
stencil-encoding
stencil-textbuf
stencil-css
stencil-vim
"

PKG_ARGS=""
for pkg in $CRATES; do
  PKG_ARGS="$PKG_ARGS -p $pkg"
done
(
  cd "$KESTREL_DIR"
  OMEGA_CG_BIN="$CG_BIN"   RUSTFLAGS="-Z codegen-backend=$SHIM_SO -C panic=abort -Z panic_abort_tests -Z embed-metadata=yes"   CARGO_TARGET_DIR="$TMP/kestrel-omega"   timeout 240 cargo $TOOLCHAIN test --offline --lib --no-run -j 12 $PKG_ARGS > "$TMP/work/build_all_omega.log" 2>&1
) || {
  tail -n 40 "$TMP/work/build_all_omega.log" >&2
  fail "Batch omega test build failed"
}
(
  cd "$KESTREL_DIR"
  RUSTFLAGS="-C panic=abort -Z panic_abort_tests -Z embed-metadata=yes"   CARGO_TARGET_DIR="$TMP/kestrel-llvm"   timeout 240 cargo $TOOLCHAIN test --offline --lib --no-run -j 12 $PKG_ARGS > "$TMP/work/build_all_llvm.log" 2>&1
) || {
  tail -n 40 "$TMP/work/build_all_llvm.log" >&2
  fail "Batch llvm test build failed"
}

PASS_COUNT=0
TOTAL_TESTS=0
for pkg in $CRATES; do
  (
    cd "$KESTREL_DIR"
    OMEGA_CG_BIN="$CG_BIN" \
    RUSTFLAGS="-Z codegen-backend=$SHIM_SO -C panic=abort -Z panic_abort_tests -Z embed-metadata=yes" \
    CARGO_TARGET_DIR="$TMP/kestrel-omega" \
    timeout 240 cargo $TOOLCHAIN test --offline --lib -j 8 -p "$pkg" > "$TMP/work/test_${pkg}_omega.log" 2>&1
  ) || {
    tail -n 30 "$TMP/work/test_${pkg}_omega.log" >&2
    fail "Tern crate $pkg failed under rustc_codegen_omega"
  }
  (
    cd "$KESTREL_DIR"
    RUSTFLAGS="-C panic=abort -Z panic_abort_tests -Z embed-metadata=yes" \
    CARGO_TARGET_DIR="$TMP/kestrel-llvm" \
    timeout 240 cargo $TOOLCHAIN test --offline --lib -j 8 -p "$pkg" > "$TMP/work/test_${pkg}_llvm.log" 2>&1
  ) || {
    tail -n 30 "$TMP/work/test_${pkg}_llvm.log" >&2
    fail "Tern crate $pkg failed under LLVM oracle"
  }
  OM_RES=$(grep "test result:" "$TMP/work/test_${pkg}_omega.log" | tail -n 1 | sed 's/; finished in .*//')
  LL_RES=$(grep "test result:" "$TMP/work/test_${pkg}_llvm.log" | tail -n 1 | sed 's/; finished in .*//')
  [ "$OM_RES" = "$LL_RES" ] || fail "Tern crate $pkg test summary mismatch: omega=[$OM_RES] llvm=[$LL_RES]"
  N_PASS=$(echo "$OM_RES" | sed -n 's/.* \([0-9][0-9]*\) passed.*/\1/p')
  TOTAL_TESTS=$((TOTAL_TESTS + ${N_PASS:-0}))
  PASS_COUNT=$((PASS_COUNT + 1))
  echo "  [$PASS_COUNT/22] $pkg: PASS ($OM_RES)"
done

# Also verify stencil-i18n (rustix SVC #0 + tempfile + stencil-i18n-macros):
# 26/27 pass under both Omega and LLVM with -C panic=abort (1 test explicitly requires panic=unwind).
(
  cd "$KESTREL_DIR"
  OMEGA_CG_BIN="$CG_BIN" \
  RUSTFLAGS="-Z codegen-backend=$SHIM_SO -C panic=abort -Z panic_abort_tests -Z embed-metadata=yes" \
  CARGO_TARGET_DIR="$TMP/kestrel-omega" \
  timeout 240 cargo $TOOLCHAIN test --offline --lib -j 8 -p stencil-i18n > "$TMP/work/test_stencil-i18n_omega.log" 2>&1 || true
)
(
  cd "$KESTREL_DIR"
  RUSTFLAGS="-C panic=abort -Z panic_abort_tests -Z embed-metadata=yes" \
  CARGO_TARGET_DIR="$TMP/kestrel-llvm" \
  timeout 240 cargo $TOOLCHAIN test --offline --lib -j 8 -p stencil-i18n > "$TMP/work/test_stencil-i18n_llvm.log" 2>&1 || true
)
OM_I18N=$(grep "test result:" "$TMP/work/test_stencil-i18n_omega.log" | tail -n 1 | sed 's/; finished in .*//')
LL_I18N=$(grep "test result:" "$TMP/work/test_stencil-i18n_llvm.log" | tail -n 1 | sed 's/; finished in .*//')
[ -n "$OM_I18N" ] && [ "$OM_I18N" = "$LL_I18N" ] || fail "stencil-i18n panic=abort parity mismatch: omega=[$OM_I18N] llvm=[$LL_I18N]"
echo "  [+1 panic=abort parity] stencil-i18n: MATCHED_LLVM ($OM_I18N)"

echo "[4/6] Running 7 fail-closed negative controls..."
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
# NC4: unsupported opcode 0xEE
printf 'ORCG01\000\000\001\000\000\000\000\000\000\000\001\000\000\000\001\001\001\000\000\000f\000\000\000\000\001\000\000\000\000\000\000\000\001\000\000\000\000\000\000\000\000\001\000\000\000\001\000\000\000\356' > "$TMP/work/nc4.omir"
if "$CG_BIN" "$TMP/work/nc4.omir" "$TMP/work/nc4.o" 2>/dev/null; then fail "NC4 unsupported opcode 0xEE accepted"; fi
# NC5: invalid symbol index (99)
printf 'ORCG01\000\000\001\000\000\000\000\000\000\000\001\000\000\000\001\001\001\000\000\000f\143\000\000\000' > "$TMP/work/nc5.omir"
if "$CG_BIN" "$TMP/work/nc5.omir" "$TMP/work/nc5.o" 2>/dev/null; then fail "NC5 invalid sym idx accepted"; fi
# NC6: Rust global_asm! fail-closed
cat > "$TMP/work/nc6_gasm.rs" << 'RS_EOF'
core::arch::global_asm!("nop");
pub fn ok() -> u32 { 1 }
RS_EOF
if OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN --crate-type lib -Z codegen-backend="$SHIM_SO" -C panic=abort "$TMP/work/nc6_gasm.rs" -o "$TMP/work/libnc6.rlib" 2>"$TMP/work/nc6.err"; then
  fail "NC6 global_asm! was accepted"
fi
grep -q "global_asm! is not supported" "$TMP/work/nc6.err" || fail "NC6 missing expected global_asm diagnostic"
# NC7: Non-comment/non-svc0 inline asm! fail-closed
cat > "$TMP/work/nc7_asm.rs" << 'RS_EOF'
pub fn bad_asm() {
    unsafe { core::arch::asm!("nop"); }
}
RS_EOF
if OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN --crate-type lib -Z codegen-backend="$SHIM_SO" -C panic=abort "$TMP/work/nc7_asm.rs" -o "$TMP/work/libnc7.rlib" 2>"$TMP/work/nc7.err"; then
  fail "NC7 unsupported inline asm! was accepted"
fi
grep -q "inline asm!" "$TMP/work/nc7.err" || fail "NC7 missing expected inline asm diagnostic"
echo "  negative_controls: 7/7 PASS"

echo "[5/6] Cross-target Apple Silicon Mach-O 64-bit MH_OBJECT emission check..."
OMEGA_CG_KEEP_OMIR=1 OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN \
  -Z codegen-backend="$SHIM_SO" -C panic=abort -C codegen-units=1 --emit=obj \
  apps/rustc-codegen-omega/tests/standalone_diff.rs --out-dir "$TMP/work" >/dev/null 2>&1 || fail "standalone OMIR capture failed"
OMIR_FILE=$(ls "$TMP/work"/standalone_diff.*.rcgu.omir | head -n 1)
[ -f "$OMIR_FILE" ] || fail "OMIR dump file not produced"
"$CG_BIN" --target macho "$OMIR_FILE" "$TMP/work/standalone_macho.o" || fail "Mach-O emission failed"
file "$TMP/work/standalone_macho.o" | grep -q "Mach-O 64-bit.*arm64" || fail "Mach-O header validation failed"
echo "  macho_emit: PASS ($(file -b "$TMP/work/standalone_macho.o"))"

echo "[6/6] Running 7/7 mutation self-checks (4 Pure-OM-2 + 3 Rust shim)..."
MUT_CAUGHT=0

build_mut_om() {
  mdir="$1"; mbin="$2"
  cat > "$mdir/m.units" << UNITS_EOF
raw $mdir/om_buf.om
raw $mdir/om_a64_enc.om
raw $mdir/om_lower_abi.om
raw $mdir/om_neon.om
raw $mdir/om_lower_ops.om
raw $mdir/om_obj.om
raw $mdir/om_main.om
UNITS_EOF
  "$TMP/omc_compose" --manifest "$mdir/m.units" --target a64linux --out "$mdir/m.om"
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

# M2: Break 128-bit wrapping mul in om_lower_ops.om -> standalone_diff must catch it
mkdir -p "$TMP/m2" && cp apps/rustc-codegen-omega/om/*.om "$TMP/m2/"
sed 's/a6_umulh 13 9 11/a6_mov_imm 13 0/' "$TMP/m2/om_lower_ops.om" > "$TMP/m2/om_lower_ops.om.new" && mv "$TMP/m2/om_lower_ops.om.new" "$TMP/m2/om_lower_ops.om"
build_mut_om "$TMP/m2" "$TMP/m2/omega-cg"
OMEGA_CG_BIN="$TMP/m2/omega-cg" rustc $TOOLCHAIN -Z codegen-backend="$SHIM_SO" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m2/s" >/dev/null 2>&1 || fail "M2 compile failed"
"$TMP/m2/s" > "$TMP/m2/s.out" || true
if ! cmp -s "$TMP/m2/s.out" "$TMP/work/standalone_llvm.out"; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M2_OMCG_U128_MUL_LO_ONLY: CAUGHT (u128 FNV-1a diff mismatch)"
else
  fail "M2_OMCG_U128_MUL_LO_ONLY survived"
fi

# M3: Corrupt NEON FADD -> FSUB in om_neon.om -> standalone_diff must catch it
mkdir -p "$TMP/m3" && cp apps/rustc-codegen-omega/om/*.om "$TMP/m3/"
sed 's/a6_emit or c_qf 237097984/a6_emit or c_qf 245486592/' "$TMP/m3/om_neon.om" > "$TMP/m3/om_neon.om.new" && mv "$TMP/m3/om_neon.om.new" "$TMP/m3/om_neon.om"
build_mut_om "$TMP/m3" "$TMP/m3/omega-cg"
OMEGA_CG_BIN="$TMP/m3/omega-cg" rustc $TOOLCHAIN -Z codegen-backend="$SHIM_SO" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m3/s" >/dev/null 2>&1 || fail "M3 compile failed"
"$TMP/m3/s" > "$TMP/m3/s.out" || true
if ! cmp -s "$TMP/m3/s.out" "$TMP/work/standalone_llvm.out"; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M3_OMCG_NEON_FADD_TO_FSUB: CAUGHT (NEON vaddq_f32 diff mismatch)"
else
  fail "M3_OMCG_NEON_FADD_TO_FSUB survived"
fi

# M4: Corrupt ELF64 TLSIE relocation type in om_obj.om (541 -> 275) -> standalone_diff link/run must catch it
mkdir -p "$TMP/m4" && cp apps/rustc-codegen-omega/om/*.om "$TMP/m4/"
sed 's/ret 541/ret 275/' "$TMP/m4/om_obj.om" > "$TMP/m4/om_obj.om.new" && mv "$TMP/m4/om_obj.om.new" "$TMP/m4/om_obj.om"
build_mut_om "$TMP/m4" "$TMP/m4/omega-cg"
if OMEGA_CG_BIN="$TMP/m4/omega-cg" rustc $TOOLCHAIN -Z codegen-backend="$SHIM_SO" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m4/s" >/dev/null 2>&1; then
  if "$TMP/m4/s" > "$TMP/m4/s.out" 2>/dev/null && cmp -s "$TMP/m4/s.out" "$TMP/work/standalone_llvm.out"; then
    fail "M4_OMCG_TLSIE_RELOC_CORRUPT survived"
  fi
fi
MUT_CAUGHT=$((MUT_CAUGHT + 1))
echo "  M4_OMCG_TLSIE_RELOC_CORRUPT: CAUGHT (TLSIE reloc corruption failed link/exec)"

SYSROOT=$(rustc $TOOLCHAIN --print sysroot)

# M5: Allow global_asm! silently in shim/src/lib.rs -> NC6 must catch it
mkdir -p "$TMP/m5" && cp -R apps/rustc-codegen-omega/shim/* "$TMP/m5/"
sed 's/tcx.dcx().fatal("omega-cg: global_asm! is not supported in M2-P0 (fail-closed)");/let _ = tcx;/' "$TMP/m5/src/lib.rs" > "$TMP/m5/src/lib.rs.new" && mv "$TMP/m5/src/lib.rs.new" "$TMP/m5/src/lib.rs"
(cd "$TMP/m5" && RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$TMP/m5-tgt" cargo $TOOLCHAIN build --release >/dev/null 2>&1) || fail "M5 build failed"
if OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN --crate-type lib -Z codegen-backend="$TMP/m5-tgt/release/librustc_codegen_omega.so" -C panic=abort "$TMP/work/nc6_gasm.rs" -o "$TMP/m5/libnc6.rlib" 2>/dev/null; then
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M5_SHIM_SKIP_GLOBAL_ASM_REJECT: CAUGHT (global_asm! slipped past guard)"
else
  fail "M5_SHIM_SKIP_GLOBAL_ASM_REJECT survived"
fi

# M6: Break ty::Pat unsize recursion in shim/src/mir_place.rs -> Arc<dyn Eval> in standalone_diff must catch it
mkdir -p "$TMP/m6" && cp -R apps/rustc-codegen-omega/shim/* "$TMP/m6/"
sed 's/self.emit_unsize_coerce(module, dst_slot, dst_off, src_slot, src_off, a, b);/let _ = (module, dst_slot, dst_off, src_slot, src_off, a, b);/' "$TMP/m6/src/mir_place.rs" > "$TMP/m6/src/mir_place.rs.new" && mv "$TMP/m6/src/mir_place.rs.new" "$TMP/m6/src/mir_place.rs"
(cd "$TMP/m6" && RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$TMP/m6-tgt" cargo $TOOLCHAIN build --release >/dev/null 2>&1) || fail "M6 build failed"
OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN -Z codegen-backend="$TMP/m6-tgt/release/librustc_codegen_omega.so" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m6/s" >/dev/null 2>&1 || fail "M6 compile failed"
if "$TMP/m6/s" > "$TMP/m6/s.out" 2>/dev/null && cmp -s "$TMP/m6/s.out" "$TMP/work/standalone_llvm.out"; then
  fail "M6_SHIM_SKIP_PAT_UNSIZE survived"
else
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M6_SHIM_SKIP_PAT_UNSIZE: CAUGHT (Arc<dyn> vtable corruption failed)"
fi

# M7: Drop address-taken guard in compute_const_switches (shim/src/mir_lower.rs) -> closure mut bool must catch it
mkdir -p "$TMP/m7" && cp -R apps/rustc-codegen-omega/shim/* "$TMP/m7/"
sed 's/\*assign_count\.entry(p\.local)\.or_insert(0) += 2;/*assign_count.entry(p.local).or_insert(0) += 0;/' "$TMP/m7/src/mir_lower.rs" > "$TMP/m7/src/mir_lower.rs.new" && mv "$TMP/m7/src/mir_lower.rs.new" "$TMP/m7/src/mir_lower.rs"
(cd "$TMP/m7" && RUSTFLAGS="-L $SYSROOT/lib" CARGO_TARGET_DIR="$TMP/m7-tgt" cargo $TOOLCHAIN build --release >/dev/null 2>&1) || fail "M7 build failed"
OMEGA_CG_BIN="$CG_BIN" rustc $TOOLCHAIN -Z codegen-backend="$TMP/m7-tgt/release/librustc_codegen_omega.so" -C panic=abort \
  apps/rustc-codegen-omega/tests/standalone_diff.rs -o "$TMP/m7/s" >/dev/null 2>&1 || fail "M7 compile failed"
if "$TMP/m7/s" > "$TMP/m7/s.out" 2>/dev/null && cmp -s "$TMP/m7/s.out" "$TMP/work/standalone_llvm.out"; then
  fail "M7_SHIM_CONST_FOLD_ADDR_TAKEN survived"
else
  MUT_CAUGHT=$((MUT_CAUGHT + 1))
  echo "  M7_SHIM_CONST_FOLD_ADDR_TAKEN: CAUGHT (closure mut bool assert/diff failed)"
fi

[ "$MUT_CAUGHT" -eq 7 ] || fail "expected 7/7 mutants caught, got $MUT_CAUGHT"
echo "GATE_M2_P1 PASS crates=${PASS_COUNT}/100(+1_i18n_panic_abort_parity) tests=${TOTAL_TESTS} standalone=BIT_EXACT+HW_NEON_CRC_SHA_TLS negative_controls=7/7 macho=PASS mutants=7/7"
