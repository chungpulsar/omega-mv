#!/bin/sh
# SPDX-License-Identifier: MIT
# Build one of the two firmware units, then check the actual published bytes.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
case ${2-pi5} in
  pi5) unit=pi5_memlend; name=BOOTAA64.EFI ;;
  spark) unit=spark_memlend; name=SPARK.EFI ;;
  *) echo "usage: $0 [output.efi [pi5|spark]]" >&2; exit 2 ;;
esac
[ "$#" -le 2 ] || exit 2
mkdir -p "$root/build/memlend"
dest=${1-"$root/build/memlend/$name"}
[ -n "$dest" ] && [ ! -L "$dest" ] && [ ! -d "$dest" ] || exit 2
case $dest in /*) ;; *) dest=$PWD/$dest ;; esac
cd "$root"
work=$(mktemp -d "$root/build/memlend/efi.XXXXXXXX")
stage=
cleanup() {
  if [ -n "$stage" ]; then rm -f -- "$stage"; fi
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 2' INT TERM
export TMPDIR="$work"
sha256sum -c seed/out/omc.sha256
[ "$(grep -c "^$unit " aienux/units.tsv)" = 1 ]
parts=$(grep "^$unit " aienux/units.tsv | cut -d' ' -f2-)
for part in $parts; do
  cat "$part"
  printf '\n'
done > "$work/unit.om"
timeout -k 5 90 ./seed/out/omc < "$work/unit.om" > "$work/raw.efi"
timeout -k 5 60 ./seed/out/omc < aienux/pi5/dory2/m2/src/pi5_pe_gicv2.om > "$work/gicv2"
chmod +x "$work/gicv2"
timeout 60 "$work/gicv2" "$work/raw.efi" "$work/image.efi"
file -b "$work/image.efi" | grep -Ei 'PE32\+.*EFI application.*(Aarch64|ARM64)'
# Disassemble the executable section, independent of the GICv2 converter.
dis=$(command -v llvm-objdump || command -v llvm-objdump-18 || command -v llvm-objdump-16)
"$dis" -d "$work/image.efi" > "$work/image.dis"
grep -Eq '[[:space:]]blr[[:space:]]+x16' "$work/image.dis"
if grep -iE '\b(dit|svc|icc_[a-z0-9_]+|ich_[a-z0-9_]+)\b' "$work/image.dis"; then
  echo 'Unexpected instruction in firmware' >&2
  exit 1
fi
stage=$(mktemp "$(dirname -- "$dest")/.memlend.XXXXXXXX")
cp "$work/image.efi" "$stage"
chmod 644 "$stage"
mv -f -- "$stage" "$dest"
stage=
printf '%s bytes=%s ' "$unit" "$(wc -c < "$dest")"
sha256sum "$dest"
