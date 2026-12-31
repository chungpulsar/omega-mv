<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# seed/a0: the first seed made for Aienux

`seedA0.hex` is a handwritten page of 112 words, 448 bytes: a 240-byte Aienux program header and 52 instructions.
It reads hex text from its data section, builds the bytes in memory and compares them with its own running code.
It makes one system call, Aienux exit.

File layout: the 448 bytes, 1,024 zero bytes of work space, this page as text, then the 100-byte signature block.

Exit value: 448 when it built itself. 1 for a bad character, 2 for a word cut short. For any other page it is a
64-bit running sum of the words: add the word, then rotate right by 57.

## The shell

`shell0.hex` is a handwritten page of 53 words, 212 bytes: the first Aienux shell. You type digits, it makes the bytes
and runs them. It reads the same language as `seed0.hex`, so the original page can be typed into it unchanged.

- `!` runs what was typed, then the shell starts over. `=` stops and shows the bytes.
- `#` starts a comment. Any other key takes back the unfinished word, or else the last whole word, and shows `?`.

The kernel gives it three calls: wait for a key (3), show a character (4) and run these bytes (5). A program it starts
has no rights of its own, its own cleared pages, and a clock limit. Up to three programs can be open inside each other.

`sh seed/a0/shell.sh TEST_OUT hand` gives you the keyboard. `sh seed/a0/shell.sh TEST_OUT` sends the keys from a script
and checks the results. Verified on 2026-12-31 (UTC), emulated: shell0 was typed into itself, and that typed copy built
`seed0` (408 bytes) and `hex1` (776 bytes) byte for byte. Physical hardware: `NOT_RUN`. Typed by a person: `NOT_RUN`.

## Test

`sh seed/a0/test.sh OUT_DIR` grows the seed assembler from 408 bytes, builds the Omega Aienux kernel, boots it in QEMU
and runs the 12 programs in `programs/`. It needs Linux AArch64, QEMU, EDK2 firmware and mtools.

Verified on 2026-12-31 (UTC), emulated: seedA0 rebuilds itself, and builds `seed0` (408 bytes) and `hex1` (776 bytes)
byte for byte. The other nine programs are controls: one changed input, two damaged files and six that misbehave.
Physical hardware: `NOT_RUN`.

`aienux/kernel/arm64/program.om` starts the programs. `door/door.s` is the doorway in and out of a program.

## Attack

`sh seed/a0/attack.sh OUT_DIR` uses the kernel that `test.sh` built. Verified on 2026-12-31 (UTC), emulated:

- All 47,632 one-bit changes to the signed seedA0 file are refused.
- After each of 24 hostile signed programs, seedA0 still builds the 408-byte seed exactly.

The first kernel trusted the firmware to keep programs away from the clock. With that access left open, one program
stopped the clock and hung the machine. `door.s` now closes it before every program.

`forge.om` makes signed programs in Omega. Its file for seedA0 equals the one the Rust tool made.

## Limits

- The signature is computed by a program with a public test key. It cannot be written by hand.
- The kernel image is compiled on Linux. QEMU and its firmware are C programs.
- shell0 itself is started from a signed file made on Linux. The bytes typed into it are not signed: whoever holds the
  keyboard decides what runs.
- Four system calls exist: exit, wait for a key, show a character, run bytes. The kernel prints the first 1,024 bytes of a program's data when it ends.
- Programs run one at a time. Capability requests are read but grant nothing.
- The kernel needs a GICv3 interrupt controller and ACPI tables. The Raspberry Pi 5 and the iMac need their own ports.
- Linux refuses the file because of its format. That is a different system contract, not a lock against emulation.
