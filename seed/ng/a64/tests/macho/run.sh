#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# The Mach-O mode of ng a64 (`@ng a64 macho`, DESIGN.md section 11), checked in two steps, as the output is for
# another system than the one the compiler runs on.
#   sh seed/ng/a64/tests/macho/run.sh bundle NG DIR   on Linux AArch64, from the omega-mv root. NG is the ng
#       built from seed/ng/ng.units. Every seed/ng/tests/ir/x-*.om, seed/ng/a64/tests/front/*.om and
#       seed/ng/a64/tests/macho/*.om goes through front-ir and opt, then `@ng a64` and `@ng a64 macho`. A unit
#       both targets refuse must give the pinned line in refused.txt. linux-only.txt lists the other refusals and
#       expected ELF status. These ELF runs also match seed/out/omc with a controlled environment. The other
#       ELF statuses and stdout hashes go to DIR/linux.txt, the Mach-O files to DIR/m/. Mutant compilers built with
#       seed/out/omc from a changed a64.om write DIR/mut1/ and DIR/mut2/ plus eight clock controls.
#       A frozen counter (mut7) must exit 2 and a lost seconds field (mut8) must exit 4.
#       mut9..11 inject the maximum signed count, one more nanosecond and the next whole second.
#       mut12 simulates failure with a dirty time slot. mut13 and mut14 supply fixed fractional times.
#       The library fixtures seed/ng/a64/tests/macho/lib/*.om (`target macos`: libfn, libptr, libcall; DESIGN.md
#       section 13) have no ELF: `@ng a64` must refuse each (exit 5, `a64: unsupported 241..243`). Their Mach-O
#       files go to DIR/lib/, what each must give (lib/expect.txt: name, status, stdout sha256) to DIR/lib.txt,
#       and four more mutant compilers write DIR/mut3/ .. DIR/mut6/. libback and libbackobjc are the callback
#       fixtures (DESIGN.md section 14): library code calls the Omega function libback.
#   sh run.sh run DIR                                  on an arm64 Mac, from anywhere (copy DIR and this file).
#       Signs every Mach-O ad hoc, runs it and compares with linux.txt. Negative controls: mut1 (read and write
#       without the CSNEG, so a failed call is plus errno) must change badfd; mut2 (a class-1 global address
#       taken as x28 plus, not minus) must change gtext. Then the library fixtures against lib.txt, with their
#       controls: mut3 (libcall does not store d0 and d1 back) must change libmath; mut4 (libfn gives dlopen for
#       every number) must change libwrite; mut5 (the callback body does not pass x0 on) and mut6 (libcall does
#       not leave its stack pointer for a callback) must change libback.
# Last line: NG-A64-MACHO-BUNDLE OK n, or NG-A64-MACHO PASS / FAIL n. Only OK and PASS exit 0.
set -eu
mode=${1:?usage: run.sh bundle NG DIR | run DIR}
sha() { if command -v sha256sum > /dev/null; then sha256sum | cut -c1-64; else shasum -a 256 | cut -c1-64; fi; }
if [ "$mode" = bundle ]; then
    NG=${2:?}; D=${3:?}
    [ "$(uname -sm)" = "Linux aarch64" ] || { echo "NG-A64-MACHO-BUNDLE NOT_RUN (host is $(uname -sm))"; exit 1; }
    mkdir -p "$D"
    [ -z "$(ls -A "$D")" ] || { echo "FAIL: use an empty bundle directory"; exit 1; }
    mkdir "$D/m" "$D/mut1" "$D/mut2" "$D/mut3" "$D/mut4" "$D/mut5" "$D/mut6" "$D/mut7" "$D/mut8" "$D/lib" "$D/w"
    mkdir "$D/mut9" "$D/mut10" "$D/mut11" "$D/mut12" "$D/mut13" "$D/mut14"
    # the mutant compilers
    mk() { # mk N SED-EXPRESSION
        mkdir -p "$D/w/src$1"; : > "$D/w/ng$1.om"
        while read -r _ p; do
            if [ "$p" = seed/ng/src/a64.om ]; then sed "$2" "$p" > "$D/w/a64-$1.om"
                ! cmp -s "$p" "$D/w/a64-$1.om" || { echo "mutant $1 not applied" >&2; exit 1; }
                cat "$D/w/a64-$1.om" >> "$D/w/ng$1.om"
            else cat "$p" >> "$D/w/ng$1.om"; fi
        done < seed/ng/ng.units
        seed/out/omc < "$D/w/ng$1.om" > "$D/w/ng$1"; chmod +x "$D/w/ng$1"
    }
    mk 1 '/^a6_ew a_csnegx 0 0 0 3 0$/d'
    mk 2 's/^a6_ew a_adr d sub tpc get a_cn 0 0 0 0$/a6_ew a_adr d sub get a_cn 0 tpc 0 0 0/;s/^a6_ew a_subx d 28 d 0 0$/a6_ew a_addx d 28 d 0 0/'
    mk 3 '/^a6_emitw 0x6d040680$/d'
    mk 4 's/^a6_emitw 0xf8707a20$/a6_emitw 0xf9400220/'
    mk 5 '/^a6_emitw 0xaa0003e1$/d'
    mk 6 '/^a6_emitw 0xf9000d33$/d'
    mk 7 's/^a6_emitw 0xd53be040$/a6_emitw 0xd53be000/'
    mk 8 '/^fn a6_mac_real to void$/,/^end$/s/^a6_ew a_ldrx 1 31 0 0 0$/a6_movi 1 0/'
    mk 9 's/^a6_ew a_udivx 2 2 3 0 0$/a6_movi 1 9223372036\na6_movi 2 854775807/'
    mk 10 's/^a6_ew a_udivx 2 2 3 0 0$/a6_movi 1 9223372036\na6_movi 2 854775808/'
    mk 11 's/^a6_ew a_udivx 2 2 3 0 0$/a6_movi 1 9223372037\na6_movi 2 0/'
    # Poison seconds, set x0 to 14, then set carry with SUBS. The error path must ignore the slot.
    mk 12 '/^fn a6_mac_real to void$/,/^end$/s/^a6_ew a_svc 128 0 0 0 0$/a6_movi 1 9223372037\na6_ew a_strx 1 31 0 0 0\na6_movi 0 14\na6_ew a_subsx 31 0 31 0 0/'
    # Simulate success. Use a nonzero high word above tv_usec and clear carry with SUBS.
    mk 13 '/^fn a6_mac_real to void$/,/^end$/s/^a6_ew a_svc 128 0 0 0 0$/a6_movi 1 2\na6_ew a_strx 1 31 0 0 0\na6_movi 2 add shl ulong 1 32 123456\na6_ew a_strx 2 31 1 0 0\na6_ew a_subsx 31 31 1 0 0/'
    mk 14 's/^a6_emitw 0xd53be040$/a6_movi 0 11/;s/^a6_emitw 0xd53be003$/a6_movi 3 4/'
    n=0; : > "$D/linux.txt"; : > "$D/refused.txt"; : > "$D/linux-only.txt"
    only=seed/ng/a64/tests/macho/linux-only.txt
    both=seed/ng/a64/tests/macho/refused.txt
    test -s "$only" && test -s "$both" || { echo "FAIL: missing refusal table"; exit 1; }
    for f in seed/ng/tests/ir/x-*.om seed/ng/a64/tests/front/*.om seed/ng/a64/tests/macho/*.om; do
        b=$(basename "$f" .om)
        [ ! -e "$D/w/$b.ir" ] || { echo "FAIL: duplicate fixture $b"; exit 1; }
        { printf '@ng front-ir\n'; cat "$f"; } | "$NG" > "$D/w/$b.ir" 2> "$D/w/$b.front" || { echo "FAIL $b: front"; exit 1; }
        { printf '@ng opt\n'; cat "$D/w/$b.ir"; } | "$NG" > "$D/w/$b.o.ir" 2> "$D/w/$b.opt"
        [ -s "$D/w/$b.ir" ] && [ -s "$D/w/$b.o.ir" ] && [ ! -s "$D/w/$b.front" ] && [ ! -s "$D/w/$b.opt" ] ||
            { echo "FAIL $b: IR or diagnostics"; exit 1; }
        r1=0; { printf '@ng a64\n'; cat "$D/w/$b.o.ir"; } | "$NG" > "$D/w/$b.elf" 2> "$D/w/$b.e1" || r1=$?
        r2=0; { printf '@ng a64 macho\n'; cat "$D/w/$b.o.ir"; } | "$NG" > "$D/m/$b" 2> "$D/w/$b.e2" || r2=$?
        if grep -q "^$b " "$only"; then
            op=$(grep "^$b " "$only" | cut -d' ' -f2)
            want=$(grep "^$b " "$only" | cut -d' ' -f3)
            printf 'a64: unsupported %s\n' "$op" > "$D/w/$b.want"
            [ $r1 -eq 0 ] && [ -s "$D/w/$b.elf" ] && [ ! -s "$D/w/$b.e1" ] &&
                [ $r2 -eq 5 ] && [ ! -s "$D/m/$b" ] && cmp -s "$D/w/$b.want" "$D/w/$b.e2" ||
                { echo "FAIL $b: expected ELF and Mach-O refusal $op"; exit 1; }
            rm "$D/m/$b"
            seed/out/omc --out "$D/w/$b.ref" < "$f" > "$D/w/$b.ref.out" 2> "$D/w/$b.ref.err"
            [ -s "$D/w/$b.ref" ] && [ ! -s "$D/w/$b.ref.out" ] && [ ! -s "$D/w/$b.ref.err" ] ||
                { echo "FAIL $b: reference build"; exit 1; }
            for fmt in elf ref; do
                chmod +x "$D/w/$b.$fmt"
                st=0
                timeout 10 env -i OMTEST=hello OMEGA_ENV_SECOND=two OMEGA_ENV_EMPTY= "$D/w/$b.$fmt" < /dev/null \
                    > "$D/w/$b.out" 2> "$D/w/$b.err" || st=$?
                [ "$st" = "$want" ] && [ ! -s "$D/w/$b.out" ] && [ ! -s "$D/w/$b.err" ] ||
                    { echo "FAIL $b: $fmt gave $st, want $want and empty streams"; exit 1; }
            done
            echo "$b $op $want" >> "$D/linux-only.txt"
            continue
        fi
        if grep -q "^$b " "$both"; then
            op=$(grep "^$b " "$both" | cut -d' ' -f2)
            printf 'a64: unsupported %s\n' "$op" > "$D/w/$b.want"
            [ $r1 -eq 5 ] && [ $r2 -eq 5 ] && [ ! -s "$D/w/$b.elf" ] && [ ! -s "$D/m/$b" ] &&
                cmp -s "$D/w/$b.want" "$D/w/$b.e1" &&
                cmp -s "$D/w/$b.e1" "$D/w/$b.e2" || { echo "FAIL $b: elf $r1, macho $r2, or another line"; exit 1; }
            rm "$D/m/$b"
            echo "$b $op" >> "$D/refused.txt"; continue
        fi
        [ $r1 -eq 0 ] && [ $r2 -eq 0 ] && [ -s "$D/w/$b.elf" ] && [ -s "$D/m/$b" ] &&
            [ ! -s "$D/w/$b.e1" ] && [ ! -s "$D/w/$b.e2" ] || { echo "FAIL $b: expected two clean builds"; exit 1; }
        chmod +x "$D/w/$b.elf"
        st=0; timeout 60 "$D/w/$b.elf" < /dev/null > "$D/w/$b.out" 2> /dev/null || st=$?
        echo "$b $st $(sha < "$D/w/$b.out")" >> "$D/linux.txt"; n=$((n + 1))
        for k in 1 2; do { printf '@ng a64 macho\n'; cat "$D/w/$b.o.ir"; } | "$D/w/ng$k" > "$D/mut$k/$b" 2> /dev/null || rm -f "$D/mut$k/$b"; done
    done
    LC_ALL=C sort "$D/linux-only.txt" > "$D/w/seen"
    cmp -s "$only" "$D/w/seen" || { echo "FAIL: Linux-only fixture set"; exit 1; }
    LC_ALL=C sort "$D/refused.txt" > "$D/w/seen"
    cmp -s "$both" "$D/w/seen" || { echo "FAIL: common refusal fixture set"; exit 1; }
    for b in badfd gtext; do grep -q "^$b " "$D/linux.txt" || { echo "FAIL: control fixture $b missing"; exit 1; }; done
    grep -Fxq "clocks 73 $(sha </dev/null)" "$D/linux.txt" || { echo "FAIL: Linux clock fixture"; exit 1; }
    grep -Fxq "pool-grow 73 $(printf Q | sha)" "$D/linux.txt" || { echo "FAIL: Linux pool growth"; exit 1; }
    for pair in "x-pool 23" "x-pool-bound 103" "x-pool-widths 0"; do
        grep -Fxq "$pair $(sha </dev/null)" "$D/linux.txt" || { echo "FAIL: $pair"; exit 1; }
    done
    for k in 7 8 9 10 11 12 13 14; do
        { printf '@ng a64 macho\n'; cat "$D/w/clocks.o.ir"; } | "$D/w/ng$k" > "$D/mut$k/clocks"
        [ -s "$D/mut$k/clocks" ] || { echo "FAIL: mut$k did not emit clocks"; exit 1; }
    done
    # the library fixtures: Mach-O only
    nl=0
    for f in seed/ng/a64/tests/macho/lib/*.om; do
        b=$(basename "$f" .om)
        [ ! -e "$D/w/$b.ir" ] || { echo "FAIL: duplicate fixture $b"; exit 1; }
        { printf '@ng front-ir\n'; cat "$f"; } | "$NG" > "$D/w/$b.ir" 2> /dev/null || { echo "FAIL lib $b: front"; exit 1; }
        { printf '@ng opt\n'; cat "$D/w/$b.ir"; } | "$NG" > "$D/w/$b.o.ir"
        r1=0; { printf '@ng a64\n'; cat "$D/w/$b.o.ir"; } | "$NG" > /dev/null 2> "$D/w/$b.e1" || r1=$?
        [ $r1 -eq 5 ] && grep -Eq '^a64: unsupported 24[123]$' "$D/w/$b.e1" || { echo "FAIL lib $b: the ELF target must refuse it (exit $r1)"; exit 1; }
        { printf '@ng a64 macho\n'; cat "$D/w/$b.o.ir"; } | "$NG" > "$D/lib/$b" 2> /dev/null || { echo "FAIL lib $b: macho"; exit 1; }
        for k in 3 4 5 6; do { printf '@ng a64 macho\n'; cat "$D/w/$b.o.ir"; } | "$D/w/ng$k" > "$D/mut$k/$b" 2> /dev/null || rm -f "$D/mut$k/$b"; done
        grep -q "^$b " seed/ng/a64/tests/macho/lib/expect.txt || { echo "FAIL lib $b: no line in expect.txt"; exit 1; }
        nl=$((nl + 1))
    done
    cp seed/ng/a64/tests/macho/lib/expect.txt "$D/lib.txt"
    [ "$(wc -l < "$D/lib.txt" | tr -d ' ')" = "$nl" ] || { echo "FAIL: expect.txt lines and library fixtures differ"; exit 1; }
    rm -rf "$D/w"
    echo "NG-A64-MACHO-BUNDLE OK $n ($(wc -l < "$D/refused.txt" | tr -d ' ') refused by both targets; $(wc -l < "$only" | tr -d ' ') Linux only; $nl library fixtures)"
    exit 0
fi
[ "$mode" = run ] || { echo "usage: run.sh bundle NG DIR | run DIR"; exit 2; }
D=${2:?}
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "NG-A64-MACHO NOT_RUN (host is $(uname -sm))"; exit 1; }
echo "host $(uname -sm) $(sw_vers -productVersion)"
fails=0; same=0
one() { # one DIR NAME -> "status sha"
    [ -s "$D/$1/$2" ] || { echo "FAIL: missing $1/$2" >&2; return 1; }
    case "$(/usr/bin/file -b "$D/$1/$2")" in
        "Mach-O 64-bit executable arm64"*) ;;
        *) echo "FAIL: invalid Mach-O $1/$2" >&2; return 1;;
    esac
    cp "$D/$1/$2" "$D/run.bin" || return 1
    chmod 755 "$D/run.bin" || return 1
    /usr/bin/codesign --force --sign - "$D/run.bin" 2> /dev/null || { echo "FAIL: signing $1/$2" >&2; return 1; }
    /usr/bin/codesign --verify --strict "$D/run.bin" 2> /dev/null || { echo "FAIL: signature $1/$2" >&2; return 1; }
    st=0; /usr/bin/perl -e 'alarm 60; exec @ARGV or exit 127' "$D/run.bin" < /dev/null > "$D/run.out" 2> /dev/null || st=$?
    case "$st" in 126|127|142) echo "FAIL: cannot execute $1/$2 or timed out" >&2; return 1;; esac
    echo "$st $(sha < "$D/run.out")"
}
empty=$(sha </dev/null)
grep -Fxq "clocks 73 $empty" "$D/linux.txt" || { echo "FAIL: missing or invalid clock baseline"; exit 1; }
while read -r b st h; do
    got=$(one m "$b")
    if [ "$got" = "$st $h" ]; then same=$((same + 1)); else fails=$((fails + 1)); echo "FAIL $b: linux $st $h, mac $got"; fi
done < "$D/linux.txt"
echo "PASS-COUNT $same of $(wc -l < "$D/linux.txt" | tr -d ' ') equal their ELF (status and stdout)"
ctl() { # ctl MUTDIR NAME WHAT
    want=$(grep "^$2 " "$D/linux.txt" | cut -d' ' -f2-)
    got=$(one "$1" "$2")
    if [ "$got" != "$want" ]; then echo "PASS control $1 ($3): $2 gives $got, not $want"
    else fails=$((fails + 1)); echo "FAIL control $1 ($3): $2 unchanged"; fi
}
ctl mut1 badfd "no CSNEG after write"
ctl mut2 gtext "class-1 global address added, not subtracted"
for pair in mut7:2 mut8:4 mut9:8 mut10:101 mut11:101 mut12:9 mut13:10 mut14:11; do
    k=${pair%:*}
    want=${pair#*:}
    got=$(one "$k" clocks)
    [ "$got" = "$want $empty" ] || { echo "FAIL control $k: clocks gave $got"; exit 1; }
    echo "PASS control $k: clocks exited $want"
done
ls=0
while read -r b st h; do
    got=$(one lib "$b")
    if [ "$got" = "$st $h" ]; then ls=$((ls + 1)); else fails=$((fails + 1)); echo "FAIL lib $b: want $st $h, mac $got"; fi
done < "$D/lib.txt"
echo "PASS-COUNT $ls of $(wc -l < "$D/lib.txt" | tr -d ' ') library fixtures give their status and stdout"
lctl() { # lctl MUTDIR NAME WHAT
    want=$(grep "^$2 " "$D/lib.txt" | cut -d' ' -f2-)
    got=$(one "$1" "$2")
    if [ "$got" != "$want" ]; then echo "PASS control $1 ($3): $2 gives $got, not $want"
    else fails=$((fails + 1)); echo "FAIL control $1 ($3): $2 unchanged"; fi
}
lctl mut3 libmath "libcall does not store d0 and d1 back"
lctl mut4 libwrite "libfn gives dlopen for every number"
lctl mut5 libback "the callback body does not pass x0 on"
lctl mut6 libback "libcall does not leave its stack pointer for a callback"
rm -f "$D/run.bin" "$D/run.out"
if [ $fails -eq 0 ]; then echo "NG-A64-MACHO PASS"; else echo "NG-A64-MACHO FAIL $fails"; exit 1; fi
