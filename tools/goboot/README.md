<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Go bootstrap tools for Omega

The first target is the official Go 1.27.5 Linux amd64 toolchain. The lock is a
standalone seeded Omega program. It reads its inputs as data. The Go binaries
belong in a separate comparison directory and never need to enter the build path.

## Inputs

Use an empty archive directory. Download the following exact files from
[Go downloads](https://go.dev/dl/) or its [archive index](https://go.dev/dl/?mode=json&include=all).
The [Go bootstrap instructions](https://go.dev/doc/install/source#go14) link
the older C source distribution. Preserve the Go license and notices when
extracting or redistributing upstream code.

| Stage | Archive |
| --- | --- |
| Bootstrap | [go1.4-bootstrap-20171003.tar.gz](https://dl.google.com/go/go1.4-bootstrap-20171003.tar.gz) |
| Intermediate | go1.17.13.src.tar.gz |
| Intermediate | go1.20.14.src.tar.gz |
| Intermediate | go1.22.12.src.tar.gz |
| Intermediate | go1.24.13.src.tar.gz |
| Target source | go1.27.5.src.tar.gz |
| Independent reference | go1.27.5.linux-amd64.tar.gz |

The bootstrap archive contains a VERSION file that says
`go1.4-bootstrap-20170531`. Use the archive digest to select the input.
The bootstrap digest in [lock.om](lock.om) pins the bytes obtained from the
Go project. The modern archive digests come from its release index.
Keep all extracted trees separate. Source archives include the compiler,
standard library, runtime, generated files and build tools for that step.

## Build and verify

From the repository root on Linux ARM64 or Linux x86-64, set `OMC` to the
pinned host compiler (`seed/out/omc` or `seed/out/omc-x86_64`). Set `D` to a
fresh working directory and `A` to the archive directory. Set `TARGET` to
`a64linux` on ARM64 or `x86linux` on x86-64. Build with the
same composer as the unified Omega compiler.

```sh
"$OMC" --target "$TARGET" < seed/omc/uni/omc_compose.om > "$D/compose"
chmod +x "$D/compose"
"$D/compose" --manifest tools/goboot/lock.units > "$D/lock.om"
"$OMC" --target "$TARGET" < "$D/lock.om" > "$D/lock"
chmod +x "$D/lock"
"$D/lock" sources "$A"
"$D/lock" distribution "$A"
```

Check each exit status. After verifying the distribution archive, extract it
under `$D/official`. Set `C` to the GOROOT produced by the independent build.

```sh
"$D/lock" compiler "$D/official/go"
"$D/lock" compare "$D/official/go" "$C"
```

The first command checks the extracted Go driver, compiler, assembler and linker
against their individual SHA-256 digests. The second also compares each whole
file byte for byte. Exit 1 indicates a missing file, read error, digest mismatch
or byte difference. Exit 2 indicates invalid usage.

For a negative control, compare a disposable copy with one byte appended to
`pkg/tool/linux_amd64/compile`. Both `compiler` on the copy and `compare`
against the reference must return 1. A missing source archive must also return 1.

A successful comparison establishes file content only. To claim a build from
the Omega seed, retain independent execution logs for each stage, including the
input digests, tool identities, clean output directories, exact commands,
environment, target, start and end times, exit statuses, controls and outputs.
Keep any build started by the host C or Go toolchain labeled as a reference.

## Translate and run the Go 1.4 scanner

Set `G14` to the extracted `go` directory from the pinned bootstrap archive.
Use the native Linux compiler, composer and fresh directory from above. No
Go installation or C compiler is needed for these commands.

```sh
"$D/compose" --manifest tools/goboot/lift.units > "$D/lift.om"
"$OMC" --target "$TARGET" < "$D/lift.om" > "$D/lift"
chmod +x "$D/lift"
"$D/lift" "$G14" > "$D/scanner.om"
"$OMC" --target "$TARGET" < "$D/scanner.om" > "$D/scanner"
chmod +x "$D/scanner"
"$D/scanner" --detail < "$G14/test/helloworld.go"
"$D/compose" --manifest tools/goboot/check.units > "$D/check.om"
"$OMC" --target "$TARGET" < "$D/check.om" > "$D/check"
chmod +x "$D/check"
mkdir "$D/tokens"
timeout 30 "$D/check" "$D/scanner" "$G14" "$D/tokens"
```

The translator verifies the exact bytes of `lex.c`, `go.h`, `y.tab.h`, the
Unicode 6.3 tables and the upstream license before releasing any output. It
parses twelve functions including `_yylex`, `yylex`, `getr` and `escchar`.
It resolves local branches and switch fallthrough, emits Omega expressions and
control flow, and binds the keyword and Unicode tables from these sources.
The generated file includes an Omega host interface and the upstream notice.
Keep the original license with any copies.

The scanner reads a single Go file from standard input. It emits one
`TOKEN number physical-line` per token, including inserted semicolons.
With `--detail`, identifiers have a hexadecimal byte payload. Compound
assignments carry their operator number. Literals carry the pinned Go
kind and either the spelling in hex, the decoded string in hex or the
decimal rune value. For example, an input consisting of the one byte
`x` produces the following two lines.

```text
TOKEN 279 1: 78
TOKEN 59 1
```

Exit 0 means scanning completed. Exit 1 indicates a lexical error and
invalidates the entire trace, including any partial output. Exit 2 means
invalid usage. Other nonzero exits also fail the run. Run the checker with a
fresh directory. It creates files exclusively and refuses to reuse them.

### What the checks establish

The checker pins six upstream inputs and the expected detailed token bytes
by hash. It also exercises invalid character literals, leading and misplaced
byte order marks, implicit termination at EOF and truncated UTF-8 in comments
and strings. To test the source lock, change a byte of `src/cmd/gc/lex.c` in
a disposable copy. The translator must return 1 and write no scanner.

For an independent comparison, build the pinned upstream 6g with debug
information in a separate reference workspace. With its GOROOT set, run
`6g -o check.6 file.go` in a debugger. Break at `lex.c:405` after input setup.
Call `yylex()` repeatedly there until it returns a negative value. Record
each return value and `lineno`. For `LNAME` use `lexbuf`, for `LASOP` use
`yylval.i`, and for `LLITERAL` record `yylval.val.ctype`. Read runes from
`u.xval->a[0]`, strings from the first `u.sval->len` bytes of `u.sval->s`,
and the spelling of numeric literals from `lexbuf`. Require zero errors and
compare every byte of the formatted trace. Invoking the parser changes the
scanner state during imports and may reject otherwise valid tokens.

This is a source-specific translation of the scanner. It has a dedicated
memory layout for lexical values, keeps physical line numbers, and preserves
floating-point spellings for later conversion. It does not implement general
C translation, Go parsing, type checking, arbitrary precision floating-point
semantics, object generation or a complete Go bootstrap.

## Translate the four Go 1.4 host tools

The `host` translator reads the pinned Go sources and writes one standalone
Omega program per tool. The Linux machine that runs each tool can be ARM64
or x86-64. The generated Go object code targets Linux amd64 in both cases.

| Selector | Upstream program | Output |
| --- | --- | --- |
| `6a` | Plan 9 assembler | amd64 object |
| `6c` | Plan 9 C compiler | Runtime objects and layout reports |
| `6g` | Go compiler | Go objects and package archives |
| `6l` | Internal linker | Linux amd64 ELF executable |

Use a new directory for each build. Keep each tool under its original name.
Continue from the composer step above with an absolute `G14` path.

```sh
set -eu
for tool in host toolcheck
do
  "$D/compose" --manifest "tools/goboot/$tool.units" > "$D/$tool.om"
  "$OMC" --target "$TARGET" < "$D/$tool.om" > "$D/$tool"
  chmod +x "$D/$tool"
done
for tool in 6a 6c 6g 6l
do
  "$D/host" "$G14" "$tool" > "$D/$tool.om"
  "$D/host" "$G14" "$tool" --notices > "$D/$tool.notices"
  "$OMC" --target "$TARGET" < "$D/$tool.om" > "$D/$tool"
  chmod +x "$D/$tool"
done
"$D/toolcheck" "$D" "$G14" "$D/check-objects"
```

The [source list](host.sources) fixes the files, their order and SHA-256
values. It covers the transitive Go headers, LICENSE and PATENTS. The
translator verifies the actual bytes before tokenization. It constructs
the opcode and instruction name tables from the pinned header enumerations.
It ignores preexisting generated copies of those two tables. Missing,
changed and unlisted inputs stop translation. The upstream license and
source notices accompany the generated code. Keep the notices with any
redistributed derivatives. The Omega implementation has its own license.

The translator handles the C features and system declarations used by
these particular tools. It preprocesses each file, resolves declarations
and storage, links reachable functions and lowers their control flow to
native Omega procedures. Explicit frames carry the return point, arguments
and local variables through recursive calls. Pointers address a shared
little-endian data segment. The `vr_*.om` modules supply memory, sorting,
numeric operations and Linux file access. Decimal assembly literals use
the translated upstream `fmtstrtod` routine.

Use the normal internal compilation path. External preprocessing, external
linking, Windows output and special diagnostic redirection are outside
this build. Unsupported process operations exit 78. Signals retain the OS
default handling. Host CPU time and caller addresses are unavailable.
The tools assume trusted local inputs and have the invoking user's file
access. This translator targets the pinned bootstrap sources only.

### Reproduce the comparisons

`toolcheck` creates its output directory and rejects reuse. It verifies the
input files, starts each executable with an explicit Go environment and
compares object bytes by SHA-256. The fixtures cover the Linux entry point,
memory operations, all 22 amd64 assembly files under `src/math`, the Linux
vDSO object, the errors package and a main program. Invalid Unicode and an
invalid linker input must produce the expected diagnostics, exit 1 and
leave no object. The expected bytes come from the original Go 1.4 tools
running on Linux amd64 with the same arguments and source path trimming.

For the optional execution test on Linux amd64, use a Go 1.4 tree with
`pkg/linux_amd64/runtime.a` already built. Record its origin and hash. If
it came from a reference build, this tests the compiler and linker against
that library. A seed bootstrap requires its own independently built runtime.

```sh
"$D/toolcheck" "$D" "$G14" "$D/check-run" --link
```

The test runs the ELF and checks both output streams and the exit status.
To independently compare bytes, run the same check again in a new directory
using the original tool directory for the first argument. Compare the
corresponding `.6` files, `errors.a` and `hello` with `cmp`. Keep reference
tools outside the build path. As an input control, append one byte to
`include/u.h` in a disposable source copy and run `host` for `6a`. Require
exit 1, a digest error naming that header and an empty output file.
