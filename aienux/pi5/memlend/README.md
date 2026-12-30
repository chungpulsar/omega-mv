<!-- SPDX-License-Identifier: MIT -->
# Network memory lending on bare-metal Aienux

## What This Unlocks

The Pi boots `BOOTAA64.EFI` and can borrow a slab on Spark, read and write it, change one 64-bit word atomically, and give it back. It can also lend its own RAM to a MacBook or Spark. No Linux installation is required on the Pi. Applications use explicit OMML01 operations. This image provides neither OS swap nor transparent shared address space.

The Pi and the standalone Spark companion link the [same engine](../../memlend/engine.om), [borrower](../../memlend/borrow.om), [carrier](../../memlend/carrier.om) and [unchanged codec](../../../protocol/memlend/src/memlend_core.om). The [unit manifest](../../units.tsv) selects the platform defaults. The normal Spark boot application is unchanged. Both companions stay in UEFI Boot Services and use the firmware's first Ethernet SNP interface. A board needs a working SNP driver. This image does not drive RP1 MACB or RTL8127 registers directly.

## Build and verify

Run from this repository's root on AArch64 Linux with the worktree compiler, Omega Inspector, GNU coreutils, `file`, LLVM objdump, QEMU AArch64 and EDK2 installed. Set `BIOS` to a QEMU-compatible AArch64 firmware image if the standard `QEMU_EFI.fd` is elsewhere.

```sh
sh aienux/pi5/memlend/build-efi.sh
sh aienux/pi5/memlend/build-efi.sh build/memlend/SPARK.EFI spark
bash aienux/pi5/memlend/test_pi5_memlend.sh
TMPDIR="$PWD/build/memlend" timeout 120 bash protocol/memlend/tests/test_memlend.sh "$PWD/seed/out/omc"
```

Use the builder's final files under `build/memlend/`. Raw compiler output still includes the GICv3 stubs. The builder applies [the Pi GICv2 converter](../dory2/m2/src/pi5_pe_gicv2.om), checks the PE32+ ARM64 header and disassembles the executable section. The test compares two builds per board, prints hashes and records serial logs under a new `check.*` directory. Its six mutants each have to compile and fail at the expected assertion. A compiler error, a hung guest or an unrelated crash fails the test.

## Configure the peers

The Pi has a built-in static `/24` address and first contacts the Spark companion's built-in address on port 14318 over TCP. The Spark companion starts as a lender. Set your own addresses in `\OMML.CFG` (next table). Start the lender first. Keep addresses unique. A Linux Spark running the existing server can take the Spark role instead. Specify `--port 14318` explicitly because its built-in default is 18860. The Linux server speaks TCP. Both EFI images accept UDP and TCP on 14318. A Mac on the same network can use the macOS OMML01 TCP runtime as a client.

The firmware reads `\OMML.CFG` from its own boot volume. A missing file or wrong size leaves networking off. Use a private, trusted test network. Traffic is unencrypted. The key is shared by all peers, stored in clear on the boot volume, and grants access to the whole lending service. Keep it out of version control. For a configured deployment, provision the same two 64-bit key words on all peers. The server accepts decimal `--key0` and `--key1` values. The stock CLI uses the codec defaults.

| File bytes | Meaning |
|---|---|
| 0 through 15 | Two little-endian 64-bit key words. A file of exactly 16 bytes uses the platform defaults. Two zero words select the public test key. |
| 16 through 19 | Optional local IPv4 address in network order |
| 20 through 23 | Optional peer IPv4 address in network order |
| 24 through 25 | Optional peer TCP or UDP port in network order |
| 26 | 0 for lender only, 1 to borrow over TCP, 2 to borrow over UDP |

Supply the entire suffix or omit it. For example, a **disposable, isolated lab only** can use the following commands on Spark with the public test key. The Linux server also starts its separate WebDAV and NBD services. Keep these off shared networks.

```sh
mkdir -p build/memlend
head -c 16 /dev/zero > build/memlend/OMML.CFG
cat si/directives/om2.om protocol/memlend/src/memlend_core.om protocol/memlend/src/memlend_server.om |
  timeout 90 ./seed/out/omc > build/memlend/server
chmod +x build/memlend/server
build/memlend/server --mb 64 --port 14318
```

For the reverse direction, either `omc --build-app memlend-cli` or a source-built CLI can query the Pi after `LENDER READY`. Both the embedded and source Linux and Mac runtimes handle the packed Hailo STAT field and verify reply opcodes.

```sh
cat si/directives/om2.om protocol/memlend/src/memlend_core.om protocol/memlend/src/memlend_linux_rt.om protocol/memlend/src/memlend_cli.om |
  timeout 90 ./seed/out/omc > build/memlend/client
chmod +x build/memlend/client
build/memlend/client stat 192.0.2.20 14318   # example only: use your Pi's address
build/memlend/client bench 192.0.2.20 14318 1
```

## Stage an existing Pi 5 UEFI USB volume

These instructions are for a later hardware run. Use a separate FAT boot volume already prepared for Pi 5 UEFI. Retain its Pi firmware, UEFI and board configuration. The EFI application alone cannot initialize a blank Pi boot device.

1. Mount that volume, verify the device and mount path, and set `ESP` to its mounted root. Keep an offline copy of the current boot volume. The commands below refuse to replace a pre-existing boot program or configuration.
2. With your chosen 16-byte or 27-byte config at `build/memlend/OMML.CFG`, stage the files from the repository root on Linux.

```sh
(
  set -eu
  : "${ESP:?Set ESP to the verified Pi FAT mount point}"
  mountpoint -q -- "$ESP"
  test ! -e "$ESP/EFI/BOOT/BOOTAA64.EFI"
  test ! -e "$ESP/OMML.CFG"
  mkdir -p "$ESP/EFI/BOOT"
  cp build/memlend/BOOTAA64.EFI "$ESP/EFI/BOOT/BOOTAA64.EFI"
  cp build/memlend/OMML.CFG "$ESP/OMML.CFG"
  sync
  cmp build/memlend/BOOTAA64.EFI "$ESP/EFI/BOOT/BOOTAA64.EFI"
  cmp build/memlend/OMML.CFG "$ESP/OMML.CFG"
  umount -- "$ESP"
)
```

3. With the Pi powered off, connect Ethernet and the staged volume. Boot the removable UEFI entry. Look for the PCI summary, arena checks, SNP initialization, peer result and `LENDER READY`. Code 51 means configuration failed. Code 52 means SNP setup failed. A missing peer leaves local lending available.
4. Press a key to terminate lending. Outstanding handles become unusable. Check for `RAM erased and FreePages complete`. Restore the previous boot volume for rollback.

## Service and transport boundaries

- The [boot unit](../../memlend/boot.om) reserves 4,096 UEFI pages (16 MiB) and runs its checks before serving. The configured borrower registers with its peer, checks the directory, exercises one temporary remote lease, yields it and checks stale access. It then listens. To use another workload, call `bm_connect`, `bm_register`, `bm_request(op, sid, generation, offset, length, expect)` and `bm_disconnect` as in the borrower. PUT and GET data start at `Bwire[80]`. CAS uses an aligned byte offset, desired value in length and expected value in arg0, matching the Linux server.
- The arena supports 64 handles and the directory holds 16 peers. A single dispatcher owns RAM across UDP and the single TCP connection. This serializes CAS against all protocol access. Generations fence reused leases within a boot. Content-addressed slabs stay pinned until local shutdown. The service makes no persistent recovery or cross-boot replay guarantee.
- The [SNP adapter](../../memlend/snp.om) uses UEFI 2.10 §§7.2 and 24.1. The firmware owns a transmit buffer until GetStatus recycles it. The current AArch64 compiler passes zero for the optional seventh SNP parameter through its X6 argument shuffle. Recheck this ABI when changing compilers.
- TCP streams support 65,536 payload bytes across ring wrap. UDP uses one unfragmented IPv4 datagram with up to 1,392 payload bytes at MTU 1500. Aienux UDP peers use a signed, increasing request arg1 echoed in reply offset. The lender caches the most recent authenticated reply per endpoint for ten seconds. A five-second retry window avoids repeating a mutation after a dropped reply. Zero arg1 requests use the ordinary single-datagram path. A timeout can leave an operation's outcome unknown.
- PCI IDs `1e60:2864` and `1e60:45c4` report Hailo-8/8L and Hailo-10H respectively. The latter advertises 8,192 MiB of NPU memory as metadata only. Only the UEFI RAM arena backs leases. STAT carries packed metadata at byte 40, PEER_REG at byte 48. The PCI probe also reports RP1 `1de4:0001`.

## Verification scope

The [test](test_pi5_memlend.sh) prints the build identity and generates the evidence for each run. Keep the resulting log with the images being tested.

| Scope | Evidence on 2026-12-26 UTC |
|---|---|
| HOST_VERIFIED | Host engine, authenticated frames, stale reuse, overflow bounds, CAS mismatch, wrong PCI vendor, immutable content, duplicate requests, six mutation controls and deterministic PE builds. Mac arm64 code generation only. |
| EMULATOR_VERIFIED | QEMU Cortex-A76 with EDK2, virtual GOP, PCI, AllocatePages and virtio-net SNP. Separate Pi and Spark images exchange Ethernet frames over paired QEMU filters. A third run uses slirp TCP guest forwarding to the host server's frame handler with pipe I/O replacing socket I/O. |
| PI5_SILICON | NOT_RUN. Physical boot, firmware SNP, RP1 link and Hailo discovery need the board. |
| SPARK_SILICON and Mac hardware | NOT_RUN. No physical EFI or Mac run. |
| Original Linux loopback suite | PASS (`MEMLEND_TEST_SUITE_ALL_PASS`: 5/5 `omega-inspector --strict CLEAN`, OMML01 `349 MB/s`, WebDAV full lifecycle, NBD exact banner, `cas=PASS stale_gen=REJECTED ca_dedup=PASS`). |
| Physical Spark <-> MacBook LAN | PASS (`Verified on 2026-12-26`: Spark `32 GiB` pool on `:14318-14320`, native Apple Silicon Mach-O `~/memlend-mac` bench `cas=PASS stale_gen=REJECTED ca_dedup=PASS`, `~/SparkRAM` WebDAV mounted). |
