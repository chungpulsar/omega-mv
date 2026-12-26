<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Upstream Mono 6.12 + F# 10.2.3 Bootstrap & Tier-2 .NET VMR Handoff

## What this unlocks for you

Think of this directory as the verified bridge between Omega's native seeded
compiler ladder and the upstream `.NET` / F# ecosystem:

1. **Real external ECMA-335 runtime on Spark (`mono` + `mcs`):** Bootstraps
   upstream Mono `6.12.0.199` from pinned source tarballs on AArch64 Linux so
   Track A (`omc --target cil` and `clr-vm`) can execute identical `.dll`
   assemblies side by side against a real external CLR.
2. **Real upstream F# `10.2.3` compiler (`fsc.exe` + `FSharp.Core.dll`):**
   Builds the Proto -> Release F# `10.2.3` compiler and core library on top of
   the bootstrapped Mono `6.12` runtime, then compiles and executes a
   deterministic `.fs` verification program (`verify_fsharp.fs`).
3. **Honest Omega-seeded C compiler accounting:** Accepts `OMEGA_CC` /
   `OMEGA_SEED_TCC_DIR` (pinned read-only to Omega-seeded TinyCC `0.9.28rc`
   `minic/t3`, SHA-256 verified by Pure Seeded OM-2 `lock.om`), logs the exact
   failing Mono translation units and diagnostics without hiding or faking
   anything, and separates the explicitly tagged `--mode referee-cc` (`gcc`/`g++`)
   build from `--mode omega-cc` (which fails closed).
4. **Clear handoff to Tier-2 Microsoft `.NET` VMR (`dotnet/dotnet` `source-build`):**
   Documents and validates the exact boundary where Tier-1 Mono/F# plus a future
   Omega-seeded C++20 compiler hands off into Microsoft's unified `dotnet/dotnet`
   VMR `source-build`.

## Files in this directory

| File | Purpose |
| --- | --- |
| `lock.om` + `lock.units` | Pure Seeded OM-2 (`seed/build/common.om`) SHA-256 lock verifying source tarballs, `omega-tccgo` seed binaries, and build outputs (`omega-inspector scan --strict`: `CLEAN`). |
| `tier1-mono-fsharp.sh` | Executable Tier-1 bootstrap harness supporting `--mode omega-cc` (fail-closed), `--mode referee-cc` (`EXTERNAL_REFEREE_GCC`), and `--mode probe-and-referee`, emitting SHA-256 rung receipts. |
| `verify_fsharp.fs` | Deterministic F# verification program (algebraic types, recursion, pattern matching, folds, FNV-1a digest) compiled by bootstrapped `fsc.exe` and executed on bootstrapped `mono`. |
| `tier2-vmr-handoff.sh` | Executable Tier-2 VMR handoff validator checking Tier-1 artifacts, Omega-seeded C++20 readiness (`-std=c++20` concepts + `consteval` probe), host tools, and disk headroom. |
| `gate_dotnet_boot.sh` | End-to-end verification gate: Pure-OM-2 build + strict inspector scan, positive controls, 5 fail-closed negative controls, and 5 injected mutation self-checks. |

## Pinned Inputs (Verified by Pure-OM-2 `lock.om`)

| Artifact | Origin | SHA-256 |
| --- | --- | --- |
| `mono-6.12.0.199.tar.xz` | `https://download.mono-project.com/sources/mono/mono-6.12.0.199.tar.xz` | `c0850d545353a6ba2238d45f0914490c6a14a0017f151d3905b558f033478ef5` |
| `fsharp-10.2.3.tar.gz` | `https://github.com/fsharp/fsharp/archive/refs/tags/10.2.3.tar.gz` | `527e4bad7a6d71668e905608c82db7c6eda44d9fd2ed9ce3c758e291e024cc4d` |
| `omega-tccgo` `minic/t3` (read-only) | `~/handoffs/omega-tccgo-20261226T152822Z.sO17BT/minic/t3` (byte-identical to `~/handoffs/omega-pyboot-1226/t4`) | `8d93ae5b87d9625b3954c3c71126fb38d1da8d627d3a51c9fd64eca00e81468a` |
| `omega-tccgo` `libtcc1.a` (read-only) | `~/handoffs/omega-tccgo-20261226T152822Z.sO17BT/minic/tinycc/libtcc1.a` | `b8f49a54a5e412ac8c8588a6c2f033b87b921aa54620ecabde8caf1145c58b68` |

## Honest `omega-tccgo` (`minic/t3`) Probe Findings on Mono 6.12.0.199

Probing `~/handoffs/omega-tccgo-20261226T152822Z.sO17BT/minic/t3` (`tcc version 0.9.28rc (AArch64 Linux)`, read-only) directly against upstream `mono-6.12.0.199` exposes three concrete capability boundaries that `--mode omega-cc` logs and refuses cleanly (zero silent fallback):

1. **Configure C++ probe (`conftest.cpp`, `checking if size_t is unsigned long`):**
   `tcc: error: conftest.cpp: unrecognized file type` (exit code 1; `configure` exits 2 with `configure: error: Unable to determine size_t among unsigned long`). TinyCC is a C-only compiler and cannot compile Mono's C++ configure checks or C++ sources.
2. **JIT return-address intrinsics (`mono/mini/mini-arm64.c`):**
   `mono/mini/mini-runtime.h:601: error: #error "Missing return address intrinsics implementation"` (exit code 1). Mono's JIT requires GCC/Clang `__builtin_return_address` intrinsics guarded by `__GNUC__`.
3. **Legacy GCC atomic builtins (`mono/utils/mono-threads.c` via `mono/utils/atomic.h` & `mono-membar.h`):**
   TinyCC compiles the file with implicit-declaration warnings and leaves undefined external symbols `U __sync_val_compare_and_swap`, `U __sync_add_and_fetch`, `U __sync_fetch_and_add`, and `U __sync_synchronize` in the object file.

Because of these three real compiler gaps, building a working upstream Mono 6.12 + F# 10.2.3 toolchain today requires an explicit `--mode referee-cc` (or `--mode probe-and-referee`) invocation using Spark's `gcc`/`g++` (`EXTERNAL_REFEREE_GCC`), while keeping the `omega-tccgo` probe receipt attached to every run.

## Usage

### Tier-1: Probe + Referee Bootstrap + Verification

```sh
# 1. Strict fail-closed omega-cc probe (exits 1 on Mono capability gap; never falls back):
sh tools/dotnet-fsharp-boot/tier1-mono-fsharp.sh --mode omega-cc --only-probe

# 2. Full probe + explicitly tagged referee-cc build + F# 10.2.3 verification:
sh tools/dotnet-fsharp-boot/tier1-mono-fsharp.sh --mode probe-and-referee --fetch

# 3. Full verification gate (Pure-OM-2 lock, positive checks, 5 negative controls, 5 mutants):
sh tools/dotnet-fsharp-boot/gate_dotnet_boot.sh seed/out/omc
```

### Tier-2: Handoff to Microsoft Unified `.NET` VMR (`dotnet/dotnet` `source-build`)

Microsoft's unified Virtual Monolithic Repository (`https://github.com/dotnet/dotnet`) builds the entire modern .NET SDK (CoreCLR, Libraries, Roslyn C#, `dotnet/fsharp`, MSBuild, NuGet, ASP.NET Core) from a single source tree using `--source-only` (formerly `source-build`).

#### Why Tier-1 alone cannot jump straight into Tier-2 VMR

1. **Native C++20 requirement:** CoreCLR (`src/runtime`), native host (`apphost`/`libhostfxr`), and Roslyn/LLVM native components require a full C++20 compiler (`clang++` or `g++` supporting `<concepts>` and `consteval`), `cmake`, and `ninja`. Omega-seeded TinyCC (`0.9.28rc`) is C-only.
2. **N-1 Managed SDK bootstrap:** `dotnet/dotnet` VMR `source-build` bootstraps SDK `N` from a previously built source-built SDK `N-1` (plus prebuilt source-build reference packages produced by `./prep-source-build.sh`), eliminating opaque Microsoft binaries in the `N-1 -> N` step.
3. **Storage & memory budget:** A full VMR `--source-only` build requires at least `40 GiB` of free disk space (build artifacts + source-built NuGet cache).

#### Exact Tier-1 -> Tier-2 Handoff Ladder

| Stage | Toolchain Inputs | Output & Verification |
| --- | --- | --- |
| **Tier-1A (Live today)** | `omc` -> `omega-tccgo` (probed honestly) + `--mode referee-cc` (`gcc`/`g++`) | Working AArch64 `mono` 6.12 + `mcs` + `fsc.exe` + `FSharp.Core.dll` (`10.2.3`), verified on `verify_fsharp.fs` and shared as live ECMA-335 referee for Track A (`seed/cil/`). |
| **Tier-1B (Omega C++20 rung)** | `omc` -> `omega-tccgo` -> Omega-seeded GCC or Clang/LLVM C++20 | First Omega-seeded `OMEGA_CXX` passing `tier2-vmr-handoff.sh` `-std=c++20` concepts + `consteval` probe. |
| **Tier-2A (VMR prep)** | Tier-1B `OMEGA_CXX` + `cmake`/`ninja` + `git clone https://github.com/dotnet/dotnet` | Run `./prep-source-build.sh` inside clean VMR checkout on a volume with `>= 40 GiB` free. |
| **Tier-2B (VMR `--source-only`)** | Prepared VMR + `CC=$OMEGA_CC CXX=$OMEGA_CXX` | Run `./build.sh --source-only --clean-while-building` to produce source-built `dotnet` SDK `N-1` (including modern `dotnet fsc` / F# compiler). |
| **Tier-2C (Self-hosted N-1 -> N)** | Source-built `dotnet` SDK `N-1` + `OMEGA_CXX` | Re-run `./build.sh --source-only --with-sdk <N-1> --with-packages <N-1-pvp>` in a clean directory and verify zero unvetted prebuilts (`prebuilt-report` clean) + deterministic SHA-256 receipts. |

Check live Tier-2 readiness at any time:

```sh
sh tools/dotnet-fsharp-boot/tier2-vmr-handoff.sh \
  --prefix ~/handoffs/dotnet-fsharp-boot-work/prefix
```

Pass `--require-ready` to fail closed (exit 1) when any Tier-1 artifact, `OMEGA_CXX` C++20 compiler, host tool, or disk-headroom prerequisite is missing.

## Verified Live Receipts on Spark (`aarch64`, Verified on 2026-12-26 UTC)

Build mode: `--mode probe-and-referee` (honest `omega-tccgo` `minic/t3` probe logged first; Mono `6.12.0.199` + F# `10.2.3` built via explicitly tagged `EXTERNAL_REFEREE_GCC`, Ubuntu `gcc`/`g++ 13.3.0`).

| Artifact / Check | Result | SHA-256 / Detail |
| --- | --- | --- |
| `seed/out/omc` | PASS | `43fde93ff059a5f2d8b1b66e090316f0a74f9e46ff8b123f5cf81ab1263c4cab` |
| `dotnet-boot-lock` (Pure-OM-2, `omega-inspector`: `CLEAN`) | PASS | `a32e19d0e5902c39f50890dd4694d4f3ebfdb39e5acca1cad5b69250a5c1740a` |
| `omega-tccgo/minic/t3` & `omega-pyboot-1226/t4` (read-only) | PASS (byte-identical) | `8d93ae5b87d9625b3954c3c71126fb38d1da8d627d3a51c9fd64eca00e81468a` |
| `omega-tccgo` Mono 6.12 probe | `FAIL_EXPECTED_CAPABILITY` | `conftest.cpp` rejected (`unrecognized file type`), `mini-arm64.c` `#error "Missing return address intrinsics implementation"`, `mono-threads.c` undefined `__sync_*` builtins |
| `prefix/bin/mono` (`mono-sgen`, 6.12.0.199 arm64 sgen) | PASS | `4a6c722dc732202cbe1f1f0f5c9f8db1f5947b62fdbdce30eba91b9244d763f2` |
| `prefix/bin/mcs` (6.12.0.199) | PASS | `5ba4e8fd316b8583464d2da8fd5c7fb3eb0d72fa53a197c4d2d435cfa7ac5105` |
| `prefix/lib/mono/fsharp/fsc.exe` (10.2.3 for F# 4.5) | PASS | `e07e295c30b1b5435cf839f16e9635ace7f0b6973037c04a4b95e3b157b40f7f` |
| `prefix/lib/mono/fsharp/FSharp.Core.dll` (10.2.3 / 4.5.0.0) | PASS | `2e8426beb931acd3d01244f2b7813c430be74b7029099e02ba1ecfcd9f30ae8e` |
| `prefix/lib/mono/fsharp/FSharp.Compiler.Private.dll` | PASS | `d754902760a5f761097987226c545cd5cc0f34c7f9bf8b9d729fba84b3f05774` |
| `verify_fsharp.fs` compile + execute (`fsc.exe` + `mono`) | PASS | `FSHARP_VERIFY expr=40 fib20=6765 sumsq10=385 fnv32=1c2faa1d` (rc=0) |
| Live Track A ECMA-335 referee handoff (`@cil-clr`) | PASS | 22/22 `.dll` assemblies executed bit-identically on live `mono` 6.12.0.199 (also caught and fixed `.cctor` `0x1886` -> `0x1896` `MethodAttributes` bit) |
| `tier2-vmr-handoff.sh` (`dotnet/dotnet` VMR) | `BLOCKED_PREREQ` | Honest blocker: `OMEGA_CXX` C++20 compiler not yet seeded (Tier-1 artifacts + host `cmake`/`ninja`/`make`/`git`/`pkg-config` + disk headroom all `PASS`) |
| `dotnet` CLI on Spark | `NOT_RUN` | Not installed on Spark |

### F# 10.2.3 `xbuild 14.0` Compatibility Notes

Building upstream `fsharp-10.2.3` directly on Mono 6.12'\''s bundled `xbuild 14.0` (without `apt-get install msbuild` or `fsharp`) applies three mechanical scratch-tree normalizations inside `tier1-mono-fsharp.sh`:
1. Decode NuGet OPC `%2B` directory names (`portable-net45%2Bwin8` -> `portable-net45+win8`) after unpacking pinned `.nupkg` archives fetched via system `curl`.
2. In `build/targets/GenerateAssemblyAttributes.targets`: replace `// <auto-generated>` (which `xbuild` interprets as a UNC path) with `(* auto-generated *)`, omit the MSBuild 15 `Encoding="Unicode"` attribute on `WriteLinesToFile`, and expand `$(Build_FileVersion)` / `$(MicroBuildAssemblyVersion)` directly.
3. In `build/targets/GenerateInternalsVisibleTo.targets`: emit `InternalsVisibleToAttribute` with the `MonoPackaging` public key via `WriteLinesToFile` without `Inputs`/`Outputs` caching so `CompileBefore` is never skipped across project-reference rebuilds.
