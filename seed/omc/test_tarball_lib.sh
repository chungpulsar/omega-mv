#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Standalone round-trip, determinism, compression, cross-target, and mutant gate for seed/omc/tarball_lib.om.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OMC="${OMC:-$ROOT/seed/out/omc}"
LIB="$ROOT/seed/omc/tarball_lib.om"
HARNESS="$ROOT/seed/omc/test_tarball_lib.om"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/test_tarball_lib.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

patch_byte() {
  f="$1"
  off="$2"
  oct="$3"
  printf "$oct" | dd of="$f" bs=1 seek="$off" count=1 conv=notrunc 2>/dev/null
}

hex_slice() {
  od -v -An -tx1 -j "$2" -N "$3" "$1" | tr -d " \n\r\t"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# 0. Static omega-inspector --strict check (if binary available)
INSPECTOR="${OMEGA_INSPECTOR:-}"
if [ -z "$INSPECTOR" ]; then
  if [ -x "$HOME/.local/bin/omega-inspector" ]; then
    INSPECTOR="$HOME/.local/bin/omega-inspector"
  elif command -v omega-inspector >/dev/null 2>&1; then
    INSPECTOR=$(command -v omega-inspector)
  fi
fi
if [ -n "$INSPECTOR" ]; then
  "$INSPECTOR" scan "$LIB" --strict --json > "$TMP/ins_lib.json" || fail "omega-inspector --strict failed on tarball_lib.om"
  "$INSPECTOR" scan "$HARNESS" --strict --json > "$TMP/ins_test.json" || fail "omega-inspector --strict failed on test_tarball_lib.om"
  printf 'PASS: omega-inspector --strict CLEAN on tarball_lib.om and test_tarball_lib.om\n'
fi

# 1. Compose and compile across all 3 host targets (a64linux, x86linux, a64macos)
{
  printf 'om2\n'
  grep -v '^om2$' "$LIB"
  grep -v '^om2$' "$HARNESS"
} > "$TMP/combined.om"

"$OMC" < "$TMP/combined.om" > "$TMP/test_a64" 2> "$TMP/err_a64" || fail "a64linux compile failed: $(cat "$TMP/err_a64")"
chmod +x "$TMP/test_a64"

{ printf 'target x86linux\n'; cat "$TMP/combined.om"; } | "$OMC" > "$TMP/test_x86" 2> "$TMP/err_x86" || fail "x86linux compile failed: $(cat "$TMP/err_x86")"
chmod +x "$TMP/test_x86"

{ printf 'target a64macos\n'; cat "$TMP/combined.om"; } | "$OMC" > "$TMP/test_macos" 2> "$TMP/err_macos" || fail "a64macos compile failed: $(cat "$TMP/err_macos")"

printf 'PASS: compiled tarball_lib + harness for a64linux (%s B), x86linux (%s B), a64macos (%s B)\n' \
  "$(wc -c < "$TMP/test_a64")" "$(wc -c < "$TMP/test_x86")" "$(wc -c < "$TMP/test_macos")"

# 2. Run in-process unit tests (CRC32 KATs, path/mode/state refusals, tgz_reset 2-run determinism)
"$TMP/test_a64" unit || fail "unit tests failed (rc=$?)"
printf 'PASS: CRC32 KATs, path/mode/state error contracts, and in-process reset determinism\n'

# 3. Emit multi-file archive twice from independent runs and verify bit-exact determinism
"$TMP/test_a64" basic > "$TMP/run1.tar.gz" || fail "basic run1 failed"
"$TMP/test_a64" basic > "$TMP/run2.tar.gz" || fail "basic run2 failed"
cmp "$TMP/run1.tar.gz" "$TMP/run2.tar.gz" || fail "run1 and run2 differ (non-deterministic)"
SHA1=$(sha256_of "$TMP/run1.tar.gz")
SHA2=$(sha256_of "$TMP/run2.tar.gz")
[ "$SHA1" = "$SHA2" ] || fail "sha256 mismatch between independent runs"
printf 'PASS: 2-run bit-exact determinism (sha256=%s)\n' "$SHA1"

# 4. Cross-arch bit-exact determinism check (x86linux via qemu-x86_64 if present)
if command -v qemu-x86_64 >/dev/null 2>&1; then
  qemu-x86_64 "$TMP/test_x86" unit || fail "qemu-x86_64 unit tests failed"
  qemu-x86_64 "$TMP/test_x86" basic > "$TMP/run_x86.tar.gz" || fail "qemu-x86_64 basic failed"
  cmp "$TMP/run1.tar.gz" "$TMP/run_x86.tar.gz" || fail "a64linux vs x86linux .tar.gz output differs"
  printf 'PASS: cross-arch a64linux == x86linux bit-exact .tar.gz\n'
fi

# 5. Verify RFC 1952 gzip header (ID1=1f ID2=8b CM=08 FLG=00 MTIME=00000000 XFL=00 OS=ff) and gzip -t
HDR10=$(hex_slice "$TMP/run1.tar.gz" 0 10)
[ "$HDR10" = "1f8b08000000000000ff" ] || fail "bad RFC 1952 header: got $HDR10"
gzip -t "$TMP/run1.tar.gz" || fail "gzip -t failed"
gzip -dc "$TMP/run1.tar.gz" > "$TMP/run1.tar" || fail "gzip -dc failed"

# 6. Verify POSIX ustar header fields (uid=0, gid=0, mtime=0, magic=ustar\0, version=00, uname/gname empty, trailing / on dir, 1024B zero EOF)
TAR_SZ=$(wc -c < "$TMP/run1.tar")
[ "$((TAR_SZ % 512))" -eq 0 ] || fail "tar size not 512-byte multiple: $TAR_SZ"
[ "$TAR_SZ" -ge 1024 ] || fail "tar too small: $TAR_SZ"
check_ustar_hdr() {
  off="$1"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 108)) 8)" = "3030303030303000" ] || fail "uid != 0000000\\0 at $off"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 116)) 8)" = "3030303030303000" ] || fail "gid != 0000000\\0 at $off"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 136)) 12)" = "303030303030303030303000" ] || fail "mtime != 00000000000\\0 at $off"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 257)) 6)" = "757374617200" ] || fail "magic != ustar\\0 at $off"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 263)) 2)" = "3030" ] || fail "version != 00 at $off"
  ZERO32="0000000000000000000000000000000000000000000000000000000000000000"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 265)) 32)" = "$ZERO32" ] || fail "uname non-empty at $off"
  [ "$(hex_slice "$TMP/run1.tar" $((off + 297)) 32)" = "$ZERO32" ] || fail "gname non-empty at $off"
}
check_ustar_hdr 0
check_ustar_hdr 512
DIR2_NAME=$(dd if="$TMP/run1.tar" bs=1 skip=512 count=20 2>/dev/null)
[ "$DIR2_NAME" = "demo-pkg/sub/nested/" ] || fail "dir2 missing trailing slash: got '$DIR2_NAME'"
[ "$(hex_slice "$TMP/run1.tar" $((512 + 156)) 1)" = "35" ] || fail "dir2 typeflag != '5'"
EOF_NZ=$(dd if="$TMP/run1.tar" bs=1 skip=$((TAR_SZ - 1024)) count=1024 2>/dev/null | tr -d '\0' | wc -c)
[ "$EOF_NZ" -eq 0 ] || fail "tar EOF 1024 bytes not all zero"
printf 'PASS: RFC 1952 header/trailer and POSIX ustar header fields verified\n'

# 7. Extract with host tar -xzf and verify exact tar -tzf paths (no //), bit-exact SHA-256s, modes, execution, long prefix/name split, and sizes
tar -tzf "$TMP/run1.tar.gz" > "$TMP/list.txt" || fail "tar -tzf failed"
WANT_LONG="demo-pkg/long_prefix_dir_alpha_0123456789/long_prefix_dir_beta_0123456789/long_prefix_dir_gamma_0123456789/deep_ustar_split_file.txt"
grep -Fx "$WANT_LONG" "$TMP/list.txt" >/dev/null || fail "exact ustar split path missing in tar -tzf (possible boundary / bug): $(cat "$TMP/list.txt")"
mkdir -p "$TMP/ext"
tar -xzf "$TMP/run1.tar.gz" -C "$TMP/ext" || fail "tar -xzf failed"

EXEC_OUT=$("$TMP/ext/demo-pkg/bin-exec") || fail "extracted bin-exec failed to execute"
[ "$EXEC_OUT" = "OM_TAR_OK" ] || fail "bin-exec unexpected output: $EXEC_OUT"

check_mode() {
  p="$1"
  want="$2"
  got=$(stat -c %a "$p" 2>/dev/null || stat -f %Lp "$p")
  [ "$got" = "$want" ] || fail "mode mismatch on $p: got $got want $want"
}
check_mode "$TMP/ext/demo-pkg" 755
check_mode "$TMP/ext/demo-pkg/sub/nested" 755
check_mode "$TMP/ext/demo-pkg/bin-exec" 755
check_mode "$TMP/ext/demo-pkg/empty.txt" 644
check_mode "$TMP/ext/demo-pkg/sub/nested/readme.txt" 644
check_mode "$TMP/ext/demo-pkg/stream.bin" 644
check_mode "$TMP/ext/demo-pkg/random.bin" 644

LONG_FILE="$TMP/ext/$WANT_LONG"
[ -f "$LONG_FILE" ] || fail "ustar 142B prefix/name split file missing after tar -xzf"
check_mode "$LONG_FILE" 644
[ "$(cat "$LONG_FILE")" = "hello" ] || fail "ustar split file content mismatch"

[ "$(wc -c < "$TMP/ext/demo-pkg/empty.txt")" -eq 0 ] || fail "empty.txt size != 0"
[ "$(wc -c < "$TMP/ext/demo-pkg/sub/nested/readme.txt")" -eq 8192 ] || fail "readme.txt size != 8192"
[ "$(wc -c < "$TMP/ext/demo-pkg/stream.bin")" -eq 70000 ] || fail "stream.bin size != 70000"
[ "$(wc -c < "$TMP/ext/demo-pkg/random.bin")" -eq 70000 ] || fail "random.bin size != 70000"

check_sha() {
  p="$1"
  want="$2"
  got=$(sha256_of "$p")
  [ "$got" = "$want" ] || fail "sha256 mismatch on $p: got $got want $want"
}
check_sha "$TMP/ext/demo-pkg/bin-exec" "c61a2cb96f1a01206b1e7b8d6dd32b3678e97c65786c732a35fd01a5d50657fe"
check_sha "$TMP/ext/demo-pkg/empty.txt" "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
check_sha "$TMP/ext/demo-pkg/sub/nested/readme.txt" "92ecebbe7b6ecbcb8e5dd4cd49c1347790ecee3813ea3a7a61eb9a1ae0eeacee"
check_sha "$TMP/ext/demo-pkg/stream.bin" "78b3fc1f78ded309b1c7df318759775c34d10ea5065bcdd7caed2f7e0bf8b758"
check_sha "$TMP/ext/demo-pkg/random.bin" "844416c006cfb7462625e9a1a312ff6724779846907d0c91ab9375abc7cff2ed"

GZ_SZ=$(wc -c < "$TMP/run1.tar.gz")
[ "$GZ_SZ" -lt "$TAR_SZ" ] || fail "mixed archive did not compress: gz=$GZ_SZ tar=$TAR_SZ"
printf 'PASS: tar -xzf extraction, exact tar -tzf paths, bit-exact SHA-256s, 0755 exec, 0644 files, 142B ustar split, 70KiB stream+random (gz=%s B < tar=%s B)\n' "$GZ_SZ" "$TAR_SZ"

# 8. Verify real compression ratio on compressible archive (< 0.25)
"$TMP/test_a64" comp > "$TMP/comp.tar.gz" || fail "comp run failed"
gzip -t "$TMP/comp.tar.gz" || fail "comp gzip -t failed"
tar -tzf "$TMP/comp.tar.gz" >/dev/null || fail "comp tar -tzf failed"
COMP_GZ=$(wc -c < "$TMP/comp.tar.gz")
COMP_TAR=$(gzip -dc "$TMP/comp.tar.gz" | wc -c)
[ "$((COMP_GZ * 4))" -lt "$COMP_TAR" ] || fail "poor compression ratio: gz=$COMP_GZ tar=$COMP_TAR"
printf 'PASS: real DEFLATE compression ratio verified (gz=%s B / tar=%s B)\n' "$COMP_GZ" "$COMP_TAR"

# 9. Negative-control mutants (>= 5 required; we test 6)

# Mutant 1: Corrupt tar header checksum
cp "$TMP/run1.tar" "$TMP/m1.tar"
patch_byte "$TMP/m1.tar" 150 '\130'
gzip -c "$TMP/m1.tar" > "$TMP/m1.tar.gz"
if tar -tzf "$TMP/m1.tar.gz" >/dev/null 2>&1; then
  fail "Mutant 1 (corrupt tar header checksum) was NOT caught"
fi
printf 'PASS: Mutant 1 caught (corrupt tar header checksum rejected by tar)\n'

# Mutant 2: Corrupt gzip CRC32 trailer
cp "$TMP/run1.tar.gz" "$TMP/m2.tar.gz"
CRC_OFF=$((GZ_SZ - 8))
CUR_CRC=$(hex_slice "$TMP/m2.tar.gz" "$CRC_OFF" 1)
if [ "$CUR_CRC" = "ff" ]; then
  patch_byte "$TMP/m2.tar.gz" "$CRC_OFF" '\000'
else
  patch_byte "$TMP/m2.tar.gz" "$CRC_OFF" '\377'
fi
if gzip -t "$TMP/m2.tar.gz" >/dev/null 2>&1; then
  fail "Mutant 2 (corrupt gzip CRC32) was NOT caught"
fi
printf 'PASS: Mutant 2 caught (corrupt gzip CRC32 rejected by gzip -t)\n'

# Mutant 3: Corrupt gzip ISIZE trailer
cp "$TMP/run1.tar.gz" "$TMP/m3.tar.gz"
ISZ_OFF=$((GZ_SZ - 4))
CUR_ISZ=$(hex_slice "$TMP/m3.tar.gz" "$ISZ_OFF" 1)
if [ "$CUR_ISZ" = "aa" ]; then
  patch_byte "$TMP/m3.tar.gz" "$ISZ_OFF" '\125'
else
  patch_byte "$TMP/m3.tar.gz" "$ISZ_OFF" '\252'
fi
if gzip -t "$TMP/m3.tar.gz" >/dev/null 2>&1; then
  fail "Mutant 3 (corrupt gzip ISIZE) was NOT caught"
fi
printf 'PASS: Mutant 3 caught (corrupt gzip ISIZE rejected by gzip -t)\n'

# Mutant 4: Bad gzip magic
cp "$TMP/run1.tar.gz" "$TMP/m4.tar.gz"
patch_byte "$TMP/m4.tar.gz" 0 '\036'
if gzip -t "$TMP/m4.tar.gz" >/dev/null 2>&1; then
  fail "Mutant 4 (bad gzip magic) was NOT caught"
fi
printf 'PASS: Mutant 4 caught (bad gzip magic rejected by gzip -t)\n'

# Mutant 5: Wrong file mode (bin-exec emitted with 0644 instead of 0755)
"$TMP/test_a64" badmode > "$TMP/m5.tar.gz" || fail "badmode emit failed"
mkdir -p "$TMP/ext_m5"
tar -xzf "$TMP/m5.tar.gz" -C "$TMP/ext_m5" || fail "badmode tar -xzf failed"
M5_MODE=$(stat -c %a "$TMP/ext_m5/demo-pkg/bin-exec" 2>/dev/null || stat -f %Lp "$TMP/ext_m5/demo-pkg/bin-exec")
if [ "$M5_MODE" = "755" ]; then
  fail "Mutant 5 (wrong file mode 0644 vs 0755) was NOT caught"
fi
printf 'PASS: Mutant 5 caught (wrong file mode detected: got %s != 755)\n' "$M5_MODE"

# Mutant 6: Non-zero mtime in ustar header
cp "$TMP/run1.tar" "$TMP/m6.tar"
patch_byte "$TMP/m6.tar" 146 '\061'
M6_MTIME=$(hex_slice "$TMP/m6.tar" 136 12)
if [ "$M6_MTIME" = "303030303030303030303000" ]; then
  fail "Mutant 6 (non-zero mtime) was NOT caught"
fi
printf 'PASS: Mutant 6 caught (non-zero ustar mtime detected)\n'

printf 'ALL TARBALL_LIB TESTS PASSED (6/6 mutants caught)\n'
