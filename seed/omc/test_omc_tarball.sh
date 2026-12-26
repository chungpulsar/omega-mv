#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/test_omc_tarball.sh -- End-to-end integration & negative-control suite
# for built-in deterministic cross-platform .tar.gz emission in omc.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OS=$(uname -s)
ARCH=$(uname -m)

if [ -n "${1:-}" ]; then
  OMC="$1"
elif [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
  OMC="$ROOT/seed/out/omc-macos"
else
  OMC="$ROOT/seed/out/omc"
fi

[ -x "$OMC" ] || { echo "TEST_OMC_TARBALL FAIL missing executable omc: $OMC" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/omc-tarball-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0
FAIL=0

pass() {
  PASS=$((PASS + 1))
  printf 'PASS %s\n' "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf 'FAIL %s\n' "$1" >&2
  exit 1
}

check_sums() {
  dir="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$dir" && sha256sum -c SHA256SUMS.txt >/dev/null)
  else
    (cd "$dir" && shasum -a 256 -c SHA256SUMS.txt >/dev/null)
  fi
}

hex_magic() {
  od -An -tx1 -N "$2" "$1" | tr -d ' \n'
}

file_mode_oct() {
  if [ "$OS" = "Darwin" ]; then
    stat -f '%Lp' "$1"
  else
    stat -c '%a' "$1"
  fi
}

run_cmd() {
  if command -v timeout >/dev/null 2>&1; then
    timeout --kill-after=5s 60s "$@"
  else
    "$@"
  fi
}

assert_fail_closed() {
  label="$1"
  in_file="$2"
  out_path="$3"
  shift 3
  rm -f "$out_path" "$TMP/neg.stdout" "$TMP/neg.stderr"
  rc=0
  run_cmd "$OMC" "$@" < "$in_file" > "$TMP/neg.stdout" 2> "$TMP/neg.stderr" || rc=$?
  [ "$rc" -ne 0 ] || fail "$label: expected non-zero rc, got 0"
  [ ! -s "$TMP/neg.stdout" ] || fail "$label: leaked stdout on failure"
  [ ! -e "$out_path" ] || fail "$label: created --out file on failure: $out_path"
  [ -s "$TMP/neg.stderr" ] || fail "$label: missing stderr diagnostic"
  pass "neg/$label (rc=$rc)"
}

# Test programs
cat > "$TMP/hello.om" <<'EOF'
om2
text msg "OMC_TARBALL_HELLO_OK\n"
fn main to int
  w = write 1 msg 0 len msg
  ret 0
end
EOF

cat > "$TMP/calc.om" <<'EOF'
om2
fn add7 a ulong to ulong
  ret add a 7
end
fn main to int
  ret int add7 35
end
EOF

cat > "$TMP/efi.om" <<'EOF'
om2
fn main to int
  ret 0
end
EOF

cat > "$TMP/wasm_hdr.om" <<'EOF'
target wasm
om2
fn add7 a ulong to ulong
  ret add a 7
end
EOF

cat > "$TMP/bad.om" <<'EOF'
om2
fn main to int
  ret undefined_symbol_xyz
end
EOF

printf 'SRCL-1.3 test license\n' > "$TMP/LICENSE"
printf 'Test companion README\n' > "$TMP/README.md"

# 1. Classic raw mode backwards compatibility
if [ "$OS" = "Darwin" ]; then
  HOST_TGT="a64macos"
elif [ "$ARCH" = "x86_64" ]; then
  HOST_TGT="x86linux"
else
  HOST_TGT="a64linux"
fi

"$OMC" --target "$HOST_TGT" < "$TMP/hello.om" > "$TMP/hello_raw"
chmod 755 "$TMP/hello_raw"
if [ "$OS" = "Darwin" ]; then
  codesign -s - -f "$TMP/hello_raw" >/dev/null 2>&1 || true
fi
out_raw=$("$TMP/hello_raw")
[ "$out_raw" = "OMC_TARBALL_HELLO_OK" ] || fail "classic raw mode mismatch: $out_raw"
pass "classic raw mode backwards-compat ($HOST_TGT)"

# 2. Single-target native host tarball + nested companion file + 2-run determinism + stdout parity
"$OMC" --tarball --target "$HOST_TGT" --pkg-name hello-1.0 --bin-name hello \
  --bundle-file "$TMP/LICENSE" --bundle-file "$TMP/README.md:docs/sub/README.md" \
  --out "$TMP/single1.tar.gz" < "$TMP/hello.om" > "$TMP/s1.stdout"
[ ! -s "$TMP/s1.stdout" ] || fail "single-target --out leaked stdout"
[ "$(file_mode_oct "$TMP/single1.tar.gz")" = "644" ] || fail "single1.tar.gz mode not 644"

"$OMC" --tarball --target "$HOST_TGT" --pkg-name hello-1.0 --bin-name hello \
  --bundle-file "$TMP/LICENSE" --bundle-file "$TMP/README.md:docs/sub/README.md" \
  --out "$TMP/single2.tar.gz" < "$TMP/hello.om"
cmp -s "$TMP/single1.tar.gz" "$TMP/single2.tar.gz" || fail "single-target 2-run determinism failed"

"$OMC" --tarball --target "$HOST_TGT" --pkg-name hello-1.0 --bin-name hello \
  --bundle-file "$TMP/LICENSE" --bundle-file "$TMP/README.md:docs/sub/README.md" \
  < "$TMP/hello.om" > "$TMP/single_stdout.tar.gz"
cmp -s "$TMP/single1.tar.gz" "$TMP/single_stdout.tar.gz" || fail "stdout tarball differs from --out tarball"

gzip -t "$TMP/single1.tar.gz" || fail "single1.tar.gz failed gzip -t"
tar -tzf "$TMP/single1.tar.gz" > "$TMP/single_list.txt"
cat > "$TMP/single_want.txt" <<'EOF'
hello-1.0/
hello-1.0/LICENSE
hello-1.0/SHA256SUMS.txt
hello-1.0/docs/
hello-1.0/docs/sub/
hello-1.0/docs/sub/README.md
hello-1.0/hello
EOF
cmp -s "$TMP/single_list.txt" "$TMP/single_want.txt" || {
  echo "GOT:"; cat "$TMP/single_list.txt"; echo "WANT:"; cat "$TMP/single_want.txt"
  fail "single-target archive entry list/order mismatch"
}

mkdir -p "$TMP/x_single"
tar -xzf "$TMP/single1.tar.gz" -C "$TMP/x_single"
check_sums "$TMP/x_single/hello-1.0" || fail "single-target SHA256SUMS.txt failed"
[ "$(file_mode_oct "$TMP/x_single/hello-1.0/hello")" = "755" ] || fail "extracted binary not 755"
[ "$(file_mode_oct "$TMP/x_single/hello-1.0/SHA256SUMS.txt")" = "644" ] || fail "SHA256SUMS.txt not 644"
[ "$(file_mode_oct "$TMP/x_single/hello-1.0/docs/sub/README.md")" = "644" ] || fail "companion README not 644"
if [ "$OS" = "Darwin" ]; then
  codesign -s - -f "$TMP/x_single/hello-1.0/hello" >/dev/null 2>&1 || true
fi
out_tb=$("$TMP/x_single/hello-1.0/hello")
[ "$out_tb" = "OMC_TARBALL_HELLO_OK" ] || fail "extracted binary output mismatch: $out_tb"
pass "single-target native round-trip + nested companion + determinism + stdout parity"

# 3. Default target (no --target flag -> deterministic a64linux)
"$OMC" --tarball --out "$TMP/def.tar.gz" < "$TMP/calc.om"
"$OMC" --tarball --target a64linux --out "$TMP/a64.tar.gz" < "$TMP/calc.om"
cmp -s "$TMP/def.tar.gz" "$TMP/a64.tar.gz" || fail "default target tarball differs from --target a64linux"
pass "default target deterministic a64linux"

# 4. Target aliases x64linux == x86linux and wasm32 == wasm
"$OMC" --tarball --target x86linux --out "$TMP/t_x86.tar.gz" < "$TMP/calc.om"
"$OMC" --tarball --target x64linux --out "$TMP/t_x64.tar.gz" < "$TMP/calc.om"
cmp -s "$TMP/t_x86.tar.gz" "$TMP/t_x64.tar.gz" || fail "x64linux alias differs from x86linux"

"$OMC" --tarball --target wasm --out "$TMP/t_wasm.tar.gz" < "$TMP/calc.om"
"$OMC" --tarball --target wasm32 --out "$TMP/t_wasm32.tar.gz" < "$TMP/calc.om"
cmp -s "$TMP/t_wasm.tar.gz" "$TMP/t_wasm32.tar.gz" || fail "wasm32 alias differs from wasm"
pass "target aliases x64linux==x86linux and wasm32==wasm"

# 5. Source leading target header (target wasm -> 0644) and CLI --target override
"$OMC" --tarball --pkg-name wpkg --bin-name wmod --out "$TMP/whdr.tar.gz" < "$TMP/wasm_hdr.om"
mkdir -p "$TMP/x_whdr"
tar -xzf "$TMP/whdr.tar.gz" -C "$TMP/x_whdr"
check_sums "$TMP/x_whdr/wpkg" || fail "wasm_hdr SHA256SUMS failed"
[ "$(file_mode_oct "$TMP/x_whdr/wpkg/wmod")" = "644" ] || fail "target wasm header mode not 644"
[ "$(hex_magic "$TMP/x_whdr/wpkg/wmod" 8)" = "0061736d01000000" ] || fail "target wasm header magic bad"

cat > "$TMP/hdr_override.om" <<'EOF'
target wasm
om2
fn main to int
  ret 42
end
EOF
"$OMC" --tarball --target a64linux,x86linux --pkg-name ovr --bin-name ovr --out "$TMP/ovr.tar.gz" < "$TMP/hdr_override.om"
mkdir -p "$TMP/x_ovr"
tar -xzf "$TMP/ovr.tar.gz" -C "$TMP/x_ovr"
check_sums "$TMP/x_ovr/ovr" || fail "override SHA256SUMS failed"
[ "$(hex_magic "$TMP/x_ovr/ovr/ovr-a64linux" 4)" = "7f454c46" ] || fail "override a64linux magic bad"
[ "$(hex_magic "$TMP/x_ovr/ovr/ovr-x86linux" 4)" = "7f454c46" ] || fail "override x86linux magic bad"
[ "$(file_mode_oct "$TMP/x_ovr/ovr/ovr-a64linux")" = "755" ] || fail "override a64linux mode not 755"
pass "source target header mode derivation + CLI multi-target override"

# 6. Multi-target 5-arch tarball (comma vs repeated --target parity + exec + magic + modes)
"$OMC" --tarball --target a64linux,x64linux,a64macos,rv64,wasm32 \
  --pkg-name calc-1.0 --bin-name calc --bundle-file "$TMP/LICENSE" \
  --out "$TMP/multi_comma.tar.gz" < "$TMP/calc.om"
"$OMC" --tarball --target a64linux --target x86linux --target a64macos --target rv64 --target wasm \
  --pkg-name calc-1.0 --bin-name calc --bundle-file "$TMP/LICENSE" \
  --out "$TMP/multi_rep.tar.gz" < "$TMP/calc.om"
cmp -s "$TMP/multi_comma.tar.gz" "$TMP/multi_rep.tar.gz" || fail "comma vs repeated --target differs"
gzip -t "$TMP/multi_comma.tar.gz" || fail "multi_comma.tar.gz failed gzip -t"

mkdir -p "$TMP/x_multi"
tar -xzf "$TMP/multi_comma.tar.gz" -C "$TMP/x_multi"
check_sums "$TMP/x_multi/calc-1.0" || fail "multi-target SHA256SUMS.txt failed"
[ "$(hex_magic "$TMP/x_multi/calc-1.0/calc-a64linux" 4)" = "7f454c46" ] || fail "a64linux magic bad"
[ "$(hex_magic "$TMP/x_multi/calc-1.0/calc-x86linux" 4)" = "7f454c46" ] || fail "x86linux magic bad"
[ "$(hex_magic "$TMP/x_multi/calc-1.0/calc-a64macos" 4)" = "cffaedfe" ] || fail "a64macos magic bad"
[ "$(hex_magic "$TMP/x_multi/calc-1.0/calc-rv64" 4)" = "7f454c46" ] || fail "rv64 magic bad"
[ "$(hex_magic "$TMP/x_multi/calc-1.0/calc-wasm" 8)" = "0061736d01000000" ] || fail "wasm magic bad"
[ "$(file_mode_oct "$TMP/x_multi/calc-1.0/calc-a64linux")" = "755" ] || fail "calc-a64linux mode not 755"
[ "$(file_mode_oct "$TMP/x_multi/calc-1.0/calc-x86linux")" = "755" ] || fail "calc-x86linux mode not 755"
[ "$(file_mode_oct "$TMP/x_multi/calc-1.0/calc-a64macos")" = "755" ] || fail "calc-a64macos mode not 755"
[ "$(file_mode_oct "$TMP/x_multi/calc-1.0/calc-rv64")" = "755" ] || fail "calc-rv64 mode not 755"
[ "$(file_mode_oct "$TMP/x_multi/calc-1.0/calc-wasm")" = "644" ] || fail "calc-wasm mode not 644"

if [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  rc_a64=0; "$TMP/x_multi/calc-1.0/calc-a64linux" || rc_a64=$?
  [ "$rc_a64" -eq 42 ] || fail "calc-a64linux rc=$rc_a64 want 42"
fi
if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
  codesign -s - -f "$TMP/x_multi/calc-1.0/calc-a64macos" >/dev/null 2>&1 || true
  rc_mac=0; "$TMP/x_multi/calc-1.0/calc-a64macos" || rc_mac=$?
  [ "$rc_mac" -eq 42 ] || fail "calc-a64macos rc=$rc_mac want 42"
fi
if command -v qemu-x86_64 >/dev/null 2>&1; then
  rc_x86=0; qemu-x86_64 "$TMP/x_multi/calc-1.0/calc-x86linux" || rc_x86=$?
  [ "$rc_x86" -eq 42 ] || fail "calc-x86linux via qemu-x86_64 rc=$rc_x86 want 42"
fi
pass "multi-target 5-arch (a64linux,x86linux,a64macos,rv64,wasm) round-trip + exec + modes"

# 7. UEFI firmware targets (a64efi, x86efi -> PE32+ MZ, mode 0644)
"$OMC" --tarball --target a64efi,x86efi --pkg-name uefi-1.0 --bin-name boot \
  --out "$TMP/uefi.tar.gz" < "$TMP/efi.om"
mkdir -p "$TMP/x_uefi"
tar -xzf "$TMP/uefi.tar.gz" -C "$TMP/x_uefi"
check_sums "$TMP/x_uefi/uefi-1.0" || fail "uefi SHA256SUMS failed"
[ "$(hex_magic "$TMP/x_uefi/uefi-1.0/boot-a64efi" 2)" = "4d5a" ] || fail "a64efi MZ magic bad"
[ "$(hex_magic "$TMP/x_uefi/uefi-1.0/boot-x86efi" 2)" = "4d5a" ] || fail "x86efi MZ magic bad"
[ "$(file_mode_oct "$TMP/x_uefi/uefi-1.0/boot-a64efi")" = "644" ] || fail "a64efi mode not 644"
[ "$(file_mode_oct "$TMP/x_uefi/uefi-1.0/boot-x86efi")" = "644" ] || fail "x86efi mode not 644"
pass "UEFI targets (a64efi, x86efi) PE32+ MZ + 0644"

# 8. GPU targets (sm121 + spirv + wgsl -> mode 0644)
printf '' > "$TMP/empty.tile"
"$OMC" --tarball --target sm121,spirv,wgsl --op fp8_gemv --pkg-name gpu-1.0 --bin-name kern \
  --out "$TMP/gpu.tar.gz" < "$TMP/empty.tile"
mkdir -p "$TMP/x_gpu"
tar -xzf "$TMP/gpu.tar.gz" -C "$TMP/x_gpu"
check_sums "$TMP/x_gpu/gpu-1.0" || fail "gpu SHA256SUMS failed"
[ -s "$TMP/x_gpu/gpu-1.0/kern-sm121" ] || fail "sm121 artifact empty"
[ "$(hex_magic "$TMP/x_gpu/gpu-1.0/kern-spirv" 4)" = "03022307" ] || fail "spirv magic bad"
[ -s "$TMP/x_gpu/gpu-1.0/kern-wgsl" ] || fail "wgsl artifact empty"
[ "$(file_mode_oct "$TMP/x_gpu/gpu-1.0/kern-sm121")" = "644" ] || fail "sm121 mode not 644"
[ "$(file_mode_oct "$TMP/x_gpu/gpu-1.0/kern-spirv")" = "644" ] || fail "spirv mode not 644"
[ "$(file_mode_oct "$TMP/x_gpu/gpu-1.0/kern-wgsl")" = "644" ] || fail "wgsl mode not 644"
pass "GPU targets (sm121, spirv, wgsl) multi-target tarball + 0644"

# 9. Cross-host bit-exact equivalence (a64linux omc vs qemu-x86_64 omc-x86_64)
OMC_X86=${OMC_X86:-$ROOT/seed/out/omc-x86_64}
if [ ! -x "$OMC_X86" ]; then fail "missing x86 compiler: $OMC_X86"; fi
if [ "$OS" = "Linux" ] && [ -x "$OMC_X86" ] && command -v qemu-x86_64 >/dev/null 2>&1; then
  run_cmd qemu-x86_64 "$OMC_X86" \
    --tarball --target a64linux,x64linux,a64macos,rv64,wasm32 \
    --pkg-name calc-1.0 --bin-name calc --bundle-file "$TMP/LICENSE" \
    --out "$TMP/multi_x86host.tar.gz" < "$TMP/calc.om"
  cmp -s "$TMP/multi_comma.tar.gz" "$TMP/multi_x86host.tar.gz" \
    || fail "cross-host mismatch: omc-x86_64 tarball differs from a64 omc tarball"
  pass "cross-host bit-exact equivalence (omc a64linux == omc-x86_64 via qemu-x86_64)"
fi

# 10. Fail-closed negative controls (14 cases)
NEG_OUT="$TMP/neg_should_not_exist.tar.gz"
assert_fail_closed "bad-target" "$TMP/calc.om" "$NEG_OUT" --tarball --target bogus --out "$NEG_OUT"
assert_fail_closed "dup-target-comma" "$TMP/calc.om" "$NEG_OUT" --tarball --target a64linux,a64linux --out "$NEG_OUT"
assert_fail_closed "dup-target-repeat" "$TMP/calc.om" "$NEG_OUT" --tarball --target a64linux --target a64linux --out "$NEG_OUT"
assert_fail_closed "multi-without-tarball" "$TMP/calc.om" "$NEG_OUT" --target a64linux,x86linux --out "$NEG_OUT"
assert_fail_closed "pkg-without-tarball" "$TMP/calc.om" "$NEG_OUT" --pkg-name foo --out "$NEG_OUT"
assert_fail_closed "bad-pkg-traversal" "$TMP/calc.om" "$NEG_OUT" --tarball --pkg-name ../evil --out "$NEG_OUT"
assert_fail_closed "bad-pkg-dotdot" "$TMP/calc.om" "$NEG_OUT" --tarball --pkg-name .. --out "$NEG_OUT"
assert_fail_closed "missing-bundle-file" "$TMP/calc.om" "$NEG_OUT" --tarball --bundle-file "$TMP/no_such_file_xyz" --out "$NEG_OUT"
assert_fail_closed "bundle-traversal" "$TMP/calc.om" "$NEG_OUT" --tarball --bundle-file "$TMP/LICENSE:../escape" --out "$NEG_OUT"
assert_fail_closed "bundle-dup-path" "$TMP/calc.om" "$NEG_OUT" --tarball --bundle-file "$TMP/LICENSE:dup.txt" --bundle-file "$TMP/README.md:dup.txt" --out "$NEG_OUT"
assert_fail_closed "bundle-sums-collision" "$TMP/calc.om" "$NEG_OUT" --tarball --bundle-file "$TMP/LICENSE:SHA256SUMS.txt" --out "$NEG_OUT"
assert_fail_closed "tool-mix-print-chips" "$TMP/calc.om" "$NEG_OUT" --tarball --print-chips --out "$NEG_OUT"
assert_fail_closed "compile-error" "$TMP/bad.om" "$NEG_OUT" --tarball --target a64linux,x86linux --out "$NEG_OUT"
assert_fail_closed "invalid-out-dir" "$TMP/calc.om" "$TMP/no_such_dir_xyz/out.tar.gz" --tarball --out "$TMP/no_such_dir_xyz/out.tar.gz"

printf 'TEST_OMC_TARBALL PASS total=%d fail=%d\n' "$PASS" "$FAIL"
