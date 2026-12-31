#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Build the echo agent, send it ordinary, damaged and hostile messages and check every byte it
# writes. A last request in each case proves that it is still running.
# Usage, from the repository root: sh protocol/acp/gate.sh [OMC]
# The case list was informed by the 57-frame suite in mehdifanai/blood-acp (MIT).
set -eu
OMC=${1:-seed/out/omc}
D=$(mktemp -d "${TMPDIR:-/tmp}/acp.XXXXXX")
trap 'rm -rf "$D"' EXIT INT TERM
{ cat si/directives/om2.om; echo; cat protocol/acp/acp.om; echo; cat protocol/acp/echo.om; } > "$D/echo.om"
"$OMC" < "$D/echo.om" > "$D/echo"
chmod 755 "$D/echo"
N=0
BAD=0
INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}'
NEW='{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}'
ALIVE='{"jsonrpc":"2.0","id":99,"method":"x"}'
{ echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":false,"promptCapabilities":{"image":false,"audio":false,"embeddedContext":false}},"authMethods":[],"agentInfo":{"name":"echo","version":"1"}}}'
  echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-1"}}'; } > "$D/hello"
echo '{"jsonrpc":"2.0","id":99,"error":{"code":-32601,"message":"Method not found"}}' > "$D/alive"

rep() { printf "%${2}s" '' | sed "s/ /$1/g"; }
# The message is in $D/frame and the expected reply in $D/want.
check() {
  N=$((N + 1))
  { printf '%s\n%s\n' "$INIT" "$NEW"; cat "$D/frame"; printf '\n%s\n' "$ALIVE"; } > "$D/in"
  rc=0
  timeout 20 "$D/echo" < "$D/in" > "$D/out" || rc=$?
  cat "$D/hello" "$D/want" "$D/alive" > "$D/full"
  if [ "$rc" = 0 ] && cmp -s "$D/out" "$D/full"; then return 0; fi
  BAD=$((BAD + 1))
  printf 'FAIL %s: exit %s, got %s\n' "$1" "$rc" "$(tail -n +3 "$D/out" | head -c 300 | tr '\n' ' ')"
}
# In a message, %b turns \\ into \ and \0NNN into a raw byte.
err()  { printf '%b' "$4" > "$D/frame"; printf '{"jsonrpc":"2.0","id":%s,"error":{"code":%s,"message":"%s"}}\n' "$2" "${3%%:*}" "${3#*:}" > "$D/want"; check "$1"; }
ok()   { printf '%b' "$3" > "$D/frame"; printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"s-2"}}\n' "$2" > "$D/want"; check "$1"; }
none() { printf '%b' "$2" > "$D/frame"; : > "$D/want"; check "$1"; }
turn() { printf '{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"s-1","prompt":%b}}' "$1"; }
say()  { # NAME TEXT-IN-REPLY PROMPT
  turn "$3" > "$D/frame"
  { printf '%s' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"'
    printf '%b' "$2"; echo '"}}}}'
    echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'; } > "$D/want"
  check "$1"
}
PARSE='-32700:Parse error'
INV='-32600:Invalid Request'
PAR='-32602:Invalid params'
new() { printf '{"jsonrpc":"2.0","id":7,"method":"session/new","params":%s}' "$1"; }
pr() { printf '{"jsonrpc":"2.0","id":7,"method":"session/prompt","params":{%s}}' "$1"; }

# Text arrives unchanged
say plain 'hello' '[{"type":"text","text":"hello"}]'
say escapes 'caf\0303\0251 \0360\0237\0232\0200 \\"q\\" \\\\ / \\u0009\\n' '[{"type":"text","text":"caf\\u00e9 \\ud83d\\uDE80 \\"q\\" \\\\ \\/ \\t\\u000a"}]'
say controls '\\u0008\\u000c\\u0000\\u001f\0177' '[{"type":"text","text":"\\b\\f\\u0000\\u001f\\u007f"}]'
say raw_utf8 '\0303\0251\0342\0202\0254\0360\0237\0232\0200' '[{"type":"text","text":"\0303\0251\0342\0202\0254\0360\0237\0232\0200"}]'
say widths '\0337\0277\0340\0240\0200\0355\0237\0277\0356\0200\0200\0364\0217\0277\0277' '[{"type":"text","text":"\\u07ff\\u0800\\ud7ff\\ue000\\udbff\\udfff"}]'
say escaped_keys 'hi' '[{"\\u0074ype":"\\u0074ext","t\\u0065xt":"hi"}]'
say joined 'a\\nb' '[ {"type":"text","text":"a"} , {"text":"b","type":"text","annotations":{"x":[1,{"text":"no"}]}} ]'
say file_link 'see\\n[a b.txt](file:///a%20b.txt)' '[{"type":"text","text":"see"},{"type":"resource_link","name":"a b.txt","uri":"file:///a%20b.txt"}]'
say long "$(rep x 100000)" "[{\"type\":\"text\",\"text\":\"$(rep x 100000)\"}]"
say many_blocks "$(rep 'y\\\\n' 299)y" "[$(rep '{"type":"text","text":"y"},' 299){\"type\":\"text\",\"text\":\"y\"}]"

# Accepted forms
ok id_u64_max 18446744073709551615 "$(new '{"cwd":"/tmp"}' | sed 's/:7,/:18446744073709551615,/')"
ok id_text_long "\"$(rep i 5000)\"" "$(new '{"cwd":"/tmp"}' | sed "s/:7,/:\"$(rep i 5000)\",/")"
ok id_fraction -1.5e+3 "$(new '{"cwd":"/tmp"}' | sed 's/:7,/:-1.5e+3,/')"
ok id_null null "$(new '{"cwd":"/tmp"}' | sed 's/:7,/:null,/')"
ok byte_order_mark 7 "\0357\0273\0277 $(new '{"cwd":"/tmp"}')"
ok carriage_return 7 "$(new '{"cwd":"/tmp"}')\r"
ok keys_any_order 7 '{"params":{"mcpServers":[],"cwd":"\\/tmp"},"method":"session\\/new","id":7,"jsonrpc":"2.0"}'
ok same_key_elsewhere 7 "$(new '{"cwd":"/tmp","_meta":{"cwd":{"cwd":1},"b":[{"cwd":1},{"cwd":2}]}}')"
ok depth_64 7 "$(new "{\"cwd\":\"/tmp\",\"m\":$(rep '[' 62)$(rep ']' 62)}")"

# No reply
none blank '  \t '
none cancel '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"s-1"}}'
none unknown_notification '{"jsonrpc":"2.0","method":"custom/x","params":{}}'
none answer '{"jsonrpc":"2.0","id":"r1","result":{}}'
none answer_error '{"jsonrpc":"2.0","id":null,"error":{"code":1,"message":"x"}}'
none answer_70_digits "{\"jsonrpc\":\"2.0\",\"id\":$(rep 9 70),\"result\":{}}"

# Damaged JSON or text
err cut_short null "$PARSE" '{"jsonrpc":"2.0","id":7,"method":"initialize"'
err trailing_text null "$PARSE" "$(new '{"cwd":"/tmp"}') x"
err trailing_comma null "$PARSE" "$(new '{"cwd":"/tmp",}')"
err list_comma null "$PARSE" "$(new '[1,]')"
err wrong_close null "$PARSE" "$(new '[1}')"
err leading_zero null "$PARSE" "$(new '[01]')"
err bare_dot null "$PARSE" "$(new '[1.]')"
err bad_word null "$PARSE" "$(new '[nul]')"
err raw_tab null "$PARSE" "$(new '{"cwd":"/tmp\011"}')"
err raw_nul null "$PARSE" "$(new '{"cwd":"/tmp\0000"}')"
err bad_escape null "$PARSE" "$(new '{"cwd":"\\x41"}')"
err short_unicode null "$PARSE" "$(new '{"cwd":"\\u004"}')"
err lone_high null "$PARSE" "$(new '{"cwd":"/\\uD800-"}')"
err lone_low null "$PARSE" "$(new '{"cwd":"/\\uDC00-"}')"
err high_then_letter null "$PARSE" "$(new '{"cwd":"/\\uD800\\u0041"}')"
err byte_ff null "$PARSE" "$(new '{"cwd":"/\0377"}')"
err utf8_cut null "$PARSE" "$(new '{"cwd":"/\0342\0202"}')"
err utf8_overlong null "$PARSE" "$(new '{"cwd":"/\0300\0257"}')"
err utf8_overlong_4 null "$PARSE" "$(new '{"cwd":"/\0360\0200\0200\0257"}')"
err utf8_surrogate null "$PARSE" "$(new '{"cwd":"/\0355\0240\0200"}')"
err utf8_too_high null "$PARSE" "$(new '{"cwd":"/\0364\0220\0200\0200"}')"
err depth_65 null "$PARSE" "$(new "$(rep '[' 64)$(rep ']' 64)")"
err key_twice null "$PARSE" '{"jsonrpc":"2.0","id":7,"id":8,"method":"session/new","params":{"cwd":"/tmp"}}'
err key_twice_escaped null "$PARSE" "$(new '{"cwd":"/tmp","\\u0063wd":"/"}')"
head -c 1100000 /dev/zero | tr '\0' x > "$D/frame"; printf '{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}\n' > "$D/want"; check over_long

# Wrong envelope
err root_array null "$INV" '[]'
err root_number null "$INV" '123'
err version 7 "$INV" '{"jsonrpc":"1.0","id":7,"method":"session/new","params":{"cwd":"/tmp"}}'
err no_method 7 "$INV" '{"jsonrpc":"2.0","id":7}'
err method_number 7 "$INV" '{"jsonrpc":"2.0","id":7,"method":1}'
err id_object null "$INV" '{"jsonrpc":"2.0","id":{},"method":"session/new","params":{"cwd":"/tmp"}}'
err id_bool null "$INV" '{"jsonrpc":"2.0","id":true,"method":"session/new","params":{"cwd":"/tmp"}}'

# Wrong parameters
err init_no_params 7 "$PAR" '{"jsonrpc":"2.0","id":7,"method":"initialize"}'
err init_text_version 7 "$PAR" '{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"1"}}'
err init_fraction 7 "$PAR" '{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":1.5}}'
err new_no_cwd 7 "$PAR" "$(new '{}')"
err new_cwd_number 7 "$PAR" "$(new '{"cwd":5}')"
err new_cwd_relative 7 "$PAR" "$(new '{"cwd":"tmp"}')"
err new_mcp_object 7 "$PAR" "$(new '{"cwd":"/tmp","mcpServers":{}}')"
T='"prompt":[{"type":"text","text":"x"}]'
err prompt_no_session 7 "$PAR" "$(pr "$T")"
err prompt_other_session 7 "$PAR" "$(pr "\"sessionId\":\"s-2\",$T")"
err prompt_zero_session 7 "$PAR" "$(pr "\"sessionId\":\"s-01\",$T")"
err prompt_missing 7 "$PAR" "$(pr '"sessionId":"s-1"')"
err prompt_empty 7 "$PAR" "$(pr '"sessionId":"s-1","prompt":[]')"
err prompt_image 7 "$PAR" "$(pr '"sessionId":"s-1","prompt":[{"type":"text","text":"see"},{"type":"image","data":"AA"}]')"
err prompt_bad_block 7 "$PAR" "$(pr '"sessionId":"s-1","prompt":[{"type":"text","text":"ok"},{"type":"text","text":1}]')"
err prompt_mixed 7 "$PAR" "$(pr '"sessionId":"s-1","prompt":[{"type":"text","text":"ok"},5]')"

# A cancellation that is already waiting stops the turn
{ turn '[{"type":"text","text":"x"}]'; printf '\n{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"s-1"}}'; } > "$D/frame"
echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"cancelled"}}' > "$D/want"
check cancel_waiting

echo "ACP $((N - BAD)) of $N messages answered as expected"
[ "$BAD" = 0 ]
