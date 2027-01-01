#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Starts the mail edge gate and the mail page server on empty temporary folders, 127.0.0.1 only, sends odd
# requests and checks that each server still answers its health page.
# Usage: sh apps/omega-post/tests/serve_survive.sh PORT   (uses PORT to PORT+13; OMC=path, DIR=folder holding other src/ and vendor/)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}; A=${DIR:-apps/omega-post}; port=$1; rc=0
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
V=$A/vendor/crypto; S=$A/src
{ echo om2
  for f in $V/sha256-om2 $V/ct_cmp $V/ct_x25 $V/x25519 $V/ct_cc $V/ct_p1 $V/chacha $V/poly $V/sha512 $V/ed25519 \
    $V/ed_sign $S/wire/endian $S/wire/bond $S/wire/capsule $S/wire/state_obj $S/policy/caps $S/policy/replay \
    $S/policy/admit $S/bridge/sanitize $S/bridge/classify $S/bridge/cortex_client $S/bridge/mailhand_bridge \
    $S/bridge/ingest_cmd $S/net/aead_cp $S/net/peer_transport $S/net/edge_gate $S/ui/hud_api $S/cli/main; do
    sed 's/^export fn /fn /' "$f.om" | grep -v '^om2$'
  done; } > "$d/p.om"
"$OMC" < "$d/p.om" > "$d/p" || { echo "compile failed"; cat "$d/p"; exit 2; }
cat > "$d/c.om" <<'O'
om2
text t_h1 "GET /health HTTP/1.1\r\n\r\n"
text t_h2 "GET /api/post/health HTTP/1.1\r\n\r\n"
text t_in "POST /ingress HTTP/1.1\r\nContent-Length:"
text t_rv "POST /api/post/cap/revoke HTTP/1.1\r\nContent-Length: 400\r\n\r\n{\"cap_id\""
text t_end "\r\n\r\n"
global b uchar 65536
global bn ulong 1

fn add_t t view uchar * to void
  n = get bn 0
  for i ulong len t bound 256
    put b add n i get t i
  end
  put bn 0 add n len t
end

fn fill c uchar k ulong to void
  n = get bn 0
  for i ulong k bound 65536
    put b add n i c
  end
  put bn 0 add n k
end

note Prints nothing. Exit 0: an answer came. 4: none within 2 s. 5: closed without an answer.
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
  fd = socknew 2 1 0
  if ne connect int fd sa 0 16 0
    ret 3
  end
  put bn 0 0
  if eq m 0
    add_t t_h1
  end
  if eq m 1
    add_t t_h2
  end
  if eq m 2
    fill 97 30000
  end
  if and ge m 3 le m 6
    add_t t_in
  end
  if eq m 3
    fill 32 100
    fill 48 1
  end
  if eq m 4
    fill 48 40
  end
  if eq m 5
    fill 97 600
  end
  if eq m 6
    fill 51 3
  end
  if and ge m 3 le m 6
    add_t t_end
  end
  if eq m 7
    add_t t_rv
    fill 32 391
  end
  x = send int fd b 0 get bn 0 0
  if eq m 6
    for i ulong 333
      e0 = waitio int fd 1 1000000
      y = send int fd b 0 1 0
    end
  end
  if le waitio int fd 1 2000000000 0
    ret 4
  end
  r = recv int fd b 0 200 0
  if le r 0
    ret 5
  end
  ret 0
end
O
"$OMC" < "$d/c.om" > "$d/c" || { cat "$d/c"; exit 2; }
chmod +x "$d/p" "$d/c"; mkdir "$d/s" "$d/w" "$d/dr"; : > "$d/caps"
start() {
  case $1 in edge) "$d/p" edge-serve "$port" "$d/caps" "$d/s" 1 1000 > /dev/null 2>&1 & ;;
    page) "$d/p" hud-serve "$port" "$d/caps" "$d/s" "$d/dr" "$d/w" 1000 > /dev/null 2>&1 & ;; esac
  pid=$!; sleep 0.2
}
run() { # SERVER HEALTH CASES
  for m in $3; do
    start "$1"
    "$d/c" "$m" "$port" > /dev/null 2>&1 || [ "$m" != "$2" ] || { echo "MAIL_SERVE FAIL $1: control"; rc=1; }
    if "$d/c" "$2" "$port" > /dev/null 2>&1; then kill "$pid"; wait "$pid" 2>/dev/null || true
    else
      kill "$pid" 2>/dev/null || true
      e=0; wait "$pid" 2>/dev/null || e=$?
      echo "MAIL_SERVE FAIL $1 case $m: server ended, status $e"; rc=1
    fi
    pid=; port=$((port + 1))
  done
}
run edge 0 "0 2 3 4 5 6"
run page 1 "1 2 3 4 5 6 7"
[ "$rc" = 0 ] && echo "MAIL_SERVE PASS"
exit "$rc"
