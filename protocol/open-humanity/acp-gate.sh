#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Ask for help through oh-cli acp with a real relay and a real helper on this computer.
# The relay's own counter shows whether anything was sent.
# Usage, from the repository root: sh protocol/open-humanity/acp-gate.sh [OMC]
set -eu
OMC=${1:-seed/out/omc}
PORT=${OH_ACP_PORT:-19976}
D=$(mktemp -d "${TMPDIR:-/tmp}/oh-acp.XXXXXX")
P=
trap '[ -z "$P" ] || kill "$P" 2>/dev/null || true; rm -rf "$D"' EXIT INT TERM
for u in open_humanity_relay open_humanity_cli; do
  : > "$D/$u.om"
  for f in $(sed -n "s/^$u //p" protocol/units.tsv); do cat "$f"; echo; done > "$D/$u.om"
  "$OMC" < "$D/$u.om" > "$D/$u"
  chmod 755 "$D/$u"
done
CLI=$D/open_humanity_cli
"$D/open_humanity_relay" 127.0.0.1 "$PORT" > "$D/relay.log" &
P=$!
k=0
while ! grep -q READY "$D/relay.log" && [ "$k" -lt 100 ]; do sleep 0.05; k=$((k + 1)); done
N=0
BAD=0
E='omc error 16 reserved out'
FIX='rename \"out\" to dst'
ask() { printf '{"jsonrpc":"2.0","id":%s,"method":"session/prompt","params":{"sessionId":"s-1","prompt":[{"type":"text","text":"%s"}]}}\n' "$1" "$2"; }
# A person answers after the question.
yes() { sleep 0.5; printf '{"jsonrpc":"2.0","id":"ask-%s","result":{"outcome":{"outcome":"selected","optionId":"yes"}}}\n' "$1"; }
no() { sleep 0.5; printf '{"jsonrpc":"2.0","id":"ask-%s",%s}\n' "$1" "$2"; }
sent() { "$CLI" status 127.0.0.1 "$PORT" | sed 's/.*signals=\([0-9]*\).*/\1/'; }
helper() { "$CLI" listen 127.0.0.1 "$PORT" "$D/helper.key" "$D/store" omega > /dev/null 2>&1 || true; }
# session WAIT PORT: messages on stdin, kept open until the program has had time to answer
session() {
  { printf '%s\n%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}'; cat; } |
    timeout 60 "$CLI" acp 127.0.0.1 "$2" "$D/me.key" omega "$1" > "$D/out"
}
expect() { # NAME SENT TEXT...
  N=$((N + 1)); n=$1; s=$2; shift 2; miss=
  [ "$(sent)" = "$s" ] || miss="sent $(sent), not $s."
  for t in "$@"; do grep -qF -- "$t" "$D/out" || miss="$miss missing: $t"; done
  [ -z "$miss" ] || { BAD=$((BAD + 1)); echo "FAIL $n: $miss"; tail -n +3 "$D/out" | cut -c 1-300; }
}
"$CLI" teach "$D/helper.key" "$D/store" omega "$E" 'rename "out" to dst' > /dev/null

{ ask 3 "$E"; no 1 '"result":{"outcome":{"outcome":"selected","optionId":"no"}}'; } | session 1 "$PORT"
expect declined 0 '"method":"session/request_permission"' 'Nothing was sent.' '"id":3,"result":{"stopReason":"refusal"}'
{ ask 3 "$E"; no 1 '"error":{"code":-32601,"message":"no"}'; } | session 1 "$PORT"
expect client_cannot_ask 0 'Nothing was sent.'
ask 3 "$E" | session 1 "$PORT"
expect client_left 0 '"id":3,"result":{"stopReason":"cancelled"}'
{ ask 3 "$E"; printf '%s\n' '{"jsonrpc":"2.0","id":"ask-2","result":{"outcome":{"outcome":"selected","optionId":"yes"}}}'; no 1 '"result":{"outcome":{"outcome":"selected","optionId":"no"}}'; } | session 1 "$PORT"
expect answer_to_another_question 0 'Nothing was sent.'
{ ask 3 'Authorization: Bearer abc'; ask 4 "$(printf '%513s' '' | sed 's/ /x/g')"; } | session 1 "$PORT"
expect private_or_long 0 'Nothing was sent.' 'up to 512 bytes' '"id":4,"result":{"stopReason":"refusal"}'
! grep -q request_permission "$D/out" || { BAD=$((BAD + 1)); echo 'FAIL private_or_long asked anyway'; }

{ ask 3 "$E"; yes 1; sleep 2; ask 4 "  $E\\n"; sleep 2; } | session 1 "$PORT" &
S=$!
k=0
while [ "$(sent)" != 1 ] && [ "$k" -lt 100 ]; do sleep 0.05; k=$((k + 1)); done
sleep 1.5
helper
wait "$S"
expect answered_later 1 'No peer has answered yet' "$FIX" '"id":4,"result":{"stopReason":"end_turn"}'
[ "$(grep -c request_permission "$D/out")" = 1 ] || { BAD=$((BAD + 1)); echo 'FAIL answered_later asked twice'; }

# The relay takes turns, so the older request does not hide this one
{ ask 3 "$E"; yes 1; sleep 3; } | session 5 "$PORT" &
S=$!
k=0
while [ "$(sent)" != 2 ] && [ "$k" -lt 100 ]; do sleep 0.05; k=$((k + 1)); done
helper
helper
wait "$S"
expect second_question 2 "$FIX"

{ ask 3 "$E"; yes 1; sleep 1; printf '%s\n' '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"s-1"}}'; sleep 1; } | session 30 "$PORT"
expect cancelled_while_waiting 3 '"id":3,"result":{"stopReason":"cancelled"}'
{ ask 3 "$E"; yes 1; sleep 1; } | session 1 1
expect relay_down 3 'could not be reached'

echo "OPEN-HUMANITY-ACP $((N - BAD)) of $N sessions as expected"
[ "$BAD" = 0 ]
