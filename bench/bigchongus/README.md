<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# BigChongus on Linux ARM64

This experiment uses the Rust subset common to the original Rust and Blood
source. The executable is produced by Omega's Rust frontend. The compiler
does not use the generator, line count, program name, expected answer or
the verifier. Use the BigChongus generator that ships with the workload.
Build the tools below from the repository root, with OMC set to the
candidate compiler and OUT set to a fresh directory on a suitable filesystem.

```sh
set -eu
"$OMC" --out "$OUT/audit" < bench/bigchongus/audit.om
{ echo om2; cat seed/uncol/rust_stream.om bench/bigchongus/physical.om; } |
    "$OMC" --out "$OUT/physical"
{ echo om2; cat core/physis/self/observe.om core/physis/self/profitability.om bench/bigchongus/measure.om; } |
    "$OMC" --out "$OUT/measure"
```

## What is measured

Generate the original source once, check its digest against the workload,
and pass the same read-only file on stdin to every invocation. Time the
compiler from process launch through the final rename, including dispatch,
parsing, code generation and linking. Time execution separately. Recheck
the source digest after the series. Each run needs a new output directory.

```sh
/usr/bin/time -v -o "$OUT/build" nice -n19 ionice -c3 prlimit --as=85899345920 -- \
    "$OMC" --mode rust --out "$OUT/bench" < "$SOURCE"
/usr/bin/time -v -o "$OUT/run" "$OUT/bench"
"$OUT/audit" "$LINES" < "$OUT/bench"
sha256sum "$OUT/bench"
```

The limit applies per process. GNU time reports the largest individual
resident set. This is a shared-host experiment. A machine-wide memory
ceiling, a cold disk and exclusive CPU access are separate conditions.

The serial reference uses the explicit `--stream` option. The ordinary
command tests the seekable input path. It uses the available CPU set and
source extent to choose the number of concurrent processes. Linux workers
parse from known boundaries and share only the ordered symbol directory.
A worker can take the next interval as a slot opens. Address assignment
precedes independent relocation and writes. Every child must succeed before
the parent commits the staged file. A missed split, unsorted exports or
an unavailable host facility falls back to the serial path. Unsupported
scalar syntax can retry the general frontend. Non-Linux ARM64 builds use
the existing dispatcher. A pipe does not enable automatic parallel mode.

The optimizer shares validated straight-line bodies with decimal fields.
It checks all other bytes and the width, syntax and range of each field.
It packs only when complete literal pairs save more than the policy's
64-bit allowance. Calls and conditional returns keep their full records.
Each interval owns its native templates. Different CPU affinities can
therefore change executable layout. Compare hashes under fixed affinity.

## Interpretation and controls

The audit reads a generated program's ELF in file order. It recomputes
the recurrence, checks every literal, child pointer, checkpoint, entry
position and file size, and allows a new native template at a shard
boundary. Its output gives helper count, leaf count, arithmetic steps,
native bodies, native bytes, record bytes, ELF length, corresponding wide
literal bytes, stored literal bytes and compact steps. It checks compact accumulator instructions, the entry stub and template
structure. It executes no submitted instructions. Always run the program
as a separate check. Change the final checkpoint and require exit 1.
Change an early literal and require both a wrong result and an audit
failure. Append a stray top-level delimiter and require rejection while
preserving any existing output.

Feed `physical` a single complete packable leaf. It times the byte-copy
loop, lexer, instruction emitter and validated reuse in memory. These
overlapping operations are diagnostic samples and cannot be added to
predict end-to-end time. Empty input must fail.

Pass one reference and nine elapsed times in GNU time m:ss.cc form to
`measure`. Results are integer centiseconds and a truncated ratio in
thousandths. The Physis comparison charges the entire observed range as
uncertainty. With three arguments, use measured read time (m:ss.cc),
total user CPU seconds (s.cc) and buffered output time (m:ss.cc).
The modeled overlap takes the maximum of those stages with CPU work
distributed uniformly across the available CPUs. The serial estimate sums
them. Neither model includes all kernel work or contention. Keep raw
wall times, cache state, faults and host conditions with the result.
