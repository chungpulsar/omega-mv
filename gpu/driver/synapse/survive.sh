#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed, long and early hang-up requests must leave both synapse servers running. CPU only.
# Usage: sh gpu/driver/synapse/survive.sh PORT   (uses PORT to PORT+3; SRCDIR= tests other sources)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}; export OMC
port=$1; rc=0
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
for s in synapse_serve synapse_gateway; do
  for p in probe.om hangup.om; do
    sed "s/^const SERVE_PORT .*/const SERVE_PORT ulong $port/" "${SRCDIR:-gpu/driver/synapse/src}/$s.om" > "$d/s.om"
    "$OMC" < "$d/s.om" > "$d/s" || { cat "$d/s"; exit 2; }
    chmod +x "$d/s"; echo "== $s $p"
    PROBE=$p sh tests/http_survive/run.sh "$port" "$d/s" || rc=1
    port=$((port+1))
  done
done
exit $rc
