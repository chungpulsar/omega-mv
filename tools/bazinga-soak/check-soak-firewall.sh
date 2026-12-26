#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
root=$(git rev-parse --show-toplevel)
cd "$root"
prior=2269698eecdb0e57af9d98a0f947e02d50238573
base=e32373a436843033015f7bde0e21c25044ee0b38
git merge-base --is-ancestor "$base" HEAD
set -- si/release/CURRENT.tsv 'seed/out/omc*' si/release-2.0.4
# Check history as well as the index, so a later revert cannot hide a leak.
# Before the canonical MIT merge, every soak commit must still match the
# original base. After it, including the merge itself, require main verbatim.
history=$(git rev-list "$base..HEAD")
changed=
for rev in $history; do
    expected=$prior
    if git merge-base --is-ancestor "$base" "$rev"; then expected=$base; fi
    if ! git diff --quiet "$expected" "$rev" -- "$@"; then changed=$rev; break; fi
done
if [ -n "$changed" ] || ! git diff --cached --quiet "$base" -- "$@"; then
    echo "FIREWALL FAIL protected commit or index $changed" >&2
    exit 1
fi
for path in si/release/CURRENT.tsv seed/out/omc seed/out/omc-macos seed/out/omc-x86_64 seed/out/omc*.sha256; do
    if [ ! -f "$path" ] || [ -L "$path" ] ||
       [ "$(git hash-object --no-filters "$path")" != "$(git rev-parse --verify "$base:$path")" ]; then
        echo "FIREWALL FAIL bytes $path" >&2
        exit 1
    fi
done
[ -z "$(git ls-files --others -- "$@")" ] || { echo "FIREWALL FAIL extra release files" >&2; exit 1; }
git diff --quiet "$base" -- "$@" || { echo "FIREWALL FAIL missing or modified release files" >&2; exit 1; }
[ -f si/release-2.0.4/SHA256SUMS.txt ] || exit 1

umask 077
mkdir -p build/bazinga-soak
d=$(mktemp -d build/bazinga-soak/ledger.XXXXXXXX)
trap 'rm -r "$d"' EXIT
trap 'exit 2' HUP INT TERM
z="$HOME/.local/bin/zinga"
"$z" keygen "$d/hot" "$d/public" >/dev/null
"$z" keygen "$d/cold" "$d/guardian" >/dev/null
"$z" init "$d/soak" "$d/hot" "$d/guardian"
[ "$(head -c 6 "$d/soak/zinga.seg")" = OMZG01 ]
"$z" verify "$d/soak"
# merge is a stateless operation. It must not advance the signed frontier.
cp "$d/soak/frontier.sha256" "$d/before"
printf 'fn left to int\nret 1\nend\nfn right to int\nret 2\nend\n' >"$d/base"
sed 's/ret 1/ret 3/' "$d/base" >"$d/ours"
sed 's/ret 2/ret 4/' "$d/base" >"$d/theirs"
sed 's/ret 2/ret 4/' "$d/ours" >"$d/expected"
"$z" merge "$d/base" "$d/ours" "$d/theirs" >"$d/out"
cmp "$d/expected" "$d/out"
"$z" verify "$d/soak"
cmp "$d/before" "$d/soak/frontier.sha256"
echo "FIREWALL PASS base=$base OMZG01 init verify merge verify"
