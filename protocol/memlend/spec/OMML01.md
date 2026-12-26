<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Omega Network Memory Lending Protocol (`OMML01`)

`OMML01` is the Pure Seeded Omega (`om2`) distributed memory-lending fabric built directly into the Omega compiler (`omc`) via `driver memlend` and `omc --build-app memlend-server|memlend-cli`.

## What It Unlocks

- **Any Omega program** can add `driver memlend` at the top of its `.om` file and allocate, read, write, atomically CAS, and yield multi-gigabyte remote RAM slabs across Linux AArch64 (DGX Spark, Raspberry Pi 5), Apple Silicon macOS (MacBook Mach-O, zero sudo), and Linux x86-64.
- **`memlend-server`** turns Spark's spare RAM (up to 64 GiB demand-paged anonymous RAM per instance via `mapnew`) into a three-protocol LAN memory lender:
  1. **`OMML01` native binary protocol (`:18860`)**: 80-byte little-endian header, 128-bit Goldilocks Poseidon2-E2M1 capability MACs, 64-bit FNV-1a payload integrity, monotonic lease generation fencing (`OMFE01` human-first yield), content-addressed immutable slab pinning (`CA_PUT`/`CA_GET`), peer directory (`PEER_REG`/`PEER_LIST`), and Hailo AI HAT+ PCIe tier discovery (`1e60:2864` Hailo-8/8L, `1e60:45c4` Hailo-10H 8 GiB).
  2. **Built-in WebDAV / HTTP RAM-Drive (`:18861`)**: Zero-sudo macOS mount via `/sbin/mount_webdav http://<spark>:18861/ ~/SparkRAM` plus live JSON `/_memlend/status`.
  3. **Built-in NBD Network Block Device (`:10809`)**: Standard Linux fixed-newstyle NBD export backed directly by the in-RAM slab so Raspberry Pi 5 Linux can mount transparent OS-level network RAM swap (`nbd-client <spark> 10809 /dev/nbd0 && mkswap /dev/nbd0 && swapon /dev/nbd0`).

## 80-Byte Wire Header (`OMML01`, Little-Endian)

| Offset | Bytes | Field | Description |
|---|---:|---|---|
| `0` | 6 | `magic` | ASCII `"OMML01"` |
| `6` | 2 | `version` | `1` (`u16` LE) |
| `8` | 2 | `op` | `1=STAT`, `2=ALLOC`, `3=PUT`, `4=GET`, `5=CAS`, `6=YIELD`, `7=PEER_REG`, `8=PEER_LIST`, `9=CA_PUT`, `10=CA_GET` |
| `10` | 2 | `status` | `0=OK`, `1=AUTH_DENY`, `2=STALE_GEN`, `3=OOM`, `4=BOUNDS`, `5=NOT_FOUND`, `6=CAS_MISMATCH`, `7=YIELDED`, `8=BAD_OP` |
| `12` | 4 | `flags` | bit 0 `REPLY`, bit 1 `IMMUTABLE_CA`, bit 2 `HAILO_TIER`, bit 3 `HUMAN_YIELD` |
| `16` | 8 | `slab_id` | Assigned slab handle (`1..64`) or content key |
| `24` | 8 | `gen` | Monotonic lease generation fence (stale generations fail closed with `STALE_GEN=2`) |
| `32` | 8 | `offset` | Byte offset inside slab, allocation size (`ALLOC`), or `expect` (`CAS`) |
| `40` | 8 | `length` | Frame payload byte length (`<= 65536`) or `want` (`CAS`) |
| `48` | 8 | `arg0` | Operation output/metadata (`total_bytes`, `prev_val`, `peer_ip_port`, etc.) |
| `56` | 8 | `arg1` | Operation output/metadata (`free_bytes`, `payload_fnv64`, `hailo_tier_mb`, etc.) |
| `64` | 16 | `cap_tag` | 128-bit Goldilocks Poseidon2-E2M1 capability MAC over `(key0, key1, hdr[0..64], payload_fnv64)` |

## Hailo AI HAT+ PCIe Tier Discovery

| PCIe Vendor:Device | Tier Code | Classification | Onboard NPU RAM |
|---|---:|---|---:|
| `1e60:2864` | `1` | `HAILO-8/8L` (Raspberry Pi AI HAT+) | On-chip SRAM (`0 MiB` host DRAM) |
| `1e60:45c4` | `2` | `HAILO-10H` (Raspberry Pi AI HAT+ 2) | `8192 MiB` LPDDR4X NPU RAM |
