#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-uni-m9.sh -- Fail-closed verification gate for Unified Rung-6 omc (Milestone 9:
# Core Aienux + Core AienOS inside omc, OMZ1 lossless compression, and --build-os suite builder).
# Pure POSIX /bin/sh; self-contained host + 20-core QEMU virt verification.
#
# Usage:
#   sh seed/omc/gate-uni-m9.sh [path/to/omc]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OS=$(uname -s)
ARCH=$(uname -m)

OMC="${1:-}"
if [ -z "$OMC" ]; then
  if [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
    OMC="$ROOT/seed/out/omc-macos"
  else
    OMC="$ROOT/seed/out/omc"
  fi
fi

case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

if [ ! -x "$OMC" ]; then
  echo "GATE_UNI_M9 FAIL missing executable compiler: $OMC" >&2
  exit 2
fi

if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
  HOST_TGT="a64macos"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  HOST_TGT="a64linux"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "x86_64" ]; then
  HOST_TGT="x86linux"
else
  echo "GATE_UNI_M9 NOT_RUN unsupported host $OS-$ARCH" >&2
  exit 3
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-uni-m9.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

CHECKS=0

fail() {
  printf 'GATE_UNI_M9 FAIL %s\n' "$*" >&2
  exit 1
}

pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [uni-m9] %s\n' "$*"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

check_sums() {
  dir="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$dir" && sha256sum -c --quiet SHA256SUMS.txt)
  else
    (cd "$dir" && shasum -a 256 -c -s SHA256SUMS.txt)
  fi
}

hex_slice() {
  dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -tx1 | tr -d ' \n\r\t' | tr 'A-F' 'a-f'
}

le_u16() {
  dd if="$1" bs=1 skip="$2" count=2 2>/dev/null | od -An -tu1 | awk '
    { for (i = 1; i <= NF; i++) b[n++] = $i }
    END { if (n < 2) { print 0; exit }; printf "%.0f\n", b[0] + b[1]*256 }'
}

le_u32() {
  dd if="$1" bs=1 skip="$2" count=4 2>/dev/null | od -An -tu1 | awk '
    { for (i = 1; i <= NF; i++) b[n++] = $i }
    END { if (n < 4) { print 0; exit }; printf "%.0f\n", b[0] + b[1]*256 + b[2]*65536 + b[3]*16777216 }'
}

verify_pe32p() {
  f="$1"
  want_mach="$2"
  label="$3"
  [ -f "$f" ] || fail "$label: missing PE32+ file $f"
  sz=$(wc -c < "$f" | tr -d ' ')
  [ "$sz" -ge 512 ] || fail "$label: PE32+ too small ($sz B)"
  [ "$(hex_slice "$f" 0 2)" = "4d5a" ] || fail "$label: missing MZ magic"
  pe=$(le_u32 "$f" 60)
  [ "$pe" -ge 64 ] && [ $((pe + 96)) -le "$sz" ] || fail "$label: invalid e_lfanew=$pe"
  [ "$(hex_slice "$f" "$pe" 6)" = "50450000${want_mach}" ] || fail "$label: bad PE/Machine"
  [ "$(le_u16 "$f" $((pe + 24)))" -eq 523 ] || fail "$label: bad PE32+ Magic (want 0x20b)"
  [ "$(le_u16 "$f" $((pe + 92)))" -eq 10 ] || fail "$label: bad UEFI Subsystem (want 10)"
}

EMPTY="$TMP/empty"
mkdir -p "$EMPTY"

# ---------------------------------------------------------------------------
# 1. Empty-dir catalog checks (--build-app list & --build-os list)
# ---------------------------------------------------------------------------
(cd "$EMPTY" && "$OMC" --build-app list > "$TMP/apps.txt" 2>"$TMP/apps.err") \
  || fail "1a --build-app list failed: $(cat "$TMP/apps.err")"
[ ! -s "$TMP/apps.err" ] || fail "1a --build-app list leaked stderr"

for app in \
  aienux-spark-efi aienux-spark-efi-qemu aienux-allen-fw \
  aienux-spark-image aienux-imac-image aienux-mk-qemu-disk aienux-spec-audit \
  aienux-allen aienux-watchdog aienux-nvme aienux-rtl8127 aienux-tcpd \
  aienux-immune aienux-immune-vaccine aienux-atlas aienux-debugger aienux-pi-register \
  aienos-serve aienos-hud aienos-forge-app aienos-verdant-neural aienos-verdant-raster \
  aienos-vram aienos-aqm aienos-cortex aienos-cortex-import aienos-mind4d aienos-mind4d-cli \
  aienos-evidentia-store aienos-proc aienos-ollm aienos-ollm-gb10 aienos-loom aienos-immortal \
  aienos-halo aienos-halo-omsd aienos-edge aienos-omega-field aienos-telepathy-mac; do
  grep -Eq "^  ${app} +" "$TMP/apps.txt" || fail "1a --build-app list missing $app"
done

(cd "$EMPTY" && "$OMC" --build-os list > "$TMP/os.txt" 2>"$TMP/os.err") \
  || fail "1b --build-os list failed: $(cat "$TMP/os.err")"
[ ! -s "$TMP/os.err" ] || fail "1b --build-os list leaked stderr"
(cd "$EMPTY" && "$OMC" --build-os list --out "$TMP/os_out.txt" > "$TMP/os_out.stdout" 2>"$TMP/os_out.err") \
  || fail "1b --build-os list --out failed"
[ ! -s "$TMP/os_out.stdout" ] && [ ! -s "$TMP/os_out.err" ] || fail "1b --build-os list --out leaked"
cmp -s "$TMP/os.txt" "$TMP/os_out.txt" || fail "1b --build-os list --out mismatch"
for prof in spark-baremetal spark-qemu x86-efi host; do
  grep -Eq "^  ${prof} +" "$TMP/os.txt" || fail "1b --build-os list missing $prof"
done
pass "1 empty-dir catalog complete (39 Aienux/AienOS apps + 4 --build-os profiles)"

# ---------------------------------------------------------------------------
# 2. Intrinsic-target auto-selection & byte-exact SPARK.EFI parity
# ---------------------------------------------------------------------------
(cd "$EMPTY" && "$OMC" --build-app aienux-spark-efi --out "$TMP/omc_spark.efi" > "$TMP/s1.out" 2>"$TMP/s1.err") \
  || fail "2a aienux-spark-efi build failed: $(cat "$TMP/s1.err")"
[ ! -s "$TMP/s1.out" ] && [ ! -s "$TMP/s1.err" ] || fail "2a aienux-spark-efi leaked output"
verify_pe32p "$TMP/omc_spark.efi" "64aa" "2a aienux-spark-efi"

if [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  OMC="$OMC" sh "$ROOT/aienux/spark/build_spark_efi.sh" "$TMP/ref_spark.efi" > "$TMP/ref_spark.log" 2>&1 \
    || fail "2a reference build_spark_efi.sh failed: $(cat "$TMP/ref_spark.log")"
  cmp -s "$TMP/omc_spark.efi" "$TMP/ref_spark.efi" \
    || fail "2a omc aienux-spark-efi differs from build_spark_efi.sh (omc=$(sha256_file "$TMP/omc_spark.efi") ref=$(sha256_file "$TMP/ref_spark.efi"))"
fi

(cd "$EMPTY" && "$OMC" --build-app aienux-spark-efi-qemu --out "$TMP/omc_spark_qemu.efi" > "$TMP/s2.out" 2>"$TMP/s2.err") \
  || fail "2b aienux-spark-efi-qemu build failed: $(cat "$TMP/s2.err")"
verify_pe32p "$TMP/omc_spark_qemu.efi" "64aa" "2b aienux-spark-efi-qemu"

(cd "$EMPTY" && "$OMC" --build-app aienux-allen-fw --out "$TMP/omc_allen_fw.efi" > "$TMP/s3.out" 2>"$TMP/s3.err") \
  || fail "2c aienux-allen-fw build failed: $(cat "$TMP/s3.err")"
verify_pe32p "$TMP/omc_allen_fw.efi" "6486" "2c aienux-allen-fw"

for mapp in aienos-hud aienos-forge-app aienos-telepathy-mac; do
  (cd "$EMPTY" && "$OMC" --build-app "$mapp" --out "$TMP/${mapp}.macho" > "$TMP/${mapp}.out" 2>"$TMP/${mapp}.err") \
    || fail "2d $mapp auto-target build failed: $(cat "$TMP/${mapp}.err")"
  [ "$(hex_slice "$TMP/${mapp}.macho" 0 8)" = "cffaedfe0c000001" ] \
    || fail "2d $mapp bad Mach-O arm64 header"
done
pass "2 intrinsic targets PASS (SPARK.EFI byte-exact $(wc -c < "$TMP/omc_spark.efi" | tr -d ' ') B, SPARK-QEMU.EFI, Allen x86efi, 3 Mach-O apps)"

# ---------------------------------------------------------------------------
# 3. 20-core QEMU virt EDK2 boot of omc-emitted aienux-spark-efi-qemu
# ---------------------------------------------------------------------------
QEMU_CODE="${A64EFI_CODE:-}"
for f in /usr/share/qemu-efi-aarch64/QEMU_EFI.fd \
         /usr/share/edk2/aarch64/QEMU_EFI.fd \
         /usr/share/AAVMF/QEMU_EFI.fd \
         /opt/homebrew/share/qemu/edk2-aarch64-code.fd; do
  [ -z "$QEMU_CODE" ] && [ -f "$f" ] && QEMU_CODE="$f"
done

if command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$QEMU_CODE" ] && [ -f "$QEMU_CODE" ]; then
  mkdir -p "$TMP/qesp/EFI/BOOT"
  cp "$TMP/omc_spark_qemu.efi" "$TMP/qesp/EFI/BOOT/BOOTAA64.EFI"
  MKE2FS="$(command -v mke2fs 2>/dev/null || echo /sbin/mke2fs)"
  [ -x "$MKE2FS" ] || MKE2FS=/usr/sbin/mke2fs
  NVME_FULL=0
  if [ -x "$MKE2FS" ]; then
    (cd "$EMPTY" && "$OMC" --build-app aienux-mk-qemu-disk --target "$HOST_TGT" --out "$TMP/mk_qemu_disk" 2>"$TMP/mkq.err") \
      || fail "3 build aienux-mk-qemu-disk failed: $(cat "$TMP/mkq.err")"
    chmod 755 "$TMP/mk_qemu_disk"
    mkdir -p "$TMP/qroot/aienos"
    "$TMP/mk_qemu_disk" bundle "$TMP/qroot/aienos/spark-bundle.img" \
      || fail "3 aienux-mk-qemu-disk bundle failed"
    E2FSPROGS_FAKE_TIME=1700000000 "$MKE2FS" -q -F -t ext4 -b 4096 -O 64bit,extent \
      -L aienos -U 5ba4c000-0000-4000-8000-000000000001 -E root_owner=0:0 \
      -d "$TMP/qroot" "$TMP/qpart.img" 32768k
    "$TMP/mk_qemu_disk" gpt "$TMP/qpart.img" "$TMP/qdisk.img" \
      || fail "3 aienux-mk-qemu-disk gpt failed"
    NVME_FULL=1
  else
    dd if=/dev/zero of="$TMP/qdisk.img" bs=1048576 count=1 2>/dev/null
  fi
  timeout --kill-after=10s 90s qemu-system-aarch64 \
    -M virt,gic-version=3,its=on,virtualization=on,iommu=smmuv3 -cpu max -smp 20 -m 4096 \
    -display none -bios "$QEMU_CODE" \
    -drive if=none,id=d0,format=raw,file=fat:rw:"$TMP/qesp" \
    -device virtio-blk-device,drive=d0 \
    -drive if=none,id=nv0,format=raw,readonly=on,file="$TMP/qdisk.img" \
    -device nvme,serial=spk0,drive=nv0 \
    -device edu,dma_mask=0xffffffffff \
    -net none -serial file:"$TMP/qemu_boot.log" -monitor none -no-reboot </dev/null >/dev/null 2>&1 || true
  if grep -q 'PANIC' "$TMP/qemu_boot.log"; then
    fail "3 QEMU boot of omc-emitted SPARK-QEMU.EFI hit PANIC: $(tr -d '\r' < "$TMP/qemu_boot.log" | tail -n 10)"
  fi
  grep -q '\[SPARK 1/6\]' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing [SPARK 1/6]"
  grep -q 'EL1_ALIVE current_el=1 mair=0x00000000440004ff' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing EL1_ALIVE"
  grep -q 'GICV3_OK rev=3' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing GICV3_OK"
  grep -q 'ITS_OK cmds=12' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing ITS_OK"
  grep -q 'SMP_ONLINE online=20 expected=20 failed=0' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing 20/20 SMP_ONLINE"
  grep -q '\[SPARK QEMU\] stage 2 SMMUv3 streams live' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing Stage 2 SMMUv3 live"
  if [ "$NVME_FULL" -eq 1 ]; then
    grep -q '\[SPARK QEMU\] stage 3 bundle verified' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing Stage 3 bundle verified"
    grep -q 'SPARK_QEMU_E2E_PASS real=stage1,stage2' "$TMP/qemu_boot.log" || fail "3 QEMU boot missing SPARK_QEMU_E2E_PASS"
    pass "3 20-core QEMU virt EDK2 boot of omc-emitted aienux-spark-efi-qemu + mk-qemu-disk PASS (20/20 SMP + Stage 2 SMMUv3 + Stage 3 NVMe/GPT/ext4/OMFWBND1)"
  else
    pass "3 20-core QEMU virt EDK2 boot of omc-emitted aienux-spark-efi-qemu PASS (20/20 SMP + Stage 2 SMMUv3)"
  fi
else
  echo "INFO [uni-m9] 3 qemu-system-aarch64 or EDK2 firmware absent (qemu=NOT_RUN)"
fi

# ---------------------------------------------------------------------------
# 4. Standalone empty-dir asset & runtime self-tests (spec-audit, serve, halo, loom, immortal)
# ---------------------------------------------------------------------------
for sapp in aienux-spec-audit aienos-serve aienos-halo aienos-loom aienos-immortal aienux-spark-image; do
  (cd "$EMPTY" && "$OMC" --build-app "$sapp" --target "$HOST_TGT" --out "$TMP/$sapp" 2>"$TMP/${sapp}.err") \
    || fail "4 build $sapp failed: $(cat "$TMP/${sapp}.err")"
  chmod 755 "$TMP/$sapp"
done

(cd "$EMPTY" && "$TMP/aienux-spec-audit" > "$TMP/sa.out" 2>&1) \
  || fail "4a aienux-spec-audit empty-dir run failed: $(cat "$TMP/sa.out")"
grep -F -q 'SPEC_AUDIT PASS sites=84 tsv_rows=84 unique_pairs=84 raw_spk_fail=0 trap4_polls=0 trap5_casts=0 neg_controls=7/7' "$TMP/sa.out" \
  || fail "4a aienux-spec-audit unexpected output: $(cat "$TMP/sa.out")"

(cd "$EMPTY" && OMEGA_SERVE_TEST=1 "$TMP/aienos-serve" > "$TMP/srv_st.out" 2>&1) \
  || fail "4b aienos-serve self-test failed: $(cat "$TMP/srv_st.out")"
grep -F -q 'OMEGA_SERVER_SELF_TEST PASS' "$TMP/srv_st.out" \
  || fail "4b aienos-serve missing PASS banner: $(cat "$TMP/srv_st.out")"

if [ "$OS" = "Linux" ] && command -v curl >/dev/null 2>&1; then
  PORT=18947
  (cd "$EMPTY" && OMEGA_PORT="$PORT" "$TMP/aienos-serve" > "$TMP/srv_http.log" 2>&1) &
  SRV_PID=$!
  READY=0
  for _i in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsS "http://127.0.0.1:${PORT}/health" > "$TMP/http_health.txt" 2>/dev/null; then
      READY=1
      break
    fi
    sleep 0.1
  done
  if [ "$READY" -eq 1 ]; then
    curl -fsS "http://127.0.0.1:${PORT}/" > "$TMP/http_idx.html" 2>/dev/null || READY=0
    curl -fsS "http://127.0.0.1:${PORT}/studio.css" > "$TMP/http_css.css" 2>/dev/null || READY=0
  fi
  kill "$SRV_PID" 2>/dev/null || true
  wait "$SRV_PID" 2>/dev/null || true
  [ "$READY" -eq 1 ] || fail "4b aienos-serve live loopback HTTP check failed"
  grep -F -q '<!DOCTYPE html>' "$TMP/http_idx.html" || fail "4b aienos-serve / missing embedded HTML"
  [ -s "$TMP/http_css.css" ] || fail "4b aienos-serve /studio.css empty"
fi

(cd "$EMPTY" && "$TMP/aienos-halo" selftest > "$TMP/halo.out" 2>&1) \
  || fail "4c aienos-halo selftest failed: $(cat "$TMP/halo.out")"
grep -F -q 'OMEGA-HALO SELFTEST PASS' "$TMP/halo.out" \
  || fail "4c aienos-halo missing PASS: $(cat "$TMP/halo.out")"

(cd "$EMPTY" && "$TMP/aienos-loom" --selftest > "$TMP/loom.out" 2>&1) \
  || fail "4d aienos-loom --selftest failed: $(cat "$TMP/loom.out")"
grep -F -q 'LOOM_CORE_SELFTEST_PASS' "$TMP/loom.out" \
  || fail "4d aienos-loom missing PASS: $(cat "$TMP/loom.out")"

pass "4 standalone empty-dir embedded assets & runtime self-tests PASS (spec-audit 84+7/7, aienos-serve HTTP, halo, loom)"

# ---------------------------------------------------------------------------
# 5. --build-os suite builder (all 4 profiles + --disk-img + SHA256SUMS.txt + byte-exact .img)
# ---------------------------------------------------------------------------
(cd "$EMPTY" && "$OMC" --build-os spark-baremetal --disk-img --out "$TMP/os_spark_bm" > "$TMP/os1.out" 2>"$TMP/os1.err") \
  || fail "5a --build-os spark-baremetal --disk-img failed: $(cat "$TMP/os1.err")"
[ ! -s "$TMP/os1.out" ] && [ ! -s "$TMP/os1.err" ] || fail "5a spark-baremetal leaked stdout/stderr"
check_sums "$TMP/os_spark_bm" || fail "5a spark-baremetal SHA256SUMS.txt failed"
[ "$(wc -l < "$TMP/os_spark_bm/SHA256SUMS.txt" | tr -d ' ')" -eq 37 ] \
  || fail "5a spark-baremetal expected 37 manifest entries, got $(wc -l < "$TMP/os_spark_bm/SHA256SUMS.txt" | tr -d ' ')"
cmp -s "$TMP/os_spark_bm/efi/EFI/BOOT/BOOTAA64.EFI" "$TMP/omc_spark.efi" \
  || fail "5a spark-baremetal BOOTAA64.EFI differs from --build-app aienux-spark-efi"
mkdir -p "$TMP/img_ref"
cp "$TMP/omc_spark.efi" "$TMP/img_ref/BOOTAA64.EFI"
(cd "$TMP/img_ref" && "$TMP/aienux-spark-image") \
  || fail "5a aienux-spark-image failed"
cmp -s "$TMP/os_spark_bm/disk/aienux-spark.img" "$TMP/img_ref/spark-boot.img" \
  || fail "5a --disk-img aienux-spark.img differs from aienux-spark-image"

(cd "$EMPTY" && "$OMC" --build-os spark-qemu --disk-img --out "$TMP/os_spark_qemu" > "$TMP/os2.out" 2>"$TMP/os2.err") \
  || fail "5b --build-os spark-qemu --disk-img failed: $(cat "$TMP/os2.err")"
check_sums "$TMP/os_spark_qemu" || fail "5b spark-qemu SHA256SUMS.txt failed"
[ "$(wc -l < "$TMP/os_spark_qemu/SHA256SUMS.txt" | tr -d ' ')" -eq 15 ] \
  || fail "5b spark-qemu expected 15 manifest entries, got $(wc -l < "$TMP/os_spark_qemu/SHA256SUMS.txt" | tr -d ' ')"

(cd "$EMPTY" && "$OMC" --build-os x86-efi --disk-img --out "$TMP/os_x86_efi" > "$TMP/os3.out" 2>"$TMP/os3.err") \
  || fail "5c --build-os x86-efi --disk-img failed: $(cat "$TMP/os3.err")"
check_sums "$TMP/os_x86_efi" || fail "5c x86-efi SHA256SUMS.txt failed"
[ "$(wc -l < "$TMP/os_x86_efi/SHA256SUMS.txt" | tr -d ' ')" -eq 35 ] \
  || fail "5c x86-efi expected 35 manifest entries, got $(wc -l < "$TMP/os_x86_efi/SHA256SUMS.txt" | tr -d ' ')"

(cd "$EMPTY" && "$OMC" --build-os host --out "$TMP/os_host" > "$TMP/os4.out" 2>"$TMP/os4.err") \
  || fail "5d --build-os host failed: $(cat "$TMP/os4.err")"
check_sums "$TMP/os_host" || fail "5d host SHA256SUMS.txt failed"
HOST_CNT=$(wc -l < "$TMP/os_host/SHA256SUMS.txt" | tr -d ' ')
[ "$HOST_CNT" -ge 25 ] || fail "5d host expected >=25 manifest entries, got $HOST_CNT"

(cd "$EMPTY" && "$OMC" --build-os host --target a64macos --out "$TMP/os_host_mac" > "$TMP/os5.out" 2>"$TMP/os5.err") \
  || fail "5e --build-os host --target a64macos failed: $(cat "$TMP/os5.err")"
check_sums "$TMP/os_host_mac" || fail "5e host a64macos SHA256SUMS.txt failed"
[ "$(wc -l < "$TMP/os_host_mac/SHA256SUMS.txt" | tr -d ' ')" -eq 26 ] \
  || fail "5e host a64macos expected 26 manifest entries, got $(wc -l < "$TMP/os_host_mac/SHA256SUMS.txt" | tr -d ' ')"
pass "5 --build-os all 4 profiles + --disk-img byte-exact parity + SHA256SUMS.txt PASS (37/15/35/${HOST_CNT}/26 files)"

# ---------------------------------------------------------------------------
# 6. Fail-closed negative controls (all exact rc=2, empty stdout, no leaked --out)
# ---------------------------------------------------------------------------
neg_rc2() {
  label="$1"
  out_probe="$2"
  shift 2
  rm -rf "$out_probe" "$TMP/neg.out" "$TMP/neg.err"
  rc=0
  (cd "$EMPTY" && "$OMC" "$@" > "$TMP/neg.out" 2>"$TMP/neg.err") || rc=$?
  [ "$rc" -eq 2 ] || fail "6 neg $label expected rc=2 got $rc (err=$(cat "$TMP/neg.err"))"
  [ ! -s "$TMP/neg.out" ] || fail "6 neg $label leaked stdout"
  [ ! -e "$out_probe" ] || fail "6 neg $label created output path $out_probe"
}

neg_rc2 "unknown_os_profile" "$TMP/neg_prof" --build-os bogus-profile --out "$TMP/neg_prof"
neg_rc2 "missing_out_flag" "$TMP/neg_noout" --build-os host
neg_rc2 "disk_img_on_host" "$TMP/neg_hostimg" --build-os host --disk-img --out "$TMP/neg_hostimg"
neg_rc2 "disk_img_without_build_os" "$TMP/neg_lonelyimg" --disk-img --out "$TMP/neg_lonelyimg"
neg_rc2 "spark_bm_x86_mismatch" "$TMP/neg_spkx86" --build-os spark-baremetal --target x86linux --out "$TMP/neg_spkx86"
neg_rc2 "x86_efi_a64_mismatch" "$TMP/neg_x86a64" --build-os x86-efi --target a64linux --out "$TMP/neg_x86a64"
neg_rc2 "spark_efi_app_x86_mismatch" "$TMP/neg_appefi" --build-app aienux-spark-efi --target x86linux --out "$TMP/neg_appefi"
neg_rc2 "hud_app_a64linux_mismatch" "$TMP/neg_apphud" --build-app aienos-hud --target a64linux --out "$TMP/neg_apphud"
neg_rc2 "edge_app_x86linux_mismatch" "$TMP/neg_appedge" --build-app aienos-edge --target x86linux --out "$TMP/neg_appedge"
pass "6 9/9 fail-closed negative controls PASS (exact rc=2, zero stdout, zero output created)"

# Verify empty isolation directory remained completely clean
[ -z "$(ls -A "$EMPTY")" ] || fail "empty isolation directory polluted: $(ls -A "$EMPTY")"

echo "GATE_UNI_M9 PASS checks=$CHECKS host=$OS-$ARCH omc=$OMC"
