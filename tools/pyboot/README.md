<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Bootstrap CPython with omc on Linux AArch64

`pyboot` builds CPython 3.15.3 from its release archive. The result is a
private installation with the standard library, extension modules, headers,
build metadata and the release's bundled pip. It leaves the system Python
and the login environment alone.

```text
408-byte seed -> omc -> Omega translator -> TinyCC in Omega -> native t0
t0 -> t1 -> t2 -> t3   (require identical t2 and t3)
t3 -> _freeze_module -> _bootstrap_python -> python -> install/bin/python3
```

The first line uses the [Omega birth chain](../../seed/README.md) and
the [Go bootstrap translator](../goboot/README.md). The middle line
builds TinyCC from the same upstream sources at each stage, including
the ARM support objects and ELF link. The final compiler builds its
support archives and passes an upstream C test before it builds CPython.
The Python programs used for freezing, packaging and installing come from
this build. CPython's bytecode compiler and interpreter are included.

## Host and inputs

Use an AArch64 Linux machine with glibc and the Debian multiarch paths.
The reference layout is Ubuntu 24.04 arm64. The host supplies the kernel,
glibc startup objects, headers, native libraries, GNU make, shell utilities,
tar, xz, pkg-config and binutils for archive and inspection tools. The build
driver supplies a fresh PATH and explicit environment. The C compiler and
linker that produce CPython are built inside the job.

Stage the archives in a trusted directory. Only this step needs network
access. From the repository root, use a new directory with a simple absolute
name (letters, digits, slash, period, underscore and hyphen).

```sh
set -eu
J=$(mktemp -d /tmp/pyboot.XXXXXXXX)
mkdir "$J/input"
rev=99bb05f00fa6494edb695c2e4df8140ef85e9c0a
git clone --no-checkout https://repo.or.cz/tinycc.git "$J/upstream"
git -C "$J/upstream" archive --format=tar "$rev" > "$J/input/tinycc.tar"
curl -fL https://www.python.org/ftp/python/3.15.3/Python-3.15.3.tar.xz \
  -o "$J/input/Python-3.15.3.tar.xz"
sha256sum "$J/input/"*
```

| Input | SHA-256 |
| --- | --- |
| tinycc.tar | `823c1ce05694b0ee5b6fe59489a48b9f1f66ee5828573ffb38abbd4fa58f90d9` |
| Python-3.15.3.tar.xz | `56662f9aa410e0477977b21dcda5f81884e5e0083c915e7259d2f4ccde4fb1a8` |

The driver hashes the bytes it copies, then extracts only those private
copies. [host.sources](host.sources) pins the individual TinyCC inputs
read by the translator, including COPYING. Use Git's tar format and the
commit object above to reproduce the archive.

## Offline build

Use a disposable source checkout to rebuild omc from the seed. The cold
build writes its own compiler and size records. A checkout with an already
verified `seed/out/omc` can begin at the checksum check.

```sh
timeout 115 sh seed/omega-from-seed.sh
sha256sum -c seed/out/omc.sha256
O=seed/out/omc
"$O" --target a64linux < seed/omc/uni/omc_compose.om > "$J/compose"
chmod +x "$J/compose"
"$J/compose" --manifest tools/pyboot/build.units > "$J/build.om"
"$O" --target a64linux < "$J/build.om" > "$J/pyboot"
chmod +x "$J/pyboot"
timeout 115 "$J/pyboot" "$J/input" "$J/output" > "$J/build.log" 2>&1
tail -n 6 "$J/build.log"
"$J/output/install/bin/python3" -I -V
"$J/output/install/bin/python3" -I -m pip --version
```

The output directory must be new. Use a durable parent directory to keep
the installation. CPython records absolute build paths, including the
new compiler in its extension build configuration. Keep those paths for
building extensions later. Each run records the actual compiler digest
from [CURRENT.tsv](../../si/release/CURRENT.tsv), checks the self-rebuilds,
compares the installed interpreter with the built one and exercises normal
startup, bytecode, JSON, threads, decimal arithmetic and malformed syntax.

### Full extension build with a private header overlay

The two-argument command uses installed development packages. The
third argument adds a header and library search path and enables
`PYTHONSTRICTEXTENSIONBUILD`. Missing or broken extensions then stop the
build. Use it in place of the two-argument invocation above. Keep
`libc6-dev`, `libssl-dev`, `libffi-dev`, `libncurses-dev`, `libzstd-dev`,
`libexpat1-dev`, `uuid-dev`, `zlib1g-dev` and the corresponding runtime
libraries available on the host. The overlay supplements the host SDK.

Here is the staging procedure on Ubuntu 24.04 arm64 when the runtime
libraries are installed but their development files are missing.

```sh
mkdir -p "$J/debs" "$J/sdk/lib"
(cd "$J/debs" && apt-get download libsqlite3-dev libgdbm-compat-dev \
  libgdbm-dev libreadline-dev liblzma-dev libbz2-dev tk8.6-dev tcl8.6-dev)
for pkg in "$J/debs/"*.deb
do
  dpkg-deb -x "$pkg" "$J/sdk"
done
for spec in bz2:1.0 gdbm:6 gdbm_compat:4 lzma:5 readline:8 sqlite3:0
do
  lib=lib${spec%:*}.so
  path=/usr/lib/aarch64-linux-gnu/$lib.${spec#*:}
  test -f "$path"
  ln -s "$path" "$J/sdk/lib/$lib"
done
timeout 115 "$J/pyboot" "$J/input" "$J/full" "$J/sdk" > "$J/full.log" 2>&1
grep -E '^Checked |^PASS ' "$J/full.log"
```

### Regenerate the parser and rebuild Python

The first build needs no installed Python. Use its trusted output to
exercise the release's own generators, then build again in a new directory.
The previous install and its configured Makefile are executable inputs.
Keep both read-only, use a private working directory and disable the network.
Run these commands from the repository root with the SDK staged above.

```sh
timeout 115 "$J/pyboot" "$J/input" "$J/regen" --regen "$J/full" \
  > "$J/regen.log" 2>&1
grep -E '^(CLEARED|REBUILT FROM SEED|MATCH|PASS) ' "$J/regen.log"
cmp tools/pyboot/regen.sources "$J/regen/regenerated.sources"
timeout 115 "$J/pyboot" "$J/input" "$J/rebuilt" "$J/sdk" "$J/regen" \
  > "$J/rebuilt.log" 2>&1
grep -E '^(IMPORTED|Checked|PASS) ' "$J/rebuilt.log"
"$J/rebuilt/install/bin/python3" -I -B -m test test_grammar test_ast test_dis
```

[`--regen`](regen.om) checks and extracts a fresh Python archive. It
empties 26 files and clears the generated bodies of four headers, keeping
their manual code. The PEG metaparser needs its own release copy as a seed.
The driver requires a new metaparser in the empty build directory and
checks it before installing it into the private source tree. That copy
generates the C parser. The remaining targets cover tokens, AST, keywords,
interpreter cases, regular expressions, slots and global objects. This
selection spans [31 pinned paths](regen.sources). It does not regenerate
every file in the release.

Only a successful check writes `regenerated.sources`. Keep the launcher
log and process trace as evidence that generation ran. A matching manifest
alone identifies the file set. The rebuild needs read access only to that
manifest and the regenerated source tree. It rechecks each imported buffer
against the built-in pin and the freshly unpacked release before writing
those bytes into the tree used for compilation. The imported files regain
the release timestamp from the unpacked CPython license file. A changed or
missing input must fail even if the manifest matches. The original archive
stays intact.

For byte comparisons mount the two fresh output directories at the same
absolute path in separate namespaces. The example uses different paths
for convenience, so its embedded prefixes can differ. The default build
and the SDK build also work without the regeneration step.

### Build an extension wheel offline

The source release includes a setuptools wheel and an example project
with five C extensions. Keep the build directory at its configured path
so that pip finds the newly built compiler through Python's sysconfig.
Use a separate copy of the project for packaging.

```sh
base="$J/full"
src="$base/Python-3.15.3"
cp -R "$src/Doc/includes/newtypes" "$J/project"
timeout 90 "$base/install/bin/python3.15" -I -B -m pip wheel \
  --no-index --no-cache-dir --no-deps --find-links "$src/Lib/test/wheeldata" \
  -w "$J/dist" "$J/project"
timeout 45 "$base/install/bin/python3.15" -I -B -m venv "$J/env"
timeout 30 "$J/env/bin/python" -I -B -m pip install --no-index --no-deps \
  --find-links "$J/dist" custom==1
"$J/env/bin/python" -I -B -m pip check
"$J/env/bin/python" -I -B -c 'import custom, custom2, custom3, custom4, sublist'
```

## Verification

For a full replay, record the revision, UTC times, host, package versions,
archive hashes, output hashes and exit statuses in a fresh job. Inspect
`execve` and `execveat` with strace in a private network namespace. The
execution trace should show the generated compilers, CPython's freezer,
bootstrap interpreter and the new Python. Reject any call to an external
C compiler, assembler, linker or Python in that trace.

Run the upstream tests separately. They need writable scratch space.
Keep `ld` and `objdump` available for ctypes library discovery during
testing. Use the installation from the full build.

```sh
"$J/full/install/bin/python3" -I -B -m pip check
timeout 110 "$J/full/install/bin/python3" -I -B -m test -j4 --timeout 80 \
  test_build_details test_call test_buffer test_external_inspection \
  test_venv test_ensurepip
timeout 110 "$J/full/install/bin/python3" -I -B -m unittest -v \
  test.test_capi.test_misc.Test_PyLock
timeout 110 "$J/full/build/python" -I -B -m unittest -v \
  test.test_sys.TestRemoteExec.test_remote_exec_deleted_static_executable
cmp "$J/full/t2" "$J/full/t3"
readelf -SW "$J/full/install/bin/python3.15" | grep -F .PyRuntime
objdump -d "$J/full/install/bin/python3.15" | grep 'cbnz.*w4, .*<__atomic_compare_exchange_'
```

Reusing a completed output directory must fail without changing its
contents. A changed archive must fail before extraction. In a disposable
copy of the TinyCC tree, append a byte to `tcc.h` and run `lift` on that
copy. Require an input digest error and an empty output. Retranslate
`6a`, `6c`, `6g` and `6l` with the Go translator, compare each generated
unit against the original and run its [toolcheck](../goboot/README.md).

## Scope and source compatibility

* Stage zero handles this pinned compiler's reachable C subset. Its
  formatted I/O, decimal conversion, error paths and host ABI are limited.
  Only the converged native compiler builds Python. The released CPython
  configure script reports an unrecognized compiler on this platform.
* [build.om](build.om) removes parentheses from two string array
  initializers, selects the larger upstream stack guard for TinyCC's
  evaluation frames, and uses TinyCC's attribute spelling for alignment
  and the Linux debug sections. Aligning those sections to the Arm64
  ELF page size keeps the runtime cookie out of the last partial page
  of the preceding segment. Otherwise a debugger looking up an unlinked
  executable can find an inactive copy of the runtime.
  A private atomic header avoids exporting
  C boolean macros into the C API tests. The driver checks each edited
  file's SHA-256. It keeps the archive inputs unchanged.
* The pinned TinyCC passes six arguments to its private compare-exchange
  helpers. Its Arm64 assembly branches on the weak flag in `w3`. That
  gives a strong sequentially consistent operation a relaxed load and
  store. Before building the support archives, the driver changes the
  four branches to test the success order in `w4`. Nonzero orders take
  the acquire and release path. This change belongs to this compiler's
  private calling convention. Keep its runtime together with this build.
* The build uses C11 thread-local storage, TinyCC's atomic support,
  portable ANSI64 libmpdec and the standard interpreter dispatch loop.
  The displayed build time is the UTC source archive timestamp because
  TinyCC reads the wall clock for C date and time macros. The operator's
  log records execution times separately. The build interpreter uses
  `-B` to avoid writing temporary timestamp caches for generated modules.
  One compileall worker writes
  checked-hash bytecode in a stable file order. For byte comparisons,
  give each clean build the same absolute paths inside its own mount
  namespace. Compare files, modes and symlink targets separately.
* First-party Omega files are covered by [MIT](../../LICENSE). TinyCC
  retains its LGPL and file notices, which accompany the generated unit.
  CPython and bundled dependencies retain their upstream terms. Preserve
  the sources and corresponding license files when sharing artifacts.
