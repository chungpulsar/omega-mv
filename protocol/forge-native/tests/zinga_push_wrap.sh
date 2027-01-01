#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Starts the store server (TCP, then UDP) on an empty temporary folder, 127.0.0.1 only, and pushes records with a
# length so large that the size sum wraps. The server must refuse them and still answer its own sync client.
# Usage: sh protocol/forge-native/tests/zinga_push_wrap.sh PORT   (OMC=path, DIR=folder with the zinga files)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}; port=$1; rc=0
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
cat > "$d/c.om" <<'O'
om2
text t_w "OMZGW1"
text t_u "OMZGU1"
global b uchar 65536

fn put64 o ulong v ulong to void
  for i ulong 8
    put b add o i uchar and shr v mul i 8 255
  end
end

note 1 PORT: TCP push, length 2^64-1.  2 PORT: UDP push, 20 pieces of a 2^63 byte record.
fn main to int
  a = new uchar 16 0
  sa = new uchar 16 0
  z = argread 1 a 0 15
  m = sub get a 0 48
  k = argread 2 a 0 15
  port = ulong 0
  for i ulong ulong k bound 15
    port = add mul port 10 ulong sub get a i 48
  end
  put sa 0 2
  put sa 2 uchar shr port 8
  put sa 3 uchar and port 255
  put sa 4 127
  put sa 7 1
  fd = long 0
  if eq m 1
    fd = socknew 2 1 0
  else
    fd = socknew 2 2 0
  end
  if ne connect int fd sa 0 16 0
    ret 3
  end
  if eq m 1
    for i ulong 6
      put b i get t_w i
    end
    put b 6 5
    put64 7 0
    put64 15 18446744073709551615
    x = send int fd b 0 23 0
    for r ulong 8
      e = waitio int fd 1 100000000
      if gt e 0
        ret 0
      end
      y = send int fd b 0 65536 0
      if le y 0
        ret 0
      end
    end
    ret 0
  end
  for i ulong 6
    put b i get t_u i
  end
  put b 6 5
  put b 12 127
  put b 15 1
  put b 17 9
  put64 28 9223372036854775808
  for p ulong 20
    put b 8 uchar p
    put64 20 0
    put64 36 mul p 1024
    put b 44 0
    put b 45 4
    x = send int fd b 0 1072 0
    e = waitio int fd 1 20000000
  end
  ret 0
end
O
"$OMC" < "$d/c.om" > "$d/c" || { cat "$d/c"; exit 2; }
chmod +x "$d/c"
one() { # NAME FOLDER
  z=$2; s=$(dirname "$z")/crypto; [ -d "$s" ] || s=$4
  { echo om2; cat "$s/sha256.om" "$s/sha512.om" "$s/ed25519.om" "$s/ed_sign.om"
    for u in defs plat_linux io store lattice merge derive crumb net udp export collider main; do
      [ ! -f "$z/zinga_$u.om" ] || cat "$z/zinga_$u.om"
    done; } > "$d/z.om"
  "$OMC" < "$d/z.om" > "$d/z" || { echo "compile failed: $1"; cat "$d/z"; exit 2; }
  awk '/zp_bind_in int lfd 1 port/ { print "put zg_ip 0 127"; print "put zg_ip 3 1"; sub(/lfd 1/, "lfd 0") } { print }' \
    "$d/z.om" > "$d/s.om"
  "$OMC" < "$d/s.om" > "$d/s" || { echo "compile failed: $1"; exit 2; }
  chmod +x "$d/z" "$d/s"
  for m in 1 2; do
    case $m in 1) sv=serve; cl=sync;; 2) sv=serve-udp; cl=sync-udp;; esac
    rm -rf "$d/a" "$d/b"
    "$d/s" $sv "$d/a" "$3" > /dev/null 2>&1 & pid=$!
    sleep 0.3
    "$d/z" $cl "$d/b" 127.0.0.1 "$3" > /dev/null 2>&1 || { echo "ZINGA_PUSH FAIL $1 $sv: control, no answer"; rc=1; }
    "$d/c" $m "$3" || true
    sleep 0.3
    if "$d/z" $cl "$d/b" 127.0.0.1 "$3" > /dev/null 2>&1 && kill -0 "$pid" 2>/dev/null; then
      kill "$pid"; wait "$pid" 2>/dev/null || true
    else
      kill "$pid" 2>/dev/null || true
      e=0; wait "$pid" 2>/dev/null || e=$?
      echo "ZINGA_PUSH FAIL $1 $sv: server ended, status $e"; rc=1
    fi
    pid=
  done
}
c=protocol/forge-native/om/crypto
if [ -n "${DIR:-}" ]; then one given "$DIR" "$port" $c; else
  one forge-native protocol/forge-native/om/zinga "$port" $c
  one bazinga protocol/bazinga/om/zinga $((port + 1)) $c
fi
[ "$rc" = 0 ] && echo "ZINGA_PUSH PASS"
exit "$rc"
