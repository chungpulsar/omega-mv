#!/bin/sh
# SPDX-License-Identifier: MIT
# parse_survive.sh: odd requests must be answered or refused, never stop the server.
# The request parsers of server_r1, r2, r4 and r5 and the JSON reader are cut from
# their files unchanged and given requests from memory. No port, no database.
# Each request runs in its own process; a parser that stops shows its exit status.
# Usage: sh research/omega-million/tests/parse_survive.sh
set -u
here=$(cd "$(dirname "$0")/../../.." && pwd)
om=$here/research/omega-million/om
omc=${OMC:-$here/seed/out/omc}
w=$(mktemp -d "${TMPDIR:-/tmp}/million_parse.XXXXXX") || exit 2
trap 'rm -rf "$w"' EXIT
: > "$w/fails"

# Print the globals, constants and texts of a file, then the named functions.
cut_fns() {
  awk -v want=" $2 " '
    /^(global|const|text) / { print; next }
    /^fn / { on = index(want, " " $2 " ") > 0 }
    on { print }
    /^end$/ { if (on) print ""; on = 0 }' "$1"
}

rd='
fn main to int
  n = ulong 0
  while lt n CAP bound 20481
    k = read 0 BUF n sub CAP n
    if le k 0
      break
    end
    n = add n ulong k
  end
  CALL
  put g_pv 0 uchar add 48 r
  put g_pv 1 10
  w = write 1 g_pv 0 2
  ret 0
end'
main_for() { printf 'global g_pv uchar 2\n'; printf '%s\n' "$rd" | sed "s/BUF/$1/; s/CAP/$3/; s/^  CALL/$2/"; }

build() { "$omc" < "$w/$1.om" > "$w/$1" 2> "$w/$1.err" || { echo "BUILD_FAIL $1: $(cat "$w/$1.err")"; exit 2; }; chmod +x "$w/$1"; }

new="to_lower rx_name_eq rx_has_gzip rx_find_hend rx_parse_method rx_parse_req_line rx_hdr_cl rx_hdr_auth rx_parse_one_hdr rx_parse_headers rx_parse_http"
old="to_lower hdr_name_eq find_hdr_end parse_method parse_req_line parse_http_req hdr_parse_cl hdr_copy_auth parse_one_hdr parse_headers"
auth='global g_auth_hdr uchar 4096
global g_auth_len ulong 1'
{ echo om2; echo "$auth"; cut_fns "$om/server_r1.om" "$old"; main_for g_rbuf "  put g_crlen 0 n\n  r = parse_http_req 0" 20480; } > "$w/r1.om"
for v in r2 r4 r5; do
  { echo om2; echo "$auth"; cut_fns "$om/server_$v.om" "$new"; main_for g_rx_tmp "  r = rx_parse_http n" 20480; } > "$w/$v.om"
done
js="parse_post_body trim_and_check_post $(sed -n 's/^fn \(js_[a-z0-9_]*\).*/\1/p' "$om/json_jwt.om" | tr '\n' ' ')"
{ echo om2; cut_fns "$om/json_jwt.om" "$js"; main_for g_js_buf "  put g_js_len 0 n\n  r = parse_post_body" 16384; } > "$w/js.om"
for v in r1 r2 r4 r5 js; do build $v; done

rep() { head -c "$2" /dev/zero | tr '\0' "$1"; }
ck() { # program, name, wanted answer; request on standard input
  cat > "$w/in"; got=$("$w/$1" < "$w/in" 2> /dev/null); rc=$?
  if [ $rc -eq 0 ] && [ "$got" = "$3" ]; then echo "ok   $1 $2 answer=$got"
  else echo "FAIL $1 $2 want=$3 got=$got status=$rc"; echo "$1 $2" >> "$w/fails"; fi
}
e='\r\n'
for v in r1 r2 r4 r5; do
  printf "GET /feed HTTP/1.1${e}Host: a$e$e" | ck $v ordinary 1
  { rep A 40; printf " / HTTP/1.1$e$e"; } | ck $v long_method 1
  { printf 'GET /'; rep a 1500; printf " HTTP/1.1$e$e"; } | ck $v address_1500 2
  { printf 'GET /?'; rep a 700; printf " HTTP/1.1$e$e"; } | ck $v query_700 1
  rep a 2100 | { cat; printf "$e$e"; } | ck $v first_line_2100 2
  { printf "GET / HTTP/1.1$e"; rep h 300; printf ": a$e$e"; } | ck $v header_name_300 1
  { printf "GET / HTTP/1.1${e}X:"; rep ' ' 100; printf "a$e$e"; } | ck $v blanks_before 1
  { printf "GET / HTTP/1.1${e}X: a"; rep ' ' 100; printf "$e$e"; } | ck $v blanks_after 1
  { printf "GET / HTTP/1.1$e"; i=0; while [ $i -lt 150 ]; do printf "X: a$e"; i=$((i + 1)); done; printf "$e"; } | ck $v header_lines_150 1
  { printf "GET / HTTP/1.1${e}X: "; rep a 5000; printf "$e$e"; } | ck $v header_line_5000 1
  { printf "GET / HTTP/1.1${e}Content-Length: "; rep 1 20; printf "$e$e"; } | ck $v length_20_digits 2
  { printf "GET / HTTP/1.1$e"; rep a 9000; } | ck $v no_end_9000 2
  { printf "GET / HTTP/1.1${e}Accept-Encoding: "; rep a 400; printf "$e$e"; } | ck $v encoding_400 1
done
printf '{"body":"hi"}' | ck js ordinary 0
printf '{"body":"hi"' | ck js cut_short 1
{ printf '{"x":'; rep 1 80; printf ',"body":"hi"}'; } | ck js number_80 0
{ printf '{"x":1.'; rep 1 80; printf ',"body":"hi"}'; } | ck js fraction_80 0
{ printf '{"x":1e'; rep 1 80; printf ',"body":"hi"}'; } | ck js exponent_80 0
{ printf '{'; i=0; while [ $i -lt 600 ]; do printf '"a":1,'; i=$((i + 1)); done; printf '"body":"hi"}'; } | ck js fields_600 0
{ printf '{"x":[1'; rep , 5000 | sed 's/,/,1/g'; printf '],"body":"hi"}'; } | ck js array_5000 0
fails=$(wc -l < "$w/fails")
if [ "$fails" -eq 0 ]; then echo "MILLION_PARSE PASS"; exit 0; fi
echo "MILLION_PARSE FAIL $fails"; exit 1
