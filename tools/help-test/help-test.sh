#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton
# help-test.sh: checks omc on your computer and writes one report you can post.
#   sh tools/help-test/help-test.sh          processor tests only, about 10 seconds
#   sh tools/help-test/help-test.sh --gpu    also sends small test jobs to an AMD or Intel graphics card
# Linux or macOS. No root, no installs, no network. It writes only to a new folder, build/help-test-<time>.
set -u
cd "$(dirname "$0")/../.." || exit 2
GPU=; case "${1:-}" in '') ;; --gpu) GPU=1 ;; *) sed -n '4,7p' "$0"; exit 2 ;; esac
case "$(uname -s) $(uname -m)" in
  'Linux x86_64') SRC=seed/out/omc-x86_64 T=x86linux ;;
  'Linux aarch64'|'Linux arm64') SRC=seed/out/omc T=a64linux ;;
  'Darwin arm64') SRC=seed/out/omc-macos T=a64macos ;;
  *) echo "omc has no build for $(uname -sm) yet"; exit 2 ;;
esac
[ -f "$SRC" ] && [ -f examples/uncol/gcd.c ] || { echo "missing $SRC or examples/uncol: run this from a clone of the repository"; exit 2; }
D=$PWD/build/help-test-$(date -u +%Y%m%d-%H%M%S); mkdir -p "$D" || exit 2
R=$D/report.txt; W=$D/work; mkdir "$W"; cp "$SRC" "$W/omc"; chmod +x "$W/omc"; O=$W/omc; EX=$PWD/examples/uncol
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -c1-64; }
# lim SECONDS COMMAND...: macOS has no timeout command
lim() { s=$1; shift; exec 3<&0; "$@" <&3 3<&- & p=$!; exec 3<&-; ( sleep "$s"; kill -9 $p ) >/dev/null 2>&1 & k=$!; wait $p 2>/dev/null; r=$?; kill $k 2>/dev/null; wait $k 2>/dev/null; return $r; }
P=0 F=0 N=0
row() { case "$1" in PASS) P=$((P+1)) ;; FAIL) F=$((F+1)) ;; *) N=$((N+1)) ;; esac; printf '%-7s %s\n' "$1" "$2" | tee -a "$R"; }
note() { sed 's/^/        /' "$1" | head -"${2:-12}" >> "$R"; }

{ echo "omc hardware report 1"; date -u +'date    %Y-%m-%dT%H:%M:%SZ'
  echo "omc     $(sha "$O")"; echo "commit  $(git rev-parse HEAD 2>/dev/null || echo unknown)"; echo "system  $(uname -srm)"
  if [ "$T" = a64macos ]; then echo "chip    $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion)"
  else echo "chip    $(sed -n 's/^model name[^:]*: //p;s/^Model[^:]*: //p' /proc/cpuinfo | sort -u | head -2 | tr '\n' ' ')"
    sed -n 's/^CPU implementer[^:]*: /        implementer /p;s/^CPU part[^:]*: /        part /p' /proc/cpuinfo | sort -u
    grep -qi microsoft /proc/version 2>/dev/null && echo "        running under WSL"
    for c in /sys/class/drm/card[0-9]*; do [ -f "$c/device/vendor" ] && echo "gpu     $(cat "$c/device/vendor") $(cat "$c/device/device") driver $(basename "$(readlink "$c/device/driver")")"; done 2>/dev/null | sort -u
  fi; echo; } | tee "$R"

# compile NAME WANTED-EXIT-CODE FILE OPTIONS...: compile, run, compare the exit code
t() { n=$1 w=$2 f=$3; shift 3; rm -f "$W/a"
  lim 20 "$O" "$@" --target $T --out "$W/a" < "$f" > "$W/log" 2>&1; c=$?
  if [ $c != 0 ] || [ ! -s "$W/a" ]; then row FAIL "$n: did not compile, code $c"; note "$W/log"; return; fi
  chmod +x "$W/a"; [ $T = a64macos ] && codesign -s - -f "$W/a" >/dev/null 2>&1
  lim 20 "$W/a" > "$W/log" 2>&1 < /dev/null; c=$?
  if [ $c = "$w" ]; then row PASS "$n"; else row FAIL "$n: ended with $c, expected $w"; note "$W/log"; fi; }
echo 'fn main to int
ret 7
end' > "$W/seven.om"; t "first program" 7 "$W/seven.om"
for l in c csharp:cs cuda:cu dew fsharp:fs go js lean lua python:py rust:rs swift zig; do
  m=${l%:*} e=${l#*:}
  for p in gcd:21 mix:241; do n=${p%:*}
    case $m in lua|swift) t "$m $n" "${p#*:}" "$EX/$n.$e" --lang-spec "$EX/$m.lang.tsv" ;; *) t "$m $n" "${p#*:}" "$EX/$n.$e" --mode $m ;; esac
  done
done
t "omega gcd" 21 "$EX/gcd.om"; t "omega mix" 241 "$EX/mix.om"
echo 'fn main to int
ret nosuchname
end' > "$W/bad.om"; lim 20 "$O" --target $T --out "$W/a" < "$W/bad.om" > "$W/log" 2>&1; c=$?
[ $c = 3 ] && row PASS "wrong program refused" || row FAIL "wrong program: compiler ended with $c, expected 3"

# app NAME: build one of omc's own tools
app() { lim 30 "$O" --build-app "$1" --target $T --out "$W/$1" < /dev/null > "$W/log" 2>&1 && chmod +x "$W/$1" && [ -s "$W/$1" ]; }
# g NAME COMMAND...: exit code 0 passes; the full output goes into the report
g() { n=$1; shift; echo "\$ $*" >> "$R"; ( cd "$W" && lim 60 "$@" ) > "$W/log" 2>&1 < /dev/null; c=$?; [ $c = 0 ] && row PASS "$n" || row FAIL "$n: ended with $c"; note "$W/log" 40; return $c; }
has() { grep -qi "^$1\$" /sys/class/drm/card*/device/vendor /sys/bus/pci/devices/*/vendor 2>/dev/null; }
if [ $T = x86linux ]; then
  if has 0x1002 && app amd-rdna; then
    ( cd "$W" && ./amd-rdna discover ) > "$W/log" 2>&1 < /dev/null; c=$?
    if [ $c = 0 ]; then
      echo '$ ./amd-rdna discover' >> "$R"; note "$W/log" 20
      node=; for n in /sys/class/kfd/kfd/topology/nodes/*; do grep -q '^gfx_target_version 120001$' "$n/properties" 2>/dev/null && node=${n##*/}; done
      for o in vadd_f32 matmul_f32 wmma_bf16 wmma_fp8; do
        "$O" --target gfx1201 --op $o --out "$W/$o.hsaco" < /dev/null; g "Radeon $o, file check" ./amd-rdna check $o $o.hsaco || continue
        if [ -z "$GPU" ]; then row SKIPPED "Radeon $o on the card: add --gpu"; elif [ -z "$node" ]; then row SKIPPED "Radeon $o: no matching node"
        else g "Radeon $o on the card" ./amd-rdna run $o $o.hsaco "$node" 1 || { row SKIPPED "the other Radeon jobs, after a failure"; break; }; fi
      done
    else row SKIPPED "AMD card found, but not one of the RX 9070 or R9700 kind (gfx1201)"; note "$W/log" 6; fi
  fi
  if has 0x8086 && ls /sys/bus/pci/drivers/xe/0000* >/dev/null 2>&1; then
    for a in intel-xe-launch intel-xe3-launch; do app $a || continue
      ( cd "$W" && ./$a probe ) > "$W/log" 2>&1 < /dev/null; c=$?; echo "\$ ./$a probe" >> "$R"; note "$W/log" 20
      if [ $c != 0 ]; then row SKIPPED "Intel $a: this chip is not the one it is for"; elif [ -n "$GPU" ]; then g "Intel $a, first job on the card" ./$a fence-test; else row SKIPPED "Intel $a on the card: add --gpu"; fi
    done
  fi
fi
printf '\nRESULT  %s passed, %s failed, %s skipped\n' $P $F $N | tee -a "$R"
# take out the user name, computer name and home folder
h=$(uname -n); u=$(id -un)
sed -e "s|$PWD|REPO|g" -e "s|${HOME:-/nohome}|HOME|g" "$R" | awk -v h="$h" -v s="${h%%.*}" -v u="$u" '
  function cut(t,x,y, i,o){ if(length(x)<4) return t; while(i=index(t,x)){ o=o substr(t,1,i-1) y; t=substr(t,i+length(x)) } return o t }
  { print cut(cut(cut($0,h,"COMPUTER"),s,"COMPUTER"),u,"USER") }' > "$R.new" && mv "$R.new" "$R"
rm -rf "$W"
echo; echo "Your report: ${R#$PWD/}"; echo "Read it, then paste it into a new issue: https://github.com/drakestapleton/omega-mv/issues/new?template=hardware-report.yml"
[ $F = 0 ]
