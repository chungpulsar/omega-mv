---
name: omega-language
description: Write, compile, check and repair Omega (.om) programs with the compiler that printed this skill.
license: MIT
---
<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton -->
# Write a program with Omega

Use the same trusted executable for guidance and compilation. Replace `omc` with
its path. This guide describes the binary in hand. Verify release identity
separately by matching its SHA-256 to a trusted release manifest. Cache
guidance by that digest. The diagnostic source hash in `--agent` identifies
the diagnostic core only. It is also printed in `omc-diag 2` records.

## Start with a complete unit

Read `omc --agent example` for the complete program. It declares read-only
text, enters `fn main to int` and compares the number of bytes written
with the length of the greeting. A short write returns 1.

Run this smoke test in a fresh directory. The example prints `hello, world`
and one newline, then exits 0. Run only trusted programs on a matching host.

```sh
case "$(uname -s)-$(uname -m)" in
  Linux-aarch64) target=a64linux ;;
  Linux-x86_64) target=x86linux ;;
  Darwin-arm64) target=a64macos ;;
  *) exit 1 ;;
esac
omc --agent example > hello.om || exit 1
OMC_DIAGNOSTICS=2 omc --target "$target" --out hello < hello.om || exit 1
chmod +x hello && ./hello
```

List the bundled files with `omc --agent examples`. Retrieve one with
`omc --agent example arrays.om`. Read `arrays.expect` the same way before
running it, then compare the exact output to `arrays.stdout`. A missing
stdout fixture means empty output. The compile and program exit statuses
are separate. The stderr fixtures use the unmodified Linux ARM64 input.
Try `functions.om`, `loops.om` and `om2_tour.om` for working patterns.
Use `err07_type_mismatch.om` for a compiler refusal or `trap3_bounds.om`
for a runtime bounds trap.

## Write and check

- Use one statement per line. Start comments with `note`. Put declarations before functions. Close each function, conditional and loop with `end`.
- Declare `fn twice x int to int`, then `ret mul x 2` and `end` on separate lines. Call it with `y = twice 21`. A function returning a value must return on every path.
- Prefix each operation to its operands. `mul add x 1 2` doubles the sum of x and 1. Use `rem` for remainder. Use `eq` or `ne` to compare. Both operands of `and` and `or` are evaluated.
- Establish types explicitly, for example `x = int 5`. Convert mixed types with a type word. Signed overflow, out-of-range conversions and division by zero can trap.
- Allocate a local array with `a = new uint 8 0` in the function's outer block. Use `for i ulong len a`, `put a i uint i`, then `end`. Guard `get a i` with a separate `if lt i len a` when the index can exceed the array.
- Use `while COND bound N` with a justified iteration bound. A loop that needs another iteration traps. For array parameters use `a view uint *` or `a edit uint *`. Pass `view a` or `edit a` respectively.
- Preserve an existing dialect. For OM-2 features put `om2` before declarations. For native contracts use `requires` at function entry and check the normal and failing inputs.
- In an OM-2 program check `argcnt` first. Pass `argview 1` directly to a read-only byte array parameter to borrow the first argument. Missing arguments trap.
- For a new syntax question, prefer a minimal prefix unit. Use `--mode omi` for infix input and keep compact syntax inside an explicit `short` block.
- For a plain prefix program, prepend a separate `check` line to a copy on stdin to request `omega-diag` output. Compile the original for the executable. Keep a single target selection.

## Repair the first failure

Read stderr and the process status separately. Successful compilation can write
binary bytes to stdout. Use a fresh `--out` path and run only after success.
With `OMC_DIAGNOSTICS=2` an `omc-diag 2` record identifies the line, span,
code and site. For `error 11` run `omc --agent explain 11`. For `site=D245`
run `omc --agent explain D245` on this same build. Fix one cause, then
recompile the same input and check stdout, status and a failing input.

Site lookup includes a repair when all paths at that site use one code.
If `code` is null or differs from the emitted code, use the numeric code
from the record. The site reason is the compiler's registered label and
can describe just one of several paths.

Read the prefix on stderr. For an `irwasm:` diagnostic, use the backend
name with its exit status, for example `omc --agent explain irwasm:20`.
The same number has a different meaning in an `omc:` diagnostic. Use
`omc --agent errors` for the complete catalog in JSON Lines format.
CLI usage errors also exit 2. Look for an actual compiler error record before
interpreting a compiler exit as a source diagnostic. A native program can
return its own status. If a trap is suspected, use its process status, for
example `omc --agent explain 103`, and verify the cause in the source.
Explicit `trap N` exits with status 100 + N. In native programs check
explicit traps first for 108 and 111 through 114.

## Ask this binary

Use `omc --agent lookup NAME` for keyword scope, excerpts and topic IDs.
Follow the returned `topics` with `omc --agent topic ID` for full context.
Null means the keyword tables had no entry. Contextual forms can still exist.
Use `omc --agent topics` for section IDs and `omc --agent topic 9.4` for arrays.
`omc --agent spec` gives the complete bundled Omegese document, including
historical sections. Start with section 9 for the seeded compiler.
Use `omc --help` for commands, `omc --print-langs` for frontend descriptors,
`omc --print-chips` for chip data and `omc --build-app list` for embedded tools.
Check the chosen mode and target with a minimal compile. Device execution
requires a separate test on the device.
