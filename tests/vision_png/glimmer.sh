#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Very wide or tall pictures and pictures with odd compressed data must not stop the glimmer server. Runs its real
# picture reader, position tables and patch merge on the CPU; the picture model itself is left out.
# Usage: sh tests/vision_png/glimmer.sh   (OMC=path; SRC= tests another copy of glimmer_vision.om)
set -eu
cd "$(dirname "$0")/../.."
OMC=${OMC:-seed/out/omc}; G=apps/omega-noca/glimmer; SRC=${SRC:-$G/glimmer_vision.om}
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
part(){ sed -n "/^$1/,/^$2/{ /^$2/d; p; }" "$3"; } # from line $1 up to, not including, line $2
{
  echo om2
  grep -hE '^const VIS_|^global vis' "$SRC"
  echo 'global ecReqBuf uchar 16777216'
  awk '/^fn engSinCore |^fn engMathSinCos64 /{p=1} p{print} /^end$/{e=1} /^fn /{e=0} p&&/^$/{p=0}' $G/*.om
  part 'fn visFloor ' 'fn visFastExpNegF32 ' "$SRC"
  part 'fn visEnsurePng ' 'fn visInitLuts ' "$SRC"
  part 'fn visComputeAxisTap ' 'fn visLnOneRow ' "$SRC"
  part 'fn visPixelShuffle ' 'fn visUploadHidAndRopeToShm ' "$SRC"
  cat tests/vision_png/glimmer_main.om
} > "$d/t.om"
"$OMC" < "$d/t.om" > "$d/t" || { cat "$d/t"; exit 2; }
"$OMC" < tests/vision_png/mkpng.om > "$d/mkpng" || { cat "$d/mkpng"; exit 2; }
chmod +x "$d/t" "$d/mkpng"; rc=0
one(){ # name, width, height, empty blocks, answer wanted
  "$d/mkpng" "$2" "$3" "$4" > "$d/p.png"; s=0
  got=$("$d/t" < "$d/p.png") || s=$?
  [ "$s" = 0 ] && [ "$got" = "$5" ] || { echo "VISION_PNG FAIL glimmer $1: status $s, answer '$got', wanted '$5'"; rc=1; }
}
one control 640 480 0 936
one wide 4000 50 0 568
one tall 50 4000 0 568
one longest 7100 1 0 1016
one too-long 8192 1 0 refused
one many-empty-blocks 64 64 1048577 16
[ $rc -ne 0 ] || echo "VISION_PNG PASS glimmer"
exit $rc
