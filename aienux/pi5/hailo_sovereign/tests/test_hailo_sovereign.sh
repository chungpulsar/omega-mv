#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Full qualification gate for Sovereign Pure-OM-2 Hailo-8/8L & Hailo-10H (8 GiB RAM) stack:
#  1. omega-inspector scan --strict on all 3 Pure-OM-2 units
#  2. Fail-closed specs/hailo_regs.tsv -> hailo_vdma.om register audit
#  3. Track 1 Mode A binary build (a64linux + x86linux), dit=0 check, --selftest, doctor, live OMML01 join
#  4. Track 2B Bare-Metal Aienux HAILO_SOVEREIGN.EFI 2x bit-exact build + dit=0/svc0=0/icc=0/ich=0 audit
#  5. QEMU AArch64 EDK2/AAVMF UEFI boot verification (PCI enumeration + ATR/VDMA + OMML01 MAC tamper)
#  6. Rule 24 Mutation Self-Check (6 deliberate mutants, all must be caught)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
OMC="${OMC:-$ROOT/seed/out/omc}"
HS="$ROOT/aienux/pi5/hailo_sovereign"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/hailo-sov.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

echo "[1/6] omega-inspector scan --strict"
for f in "$HS/src/hailo_vdma.om" "$HS/src/hailo_mode_a.om" "$HS/src/hailo_efi_mmio.om"; do
  out="$(omega-inspector scan --strict "$f")"
  echo "  $(basename "$f"): $out"
  echo "$out" | grep -q '"verdict":"CLEAN"'
done

echo "[2/6] specs/hailo_regs.tsv fail-closed register audit"
checked=0
while IFS=$'\t' read -r name hex dec scope desc; do
  [[ -z "$name" || "$name" == \#* || "$name" == "name" ]] && continue
  want_dec=$((hex))
  if [[ "$want_dec" != "$dec" ]]; then
    echo "FAIL: spec table mismatch $name hex=$hex ($want_dec) != dec=$dec" >&2
    exit 1
  fi
  if ! grep -Eq "^const[[:space:]]+${name}[[:space:]]+ulong[[:space:]]+${dec}$" "$HS/src/hailo_vdma.om"; then
    echo "FAIL: hailo_vdma.om missing exact constant: const $name ulong $dec" >&2
    exit 1
  fi
  checked=$((checked + 1))
done < "$HS/specs/hailo_regs.tsv"
echo "  SPEC_AUDIT PASS: $checked/$checked register constants verified exact"

echo "[3/6] Track 1 Mode A build (a64linux + x86linux), dit=0, selftest, doctor"
{
  echo "om2"
  cat \
    "$ROOT/protocol/memlend/src/memlend_core.om" \
    "$ROOT/protocol/memlend/src/memlend_linux_rt.om" \
    "$HS/src/hailo_vdma.om" \
    "$HS/src/hailo_mode_a.om"
} > "$TMP/hailo_mode_a_all.om"

timeout 60s "$OMC" < "$TMP/hailo_mode_a_all.om" > "$TMP/hailo-sovereign"
chmod +x "$TMP/hailo-sovereign"
dit_cnt="$(objdump -d "$TMP/hailo-sovereign" 2>/dev/null | grep -iEc 'msr[[:space:]]+dit|s3_3_c4_c2_5' || true)"
if [[ "$dit_cnt" != "0" ]]; then
  echo "FAIL: a64linux binary contains FEAT_DIT ($dit_cnt)" >&2
  exit 1
fi
echo "  a64linux build OK ($(stat -c%s "$TMP/hailo-sovereign") B, dit=0)"

printf 'target x86linux\n' > "$TMP/hailo_mode_a_x86.om"
cat "$TMP/hailo_mode_a_all.om" >> "$TMP/hailo_mode_a_x86.om"
timeout 60s "$OMC" < "$TMP/hailo_mode_a_x86.om" > "$TMP/hailo-sovereign-x86"
file "$TMP/hailo-sovereign-x86" | grep -q "x86-64"
echo "  x86linux cross-build OK ($(stat -c%s "$TMP/hailo-sovereign-x86") B)"

self_out="$("$TMP/hailo-sovereign" --selftest)"
echo "  $self_out"
echo "$self_out" | grep -q "HAILO_SOVEREIGN_SELFTEST PASS"

doc_out="$("$TMP/hailo-sovereign" doctor)"
echo "  $doc_out"
echo "$doc_out" | grep -q "HAILO_MODE_A_DOCTOR tier="

if ss -tln 2>/dev/null | grep -q ':14318 '; then
  join_out="$("$TMP/hailo-sovereign" join 127.0.0.1 14318 127.0.0.1 14318 32768)"
  echo "  LIVE_SPARK_JOIN: $join_out"
  echo "$join_out" | grep -q "HAILO_MODE_A_JOIN PASS"
else
  echo "  LIVE_SPARK_JOIN: SKIPPED (no local :14318 listener)"
fi

echo "[4/6] Track 2B Bare-Metal Aienux HAILO_SOVEREIGN.EFI 2x bit-exact build & instruction audit"
{
  echo "target a64efi"
  echo "om2"
  cat \
    "$ROOT/seed/a64efi/efirt.om" \
    "$ROOT/protocol/memlend/src/memlend_core.om" \
    "$HS/src/hailo_vdma.om" \
    "$HS/src/hailo_efi_mmio.om"
} > "$TMP/hailo_efi_all.om"

timeout 60s "$OMC" < "$ROOT/aienux/pi5/dory2/m2/src/pi5_pe_gicv2.om" > "$TMP/pi5_pe_gicv2"
chmod +x "$TMP/pi5_pe_gicv2"

timeout 60s "$OMC" < "$TMP/hailo_efi_all.om" > "$TMP/HAILO_RAW_1.EFI"
timeout 60s "$OMC" < "$TMP/hailo_efi_all.om" > "$TMP/HAILO_RAW_2.EFI"
"$TMP/pi5_pe_gicv2" "$TMP/HAILO_RAW_1.EFI" "$TMP/HAILO_1.EFI"
"$TMP/pi5_pe_gicv2" "$TMP/HAILO_RAW_2.EFI" "$TMP/HAILO_2.EFI"
sha1="$(sha256sum "$TMP/HAILO_1.EFI" | awk '{print $1}')"
sha2="$(sha256sum "$TMP/HAILO_2.EFI" | awk '{print $1}')"
if [[ "$sha1" != "$sha2" ]]; then
  echo "FAIL: non-deterministic EFI build ($sha1 vs $sha2)" >&2
  exit 1
fi
objdump -d "$TMP/HAILO_1.EFI" > "$TMP/efi.dis"
efi_dit="$(grep -iEc 'msr[[:space:]]+dit|s3_3_c4_c2_5' "$TMP/efi.dis" || true)"
efi_svc="$(grep -iEc '[[:space:]]svc[[:space:]]+#0x0|[[:space:]]svc[[:space:]]+#0$' "$TMP/efi.dis" || true)"
efi_icc="$(grep -iEc 'icc_' "$TMP/efi.dis" || true)"
efi_ich="$(grep -iEc 'ich_' "$TMP/efi.dis" || true)"
echo "  HAILO_SOVEREIGN.EFI: $(stat -c%s "$TMP/HAILO_1.EFI") B sha256=$sha1 dit=$efi_dit svc0=$efi_svc icc=$efi_icc ich=$efi_ich"
if [[ "$efi_dit" != "0" || "$efi_svc" != "0" || "$efi_icc" != "0" || "$efi_ich" != "0" ]]; then
  echo "FAIL: forbidden instruction in HAILO_SOVEREIGN.EFI" >&2
  exit 1
fi

echo "[5/6] QEMU AArch64 UEFI Boot Verification (EMULATOR_VERIFIED)"
FW=""
for cand in /usr/share/qemu-efi-aarch64/QEMU_EFI.fd /usr/share/AAVMF/AAVMF_CODE.no-secboot.fd /usr/share/AAVMF/AAVMF_CODE.fd; do
  if [[ -r "$cand" ]]; then
    FW="$cand"
    break
  fi
done
if [[ -z "$FW" ]]; then
  echo "FAIL: no AArch64 UEFI firmware found" >&2
  exit 1
fi
mkdir -p "$TMP/esp/EFI/BOOT"
cp "$TMP/HAILO_1.EFI" "$TMP/esp/EFI/BOOT/BOOTAA64.EFI"
set +e
timeout -k 3 45s qemu-system-aarch64 \
  -M virt,gic-version=2 -cpu cortex-a76 -m 512 \
  -display none -monitor none -no-reboot \
  -bios "$FW" \
  -device virtio-blk-device,drive=d0 \
  -drive "if=none,id=d0,format=raw,readonly=on,file=fat:ro:$TMP/esp" \
  -serial "file:$TMP/qemu.log" \
  -net none \
  </dev/null >/dev/null 2>&1
qrc=$?
set -e
tr -d '\r' < "$TMP/qemu.log" | grep -E '\[AIENUX-HAILO-SOVEREIGN\]' || {
  echo "FAIL: QEMU log missing AIENUX-HAILO-SOVEREIGN output (rc=$qrc)" >&2
  tail -n 40 "$TMP/qemu.log" >&2
  exit 1
}
grep -q '\[AIENUX-HAILO-SOVEREIGN\] PCI_DEVICES=' "$TMP/qemu.log"
grep -q '\[AIENUX-HAILO-SOVEREIGN\] ATR_VDMA_RING_CHECK=PASS descs=3' "$TMP/qemu.log"
grep -q '\[AIENUX-HAILO-SOVEREIGN\] OMML01_MAC_TAMPER_CHECK=PASS' "$TMP/qemu.log"
grep -q '\[AIENUX-HAILO-SOVEREIGN\] GATE_PASS' "$TMP/qemu.log"
echo "  QEMU_UEFI_BOOT PASS (rc=$qrc)"

echo "[6/6] Rule 24 Mutation Self-Check (6 deliberate mutants)"
run_mutant() {
  local mname="$1"
  local sed_expr="$2"
  sed "$sed_expr" "$HS/src/hailo_vdma.om" > "$TMP/mut_${mname}.om"
  if diff -q "$HS/src/hailo_vdma.om" "$TMP/mut_${mname}.om" >/dev/null; then
    echo "FAIL: mutant $mname did not alter source" >&2
    exit 1
  fi
  {
    echo "om2"
    cat \
      "$ROOT/protocol/memlend/src/memlend_core.om" \
      "$ROOT/protocol/memlend/src/memlend_linux_rt.om" \
      "$TMP/mut_${mname}.om" \
      "$HS/src/hailo_mode_a.om"
  } > "$TMP/mut_${mname}_all.om"
  timeout 60s "$OMC" < "$TMP/mut_${mname}_all.om" > "$TMP/mut_${mname}.bin"
  chmod +x "$TMP/mut_${mname}.bin"
  if "$TMP/mut_${mname}.bin" --selftest >/dev/null 2>&1; then
    echo "FAIL: MUTANT SURVIVED: $mname" >&2
    exit 1
  fi
  echo "  MUTANT KILLED: $mname"
}

run_mutant "m1_pci_vid_bypass"       's/if ne vid HS_PCI_VID_HAILO/if eq vid 0/'
run_mutant "m2_atr_align_bypass"     's/if ne and trsl_addr 4095 0/if eq trsl_addr 1/'
run_mutant "m3_vdma_align_bypass"    's/ret eq and dma_addr 65535 0/ret true/'
run_mutant "m4_fw_magic_bypass"      's/if or eq want 0 ne mg want/if eq want 0/'
run_mutant "m5_hef_magic_bypass"     's/if ne mg HS_HEF_MAGIC/if eq mg 0/'
run_mutant "m6_h10h_dram_cap_bypass" 's/if or eq lend_mb 0 gt lend_mb avail_mb/if eq lend_mb 0/'

echo "ALL_HAILO_SOVEREIGN_GATES PASS (Effect: 100% 6/6 gates + 6/6 mutants killed)"
