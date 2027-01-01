#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Hostile clients against memlend-server on loopback: wrapped ranges, then malformed WebDAV requests.
# Usage: sh protocol/memlend/tests/hostile.sh PORT [ranges|http]   (uses PORT, PORT+1, PORT+2; SRC= tests another server source)
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
s=$root/protocol/memlend; OMC=${OMC:-$root/seed/out/omc}; p=$1; mode=${2:-all}
d=$(mktemp -d); pid=
trap 'if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi; rm -rf "$d"' EXIT
mk() { out=$1; shift; { echo om2; cat "$@"; } > "$d/u.om"; "$OMC" < "$d/u.om" > "$out" || { cat "$out"; exit 2; }; chmod +x "$out"; }
mk "$d/server" "$s/src/memlend_core.om" "${SRC:-$s/src/memlend_server.om}"
args="--bind-loopback --mb 64 --port $p --dav-port $((p+1)) --nbd-port $((p+2))"
rc=0
if [ "$mode" != http ]; then
  mk "$d/hostile" "$s/src/memlend_core.om" "$s/tests/hostile.om"
  "$d/server" $args > /dev/null & pid=$!
  sleep 1
  "$d/hostile" "$p" || rc=1
  kill "$pid" 2>/dev/null || { echo "MEMLEND_HOSTILE FAIL server gone"; rc=1; }
  wait "$pid" 2>/dev/null || true; pid=
fi
if [ "$mode" != ranges ]; then
  sh "$root/tests/http_survive/run.sh" "$((p+1))" "$d/server" $args || rc=1
fi
exit $rc
