#!/bin/sh
# SPDX-License-Identifier: MIT
# Git supplies %O %A %B. Only replace %A with a complete result.
set -eu
[ "$#" = 3 ] || exit 2
z="$HOME/.local/bin/zinga"
d=$(mktemp -d "$2.zinga.XXXXXXXX")
trap 'rm -r "$d"' EXIT
trap 'exit 2' HUP INT TERM
rc=0
"$z" merge "$1" "$2" "$3" >"$d/out" || rc=$?
case $rc in
    0|20)
        # Zinga walks lines in lockstep. Check whole declarations and align
        # independent additions before retrying a shape refusal.
        seed/out/omc < "$(dirname "$0")/align.om" >"$d/align"
        chmod +x "$d/align"
        if "$d/align" "$1" "$2" "$3" 3>"$d/base" 4>"$d/ours" 5>"$d/theirs" >"$d/expected"; then
            if [ "$rc" = 20 ]; then
                rc=0
                "$z" merge "$d/base" "$d/ours" "$d/theirs" >"$d/out" || rc=$?
            fi
            if [ "$rc" = 0 ] && cmp -s "$d/expected" "$d/out"; then
                mv "$d/out" "$2"
                exit 0
            fi
        fi ;;
    10) cat "$d/out" >&2 ;;
    *) echo "zinga merge failed (rc=$rc)" >&2; exit 1 ;;
esac
# Diagnostics are not source. Keep both complete inputs for manual resolution.
{
    printf '<<<<<<< ours\n'
    cat "$2"
    printf '\n=======\n'
    cat "$3"
    printf '\n>>>>>>> theirs\n'
} >"$d/conflict"
mv "$d/conflict" "$2"
exit 1
