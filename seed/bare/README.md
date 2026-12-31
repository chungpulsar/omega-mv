<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# The bare seed

A second route up to the compiler that starts from nothing but a chip. It does not use `seed0` (the 408 bytes).

- `seed.hex`: 12 words, 48 bytes. The only thing placed in memory. It waits for a key, shows it, and turns typed digits
  into words. Space ends a word. Enter runs what was typed.
- `floor.hex`: 120 words, 480 bytes, typed into the seed. It stands where Linux stood, with five requests: read, write,
  end, and two ways to ask for memory. A program's output is kept and becomes the next program.
- Then `hex1` (typed as digits from its own page), `asm2`, `om4` and the compiler, the same source files the 408 route
  uses.
- `run.sh OUT` does the whole route on an emulated chip and compares every output, byte for byte, with the same step
  built on Linux from the 408 bytes.

## Why these choices

- Sixteen digits `0123456789:;<=>?` are sixteen characters in a row, so turning a key into its value is one subtraction.
- The seed has no error handling and no editing. A wrong key gives a wrong word; start again.
- It assumes a serial port that firmware has already set up (PL011 at 0x09000000 on the emulated `virt` machine).

## Limits

- Emulated only. Physical hardware: `NOT_RUN`. Typed by a person: `NOT_RUN`: a script sends the keys.
- The page words were produced with a Linux assembler, then written out by hand-readable listing. They can be checked
  against the Arm manual (DDI 0487) without trusting that assembler.
- `hex1`, `asm2` and `om4` are reused, not rewritten. They were first grown from the 408 bytes.
