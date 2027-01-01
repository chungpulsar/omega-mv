#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Very wide or tall pictures, pictures with odd compressed data, and a picture in a long chat must not stop the
# qwen4 server. Runs its real picture reader and position tables on the CPU; only the two GPU copies are left out.
# Usage: sh tests/vision_png/qwen4.sh   (OMC=path; CLI=, UNI= test other copies of the two source files)
set -eu
cd "$(dirname "$0")/../.."
OMC=${OMC:-seed/out/omc}; E=om/gpu/engine
CLI=${CLI:-$E/qwen4_nvrm_cli.om}; UNI=${UNI:-$E/qwen4_nvrm_unified.om}
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
part(){ sed -n "/^$1/,/^$2/{ /^$2/d; p; }" "$3"; } # from line $1 up to, not including, line $2
{
  echo om2
  part 'const VIS_WSIZE ' 'global visAttnShm ' "$UNI"
  grep -E '^(const MS_ROPE_DIMS|const MS_MAX_CTX|global engSpec|global engIoBuf|global engRopeFreq) ' "$UNI"
  printf 'global engScratchVa ulong 1\nglobal engRopeVa ulong 1\nglobal ecReqBuf uchar 16777216\n'
  part 'fn engSinCore ' 'fn engPutU32Io ' "$UNI"
  part 'fn engPutU32Io ' 'fn engGetU32Io ' "$UNI"
  printf 'fn engGpuCopy a ulong b ulong n ulong to bool\nret true\nend\n'
  part 'fn visEnsurePng ' 'fn visAlign64 ' "$CLI"
  part 'fn visAddPosAndBuildRope ' 'fn visPrepQOne ' "$CLI"
  part 'fn visFillMRopeRow ' 'fn visRestoreRope1D ' "$CLI" | sed 's/^if ne mapwrite .*/if false/'
  cat tests/vision_png/qwen4_main.om
} > "$d/t.om"
"$OMC" < "$d/t.om" > "$d/t" || { cat "$d/t"; exit 2; }
"$OMC" < tests/vision_png/mkpng.om > "$d/mkpng" || { cat "$d/mkpng"; exit 2; }
chmod +x "$d/t" "$d/mkpng"; rc=0
one(){ # name, width, height, empty blocks, tokens in the chat, answer wanted
  "$d/mkpng" "$2" "$3" "$4" > "$d/p.png"; s=0
  got=$("$d/t" "$5" < "$d/p.png") || s=$?
  [ "$s" = 0 ] && [ "$got" = "$6" ] || { echo "VISION_PNG FAIL qwen4 $1: status $s, answer '$got', wanted '$6'"; rc=1; }
}
one control 640 480 0 1000 '1008'
one wide 4000 100 0 1000 '1020'
one tall 100 4000 0 1000 '1020'
one one-pixel-high 8192 1 0 1000 '1024'
one many-empty-blocks 64 64 1048577 1000 '256'
one long-chat 640 480 0 40000 '1008'
[ $rc -ne 0 ] || echo "VISION_PNG PASS qwen4"
exit $rc
