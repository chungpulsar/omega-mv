<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Visor

Visor is the Aienux program runner. It takes the place of the shell. It is part of the Aienux system (`visor.om`): there
are no files, no process copying, no Linux-style calls and no outside system beneath it.

- Every input, output and program is an object, known by its SHA-256 fingerprint. Names exist only inside a list.
- A program is a signed Aienux program with no rights of its own. It gets its input as memory, leaves its output in
  memory, and is cleared away when it ends.
- A list is one step per line: `take`, `run`, `fails`, `same`, `differ`, `is`, `say`. The first failed step ends it.
  `visor.om` describes each one.

`seed.list` is the first list. It takes the place of the checks in `seed/a0/test.sh`: the seed builds itself (448
bytes), `seed0` (408 bytes) and `hex1` (776 bytes), and eight bad or hostile programs are refused or stopped.

Boot media: the list is `\EFI\VISOR\LIST`; boot objects are `\EFI\VISOR\O00` to `O31`, found by fingerprint, so their
order does not matter.
`seed.list` needs these files as boot objects: `seed/a0/programs/P02.AIEN` and `P04.AIEN` to `P11.AIEN`,
`seed/a0/seedA0.hex`, `seed/rung0/seed0.hex`, `seed/rung1/hex1.hex`, `aienux/visor/seed0-changed.hex` and
`aienux/visor/tiny`.

## State

Verified on 2026-12-31 (UTC), emulated only (QEMU `virt`): `sh aienux/visor/test.sh TEST_OUT` runs `seed.list` (normal
and reversed object order, 41 steps) and 21 negative and adversarial lists. Physical hardware: `NOT_RUN`.

Not done yet:

- The kernel and the boot disk are still built on Linux, with `seed/a0/test.sh`.
- Objects live in memory. They are not yet kept in the Aienux store, and there is no capability check, typed message or
  event record around a step.
- The compiler cannot yet produce programs for this kind of input and output, so only the seed programs run here.
