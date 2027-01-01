#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Starts a server, runs probe.om against it on 127.0.0.1, and checks the same process is still up.
# Usage: sh tests/http_survive/run.sh PORT server [args...]   (OMC=path overrides seed/out/omc)
# PROBE=hangup.om runs the early hang-up test instead of probe.om.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OMC=${OMC:-$here/../../seed/out/omc}
port=$1; shift
d=$(mktemp -d)
"$OMC" < "$here/${PROBE:-probe.om}" > "$d/probe" || { cat "$d/probe"; exit 2; }
chmod +x "$d/probe"
"$@" > "$d/out" 2>&1 < /dev/null &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
sleep 1
rc=0
"$d/probe" "$port" || rc=1
if ! kill -0 "$pid" 2>/dev/null; then
  s=0; wait "$pid" || s=$?
  echo "HTTP_SURVIVE FAIL server exited with status $s"; rc=1
fi
exit $rc
