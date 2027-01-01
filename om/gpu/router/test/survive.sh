#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed requests must not end the router. CPU only: the copy under test has its backend ports and
# /tmp names replaced and an empty HOME, so it cannot reach or start a model server.
# Usage: sh om/gpu/router/test/survive.sh PORT GPU_PORT CPU_PORT   (three unused loopback ports)
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$here/../../../..
[ $# -eq 3 ] || { echo "usage: survive.sh PORT GPU_PORT CPU_PORT"; exit 2; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir "$t/home"
sed -e "s/18091/$2/g" -e "s/18098/$3/g" -e "s#/tmp/omega_#$t/omega_#g" "${SRC:-$here/../omega_router.om}" > "$t/r.om"
"${OMC:-$root/seed/out/omc}" < "$t/r.om" > "$t/r" || { cat "$t/r"; exit 2; }
chmod +x "$t/r"
if strings "$t/r" | grep -qE '18091|18098|^/tmp/omega_'; then echo "SURVIVE FAIL live name left in the test copy"; exit 1; fi
HOME=$t/home sh "$root/tests/http_survive/run.sh" "$1" "$t/r" "$1"
