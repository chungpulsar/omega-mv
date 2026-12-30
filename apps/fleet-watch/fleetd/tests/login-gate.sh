#!/bin/sh
# Checks fleetd's login. Usage: tests/login-gate.sh FLEETD [STUDIO_TOOLS_SERVER] ; set RUN to an emulator if needed.
set -u
FLEETD=$(realpath "$1"); TOOLS=${2:+$(realpath "$2")}; RUN=${RUN:-}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d); P=${PORT:-18533}; Q=$((P + 1)); U=http://127.0.0.1:$P; n=0; bad=0
export HOME="$T/home"; mkdir -p "$HOME" "$T/ui"; echo '<p>page</p>' > "$T/ui/index.html"; echo 'x' > "$T/ui/app.js"
pids=; trap 'kill $pids 2>/dev/null; rm -rf "$T"' EXIT
is() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got $3, wanted $2"; bad=$((bad + 1)); fi; }
code() { curl -s -m 8 -o "$T/body" -w '%{http_code}' "$@"; }
(cd "$T" && exec $RUN "$FLEETD" "$P" "$T/ui" 1 > "$T/log" 2>&1) & pids=$!
for i in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null -m 1 "$U/" && break; sleep 0.5; done
is "page opens without a token" 200 "$(code "$U/")"
is "script opens without a token" 200 "$(code "$U/app.js")"
is "no token file: refused" 401 "$(code "$U/api/v1/graph")"
is "no token file, some token sent: refused" 401 "$(code -H "Authorization: Bearer $(printf '%064d' 0)" "$U/api/v1/graph")"
sh "$HERE/scripts/make-token.sh" > "$T/mk"; H="$HOME/.config/omega-fleet"
is "token file is private" "600 700" "$(stat -c %a "$H/token") $(stat -c %a "$H")"
tok=$(cat "$H/token"); first=$tok
is "making it again keeps it" "$tok" "$(sh "$HERE/scripts/make-token.sh" > /dev/null; cat "$H/token")"
is "right token, no restart needed" 200 "$(code -H "@$H/header" "$U/api/v1/graph")"
is "header name in capitals" 200 "$(code -H "AUTHORIZATION: bearer $tok" "$U/api/v1/graph")"
for p in graph events gitlab/status mesh/status mesh/ledger bazinga/status trace/live.omtr anything; do
  is "GET $p without a token" 401 "$(code "$U/api/v1/$p")"; done
for p in missions rsi/harvest rsi/step droids/kill droids/resume droids/steer droids/spawn droids/exec receipts/verdict \
  workers/register workers/result droids/patrol droids/mail-triage droids/crystallize droids/mrmoe-cycle droids/feistel-undo \
  droids/trace-audit mesh/exec-om mesh/bft-run mesh/trit bazinga/project bazinga/sync manager/run manager/brief; do
  is "POST $p without a token" 401 "$(code -d "1 touch $T/ran" "$U/api/v1/$p")"; done
is "POST to the page without a token" 401 "$(code -d x "$U/")"
is "PUT without a token" 401 "$(code -X PUT -d "1 touch $T/ran" "$U/api/v1/droids/exec")"
is "nothing ran" no "$([ -e "$T/ran" ] && echo yes || echo no)"
c=${tok%?}; l=${tok#"$c"}; [ "$l" = 0 ] && o=1 || o=0
is "last character wrong" 401 "$(code -H "Authorization: Bearer $c$o" "$U/api/v1/graph")"
is "one character short" 401 "$(code -H "Authorization: Bearer $c" "$U/api/v1/graph")"
is "one character long" 401 "$(code -H "Authorization: Bearer ${tok}0" "$U/api/v1/graph")"
is "empty token" 401 "$(code -H 'Authorization: Bearer ' "$U/api/v1/graph")"
is "two headers" 401 "$(code -H "Authorization: Bearer $tok" -H "authorization: Bearer $tok" "$U/api/v1/graph")"
is "token in the address only" 401 "$(code "$U/api/v1/graph?Authorization:%20Bearer%20$tok")"
is "token in the body only" 401 "$(code -d "Authorization: Bearer $tok" "$U/api/v1/droids/patrol")"
is "token in another header" 401 "$(code -H "X-Authorization: Bearer $tok" "$U/api/v1/graph")"
is "preflight gives other sites nothing" 0 "$(curl -s -m 5 -i -X OPTIONS -H 'Origin: http://example.com' "$U/api/v1/droids/exec" | grep -ci 'access-control-allow')"
is "answers give other sites nothing" 0 "$(curl -s -m 5 -i -H "@$H/header" -H 'Origin: http://example.com' "$U/api/v1/graph" | grep -ci 'access-control-allow')"
is "resume with the token" 200 "$(code -H "@$H/header" -d 1 "$U/api/v1/droids/resume")"
is "exec with the token" 200 "$(code -H "@$H/header" -d "1 touch $T/ran" "$U/api/v1/droids/exec")"
is "guardrail still blocks" 403 "$(code -H "@$H/header" -d '1 cat .env' "$U/api/v1/droids/exec")"
is "exec really ran" yes "$([ -e "$T/ran" ] && echo yes || echo no)"
is "events stream with the token" 1 "$(curl -s -N -m 4 -H "@$H/header" "$U/api/v1/events" | grep -c -m1 '^data: ')"
is "worker sign-in with the token" 200 "$(code -H "@$H/header" -d ok "$U/api/v1/workers/register")"
if [ -n "$TOOLS" ]; then
  (exec $RUN "$TOOLS" "$Q" 1 "$P" 1 "$T/board" > "$T/log2" 2>&1) & pids="$pids $!"; sleep 1.5
  st() { curl -s -m 8 -o "$T/body" -w '%{http_code}' -H 'x-aien-studio: 1' -H 'Content-Type: application/json' -d "{\"tool\":\"$1\"}" "http://127.0.0.1:$Q/studio/v1"; }
  is "studio tools: graph" 200 "$(st "${TOOL_GRAPH:-fleet_graph}")"
  is "studio tools: patrol" 200 "$(st "${TOOL_PATROL:-fleet_patrol}")"
fi
sh "$HERE/scripts/make-token.sh" --new > /dev/null
is "a new token works at once" 200 "$(code -H "@$H/header" "$U/api/v1/graph")"
is "the old token stops at once" 401 "$(code -H "Authorization: Bearer $first" "$U/api/v1/graph")"
printf 'short\n' > "$H/token"
is "broken token file: refused" 401 "$(code -H 'Authorization: Bearer short' "$U/api/v1/graph")"
is "no token in the log" 0 "$(grep -c "$first" "$T/log")"
is "still running" yes "$(kill -0 ${pids%% *} 2>/dev/null && echo yes || echo no)"
echo "login gate: $((n - bad)) of $n passed"; [ "$bad" = 0 ]
