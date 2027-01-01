#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Sends long texts to the embed worker's real request code and checks that it answers and stays up. Only the
# model itself is replaced: the weights loader by the small built-in word list, the forward pass by a stub.
# CPU only, 127.0.0.1 only. Usage: sh realizer/embed_worker/tests/survive.sh PORT   (OMC=path, SRC=folder with
# another worker_main.om and wordpiece.om, CASE="name blanks letters every" runs one long case)
set -eu
cd "$(dirname "$0")/.."
OMC=${OMC:-../../seed/out/omc}; SRC=${SRC:-.}; port=$1
d=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$d"' EXIT
{ echo om2; cat ../src/rz_os_linux.om bert_core.om "$SRC/wordpiece.om" loader.om "$SRC/worker_main.om"; } |
  awk '
    !f && $1 == "fn" && ($2 == "ew_forward" || $2 == "ew_try_load_cli") { f = 1; n = 1; next }
    f { if ($1 == "if" || $1 == "while" || $1 == "for") n++; else if ($1 == "end" && --n == 0) f = 0; next }
    { print }
    END {
      print "fn ew_forward ids view ulong * seq ulong to ulong\nret 0\nend"
      print "fn ew_try_load_cli to bool\nn = ew_wp_load_vocab_bytes ew_t_vocab_synth len ew_t_vocab_synth"
      print "put ew_cfg 11 1\nret gt n 0\nend"
    }' > "$d/w.om"
"$OMC" < "$d/w.om" > "$d/w" || { cat "$d/w"; exit 2; }
cat > "$d/c.om" <<'O'
om2
text t_a "POST /embed HTTP/1.1\r\nHost: x\r\n\r\n{\"text\":"
text t_ok "HTTP/1.1 200"
note Arguments: port, blanks before the text, number of letters, a space after every so many letters (0: none).
fn num i ulong to ulong
  a = new uchar 16 0
  k = argread i a 0 15
  v = ulong 0
  for j ulong ulong k bound 15
    v = add mul v 10 ulong sub get a j 48
  end
  ret v
end
fn main to int
  port = num 1
  b = new uchar 65000 32
  n = ulong 0
  for i ulong len t_a
    put b n get t_a i
    n = add n 1
  end
  n = add n num 2
  put b n 34
  n = add n 1
  every = num 4
  for i ulong num 3 bound 60000
    put b n 109
    if gt every 0
      if eq rem i every 0
        put b n 32
      end
    end
    n = add n 1
  end
  put b n 34
  put b add n 1 125
  n = add n 2
  sa = new uchar 16 0
  put sa 0 2
  put sa 2 uchar shr port 8
  put sa 3 uchar and port 255
  put sa 4 127
  put sa 7 1
  fd = socknew 2 1 0
  if ne connect int fd sa 0 16 0
    ret 3
  end
  x = send int fd b 0 n 0
  if le waitio int fd 1 5000000000 0
    ret 4
  end
  r = recv int fd b 0 1000 0
  if lt r 12
    ret 5
  end
  for i ulong 12
    if ne get b i get t_ok i
      ret 6
    end
  end
  ret 0
end
O
"$OMC" < "$d/c.om" > "$d/c" || { cat "$d/c"; exit 2; }
chmod +x "$d/w" "$d/c"
"$d/w" serve --port "$port" > "$d/out" 2>&1 < /dev/null &
pid=$!
sleep 1
bad=0
while read -r name blanks letters every; do
  s=0; "$d/c" "$port" "$blanks" "$letters" "$every" || s=$?
  if ! kill -0 "$pid" 2>/dev/null; then
    s=0; wait "$pid" || s=$?; pid=
    echo "EMBED_SURVIVE FAIL $name: worker exited with status $s"; exit 1
  fi
  [ "$s" = 0 ] || { echo "EMBED_SURVIVE FAIL $name: client status $s"; bad=1; }
done <<C
short 1 20 5
page 1 3000 6
${CASE:-long-text 1 5000 6
long-word 1 600 0
blanks 300 20 5
largest 1 60000 6}
short-again 1 20 5
C
[ "$bad" = 0 ] && echo "EMBED_SURVIVE PASS"
exit "$bad"
