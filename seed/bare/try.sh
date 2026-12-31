#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/bare/try.sh: type into the 12-word seed yourself, on an emulated chip with nothing else on it.
# Quit with Ctrl-A then x. Emulated, not hardware.
set -eu
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
sh "$R/seed/rung0/load0.sh" "$R/seed/bare/seed.hex" "$W/seed.bin"
at=$(sed -n 's/.*Place it at \(0x[0-9a-f]*\).*/\1/p' "$R/seed/bare/seed.hex")
echo "The seed is waiting. Type:  =2800820 ;9000020 14000000   then Enter. It should print A."
qemu-system-aarch64 -M virt,gic-version=3 -cpu max -m 5G -display none -nic none -serial mon:stdio \
  -device loader,file="$W/seed.bin",addr="$at",force-raw=on -device loader,addr="$at",cpu-num=0
