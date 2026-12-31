#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/bare/run.sh OUT: grow the compiler on an emulated chip with nothing on it but the 12-word seed, and compare
# every output with the same step built on Linux from the 408-byte seed. Emulated, not hardware. Linux aarch64 host.
# Only seed.hex is placed in memory. Everything else arrives as keys: floor.hex and hex1 as typed digits, then the
# rest as text. The host's part is to send the keys and read the screen.
set -eu
[ -n "${1:-}" ] || { echo "usage: seed/bare/run.sh OUT" >&2; exit 2; }
R=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd); mkdir -p "$1"; W=$(cd "$1" && pwd); cd "$R"
hx() { sh seed/rung0/load0.sh "$1" "$2"; chmod +x "$2"; }
# The comparison side: the old ladder, on Linux.
hx seed/rung0/seed0.hex "$W/seed0"; "$W/seed0" < seed/rung1/hex1.hex > "$W/hex1"; chmod +x "$W/hex1"
"$W/hex1" < seed/rung2/asm2.hex1 > "$W/asm2"; chmod +x "$W/asm2"
cat seed/rung2/table.s2 seed/rung3/table3.s2 seed/rung4/table4.s2 seed/rung4/om4.s > "$W/om4.in"
"$W/asm2" < "$W/om4.in" > "$W/om4"; chmod +x "$W/om4"
"$W/om4" < seed/omc/omc.om > "$W/core1"; chmod +x "$W/core1"
"$W/core1" < seed/omc/omc.om > "$W/core2"; chmod +x "$W/core2"
"$W/core2" < seed/omc/omc.om > "$W/core3"; cmp "$W/core2" "$W/core3"
"$W/core2" < seed/omc/uni/omc_compose.om > "$W/compose"; chmod +x "$W/compose"
"$W/compose" < seed/omc/uni/omc-uni.units > "$W/full.om"
"$W/core2" < "$W/full.om" > "$W/full1"; chmod +x "$W/full1"
"$W/full1" < "$W/full.om" > "$W/full2"; chmod +x "$W/full2"
"$W/full2" < "$W/full.om" > "$W/full3"; cmp "$W/full2" "$W/full3"
# The keys. A word is typed lowest digit group first, exactly as it stands on its page.
typed() { od -An -v -tx4 "$1" | tr -s ' \n' '\n\n' | grep . | tr 'abcdef' ':;<=>?' | tr '\n' ' ' | sed 's/ $//'; printf '\r'; }
text() { cat "$@"; printf '\004'; }
hx seed/bare/seed.hex "$W/seed.bin"; hx seed/bare/floor.hex "$W/floor.bin"; hx seed/rung1/hex1.hex "$W/hex1.page"
keys() {
  typed "$W/floor.bin"; typed "$W/hex1.page"
  text seed/rung2/asm2.hex1; text "$W/om4.in"
  text seed/omc/omc.om; text seed/omc/omc.om; text seed/omc/omc.om
  text "$W/full.om"; text "$W/full.om"; text "$W/full.om"
}
typed "$W/floor.bin" > "$W/want"; typed "$W/hex1.page" >> "$W/want"
cat "$W/asm2" "$W/om4" "$W/core1" "$W/core2" "$W/core3" "$W/full1" "$W/full2" "$W/full3" >> "$W/want"
at=$(sed -n 's/.*Place it at \(0x[0-9a-f]*\).*/\1/p' seed/bare/seed.hex)
: > "$W/screen"; rm -f "$W/fifo"; mkfifo "$W/fifo"
qemu-system-aarch64 -M virt,gic-version=3 -cpu max -m 5G -display none -monitor none -net none -serial stdio \
  -device loader,file="$W/seed.bin",addr="$at",force-raw=on -device loader,addr="$at",cpu-num=0 \
  < "$W/fifo" > "$W/screen" & q=$!
trap 'kill $q 2>/dev/null || true' EXIT INT TERM
exec 3> "$W/fifo"; keys >&3 & k=$!
full=$(wc -c < "$W/want"); last=-1; same=0
while kill -0 $q 2>/dev/null; do
  sleep 5; n=$(wc -c < "$W/screen")
  [ "$n" -ge "$full" ] && break
  if [ "$n" -eq "$last" ]; then same=$((same + 1)); else same=0; fi; last=$n
  [ $same -lt 300 ] || break
done
sleep 2; kill $q 2>/dev/null || true; kill $k 2>/dev/null || true
if cmp -s "$W/want" "$W/screen"; then echo "BARE PASS (EMULATED): $(wc -c < "$W/screen") bytes, every one as expected"
else echo "BARE FAIL: got $(wc -c < "$W/screen") of $full bytes"; cmp "$W/want" "$W/screen" || true; exit 1; fi
