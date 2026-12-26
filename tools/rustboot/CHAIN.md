<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Build later Rust releases from the 1.90.0 source bootstrap

Start with the [Linux AArch64 instructions](README.md). Build the Omega
programs and complete `mrseed pack`. Keep that job at its original path.
The first transition checks the exact paths and hashes in `seed-stage-3`
to distinguish the self-hosted compiler from the earlier mrustc output.

Use the `step` group from [inputs.tsv](inputs.tsv) plus these files.

- From `seed`, take the three LLVM 20 packages.
- From `current`, take the 1.101.0 source archive and the four LLVM 23
  packages. The three binary Rust 1.100.0 archives are unnecessary here.

Keep the inputs in `$I`. Use absolute paths and a separate writable job
directory per release. Keep the inputs, build directories, output prefixes
and any official test references separate. Host requirements include GNU
diff and FileCheck-18. Use a private host environment without rustc or
Cargo on the system PATH. The Rust bootstrap program itself uses the
preceding toolchain through its private stage0 copy. Its configuration
selects local LLVM, locked dependencies, vendored sources and offline Cargo.

| Minor argument | Source release | Preceding compiler | LLVM |
| --- | --- | --- | --- |
| 91 through 95 | 1.91.0 through 1.95.0 | 1.90.0 through 1.94.0 | 20 |
| 96 | 1.96.0 | 1.95.0 | 22 |
| 97 | 1.97.1 | 1.96.0 | 22 |
| 98 | 1.98.0 | 1.97.1 | 22 |
| 99 and 100 | 1.99.0 and 1.100.0 | 1.98.0 and 1.99.0 | 22 |
| 101 | 1.101.0 | 1.100.0 | 23 |

Each source archive has its own SHA-256 pin. Its `src/version` and
the `compiler_version` line in `src/stage0` must agree with the table.
The 1.98.0 manifest calls for the patch release 1.97.1.

## One intermediate release

Set `P` to the completed job directory, including its records, `dist` and
`samples`. Use the following commands for 91. Repeat in order through 100,
setting `P` to the newly finished job and updating `N` and `K` each time.
Preserve stdout, stderr, exit status and timestamps per invocation.

```sh
export PATH=/usr/bin:/bin
A=$D/ruststep
P=$J
N=91
K=$D/source91
timeout -k 3 113 "$A" prepare "$K" "$I" "$N" "$P"
timeout -k 3 113 "$A" bootstrap "$K" "$W" "$N"
timeout -k 3 113 "$A" stage1 "$K" "$W" "$N"
timeout -k 3 113 "$A" cargo "$K" "$W" "$N"
timeout -k 3 113 "$A" pack "$K" "$W" "$N"
```

These are individual invocations. Inspect exit 124 before repeating an
unfinished compiler, Cargo or bootstrap command. Append `limited` to
those commands to use two jobs when the host is busy. Diagnose repeated
stalls by checking which crate completed and which was interrupted.
Keep a failed job for inspection. Preparation and packing need fresh
destinations. A completed stage is guarded against accidental reuse.

The intermediate release uses the new stage 1 compiler, its native
target libraries and Cargo. Packaging copies the target subdirectory
only, compares it with the build, and leaves the source links behind.
It runs the compiler directly and builds an upstream sample offline
with Cargo using the packaged rustc. A successful pack writes `step-ready`
after these checks. The input and output records cover the principal
executables, runtime libraries and selected standard libraries. They
detect drift in the trusted workspace. They are not signed attestations.

## Finish 1.101.0

```sh
P=$D/source100
K=$D/source101
timeout -k 3 113 "$A" prepare "$K" "$I" 101 "$P"
timeout -k 3 113 "$A" bootstrap "$K" "$W" 101
timeout -k 3 113 "$A" stage1 "$K" "$W" 101
timeout -k 3 113 "$A" stage2 "$K" "$W" 101
timeout -k 3 113 "$A" stage3 "$K" "$W" 101
timeout -k 3 113 "$A" compare "$K" "$W" 101
timeout -k 3 113 "$A" cargo "$K" "$W" 101
timeout -k 3 113 "$A" pack "$K" "$W" 101
```

The final source extraction regenerates the Unicode 17 table with Omega.
The stage comparison covers the 57 compiler, linker and library files
listed by [artifacts.om](artifacts.om). It excludes Cargo, LLVM, notices
and build-only dependencies. Keep the comparison separate from testing
against an official distribution. Run the [independent tests](README.md#independent-tests)
with `K` set to this job. The checker detects `step-input` and verifies
the source chain configuration before selecting the requested stage.
The packaged prefix is `$K/dist`. It is for Linux AArch64 and still
requires the host linker and system shared libraries.
