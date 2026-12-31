#!/bin/sh
# Studio's hub: sends the fleet login, and answers only its own page and programs on this machine.
# Usage: test_studio_login.sh HUB FLEETD MAKE_TOKEN ; set RUN to an emulator if needed.
set -u
HUB=$(realpath "$1"); FLEETD=$(realpath "$2"); MK=$(realpath "$3"); RUN=${RUN:-}
UI=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/ui
T=$(mktemp -d); P=${PORT:-18541}; F=$((P + 1)); U=http://127.0.0.1:$P; n=0; bad=0
export HOME="$T/home"; mkdir -p "$HOME" "$T/traces" "$T/ui"; echo page > "$T/ui/index.html"
pids=; trap 'kill $pids 2>/dev/null; rm -rf "$T"' EXIT
is() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got $3, wanted $2"; bad=$((bad + 1)); fi; }
code() { curl -s -m 9 -o "$T/body" -w '%{http_code}' "$@"; }
hub() { printf '#!/bin/sh\necho ran >> %s/agent\n' "$T" > "$T/agent.sh"; chmod +x "$T/agent.sh"
  OMEGA_PORT=$P OMEGA_FLEET_HOST=127.0.0.1 OMEGA_FLEET_PORT=$F OMEGA_ROUTER_PORT=1 OMEGA_DROID_PORT=1 OMEGA_LOOM_PORT=1 OMEGA_CORTEX_PORT=1 OMEGA_EMBED_PORT=1 \
  OMEGA_STORE_PATH="$T/s.omds" OMEGA_UI_DIR="$UI" OMEGA_TRACE_DIR="$T/traces" OMEGA_AGENT_BIN="$T/agent.sh" $RUN "$HUB" > "$T/hlog" 2>&1 & h=$!; pids="$pids $h"
  for i in 1 2 3 4 5 6 7 8; do curl -s -o /dev/null -m 2 "$U/" && break; sleep 0.4; done; }
(cd "$T" && exec $RUN "$FLEETD" "$F" "$T/ui" 1 > "$T/flog" 2>&1) & pids=$!; sleep 1
hub
is "without a token the droid panel says so" 1 "$(curl -s -m 9 "$U/api/v1/fleet/graph" | grep -c fleet_unreachable)"
kill "$h"; wait "$h" 2>/dev/null
sh "$MK" > /dev/null; tok=$(cat "$HOME/.config/omega-fleet/token"); hub
is "droid panel loads" 1 "$(curl -s -m 9 "$U/api/v1/fleet/graph" | grep -c '"tick"')"
is "health shows fleetd up" 1 "$(curl -s -m 9 "$U/api/v1/health" | grep -c '"fleet_18500":true')"
is "droid action works" 1 "$(curl -s -m 9 -H 'Content-Type: application/json' -d '{"action":"resume","arg":"1"}' "$U/api/v1/fleet/action" | grep -c '"tick"')"
is "token never leaves the hub" 0 "$(for p in health state config fleet/graph nodes metrics; do curl -s -m 9 "$U/api/v1/$p"; done | grep -c "$tok")"
J='Content-Type: application/json'; A='{"prompt":"hi","cwd":"/tmp","mode":"auto-edit"}'
is "own page opens" 200 "$(code "$U/")"
is "own page by localhost" 200 "$(code -H "Host: localhost:$P" "$U/")"
is "own page posts" 200 "$(code -H "Origin: $U" -H 'Sec-Fetch-Site: same-origin' -H "$J" -d '{"title":"x"}' "$U/api/v1/tasks/create")"
is "own page posts by localhost" 200 "$(code -H "Host: localhost:$P" -H "Origin: http://localhost:$P" -H "$J" -d '{"title":"x"}' "$U/api/v1/tasks/create")"
is "own page reads" 200 "$(code -H 'Sec-Fetch-Site: same-origin' "$U/api/v1/state")"
is "program with no browser headers" 200 "$(code "$U/api/v1/state")"
is "typed address" 200 "$(code -H 'Sec-Fetch-Site: none' "$U/")"
is "link from another site opens the page" 200 "$(code -H 'Sec-Fetch-Site: cross-site' "$U/")"
for o in http://example.com https://example.com null "http://127.0.0.1:1$P" "http://127.0.0.1.example.com" "https://127.0.0.1:$P" "http://127.0.0.1:$P.example.com" http://localhost:3000; do
  is "agent run from $o" 403 "$(code -H "Origin: $o" -H "$J" -d "$A" "$U/api/v1/agent/run")"; done
for r in agent/run write config fleet/action tasks/apply tasks/cancel helix/train loom/run voice/tts; do
  is "$r from another site, plain form" 403 "$(code -H 'Origin: http://example.com' -H 'Sec-Fetch-Site: cross-site' -H 'Content-Type: text/plain' -d "$A" "$U/api/v1/$r")"
  is "$r from another site, as a picture" 403 "$(code -H 'Sec-Fetch-Site: cross-site' "$U/api/v1/$r")"; done
is "same machine, other port" 403 "$(code -H 'Sec-Fetch-Site: same-site' "$U/api/v1/state")"
is "other site, encoded address" 403 "$(code -H 'Sec-Fetch-Site: cross-site' "$U/%61pi/v1/state")"
is "other host name" 403 "$(code -H "Host: evil.example.com:$P" "$U/api/v1/state")"
is "other host name, matching origin" 403 "$(code -H "Host: evil.example.com:$P" -H "Origin: http://evil.example.com:$P" -H "$J" -d "$A" "$U/api/v1/agent/run")"
is "host name that starts right" 403 "$(code -H "Host: 127.0.0.1.example.com" "$U/api/v1/state")"
is "two origins" 403 "$(code -H "Origin: $U" -H 'Origin: http://example.com' -H "$J" -d "$A" "$U/api/v1/agent/run")"
is "preflight from another site" 403 "$(code -X OPTIONS -H 'Origin: http://example.com' -H 'Access-Control-Request-Method: POST' "$U/api/v1/agent/run")"
is "answers give other sites nothing" 0 "$(curl -s -i -m 9 "$U/api/v1/health" | grep -ci 'access-control-allow')"
sleep 1; is "no agent ran" no "$([ -e "$T/agent" ] && echo yes || echo no)"
is "agent run from the own page" 200 "$(code -H "Origin: $U" -H "$J" -d "$A" "$U/api/v1/agent/run")"
sleep 2; is "that agent ran" yes "$([ -e "$T/agent" ] && echo yes || echo no)"
is "path traversal still blocked" 403 "$(code --path-as-is "$U/../etc/passwd")"
echo "studio login gate: $((n - bad)) of $n passed"; [ "$bad" = 0 ]
