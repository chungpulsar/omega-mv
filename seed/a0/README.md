<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# seed/a0: the first seed made for Aienux

`seedA0.hex` is a handwritten page of 112 words, 448 bytes: a 240-byte Aienux program header and 52 instructions.
It reads hex text from its data section, builds the bytes in memory and compares them with its own running code.
It makes one system call, Aienux exit.

File layout: the 448 bytes, 1,024 zero bytes of work space, this page as text, then the 100-byte signature block.

Exit value: 448 when it built itself. 1 for a bad character, 2 for a word cut short. For any other page it is a
64-bit running sum of the words: add the word, then rotate right by 57.

## Status, 2026-12-31 UTC: prototype

Run in QEMU on the Aienux Rust kernel at 3d26618eb0604ebc6a04330e4256da939f30de5a, `seed0b-qualification` build.

| Input | Exit | Result |
|---|---|---|
| its own page | `0x1c0` | rebuilt itself, 448 bytes |
| `seed/rung0/seed0.hex` | `0xbabcd7385315b8fa` | matches the sum of the 408-byte seed0 |
| `seed/rung1/hex1.hex` | `0x85fd78cd75eee239` | matches the sum of the 776-byte hex1 |
| seed0 page, one digit changed | `0xbabcd7385315b8ea` | the change shows |
| signature or code byte changed | none | see the run log; expected refusal |

Physical hardware: `NOT_RUN`. The running sum is not a cryptographic hash.

## Limits

- The signature is computed by a tool with a public test key. It cannot be written by hand.
- The kernel that ran it is written in Rust. The Omega kernel does not start programs of this kind yet.
- Aienux programs cannot yet write a file, so the built bytes stay in memory and only the exit value comes out.
- Linux refuses the file because of its format. That is a different system contract, not a lock against emulation.
