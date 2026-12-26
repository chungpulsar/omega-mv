# Mode A: Zero-Reboot Easy Memory Lending (Spark + MacBook + Hailo)

## What This Unlocks For You

Think of Mode A like plugging an external RAM bank into your MacBook Air and Raspberry Pi over your local network with one command and zero reboots. Your DGX Spark (`121 GiB` RAM) serves a `32 GiB` demand-paged memory pool over your LAN. Your MacBook mounts it as a native Finder folder (`~/SparkRAM`) and uses it directly from compiled Omega apps with no kernel extensions, no `sudo`, and no firmware edits.

| Machine | Role in Mode A | Reboot Required | Kernel / UEFI Changes | Live Command |
| :--- | :--- | :--- | :--- | :--- |
| DGX Spark (`192.168.1.108`) | Memory lender (`32 GiB` demand-paged pool on ports `14318-14320`) | No | None | `./memlend-easy.sh spark-start` |
| M2 MacBook Air (`192.168.1.193`) | Direct `OMML01` client + Finder WebDAV RAM drive (`~/SparkRAM`) | No | None | `./memlend-easy.sh mac-mount` |
| Linux / Hailo Host | Local Hailo-8/8L & Hailo-10H (`8 GiB` RAM) doctor + `OMML01` mesh join | No | None | `./memlend-easy.sh hailo-doctor` |

## Quick Start

```bash
# 1. Check live Spark pool, omega-router health, and local binaries
./protocol/memlend/mode_a/memlend-easy.sh status

# 2. Start or restart the 32 GiB demand-paged lender on Spark (ports 14318-14320)
./protocol/memlend/mode_a/memlend-easy.sh spark-start

# 3. Verify live LAN read/write, CAS, stale-generation rejection, and dedup from MacBook
./protocol/memlend/mode_a/memlend-easy.sh mac-bench 16

# 4. Mount Spark RAM drive on MacBook at ~/SparkRAM (zero sudo, built-in WebDAV)
./protocol/memlend/mode_a/memlend-easy.sh mac-mount

# 5. Probe local Hailo PCIe card and register into Spark OMML01 peer mesh
./protocol/memlend/mode_a/memlend-easy.sh hailo-doctor
./protocol/memlend/mode_a/memlend-easy.sh hailo-join 192.168.1.108 14318 192.168.1.192 14318 8192
```

## Protocol & Security Boundaries

- **Binary protocol (`14318/tcp`):** `OMML01` 80-byte little-endian frames authenticated with a 128-bit Goldilocks Poseidon2-E2M1 capability MAC and 64-bit FNV-1a payload integrity check.
- **WebDAV RAM drive (`14319/tcp`):** Native macOS `/sbin/mount_webdav` mounts `http://192.168.1.108:14319/` directly into `~/SparkRAM` with zero third-party drivers.
- **Linux NBD swap/block (`14320/tcp`):** Fixed-newstyle NBD handshake (`NBDMAGIC` + `IHAVEOPT`) for Linux clients when needed.
- **Network scope:** Uses Spark's sanctioned LAN mesh window (`14318-14320`) with scoped LAN-only firewall rules for MacBook (`192.168.1.193`) and Pi 5 (`192.168.1.192`).
- **Sovereign Track (Zero Manufacturer Dependency):** For bare-metal Aienux `BOOTAA64.EFI` on Pi 5 and sovereign PCIe BAR0/BAR2 Hailo-8/10H control without Linux or vendor runtime stacks, see [`aienux/pi5/hailo_sovereign/README.md`](../../../aienux/pi5/hailo_sovereign/README.md) and `aienux/memlend/`.
