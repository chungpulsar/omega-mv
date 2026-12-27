<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# BigChongus Audit and Measurement Probes

Standalone Pure Seeded OM-2 benchmark audit and Physis measurement tools for scalar Rust stream outputs (`bench/bigchongus/audit.om` and `bench/bigchongus/measure.om`).

The compiler's `seed/uncol/rust_stream.om` stays cross-platform across Linux AArch64, Linux x86-64, and Apple Silicon macOS (`--mode rust --stream`).

## Build

From the repository root, with `OMC` set to the candidate compiler and `OUT` set to a fresh directory:

```sh
set -eu
"$OMC" --out "$OUT/audit" < bench/bigchongus/audit.om
{ echo om2; cat core/physis/self/observe.om core/physis/self/profitability.om bench/bigchongus/measure.om; } |
    "$OMC" --out "$OUT/measure"
```

## Tools

- `audit.om`: Reads a generated AArch64 ELF executable in file order without executing submitted instructions, recomputes the recurrence, and checks literals, child pointers, checkpoints, entry position, and file size.
- `measure.om`: Takes one reference and nine elapsed GNU `time` (`m:ss.cc`) measurements, reporting integer centiseconds, truncated ratio in thousandths, and Physis decision with the full observed range charged as uncertainty.
