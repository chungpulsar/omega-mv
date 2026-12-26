# Sovereign Pure-OM-2 Hailo-8/8L & Hailo-10H (8 GiB RAM) Stack

## What This Unlocks For You

This is the Raspberry Pi 5 AI HAT+ twin of our DGX Spark sovereign userspace driver strategy. Instead of depending on Hailo's Linux kernel module (`hailo_pci.ko`) or proprietary HailoRT daemon, every PCIe register offset, BAR0 Address Translation Register (ATR) window, BAR2 VDMA channel doorbell, 16-byte hardware VDMA descriptor ring, firmware header check, SoC mailbox packet, HEF container validator, and Hailo-10H `8 GiB` LPDDR4X memory-lending aperture planner is written in 100% Pure Seeded Omega (`.om`, `dit=0`, `SPDX-License-Identifier: MIT`).

## Honest Hardware & Firmware Boundary

| Layer | Sovereign Pure-OM-2 Coverage | Vendor Dependency |
| :--- | :--- | :--- |
| PCIe config & BAR0/BAR2/BAR4 discovery (`1e60:2864`, `1e60:45c4`, `1e60:43a2`, `1e60:26a2`) | 100% Pure-OM-2 (`hailo_vdma.om`, `hailo_efi_mmio.om`) | None |
| BAR0 ATR (`0x700+i*0x20`, 4 KiB sliding window) & host IRQ masks | 100% Pure-OM-2 (`hailo_vdma.om`) | None |
| BAR2 VDMA 32-channel `src`/`dest` doorbells & 64 KiB aligned 16 B descriptor rings | 100% Pure-OM-2 (`hailo_vdma.om`) | None |
| Hailo-10H `8 GiB` LPDDR4X lending aperture (`0x80300000+`, `768 MiB` boot reserve) | 100% Pure-OM-2 (`hs_plan_dram_lending`) | None |
| Firmware header validator (`H8`/`H10H`/`H15L`/`Mars`) & HEF v1-v3 parser | 100% Pure-OM-2 (`hs_fw_hdr_validate`, `hs_hef_validate`) | None |
| On-chip signed boot blobs (`hailo8_fw.bin`, `scu_fw.bin`, `hailo10h_fw.bin`) | Loaded over BAR0 ATR / BAR2 VDMA (same boundary as signed accelerator firmware) | Signed chip silicon ROM requires Hailo-signed firmware blob |

## Hardware Spec Provenance

Every constant in [`specs/hailo_regs.tsv`](specs/hailo_regs.tsv) (49 register/magic constants) was cross-checked against MIT-licensed upstream `hailo-ai/hailort-drivers` (`master` `59b5a8ca` and `hailo8` `5d9ce886`) and is enforced fail-closed by [`tests/test_hailo_sovereign.sh`](tests/test_hailo_sovereign.sh).

## Units

- [`src/hailo_vdma.om`](src/hailo_vdma.om): Target-independent Pure-OM-2 register/ATR/VDMA/firmware/HEF/DRAM engine (zero syscalls, `dit=0`, also embedded into `omc` as `driver hailo`).
- [`src/hailo_mode_a.om`](src/hailo_mode_a.om): Track 1 Zero-Reboot Linux CLI (`--selftest`, `doctor`, `join`) embedded into `omc` as `--build-app hailo-sovereign`.
- [`src/hailo_efi_mmio.om`](src/hailo_efi_mmio.om): Track 2B Bare-Metal Aienux UEFI (`target a64efi`, `dit=0`, `svc0=0`, `icc=0`, `ich=0`) PCIe + BAR0 MMIO + VDMA + `OMML01` self-qualifying image (`HAILO_SOVEREIGN.EFI`).

## Verification

```bash
./aienux/pi5/hailo_sovereign/tests/test_hailo_sovereign.sh
```

| Scope | Status | Evidence |
| :--- | :--- | :--- |
| `HOST_VERIFIED` (Spark ARM64 + x86-64 cross-build + 49/49 spec audit + 6/6 mutants killed + live Spark `:14318` join) | `HOST_VERIFIED` (`Verified on 2026-12-26`) | `test_hailo_sovereign.sh` |
| `EMULATOR_VERIFIED` (QEMU AArch64 Cortex-A76 EDK2/AAVMF UEFI boot of `HAILO_SOVEREIGN.EFI`, `dit=0 svc0=0 icc=0 ich=0`) | `EMULATOR_VERIFIED` (`Verified on 2026-12-26`) | `test_hailo_sovereign.sh` |
| `PI5_SILICON` (Physical Raspberry Pi 5 + Hailo-8/8L or Hailo-10H PCIe MMIO) | `NOT_RUN` | Pi 5 (`192.168.1.192`) is currently running bare-metal AienOS without remote SSH/SD flashing in this session |
