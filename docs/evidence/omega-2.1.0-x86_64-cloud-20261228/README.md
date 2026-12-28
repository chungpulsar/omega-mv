<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Omega 2.1.0 (`v2.1.0`) Linux x86-64 Cloud VM Verification Receipt

**Verified on 2026-12-28 (UTC)** · [Machine-readable receipt](receipt.cdabe2b43bde45eecca4488687afef7d45d3b8713e6af42a153a20a6405a0663.json) · [Input digests](inputs.sha256) · [Check outputs](checks.txt) · [Checksums](SHA256SUMS.txt)

This receipt records native Linux x86-64 verification of the published Omega `v2.1.0` compiler (`omc-x86_64`) pulled from [drakestapleton/omega-mv release `v2.1.0`](https://github.com/drakestapleton/omega-mv/releases/tag/v2.1.0) on a virtualized KVM cloud host (`CLOUD_X86_VM` / `VIRTUAL`).

> **Scope and non-physical boundary:** This run executes x86-64 ELF64 binaries directly on a virtualized x86-64 KVM guest CPU without user-mode ISA emulation (`qemu-x86_64` is absent and unused). It is **`CLOUD_X86_VM` / `VIRTUAL`**, **not** bare-metal `PHYSICAL` hardware qualification, and it does **not** substitute for a bare-metal x86-64 host, a GitLab tag-pipeline `--capture linux-x86_64` launcher artifact, or physical GPU/NPU qualification. This PR is additions-only under `docs/evidence/` and leaves the frozen `v2.1.0` release files (`docs/releases/v2.1.0.md`, `si/release-2.1/SHA256SUMS.txt`, `si/release/CURRENT.tsv`, `README.md`) unmodified so `sha256sum -c si/release-2.1/SHA256SUMS.txt` stays `20/20 OK`.

## Candidate Identity & Checksum Verification

| Field | Value |
| --- | --- |
| Release URL | `https://github.com/drakestapleton/omega-mv/releases/tag/v2.1.0` |
| Annotated tag object | `8b7e9a4a1c1ed3273a86df4a0e18ca35b87111e1` (`v2.1.0`, published `2026-12-28T03:09:06Z`) |
| Target commit (`HEAD`) | `39892994061e82d1517ead0159bd6892e6dc3866` |
| Downloaded `omc-x86_64` | `13,528,196` B, SHA-256 `4c1254605bfaa87b101187375e3aa3365e5cc7d5243a711d95f9fe7d447e43d9` |
| Downloaded `SHA256SUMS.txt` | `1,871` B, SHA-256 `bf24cbc58c087525c8d18ff11c29b34119257838cacc8742638a29ae60a52a25` |
| Byte parity vs repo | `cmp` downloaded `omc-x86_64` vs `seed/out/omc-x86_64`: `0` (identical); `diff -u` downloaded `SHA256SUMS.txt` vs `si/release-2.1/SHA256SUMS.txt`: empty |
| Full manifest check | `sha256sum -c si/release-2.1/SHA256SUMS.txt`: `20/20 OK`; `sha256sum -c seed/out/omc-x86_64.sha256`: `OK` |
| ELF binary format | `ELF 64-bit LSB executable, x86-64, version 1 (SYSV), statically linked, no section header` (`ldd`: `not a dynamic executable`) |

## Actual Runtime Architecture

| Property | Observed Value |
| --- | --- |
| Classification | **`CLOUD_X86_VM` / `VIRTUAL`** (`cpu-only`, `host-only`; **not** `PHYSICAL`, **not** `EMULATED`) |
| `uname -a` | `Linux devbox 6.18.65 #1-DevBox SMP PREEMPT_DYNAMIC @1795419406 x86_64 x86_64 x86_64 GNU/Linux` |
| `uname -sm` | `Linux x86_64` |
| OS | `Ubuntu 24.04.5 LTS (Noble Numbat)` |
| CPU | `Intel(R) Xeon(R) CPU @ 2.30GHz` (CPU family `6`, Model `63`, Stepping `0`, 4 vCPUs, 1 socket) |
| Key CPU ISA flags | `sse4_1`, `sse4_2`, `avx`, `avx2`, `fma`, `aes`, `bmi1`, `bmi2`, `f16c`, `rdrand`, `hypervisor` (no AVX-512) |
| Virtualization | `systemd-detect-virt`: `kvm`; `lscpu`: `Hypervisor vendor: KVM`, `Virtualization type: full` |
| DMI | `sys_vendor=Cloud Hypervisor`, `product_name=cloud-hypervisor`, `bios_vendor=cloud-hypervisor` |
| Memory | `15 GiB` RAM, `8.0 GiB` swap |
| Emulators | `qemu-x86_64`: not installed; `qemu-system-x86_64`/OVMF: not installed |

## Verification Summary (`CLOUD_X86_VM` / `VIRTUAL`)

| Suite / Check | Verdict | Runtime Scope | Key Observed Evidence |
| --- | --- | --- | --- |
| Release checksums & MIT license | `PASS` | `CLOUD_X86_VM` | `sha256sum -c si/release-2.1/SHA256SUMS.txt` (`20/20 OK`), `seed/out/omc-x86_64.sha256` (`OK`), `sh si/harness/scripts/check-license.sh .` (`LICENSE PASS`, `610fb442...`) |
| `sh si/release/test_release_gate.sh --workload linux-x86_64 <omc-x86_64>` | `PASS` | `CLOUD_X86_VM` | `hello compile=0` (emitted ELF SHA-256 `6b0066ca0921d3875f1a2bf8d87fdfc3894e7926fddf47f7346712bee8f50c14`, exact `hello.stdout`), `PASS hello`; `err03_unknown_name compile=3`, `PASS err03_unknown_name` |
| `sh si/release/test_release_gate.sh --rust-stream-native <omc-x86_64>` | `PASS` | `CLOUD_X86_VM` | `RUST_STREAM_NATIVE PASS x86linux` (positive execution, mutated `rc=4`, syntax refusal `rc=61` with zero output file) |
| `sh si/release/test_release_gate.sh` | `PASS` | `CLOUD_X86_VM` | Executed natively via `seed/out/omc-x86_64`: `PASS MIT composition and header refusal controls`, `RELEASE_GOVERNANCE_GATE PASS version=2.1.0 checks=26`, `RELEASE_GOVERNANCE_SELFTEST PASS positive=1 mutants=35/35` |
| `sh seed/challenge/test-seed-x86.sh --skip-ovmf` | `PASS` | `CLOUD_X86_VM` | `SEED_X86 PASS scope=NATIVE_X86_64_VERIFIED host=Linux/x86_64 runner="native" only=all layout=monorepo pass=28 neg=5 efi_ovmf=NOT_RUN(skipped) wall=100s` — 328 B `seed0_x86_64.hex` W^X (`p_flags=5`, rejects RWX `p_flags=7`), self-reproduction, 3 historical challenges (`orig`, `guard16`, `v2.0.0`) + live `--tree .` cold bootstrap (`rel == abs`), bidirectional 3-host convergence (`omc` `6e485286...`, `omc-macos` `8b13549b...`, `omc-x86_64` `4c125460...`, PE32+ EFI `5e6e4ed7...`), and `5/5` isolated negative controls (`NC1..NC5`) |
| `sh seed/omc/gate-agent-v1.sh <omc-x86_64>` | `PASS` | `CLOUD_X86_VM` | `GATE_AGENT_V1 PASS checks=10 host=Linux-x86_64 binary_bytes=13528196 agent_bytes=2471 approx_tokens=618 latency_ms=5 keywords=242 topics=17+35 errors=53 sites=797` (incl. `5/5` negative-control classes) |
| `linux-x86_64-seed-verify` live workloads (`si/seed-challenge/test.om`, Crucible, `omgc-x86_64`, lessons, cross-arch refusal) | `PASS` | `CLOUD_X86_VM` | `SEED-CHALLENGE TEST SUITE PASS (27/27)`; AIEN Crucible `golden=3/3` (`4096`, `65536`, `262144`) + `mutants=7/7` caught; `omgc-x86_64` NVFP4 SASS `5,120` B (`aba576c8146501ec3948ddb1d1be3986a023ff7ddc947158f5cf1d41738ab71b`); lessons `hello` (`rc=0`, `Hello Humanity`), `arrays` (`rc=0`, `204 8 64`), `contracts_ok` (`rc=0`), `contract_requires` (`rc=109`), `err03_unknown_name` (`rc=3`); cross-arch refusal `sh seed/challenge/test-seed-a64.sh` (`rc=3`, `TEST_SEED_A64 NOT_RUN`) |
| Empty-directory standalone `omc-x86_64` apps, OS host profile, UNCOL, Blood, traps & refusals | `PASS` | `CLOUD_X86_VM` | `--build-app list` (`131` apps), `5/5` outside Open Humanity app refusals (`rc=2`), `--build-app sym --target a64linux` (`2,738,172` B, `6a883cd4...`) + `--target x86linux` refusal (`rc=2`), `--build-app atlas --target x86linux` (`61,197` B, `880c8fc0...`), `--build-os host --target x86linux` (`34/34` `SHA256SUMS.txt` OK), `--target wasm` (`107` B), `--target gfx1201` (`2,560` B, `79153f5f...`), `--build-app spark-bar0-ident` (`6,600` B, `911e48d4...`), `--arch-verify` (`PASS`), `9/9` native x86-64 runtime traps (`101..107`), `3/3` CLI refusals (`rc=2`), `3/3` Lean prover refusals (`rc=61`, zero-Lean host test), UNCOL 5-language `SEMANTIC_ID` + native execution parity (`c`/`rust`/`go`/`zig`/`dew` on `gcd` `rc=21` `93acfe6b...` and `mix` `rc=241` `d964ab09...`), Blood 0.0.22 positive (`rc=42`) + `.Net` capability sealing refusal (`rc=61`, `capability .Net is not granted in package.blood caps`), empty-dir clean (`entries=1`) |
| Native x86-64 128-bit SSE2 SIMD (`seed/omc/gate-simd.sh` without `qemu-x86_64`) | `PASS` | `CLOUD_X86_VM` | `GATE-SIMD PASS` (`18/18` positive, trap `103`, and compile-refusal cases natively on x86-64) |
| Native x86-64 256-bit AVX2/FMA3 SIMD (`seed/omc/gate-avx2.sh` without `qemu-x86_64`) | `FAIL` (objdump `vzeroupper`) / `PASS` (10/10 functional + traps) | `CLOUD_X86_VM` | All `10/10` functional, trap `103`, and compile-refusal cases (`pos_avx2_float`, `pos_avx2_int`, `pos_vdot16`, 3 runtime traps, 4 compile refusals) executed natively on Xeon AVX2+FMA3 with `vmovdqu`, `vfmadd231ps`, `vfmadd231pd`, `vpmaddwd`, `vphaddd` verified; **preserved finding:** `gate-avx2.sh` step 4 (`x86_64-linux-gnu-objdump` check, skipped on hosts without that binary) failed on missing `vzeroupper` (`c5 f8 77`: `0` occurrences in `pos_avx2_float.bin`) |
| Native x86-64 `receipt_lint.om` check | `PASS` | `CLOUD_X86_VM` | Compiled `si/harness/om/receipt_lint.om` natively with `omc-x86_64` and linted `docs/releases/v2.1.0.md` and this receipt (`errors=0`) |

## Explicit `NOT_RUN` & Qualification Boundaries

| Scope | Verdict | Reason |
| --- | --- | --- |
| Bare-metal physical Linux x86-64 qualification | `NOT_RUN` | Cloud host is a KVM virtual machine (`Cloud Hypervisor`, `hypervisor` CPU flag set); virtual runs are never reported as `PHYSICAL`. |
| GitLab tag pipeline `--capture linux-x86_64` & `--publish` | `NOT_RUN` | Requires GitLab runner identity (`CI_PROJECT_ID`, `CI_PIPELINE_ID`, `CI_JOB_ID`) and independent launcher capture outside this cloud session. |
| QEMU OVMF UEFI boot (`test-seed-x86.sh` `efi_ovmf`) | `NOT_RUN` | `qemu-system-x86_64` / OVMF / `mtools` absent; PE32+ EFI binary (`31,232` B, `5e6e4ed7...`) build and convergence parity passed. |
| Physical GPU / NPU hardware (`nvidia-gb10`, `npu-hailo`, `amd-kfd`, `intel-xe`) | `NOT_RUN` | CPU-only Linux x86-64 cloud VM; zero GPU/NPU hardware present (`host-only`, `cpu-only`). |

## Reproduce

```sh
gh release download v2.1.0 -R drakestapleton/omega-mv -p omc-x86_64 -p SHA256SUMS.txt -D /tmp/v2.1.0-assets
chmod +x /tmp/v2.1.0-assets/omc-x86_64
cmp /tmp/v2.1.0-assets/omc-x86_64 seed/out/omc-x86_64
diff -u /tmp/v2.1.0-assets/SHA256SUMS.txt si/release-2.1/SHA256SUMS.txt
sha256sum -c si/release-2.1/SHA256SUMS.txt
sh si/release/test_release_gate.sh --workload linux-x86_64 /tmp/v2.1.0-assets/omc-x86_64
sh si/release/test_release_gate.sh --rust-stream-native /tmp/v2.1.0-assets/omc-x86_64
sh si/release/test_release_gate.sh
sh seed/omc/gate-agent-v1.sh /tmp/v2.1.0-assets/omc-x86_64
sh seed/challenge/test-seed-x86.sh --skip-ovmf
```
