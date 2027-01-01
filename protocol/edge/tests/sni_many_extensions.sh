#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# A TLS greeting with hundreds of extensions, or a long list of names, must not stop the TLS name router.
# Usage: sh protocol/edge/tests/sni_many_extensions.sh PORT   (OMC=path; SRC= tests another source file)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-seed/out/omc}
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
"$OMC" < "${SRC:-protocol/edge/om/omega_sni.om}" > "$d/sni" || { cat "$d/sni"; exit 2; }
chmod +x "$d/sni"; "$d/sni" "$1" --sandbox > "$d/out" 2>&1 & pid=$!
sleep 1; rc=0
python3 - "$1" <<'PY' || rc=1
import socket, struct, sys
port = int(sys.argv[1])
def hello(ext):
    body = b"\x03\x03" + bytes(32) + b"\0" + b"\0\x02\x13\x01" + b"\x01\0" + struct.pack(">H", len(ext)) + ext
    hs = b"\x01" + struct.pack(">I", len(body))[1:] + body
    return b"\x16\x03\x01" + struct.pack(">H", len(hs)) + hs
def names(body):
    return struct.pack(">HHH", 0, len(body) + 2, len(body)) + body
cases = [
    ("control", hello(names(b"\0\0\x0bunknown.org"))),
    ("600 empty extensions", hello(struct.pack(">HH", 0x1234, 0) * 600)),
    ("100 names of another kind", hello(names(b"\x01\0\0" * 100))),
    ("empty record", b"\x16\x03\x01\0\0"),
]
for name, data in cases:
    try:
        s = socket.create_connection(("127.0.0.1", port), 3)
        s.sendall(data); s.settimeout(5)
        try: s.recv(1)
        except ConnectionResetError: pass
        s.close()
        socket.create_connection(("127.0.0.1", port), 3).close()
    except OSError as e:
        print("SNI FAIL after", name, "-", e); sys.exit(1)
PY
if ! kill -0 "$pid" 2>/dev/null; then s=0; wait "$pid" || s=$?; echo "SNI FAIL router ended with status $s"; rc=1; fi
[ $rc -ne 0 ] || echo "SNI PASS"
exit $rc
