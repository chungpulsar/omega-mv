#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Gives long addresses to the frontier and water page servers' real request parsing and checks that the
# process survives. Nothing is started, listened on or contacted: main is replaced and the bytes come from memory.
# Usage: sh apps/omega-studio/om/server/tests/viewer_parse_survive.sh   (OMC=path, SRC=folder with other copies)
set -eu
cd "$(dirname "$0")/../.."
OMC=${OMC:-../../../seed/out/omc}
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
cat > "$d/m.om" <<'O'
fn main to int
  a = new uchar 8 0
  z = argread 1 a 0 8
  k = sub get a 0 48
  n = ulong 1
  if eq k 2
    n = ulong 300
  end
  if eq k 3
    n = ulong 600
  end
  if eq k 4
    n = ulong 8187
  end
  put g_req 0 71
  put g_req 1 69
  put g_req 2 84
  put g_req 3 32
  put g_req 4 47
  for i ulong sub n 1 bound 8192
    put g_req add 5 i 97
  end
  put g_req add 4 n 32
  tot = add 5 n
  if lt tot 12
    tot = ulong 12
  end
  if not parse_req_line tot
    ret 90
  end
  if ne get g_st 3 n
    ret 91
  end
  if req_path_has_dotdot
    ret 92
  end
  if ne req_path_eq t_p_root eq k 1
    ret 93
  end
  if gt n 2
    put g_req add 2 n 46
    put g_req add 3 n 46
    if not req_path_has_dotdot
      ret 94
    end
  end
  ret 0
end
O
rc=0
for v in frontier water; do
  c=$v/${v}_serve_core.om; [ -z "${SRC:-}" ] || c=$SRC/${v}_serve_core.om
  cat $v/${v}_serve_linux.om "$c" | awk '/^fn main /{exit} {print}' > "$d/t.om"
  cat "$d/m.om" >> "$d/t.om"
  "$OMC" < "$d/t.om" > "$d/t" || { echo "compile failed: $v"; cat "$d/t"; exit 2; }
  chmod +x "$d/t"
  for k in 1 2 3 4; do
    e=0; "$d/t" "$k" > /dev/null 2>&1 || e=$?
    [ "$e" = 0 ] || { echo "VIEWER_PARSE FAIL $v case $k: status $e"; rc=1; }
  done
done
[ "$rc" = 0 ] && echo "VIEWER_PARSE PASS"
exit "$rc"
