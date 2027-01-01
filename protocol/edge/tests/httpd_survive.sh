#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed headers, hundreds of header lines and hundreds of requests in one packet must not stop omega-httpd.
# Usage: sh protocol/edge/tests/httpd_survive.sh PORT   (uses PORT to PORT+2; OMC=path; SRC= tests another source file)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-$PWD/seed/out/omc}; export OMC
d=$(mktemp -d); pid=; rc=0
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
{ echo om2; cat protocol/edge/om/sha256.om "${SRC:-protocol/edge/om/omega_httpd.om}"; } > "$d/h.om"
"$OMC" < "$d/h.om" > "$d/h" || { cat "$d/h"; exit 2; }
chmod +x "$d/h"
sh tests/http_survive/run.sh "$1" "$d/h" "$1" || rc=1
PROBE=hangup.om sh tests/http_survive/run.sh $(($1+1)) "$d/h" $(($1+1)) || rc=1
p=$(($1+2)); "$d/h" "$p" > "$d/out" 2>&1 & pid=$!
sleep 1
python3 - "$p" <<'PY' || rc=1
import socket, sys
port = int(sys.argv[1]); get = b"GET /plaintext HTTP/1.1\r\n"
cases = [
    ("control", get + b"\r\n"),
    ("600 header lines", get + b"a:\r\n" * 600 + b"\r\n"),
    ("600 spaces after a name", get + b"a:" + b" " * 600 + b"b\r\n\r\n"),
    ("600 byte connection value", get + b"Connection: " + b"x" * 600 + b"\r\n\r\n"),
    ("600 digit length of zero", get + b"Content-Length: " + b"0" * 600 + b"\r\n\r\n"),
    ("150 requests in one packet", (b"GET / HTTP/1.1\r\na:\r\n\r\n") * 150),
]
bad = 0
for name, data in cases:
    try:
        s = socket.create_connection(("127.0.0.1", port), 3); s.sendall(data); s.settimeout(5)
        if s.recv(5) != b"HTTP/": raise OSError("no answer")
        s.close()
    except OSError as e:
        print("HTTPD FAIL", name, "-", e); bad = 1; break
sys.exit(bad)
PY
if ! kill -0 "$pid" 2>/dev/null; then s=0; wait "$pid" || s=$?; echo "HTTPD FAIL server ended with status $s"; rc=1; fi
[ $rc -ne 0 ] || echo "HTTPD PASS"
exit $rc
