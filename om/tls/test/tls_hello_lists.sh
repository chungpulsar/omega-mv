#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Runs tls_hello_lists.om against every TLS server that parses a ClientHello. CPU only, no sockets.
# Usage: sh om/tls/test/tls_hello_lists.sh   (OMC=path overrides seed/out/omc)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
T=om/tls
rc=0
for s in "$T/tls_linux_transport.om $T/tls_server.om" \
  protocol/edge/om/tls_server.om protocol/edge/om/tls_server_v3.om \
  protocol/edge/om/tls_server_v3_r0.om; do
  { printf 'om2\n'
    cat $T/sha2.om $T/hkdf.om $T/x25519.om $T/aesgcm.om $T/chacha.om $T/ec.om $T/ecdh.om \
      $T/ecdsa_sign.om $s $T/test/tls_hello_lists.om; } > "$d/t.om"
  "$OMC" < "$d/t.om" > "$d/t" || { echo "compile failed: $s"; cat "$d/t"; exit 1; }
  chmod +x "$d/t"
  echo "== ${s##* }"
  "$d/t" < /dev/null || rc=1
done
exit $rc
