#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed, long and early hang-up requests must leave the seats daemon running. CPU only, loopback,
# own runtime folder, and no seat is created.
# Usage: sh research/omega-seats/tests/survive.sh PORT   (uses PORT to PORT+2; SRCDIR= tests other sources)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-$PWD/seed/out/omc}; export OMC
port=$1; S=${SRCDIR:-research/omega-seats/src}; rc=0
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
{ echo om2; for m in state util png seat_core x11_wire proc wayland_wire wayland_comp http_mcp daemon_main; do cat "$S/$m.om"; done; } > "$d/s.om"
"$OMC" < "$d/s.om" > "$d/s" || { cat "$d/s"; exit 2; }
chmod +x "$d/s"
sh tests/http_survive/run.sh "$port" "$d/s" --port "$port" --runtime-dir "$d/r1" || rc=1
PROBE=hangup.om sh tests/http_survive/run.sh $((port+1)) "$d/s" --port $((port+1)) --runtime-dir "$d/r2" || rc=1
port=$((port+2)); u=http://127.0.0.1:$port
serve(){ "$d/s" --port "$port" --runtime-dir "$d/r3" > "$d/out" 2>&1 & pid=$!; sleep 1; }
serve
ask(){ # name, path, then curl arguments; then a harmless request must still be answered
  n=$1; p=$2; shift 2
  curl -s -m 10 -o /dev/null "$@" "$u$p" || true
  c=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$u/v1/health" || true)
  [ "$c" = 200 ] || { echo "SEATS_SURVIVE FAIL after $n"; rc=1; kill "$pid" 2>/dev/null || true; serve; }
}
sp=$(printf '%300s' ''); dg=$(printf '%0100d' 7); long=$(printf '%02000d' 0)
ask control /mcp --data-binary '{"id":1,"method":"ping"}'
ask long-method /mcp --data-binary "{\"id\":1,\"method\":\"$long\"}"
ask long-id /mcp --data-binary "{\"id\":$dg,\"method\":\"ping\"}"
ask long-seat-number "/v1/seats/$dg/pointer"
ask long-token /mcp -H "X-Seat-Token: $long" --data-binary '{"id":1,"method":"tools/call","params":{"name":"seat_click","arguments":{"seat_id":1}}}'
ask spaces-in-token /mcp -H "X-Seat-Token: a$sp" --data-binary '{"id":1,"method":"tools/call","params":{"name":"seat_click","arguments":{"seat_id":1}}}'
[ $rc -ne 0 ] || echo "SEATS_SURVIVE PASS"
exit $rc
