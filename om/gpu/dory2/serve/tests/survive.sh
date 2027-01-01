#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed, long and early hang-up requests must leave the dory2 server running. CPU only: real request
# code, chat template and socket code, with the mock engine in place of the GPU.
# Usage: sh om/gpu/dory2/serve/tests/survive.sh PORT   (uses PORT to PORT+2; SRCDIR= tests other sources)
set -eu
cd "$(dirname "$0")/../../../../.."
OMC=${OMC:-$PWD/seed/out/omc}; export OMC
port=$1; D=om/gpu/dory2/serve; S=${SRCDIR:-$D}; rc=0
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
build(){ # port, output
  { echo om2
    for f in json_top chat_template stream_parse elastic_loop engine_iface prefix_cache self_spec http_sse net_srv; do cat "$S/$f.om"; done
    cat "$D/tests/mock_engine.om"
    printf 'fn main to int\nmockTokInit\nmockResetCounters\nlfd = d2nListen %s\nif lt lfd 0\nret 40\nend\nwhile true bound 100000000\ncfd = accept int lfd 0\nif ge cfd 0\nd2nServeOne int cfd false\nr = fclose int cfd\nend\nend\nret 0\nend\n' "$1"; } > "$d/s.om"
  "$OMC" < "$d/s.om" > "$2" || { cat "$2"; exit 2; }
  chmod +x "$2"
}
build "$port" "$d/a"; build $((port+1)) "$d/b"; build $((port+2)) "$d/c"
sh tests/http_survive/run.sh "$port" "$d/a" || rc=1
PROBE=hangup.om sh tests/http_survive/run.sh $((port+1)) "$d/b" || rc=1
u=http://127.0.0.1:$((port+2))
serve(){ "$d/c" > "$d/out" 2>&1 & pid=$!; sleep 1; }
serve
rep(){ awk -v n="$1" -v s="$2" 'BEGIN{for(i=0;i<n;i++) printf "%s%s", (i?",":""), s}'; } # n copies, comma between
ask(){ # name, body; then a harmless request must still be answered
  printf '%s' "$2" > "$d/body"
  curl -s -m 20 -o /dev/null --data-binary "@$d/body" "$u/v1/chat/completions" || true
  c=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$u/health" || true)
  [ "$c" = 200 ] || { echo "DORY2_SURVIVE FAIL after $1"; rc=1; kill "$pid" 2>/dev/null || true; serve; }
}
hi='{"role":"user","content":"hi"}'
tool='{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{}}}}'
ask control "{\"max_tokens\":4,\"messages\":[$hi]}"
ask many-tools "{\"max_tokens\":4,\"messages\":[$hi],\"tools\":[$(rep 300 "$tool")]}"
ask many-properties "{\"max_tokens\":4,\"messages\":[$hi],\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"f\",\"parameters\":{\"type\":\"object\",\"properties\":{$(rep 300 '"a":{"type":"string"}')}}}}]}"
ask many-extras "{\"max_tokens\":4,\"messages\":[$hi],\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"f\",\"parameters\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"string\",$(rep 400 '"x":1')}}}}}]}"
ask many-calls "{\"max_tokens\":4,\"messages\":[$hi,{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[$(rep 100 '{"type":"function","function":{"name":"f","arguments":"{}"}}')]},$hi]}"
ask many-arguments "{\"max_tokens\":4,\"messages\":[$hi,{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"type\":\"function\",\"function\":{\"name\":\"f\",\"arguments\":{$(rep 200 '"a":1')}}}]},$hi]}"
ask many-parts "{\"max_tokens\":4,\"messages\":[{\"role\":\"user\",\"content\":[$(rep 6000 '{"type":"text","text":"a"}')]}]}"
ask many-messages "{\"max_tokens\":4,\"messages\":[$(rep 3000 "$hi")]}"
ask not-messages "{\"max_tokens\":4,\"messages\":[$(rep 3000 1)]}"
ask long-number "{\"max_tokens\":$(printf '%0100d' 4),\"messages\":[$hi]}"
[ $rc -ne 0 ] || echo "DORY2_SURVIVE PASS"
exit $rc
