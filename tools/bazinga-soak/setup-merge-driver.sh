#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
cd "$(dirname "$0")/../.."
test -x "$HOME/.local/bin/zinga"
# Never enable extensions or change the shared configuration of a linked tree.
if [ "$(git config --bool --get extensions.worktreeConfig || :)" = true ]; then
    scope=--worktree
elif [ "$(git rev-parse --git-dir)" = "$(git rev-parse --git-common-dir)" ]; then
    scope=--local
else
    echo "Linked worktree needs extensions.worktreeConfig" >&2
    exit 1
fi
git config "$scope" merge.zinga.name 'Bazinga declaration merge for Omega'
git config "$scope" merge.zinga.recursive binary
git config "$scope" merge.zinga.driver 'sh tools/bazinga-soak/zinga-git-merge-driver.sh %O %A %B'
git check-attr merge -- probe.om | grep -Fx 'probe.om: merge: zinga'
