#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
tools=tools/bazinga-soak
driver=$tools/zinga-git-merge-driver.sh
wall=$tools/check-soak-firewall.sh
z="$HOME/.local/bin/zinga"
mkdir -p build/bazinga-soak
d=$(mktemp -d "$root/build/bazinga-soak/gate.XXXXXXXX")
trap 'rm -rf "$d"' EXIT
trap 'exit 2' HUP INT TERM
fail() { echo "BAZINGA FAIL $*" >&2; exit 1; }
expect() {
    want=$1
    shift
    rc=0
    "$@" || rc=$?
    [ "$rc" = "$want" ] || fail "expected $want got $rc for $*"
}
sh "$wall"
# Use a private index based on HEAD. No release file is written.
(
    export GIT_INDEX_FILE="$d/index"
    git read-tree HEAD
    path=si/release/CURRENT.tsv
    blob=$(git rev-parse HEAD:LICENSE)
    git update-index --cacheinfo "100644,$blob,$path"
    expect 1 sh "$wall" >"$d/firewall.log" 2>&1
    grep -F 'FIREWALL FAIL protected' "$d/firewall.log"
    echo "PASS CURRENT.tsv staged mutation refused"
    # The mutant drops just the index check. Keep repository-relative paths.
    mkdir "$d/mutant"
    sed 's/! git diff --cached --quiet .*; then/false; then/' "$wall" >"$d/mutant/firewall.sh"
    sh "$d/mutant/firewall.sh" >"$d/mutant.log"
    grep -q 'FIREWALL PASS' "$d/mutant.log" || fail 'index mutant undetected'
    echo "KILLED M1 missing index comparison accepted staged mutation"
)
printf 'fn main to int\nret sub add leftval rightval 42\nend\n' >"$d/base"
printf 'fn leftval to int\nret 17\nend\n' >"$d/add1"
printf 'fn rightval to int\nret 25\nend\n' >"$d/add2"
cat "$d/base" "$d/add1" >"$d/ours"
cat "$d/base" "$d/add2" >"$d/theirs"
cat "$d/ours" "$d/add2" >"$d/expected"
seed/out/omc <"$tools/align.om" >"$d/align"
chmod +x "$d/align"
"$d/align" "$d/base" "$d/ours" "$d/theirs" 3>"$d/b" 4>"$d/o" 5>"$d/t" >"$d/check"
"$z" merge "$d/b" "$d/o" "$d/t" >"$d/merged"
cmp "$d/expected" "$d/merged"
echo "PASS aligned disjoint additions zinga rc=0"

printf 'fn main to int\nx = int 1\nret add x 2\nend\n' >"$d/common"
sed 's/int 1/int 3/' "$d/common" >"$d/left"
sed 's/int 1/int 4/' "$d/common" >"$d/right"
expect 10 "$z" merge "$d/common" "$d/left" "$d/right"
cp "$d/left" "$d/result"
expect 1 sh "$driver" "$d/common" "$d/result" "$d/right"
grep -q '^<<<<<<< ' "$d/result"
grep -q '^>>>>>>> ' "$d/result"
echo "PASS semantic conflict zinga rc=10 driver rc=1"
sed 's/^    10).*/    10) exit 0 ;;/' "$driver" >"$d/mutant/driver.sh"
cp "$d/left" "$d/result"
expect 0 sh "$d/mutant/driver.sh" "$d/common" "$d/result" "$d/right"
echo "KILLED M2 conflict returned success"
sed 's/x 2/x 5/' "$d/common" >"$d/other"
cp "$d/left" "$d/result"
expect 1 sh "$driver" "$d/common" "$d/result" "$d/other"
echo "PASS divergent edits on separate lines of same function refused"

# Exercise actual Git dispatch, staging and marker retention in a disposable repo.
(
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    git init -q -b fixture "$d/git"
    cd "$d/git"
    git config user.name 'Bazinga fixture'
    git config user.email fixture@invalid.example
    mkdir -p "$tools" seed
    ln -s "$root/seed/out" seed/out
    cp "$root/.gitattributes" .
    cp "$root/$tools/"*.sh "$root/$tools/align.om" "$tools/"
    sh "$tools/setup-merge-driver.sh"
    commit_case() {
        cp "$d/$1" test.om
        git add test.om .gitattributes
        git commit -qm "$1"
    }
    commit_case base
    git switch -qc other
    commit_case theirs
    git switch -q fixture
    commit_case ours
    git merge -q --no-edit other
    cmp test.om "$d/expected"
    seed/out/omc <test.om >"$d/test"
    chmod +x "$d/test"
    "$d/test"
    echo "PASS automatic Git merge compiled and ran both additions"
    commit_case common
    git switch -qc conflicting
    commit_case right
    git switch -q fixture
    commit_case left
    expect 1 git merge -q --no-edit conflicting
    git ls-files -u -- test.om | grep -q ' 3[[:space:]]'
    grep -q '^<<<<<<< ours' test.om
    grep -q '^>>>>>>> theirs' test.om
    grep -q '^x = int 3' test.om
    grep -q '^x = int 4' test.om
    echo "PASS Git halted with unmerged stages and both sides"
)
echo 'BAZINGA SOAK PASS mutants=2/2'
