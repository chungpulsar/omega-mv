#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Hands single connections to the real connection handler of the GPU model servers and checks that the process
# survives. No server is started and nothing can be launched: main and run_inference are replaced, and each
# connection is made inside the test process on 127.0.0.1. CPU only.
# Usage: sh tests/gpu_serve/conn_survive.sh [hangup|malformed]   (OMC=path, SRC=folder with other copies)
set -eu
cd "$(dirname "$0")/../.."
OMC=${OMC:-seed/out/omc}
case ${1:-all} in hangup) cases=2;; malformed) cases="1 3 4 5 6 7";; *) cases="1 2 3 4 5 6 7";; esac
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
rc=0
for f in gpu/nvidia/hopper/serve/omega_serve_nv.om gpu/amd/serve/omega_serve_amd.om gpu/spark/vendors/amd/amd_serve.om; do
  s=$f; [ -z "${SRC:-}" ] || s=$SRC/$(basename "$f")
  awk '
    !f && $1 == "fn" && ($2 == "main" || $2 == "run_inference") { f = 1; n = 1; next }
    f { if ($1 == "if" || $1 == "while" || $1 == "for") n++; else if ($1 == "end" && --n == 0) f = 0; next }
    { print }' "$s" > "$d/t.om"
  grep '^fn run_inference' "$s" >> "$d/t.om"
  printf 'ret false\nend\n' >> "$d/t.om"
  cat tests/gpu_serve/conn_main.om >> "$d/t.om"
  "$OMC" < "$d/t.om" > "$d/t" || { echo "compile failed: $s"; cat "$d/t"; exit 2; }
  chmod +x "$d/t"
  for c in $cases; do
    e=0; "$d/t" "$c" < /dev/null > /dev/null 2>&1 || e=$?
    [ "$e" = 0 ] || { echo "GPU_SERVE FAIL $(basename "$f") case $c: status $e"; rc=1; }
  done
done
[ "$rc" = 0 ] && echo "GPU_SERVE PASS"
exit "$rc"
