#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Gives long requests to the Studio server's real request parsing and checks that the process survives.
# Nothing is started, listened on or contacted: main is replaced and the request bytes come from memory.
# Usage: sh apps/omega-studio/om/server/tests/parse_survive.sh   (OMC=path, SRC=folder with other copies)
set -eu
cd "$(dirname "$0")/.."
OMC=${OMC:-../../../../seed/out/omc}
core=${SRC:-.}/serve_core.om; one=${SRC:-.}/omega_verdant_serve.om; forge=${SRC:-../forge}/workspace.om
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
cat > "$d/m.om" <<'O'
text tt_get "GET "
text tt_forge "/studio/forge/?project="
text tt_end " HTTP/1.1\r\n"
text tt_cl "Content-Length: "
text tt_mode "{\"mode\":"
text tt_fin "\r\n\r\n"

global tt_n ulong 1

fn tt_add t view uchar * to void
  n = get tt_n 0
  for i ulong len t bound 256
    put g_req add n i get t i
  end
  put tt_n 0 add n len t
end

fn tt_fill c uchar k ulong to void
  n = get tt_n 0
  for i ulong k bound 131072
    put g_req add n i c
  end
  put tt_n 0 add n k
end

fn main to int
  a = new uchar 8 0
  z = argread 1 a 0 8
  k = sub get a 0 48
  put tt_n 0 0
  tt_add tt_get
  if eq k 1
    tt_add part tt_forge 0 14
  end
  if eq k 2
    tt_fill 47 1
    tt_fill 97 3000
  end
  if eq k 3
    tt_add part tt_forge 0 15
    tt_fill 97 40
  end
  if eq k 4
    tt_add tt_forge
    tt_fill 97 100
  end
  if ge k 5
    tt_fill 47 1
  end
  tt_add tt_end
  tt_add tt_cl
  if eq k 5
    tt_fill 32 50
  end
  c = uchar 48
  if eq k 6
    tt_fill 57 40
  end
  tt_fill c 1
  tt_add tt_fin
  h = get tt_n 0
  tt_add tt_mode
  if eq k 7
    tt_fill 32 60
  end
  if eq k 8
    tt_fill 57 40
  end
  tt_fill 125 1
  n = get tt_n 0
  if not parse_req_line n
    ret 90
  end
  p = get g_st ulong 6
  l = get g_st ulong 7
  r = fg_route
  if lt r 4
    ok = fg_params
    if ne ok eq k 1
      ret 91
    end
  end
  t = path_has_traversal p l
  e = path_eq p l t_p_root
  if and ge k 5 not e
    ret 92
  end
  hh = find_hdr_end n
  if ne hh h
    ret 93
  end
  cl = find_clen hh
  m = req_parse_uint_after hh n t_k_mode ulong 2
  ret 0
end
O
rc=0
for v in core one; do
  case $v in core) cat serve_linux.om "$core" "$forge";; one) cat "$one";; esac |
    awk '
      !f && $1 == "fn" && $2 == "main" { f = 1; n = 1; next }
      f { if ($1 == "if" || $1 == "while" || $1 == "for") n++; else if ($1 == "end" && --n == 0) f = 0; next }
      { print }' > "$d/t.om"
  cat "$d/m.om" >> "$d/t.om"
  "$OMC" < "$d/t.om" > "$d/t" || { echo "compile failed: $v"; cat "$d/t"; exit 2; }
  chmod +x "$d/t"
  for c in 1 2 3 4 5 6 7 8; do
    e=0; "$d/t" "$c" > /dev/null 2>&1 || e=$?
    [ "$e" = 0 ] || { echo "STUDIO_PARSE FAIL $v case $c: status $e"; rc=1; }
  done
done
[ "$rc" = 0 ] && echo "STUDIO_PARSE PASS"
exit "$rc"
