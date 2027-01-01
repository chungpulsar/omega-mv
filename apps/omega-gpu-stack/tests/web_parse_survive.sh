#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Gives long addresses and numbers to the web page server's real request parsing and checks that the process
# survives. Nothing is started, listened on or contacted: main is replaced, the bytes come from memory, and
# the GPU launcher is left out (gb10_stub_macos.om takes its place).
# Usage: sh apps/omega-gpu-stack/tests/web_parse_survive.sh   (OMC=path, SRC=other web_server.om)
set -eu
cd "$(dirname "$0")/.."
R=../..; OMC=${OMC:-$R/seed/out/omc}; web=${SRC:-web_server.om}
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
cat > "$d/m.om" <<'O'
text tt_get "GET /api/ink/splat?"
text tt_x "x="
text tt_end " HTTP/1.1\r\n"

global tt_n ulong 1

fn tt_add t view uchar * to void
  n = get tt_n 0
  for i ulong len t bound 256
    put ws_req add n i get t i
  end
  put tt_n 0 add n len t
end

fn tt_fill c uchar k ulong to void
  n = get tt_n 0
  for i ulong k bound 16384
    put ws_req add n i c
  end
  put tt_n 0 add n k
end

fn main to int
  a = new uchar 8 0
  z = argread 1 a 0 8
  k = sub get a 0 48
  put tt_n 0 0
  tt_add tt_get
  if eq k 2
    tt_fill 97 1200
    tt_fill 38 1
  end
  if eq k 3
    tt_fill 97 16000
    tt_fill 38 1
  end
  tt_add tt_x
  if eq k 4
    tt_fill 48 30
  end
  if eq k 5
    tt_fill 48 400
  end
  tt_fill 55 1
  tt_add tt_end
  if not ws_parse_request get tt_n 0
    ret 90
  end
  if not ws_query_has t_ws_q_x
    ret 91
  end
  if ws_query_has t_ws_q_step
    ret 92
  end
  l = ws_query_get t_ws_q_x
  v = ws_parse_qbuf_i64 l
  if and lt k 5 ne v 7
    ret 93
  end
  ret 0
end
O
awk '/^fn gx_fail /{exit} {print}' gb10_exec.om > "$d/gx.om"
cat $R/si/directives/om2.om $R/om/encoder/bw_enc_sm121.om common.om "$d/gx.om" gb10_stub_macos.om \
  stack_cells_core.om stack_cells_libs.om ink_sim.om galaxy_sim.om > "$d/t.om"
awk '/^fn main /{exit} {print}' "$web" >> "$d/t.om"
cat os_linux.om "$d/m.om" >> "$d/t.om"
"$OMC" < "$d/t.om" > "$d/t" || { echo "compile failed"; cat "$d/t"; exit 2; }
chmod +x "$d/t"
rc=0
for k in 1 2 3 4 5; do
  e=0; "$d/t" "$k" > /dev/null 2>&1 || e=$?
  [ "$e" = 0 ] || { echo "WEB_PARSE FAIL case $k: status $e"; rc=1; }
done
[ "$rc" = 0 ] && echo "WEB_PARSE PASS"
exit "$rc"
