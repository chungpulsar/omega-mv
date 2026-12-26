<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Bootstrap rustc on Linux AArch64

Build in a private directory on the target machine. The commands leave
the system compiler unchanged.

| Program | Starting point | What it produces |
| --- | --- | --- |
| `mrseed` | omc, a host C/C++ toolchain and upstream mrustc source | Rust 1.90.0 with its own rebuilt compiler and standard library, plus the mrustc-built Cargo |
| [`ruststep`](CHAIN.md) | The compiler and Cargo packaged by `mrseed` | Successive source releases up to Rust 1.101.0 and its Cargo, with no binary Rust seed |
| `rustboot` | omc and the official Rust 1.100.0 compiler, standard library and Cargo | Rust 1.101.0 through a full stage 3 rebuild, with a comparison of stage 2 and stage 3 |

Use `mrseed` followed by `ruststep` for a source bootstrap. The separate
`rustboot` path starts from an official prebuilt Rust toolchain. All use
upstream build tools and LLVM. Omega supplies the build drivers, input
checks, Unicode generators, artifact checks and differential test runner.

## Host and inputs

Use a disposable checkout, a private directory on a filesystem that allows
execution, and a native little-endian AArch64 Linux host. Use short absolute
paths containing only letters, numbers, slash, dot, underscore and hyphen.
Keep the checkout and job directories at their original paths throughout
the build. Use a new job for every independent run.

The host used for development has Ubuntu 24.04, GNU Make, binutils,
GNU tar with xz and gzip, patch, dpkg-deb, Clang and Clang++ 18, LLVM 18
tools (including opt and llc), a system linker, C and C++ headers and
libraries, CMake, pkg-config, OpenSSL and compression development files.
The upstream builds can invoke their own build scripts. The Omega programs
add no Python launcher. For `mrseed`, /usr/bin and /bin must be free of
rustc and cargo. Use a trusted host and a job directory writable only by
the builder. The hash checks detect changed inputs and outputs within
that workflow. They do not authenticate an untrusted host.

[inputs.tsv](inputs.tsv) lists the exact source archives, packages and
reference distributions. Store the selected groups under the filenames
in column two. Verify the SHA-256 in column three before use. The
build groups are `seed`, `step` and `current`. The `check90` and `check101` groups
are independent reference inputs for testing only. Keep the packages
private to the job. No system LLVM installation is replaced.

## Build the Omega programs

Run from the repository root. Set `D` to a new private directory for the
tools and jobs. Set `I` to an absolute directory with the inputs. Keep a
separate log for each invocation and record the source revision and tool
hashes. Stop on a nonzero exit except for the bounded resumes below.

```sh
W=$PWD
umask 077
mkdir "$D"
timeout 115 sh seed/omega-from-seed.sh
sha256sum -c seed/out/omc.sha256
O=$W/seed/out/omc
"$O" --target a64linux < seed/omc/uni/omc_compose.om > "$D/compose"
chmod 700 "$D/compose"
"$D/compose" --manifest tools/rustboot/lookup.units > "$D/lookup.om"
"$O" --target a64linux < "$D/lookup.om" > "$D/lookup"
chmod 700 "$D/lookup"
"$D/lookup"
"$D/compose" --manifest tools/rustboot/mrseed.units > "$D/mrseed.om"
"$O" --target a64linux < "$D/mrseed.om" > "$D/mrseed"
"$D/compose" --manifest tools/rustboot/rustboot.units > "$D/rustboot.om"
"$O" --target a64linux < "$D/rustboot.om" > "$D/rustboot"
"$D/compose" --manifest tools/rustboot/check.units > "$D/check.om"
"$O" --target a64linux < "$D/check.om" > "$D/check"
"$D/compose" --manifest tools/rustboot/ruststep.units > "$D/ruststep.om"
"$O" --target a64linux < "$D/ruststep.om" > "$D/ruststep"
chmod 700 "$D/mrseed" "$D/rustboot" "$D/check" "$D/ruststep"
```

The pinned lookup ELF is specific to this compiler and target. Its
built-in check visits every code point against three synthetic ranges.
`xid16.units` and `xidobj.units` provide standalone diagnostics for the
generator and relocatable object writer. The main build includes them.

## Rust 1.90.0 from source

Place the freshly compiled `lookup` beside the `seed` inputs. Set `TCC`
to the verified TinyCC bootstrap output directory containing `t3` and
`tinycc/` if using the cross-project entry step. The optional step must
run after `rustc` and before `hello`. Omit the entire `entry` command for
the ordinary Clang entry. The recorded compiler paths differ.

```sh
cp "$D/lookup" "$I/lookup"
export PATH=/usr/bin:/bin
M=$D/mrseed
J=$D/source90
timeout -k 3 113 "$M" prepare "$J" "$I"
timeout -k 3 113 "$M" tools "$J"
timeout -k 3 113 "$M" libs "$J"
timeout -k 3 113 "$M" lexer "$J"
timeout -k 3 113 "$M" rustc "$J"
timeout -k 3 113 "$M" entry "$J" "$TCC"
timeout -k 3 113 "$M" cargo "$J"
timeout -k 3 113 "$M" hello "$J"
timeout -k 3 113 "$M" std "$J"
timeout -k 3 113 "$M" rebuild "$J"
timeout -k 3 113 "$M" test "$J"
timeout -k 3 113 "$M" pack "$J" "$W"
```

These commands are individual steps. Many take multiple time slices. On
timeout (124), inspect the log and resume the same incomplete build step.
After a timeout during `libs`, `lexer`, `rustc` or `cargo`, first run
`timeout -k 3 113 "$M" finish "$J"`. Resume `finish` itself if necessary.
It completes deferred crate objects from the job's own Clang response
files. Large objects use separate Clang, opt and llc steps. Interrupted
Cargo objects can use lower optimization. A missing input or malformed
object is a failure. Diagnose it before continuing. Preparation, entry
replacement and packaging require fresh destinations. Do not remove a
completion record to force a retry.

The Cargo build checks the bundled SQLite archive and the final linker
response. If the upstream SQLite build script timed out, the next
`cargo` invocation saves its incomplete transcript under
`archives/sqlite-interrupted.txt` and lets minicargo rerun it. A second
interruption or existing dependent metadata requires investigation.

1. `prepare` extracts the pinned mrustc and Rust sources, applies the
   upstream 1.90 patch, selects rustix's libc path on AArch64, and
   regenerates unicode-ident 1.0.18's Unicode 16 table from its intervals.
2. `tools` builds mrustc and minicargo. `libs` builds their Rust libraries.
   `lexer` builds rustc_lexer and replaces its unicode-xid object with a
   relocatable ELF generated by Omega. The object contains a pinned omc
   lookup function, interval data and relocations for the three imports.
   The original is saved under `archives/`.
3. `rustc` builds the first compiler. `entry` recompiles the actual
   mrustc-generated rustc_main entry with the Omega-bootstrapped TinyCC
   and relinks it. [entry.om](entry.om) pins the compiler, generated
   source, filtered copy and object. It removes only the unused 128-bit
   definitions that this TinyCC cannot parse. Clang still compiles the
   other generated C and links the executable.
4. `cargo` builds Cargo. `hello` runs the first compiler. `std` builds
   libraries for the self-build. `rebuild` invokes the upstream
   run_rustc build and compares the new binary and driver with Cargo's
   outputs. `test` uses the new compiler to build the final sysroot and
   the upstream sample. The self-built compiler uses its own Rust lexer.
5. `pack` checks the stage record, copies the actual compiler binary,
   driver, Cargo, LLVM 20, standard library and notices into `$J/dist`,
   then compiles and runs the upstream sample with rustc and offline Cargo.

To continue with this package, follow [the source builds](CHAIN.md).

## Rust 1.101.0 with a release seed

Use the `current` group. The driver extracts the source without the packed
Unicode 17 identifier table. Omega regenerates it from unicode-ident
1.0.24's test intervals and verifies the exact upstream bytes. The driver
checks all three stage 0 archives against the Rust source manifest,
builds upstream bootstrap with frozen dependencies and uses its Rust
entry point directly. The configuration enables full bootstrap, local
LLVM 23, vendoring, locked dependencies and offline Cargo.

```sh
B=$D/rustboot
K=$D/current101
timeout -k 3 113 "$B" prepare "$K" "$I"
timeout -k 3 113 "$B" bootstrap "$K"
timeout -k 3 113 "$B" stage1 "$K"
timeout -k 3 113 "$B" stage2 "$K"
timeout -k 3 113 "$B" stage3 "$K"
timeout -k 3 113 "$B" compare "$K"
timeout -k 3 113 "$B" pack "$K" "$W"
```

After a timeout, inspect the log and repeat the unfinished bootstrap or
stage command. The driver checks preceding records and rejects a completed
stage. Each new compiler builds the full library target. For independent
test results, run the corresponding check below before proceeding to the
next stage.

The comparison covers the relative names, SHA-256 records and bytes of
57 files. They are rustc, librustc_driver, two linker tools, the shared
standard library and 26 pairs of .rlib and .rmeta files. Later builds
install extra compiler dependencies in earlier directories. These are
outside the shipped inventory. `pack` rechecks this inventory and the
LLVM library in `$K/dist`, then builds and runs the upstream example.
Cargo is a build input on this route.

## Independent tests

Extract each reference rustc and rust-std component under a separate
prefix, stripping the enclosing archive and component directories. For
example, with the `check90` files under `$I`, use the following commands.

```sh
T=aarch64-unknown-linux-gnu
R90=$D/ref90
mkdir "$R90"
tar -xJf "$I/rustc-1.90.0-$T.tar.xz" --strip-components=2 -C "$R90" "rustc-1.90.0-$T/rustc"
tar -xJf "$I/rust-std-1.90.0-$T.tar.xz" --strip-components=2 -C "$R90" "rust-std-1.90.0-$T/rust-std-$T"
```

Use the same procedure with 1.101.0 in a new `$R101`. Set `SRC` to the
extracted 1.101.0 source directory containing `tests/ui`. The tests reuse
the same upstream Rust inputs across the two versions. Version-specific
expected diagnostics and cases are explicit in [check.om](check.om).

```sh
timeout 110 "$D/check" "$D/test-first" "$J/run_rustc/output-native/prefix-s" "$SRC" "$R90" "$J/llvm/usr/lib/aarch64-linux-gnu"
timeout 110 "$D/check" "$D/test-self" "$J/dist" "$SRC" "$R90" "$J/dist/lib"
timeout 110 "$D/check" "$D/test-1" "$K" 1 "$R101"
timeout 110 "$D/check" "$D/test-2" "$K" 2 "$R101"
timeout 110 "$D/check" "$D/test-3" "$K" 3 "$R101"
timeout 110 "$D/check" "$D/test-dist" "$K" 4 "$R101"
```

The checker verifies the reference executables, drivers, LLVM, standard
libraries and individual test sources. It compares compiler output,
diagnostics and successful program streams. Negative cases must fail with
their expected error. Each test directory must be new. Retain it along
with the original logs, source revision, hashes and failed controls.

## Licensing

The Omega code in this directory is MIT licensed. See the repository
[LICENSE](../../LICENSE) and [NOTICE](../../NOTICE). Rust, its vendored
crates, LLVM, mrustc and TinyCC retain their own terms. The build inputs
and produced toolchains are separate from this repository. Preserve
component notices and review redistribution terms before distributing a
toolchain.
