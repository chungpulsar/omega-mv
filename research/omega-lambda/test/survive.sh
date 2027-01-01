#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed, long and early hang-up requests must leave the lambda server running. CPU only, loopback.
# Usage: sh research/omega-lambda/test/survive.sh PORT   (uses PORT to PORT+2; SRC= tests another server source)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-$PWD/seed/out/omc}; export OMC
port=$1; L=research/omega-lambda/om; rc=0
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
{ echo om2; cat si/inspector/src/proc/crypto/sha256.om $L/lambda_core.om "${SRC:-$L/lambda_server.om}"; } > "$d/s.om"
"$OMC" < "$d/s.om" > "$d/s" || { cat "$d/s"; exit 2; }
chmod +x "$d/s"
sh tests/http_survive/run.sh "$port" "$d/s" "$port" "$OMC" || rc=1
PROBE=hangup.om sh tests/http_survive/run.sh $((port+1)) "$d/s" $((port+1)) "$OMC" || rc=1
port=$((port+2))
"$d/s" "$port" "$OMC" > "$d/out" 2>&1 & pid=$!
sleep 1
sp=$(printf '%300s' ''); dg=$(printf '%0100d' 7)
ask(){ # name, then curl arguments; then a harmless request must still be answered
  n=$1; shift
  curl -s -m 10 -o /dev/null "$@" "http://127.0.0.1:$port/invoke" || true
  c=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/health" || true)
  [ "$c" = 200 ] || { echo "LAMBDA_SURVIVE FAIL after $n"; rc=1; }
}
ask control --data-binary '{"code":"bad"}'
ask spaces-before-body --data-binary "$sp{\"code\":\"bad\"}"
ask spaces-after-key --data-binary "{\"code\"$sp:\"bad\"}"
ask spaces-before-value --data-binary "{\"code\":$sp\"bad\"}"
ask long-number --data-binary "{\"code\":\"bad\",\"memo\":$dg}"
ask long-header-number -H "X-Lambda-Memo: $dg" --data-binary bad
[ $rc -ne 0 ] || echo "LAMBDA_SURVIVE PASS"
exit $rc
