#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Starts the public web worker (one process, no shared sockets) and sends address lines whose first word is as
# long as the line allows. The worker must close each one and keep serving. CPU only, 127.0.0.1 only.
# Usage: sh protocol/edge/tests/proxy_long_word.sh PORT   (OMC=path, SRC=another edge_v3_http_opt.om)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}; P=protocol/edge/om; T=om/tls; port=$1
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
{ echo om2
  cat $T/sha2.om $T/hkdf.om $T/x25519.om $T/aesgcm.om $T/chacha.om $P/chacha_fast.om $T/ec.om $T/ecdh.om \
    $P/ecdsa_sign.om $P/tls_cipher_r2.om $P/tls_server_v3_opt.om $P/edge_v3_rl.om "${SRC:-$P/edge_v3_http_opt.om}" \
    $P/edge_v3_vhosts_opt.om $P/edge_v3_worker_opt.om; } > "$d/w.om"
"$OMC" < "$d/w.om" > "$d/w" || { cat "$d/w"; exit 2; }
cat > "$d/c.om" <<'O'
om2
text t_pre "PROXY TCP4 "
note Sends "PROXY TCP4 " then n digits and a line end. Prints the number of bytes that came back.
fn main to int
  a = new uchar 16 0
  sa = new uchar 16 0
  b = new uchar 200 49
  k = argread 1 a 0 15
  port = ulong 0
  for i ulong ulong k bound 15
    port = add mul port 10 ulong sub get a i 48
  end
  k2 = argread 2 a 0 15
  n = ulong 0
  for i ulong ulong k2 bound 15
    n = add mul n 10 ulong sub get a i 48
  end
  put sa 0 2
  put sa 2 uchar shr port 8
  put sa 3 uchar and port 255
  put sa 4 127
  put sa 7 1
  for i ulong 11
    put b i get t_pre i
  end
  m = add 11 n
  put b m 13
  put b add m 1 10
  fd = socknew 2 1 0
  if ne connect int fd sa 0 16 0
    ret 3
  end
  x = send int fd b 0 add m 2 0
  if le waitio int fd 1 2000000000 0
    ret 4
  end
  r = recv int fd b 0 200 0
  if gt r 0
    ret 5
  end
  ret 0
end
O
"$OMC" < "$d/c.om" > "$d/c" || { cat "$d/c"; exit 2; }
chmod +x "$d/w" "$d/c"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$d/k.pem" -out "$d/c.pem" \
  -days 2 -subj /CN=hopbot.org 2>/dev/null
"$d/w" hopbot "$port" "$d/c.pem" "$d/k.pem" --bench --workers 1 --proxy > "$d/out" 2>&1 < /dev/null &
pid=$!
sleep 1
for n in 20 64 65 90 95; do
  s=0; "$d/c" "$port" "$n" || s=$?
  if ! kill -0 "$pid" 2>/dev/null; then
    s=0; wait "$pid" || s=$?; pid=
    echo "PROXY_LONG_WORD FAIL after $n: worker exited with status $s"; exit 1
  fi
  [ "$s" = 0 ] || { echo "PROXY_LONG_WORD FAIL $n: client status $s"; exit 1; }
done
echo "PROXY_LONG_WORD PASS 5"
