#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Malformed, long and early hang-up requests must not stop the glimmer server. The GPU functions are replaced by
# stand-ins, so this needs the model folder (for the tokenizer) and no GPU. The prefill stand-in traps, like the real
# one, when a prompt is longer than the context.
# Usage: sh apps/omega-noca/tests/glimmer_survive.sh PORT MODEL_DIR   (uses PORT to PORT+2; OMC=path; SRC=, VIS= test
# other copies of 06_gl_http_atem.om and glimmer_vision.om)
set -eu
cd "$(dirname "$0")/../../.."
OMC=${OMC:-$PWD/seed/out/omc}; export OMC
G=apps/omega-noca/glimmer; port=$1; rc=0
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
cat $G/01_nvrm_sass.om $G/02_gl_kernels.om $G/03_tok_safetensors.om $G/04_gl_engine.om "${VIS:-$G/glimmer_vision.om}" \
  "${SRC:-$G/06_gl_http_atem.om}" | awk '
  BEGIN { s["engGpuInit"]="ret 0"; s["glLoadAll"]="ret 0"; s["glRecordDecodePkt"]="ret true"
          s["glPrefillSeqSlot"]="if gt ntok GL_MAX_CTX\ntrap 4\nend\nret 1000"
          s["glStepDecode"]="ret 200001"; s["glStepDecode8"]="ret false"; s["visLoadWeights"]="ret true" }
  /^fn / { skip=0; if ($2 in s) { print; print s[$2]; print "end"; skip=1; n++; next } }
  skip && !/^(global|const|text) / { next }
  { print }
  END { if (n != 7) { print "stand-ins: " n " of 7" > "/dev/stderr"; exit 1 } }' > "$d/glimmer.om"
"$OMC" < "$d/glimmer.om" > "$d/glimmer" || { cat "$d/glimmer"; exit 2; }
chmod +x "$d/glimmer"
sh tests/http_survive/run.sh "$port" "$d/glimmer" serve "$2" --port "$port" || rc=1
PROBE=hangup.om sh tests/http_survive/run.sh $((port+1)) "$d/glimmer" serve "$2" --port $((port+1)) || rc=1
p=$((port+2)); u=http://127.0.0.1:$p
serve(){ "$d/glimmer" serve "$model" --port "$p" > "$d/out" 2>&1 & pid=$!; sleep 1; }
model=$2; serve
rep(){ awk -v n="$1" -v s="$2" -v c="$3" 'BEGIN{for(i=0;i<n;i++) printf "%s%s", (i?c:""), s}'; } # n copies of s, c between
ask(){ # name, status wanted, body; then a harmless request must still be answered
  printf '%s' "$3" > "$d/body"
  c=$(curl -s -m 20 -o /dev/null -w '%{http_code}' --data-binary "@$d/body" "$u/v1/chat/completions" || true)
  h=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$u/health" || true)
  if [ "$h" != 200 ]; then
    s=0; wait "$pid" || s=$?; echo "GLIMMER_SURVIVE FAIL $1: the server ended with status $s"; rc=1; serve
  elif [ "$c" != "$2" ]; then echo "GLIMMER_SURVIVE FAIL $1: answer $c, wanted $2"; rc=1; fi
}
hi='{"role":"user","content":"hi"}'
name=$(rep 120 n '')
ask control 200 "{\"messages\":[$hi]}"
ask long-tool-name 200 "{\"messages\":[$hi],\"tools\":[{\"function\":{\"name\":\"$name\"}}],\"tool_choice\":{\"function\":{\"name\":\"$name\"}}}"
ask cut-off-tool-name 200 "{\"messages\":[$hi],\"tools\":[{\"function\":{\"name\":\""
ask long-prompt 404 "{\"messages\":[{\"role\":\"user\",\"content\":\"$(rep 20000 a ' ')\"}]}"
ask long-prompt-and-messages 404 "{\"messages\":[{\"role\":\"user\",\"content\":\"$(rep 140000 a ' ')\"},$(rep 100 "$hi" ,)]}"
ask long-number 200 "{\"messages\":[$hi],\"max_tokens\":$(rep 90 9 '')}"
"$OMC" < tests/vision_png/mkpng.om > "$d/mkpng"; chmod +x "$d/mkpng"
ask wide-picture 200 "{\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:image/png;base64,$("$d/mkpng" 4000 50 0 | base64 -w0)\"}}]}]}"
[ $rc -ne 0 ] || echo "GLIMMER_SURVIVE PASS"
exit $rc
