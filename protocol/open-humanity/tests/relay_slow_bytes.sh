#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# A request that arrives one byte at a time must not stop the relay, and a silent client must not hold it.
# CPU only, loopback. Only the signature functions are stubbed (every signature is refused); the socket and frame code is real.
# Usage: sh protocol/open-humanity/tests/relay_slow_bytes.sh PORT   (SRC= tests another relay source)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}; P=protocol/open-humanity; port=$1
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
{ echo om2; grep -v '^om2$' "$P/oh_relay_core.om"
  printf 'fn ohtx_ed_pubkey a view uchar * b edit uchar * to void\nend\nfn ohtx_ed_sign a view uchar * b view uchar * n ulong c edit uchar * to void\nend\nfn edverify p view uchar * m view uchar * n ulong s view uchar * o ulong to ulong\nret 0\nend\n'
  grep -v '^om2$' "${SRC:-$P/oh_relay.om}"; } > "$d/s.om"
"$OMC" < "$d/s.om" > "$d/s" || { cat "$d/s"; cp "$d/s.om" "${KEEP:-/dev/null}"; exit 2; }
"$OMC" < "$P/tests/relay_slow_bytes.om" > "$d/c" || { cat "$d/c"; exit 2; }
chmod +x "$d/s" "$d/c"
"$d/s" 127.0.0.1 "$port" > "$d/out" 2>&1 & pid=$!
sleep 1
rc=0; "$d/c" "$port" || rc=1
if ! kill -0 "$pid" 2>/dev/null; then s=0; wait "$pid" || s=$?; echo "RELAY_SLOW FAIL relay exited with status $s"; rc=1; fi
exit $rc
