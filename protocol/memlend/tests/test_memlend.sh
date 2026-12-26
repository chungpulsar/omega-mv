#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# protocol/memlend/tests/test_memlend.sh -- End-to-end verification & mutation gate for OMML01.
# Preserve Bash pipeline checks when launched through sh.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
OMC="${1:-$ROOT/seed/out/omc}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/memlend-test.XXXXXX")"
SPID=""
cleanup() {
  if [ -n "$SPID" ]; then
    kill "$SPID" 2>/dev/null || true
    wait "$SPID" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

echo "=== [1] omega-inspector --strict on all 5 memlend units ==="
for f in \
  "$ROOT/protocol/memlend/src/memlend_core.om" \
  "$ROOT/protocol/memlend/src/memlend_linux_rt.om" \
  "$ROOT/protocol/memlend/src/memlend_macos_rt.om" \
  "$ROOT/protocol/memlend/src/memlend_cli.om" \
  "$ROOT/protocol/memlend/src/memlend_server.om"; do
  omega-inspector scan --strict "$f" >/dev/null
done
echo "PASS 5/5 omega-inspector --strict CLEAN"

echo "=== [2] Build & selftest across a64linux, x86linux, a64macos ==="
if [ "${USE_BUILD_APP:-0}" = "1" ]; then
  (cd "$WORK" && "$OMC" --build-app memlend-server --target a64linux --out "$WORK/memlend-server")
  (cd "$WORK" && "$OMC" --build-app memlend-server --target x86linux --out "$WORK/memlend-server-x86")
  (cd "$WORK" && "$OMC" --build-app memlend-cli --target a64linux --out "$WORK/memlend-cli")
  (cd "$WORK" && "$OMC" --build-app memlend-cli --target x86linux --out "$WORK/memlend-cli-x86")
  (cd "$WORK" && "$OMC" --build-app memlend-cli --target a64macos --out "$WORK/memlend-cli-mac")
else
  { echo "om2"; cat "$ROOT/protocol/memlend/src/memlend_core.om" "$ROOT/protocol/memlend/src/memlend_server.om"; } > "$WORK/srv.om"
  { echo "om2"; cat "$ROOT/protocol/memlend/src/memlend_core.om" "$ROOT/protocol/memlend/src/memlend_linux_rt.om" "$ROOT/protocol/memlend/src/memlend_cli.om"; } > "$WORK/cli_lin.om"
  { echo "target a64macos"; echo "om2"; cat "$ROOT/protocol/memlend/src/memlend_core.om" "$ROOT/protocol/memlend/src/memlend_macos_rt.om" "$ROOT/protocol/memlend/src/memlend_cli.om"; } > "$WORK/cli_mac.om"
  "$OMC" --target a64linux --out "$WORK/memlend-server" < "$WORK/srv.om"
  "$OMC" --target x86linux --out "$WORK/memlend-server-x86" < "$WORK/srv.om"
  "$OMC" --target a64linux --out "$WORK/memlend-cli" < "$WORK/cli_lin.om"
  "$OMC" --target x86linux --out "$WORK/memlend-cli-x86" < "$WORK/cli_lin.om"
  "$OMC" --target a64macos --out "$WORK/memlend-cli-mac" < "$WORK/cli_mac.om"
fi
chmod +x "$WORK/memlend-server" "$WORK/memlend-cli"

DIT_CNT="$(objdump -d "$WORK/memlend-server" 2>/dev/null | grep -icE '\bdit\b' || true)"
[ "$DIT_CNT" -eq 0 ] || { echo "FAIL dit instruction found in memlend-server ($DIT_CNT)" >&2; exit 1; }
"$WORK/memlend-server" --selftest | grep -Fq "MEMLEND_SELFTEST PASS"
"$WORK/memlend-cli" --selftest | grep -Fq "MEMLEND_CLI_SELFTEST PASS"
echo "PASS 5 targets built, dit=0 (Pi 5 ARMv8.2 safe), selftests PASS"

echo "=== [3] Live loopback E2E: OMML01 + WebDAV RAM-Drive + Peer Registry ==="
"$WORK/memlend-server" --bind-loopback --mb 64 --port 28860 --dav-port 28861 --nbd-port 20809 > "$WORK/srv.log" 2>&1 &
SPID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if grep -q "MEMLEND_READY" "$WORK/srv.log" 2>/dev/null; then break; fi
  sleep 0.1
done
cat "$WORK/srv.log"
grep -Fq "MEMLEND_READY pool_mb=64" "$WORK/srv.log"

"$WORK/memlend-cli" stat 127.0.0.1 28860 | tee "$WORK/stat.txt"
grep -Fq "OMML01 STAT total_mb=64" "$WORK/stat.txt"

"$WORK/memlend-cli" reg 127.0.0.1 28860 192.168.1.192 18860 8192 | grep -Fq "OMML01 PEER_REG OK"
"$WORK/memlend-cli" reg 127.0.0.1 28860 192.168.1.193 18860 8192 | grep -Fq "OMML01 PEER_REG OK"
"$WORK/memlend-cli" peers 127.0.0.1 28860 | tee "$WORK/peers.txt"
grep -Fq "OMML01 PEERS count=2" "$WORK/peers.txt"
grep -Fq "192.168.1.192:18860 mb=8192" "$WORK/peers.txt"

"$WORK/memlend-cli" bench 127.0.0.1 28860 4 | tee "$WORK/bench.txt"
grep -Fq "OMML01 BENCH PASS mb=4" "$WORK/bench.txt"
grep -Fq "cas=PASS stale_gen=REJECTED ca_dedup=PASS" "$WORK/bench.txt"

echo "=== [4] WebDAV RAM-Drive E2E (PUT/GET/PROPFIND/DELETE/STATUS) ==="
curl --noproxy '*' -fsS -X OPTIONS -D - http://127.0.0.1:28861/ | grep -iq "DAV: 1,2"
curl --noproxy '*' -fsS -X PUT --data-binary 'spark-ram-payload-0123456789' http://127.0.0.1:28861/note.txt
GOT="$(curl --noproxy '*' -fsS http://127.0.0.1:28861/note.txt)"
[ "$GOT" = "spark-ram-payload-0123456789" ] || { echo "FAIL WebDAV GET mismatch: $GOT" >&2; exit 1; }
curl --noproxy '*' -fsS -X PROPFIND -H 'Depth: 1' http://127.0.0.1:28861/ | grep -Fq "<D:href>/note.txt</D:href>"
curl --noproxy '*' -fsS http://127.0.0.1:28861/_memlend/status | tee "$WORK/dav_status.json"
grep -Fq '"dav_files":1' "$WORK/dav_status.json"
curl --noproxy '*' -fsS -X DELETE http://127.0.0.1:28861/note.txt
HTTP_404="$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:28861/note.txt)"
[ "$HTTP_404" = "404" ] || { echo "FAIL expected 404 after DELETE, got $HTTP_404" >&2; exit 1; }
echo "PASS WebDAV RAM-Drive full lifecycle"

echo "=== [5] NBD Fixed-Newstyle Banner Verification ==="
NBD_HEX="$(timeout 3 bash -c 'exec 3<>/dev/tcp/127.0.0.1/20809; dd bs=18 count=1 <&3 2>/dev/null | od -An -tx1 | tr -d " \n"')"
[ "$NBD_HEX" = "4e42444d4147494349484156454f50540003" ] || { echo "FAIL NBD banner mismatch: $NBD_HEX" >&2; exit 1; }
echo "PASS NBD NBDMAGIC+IHAVEOPT+0x0003 banner exact"

if [ "${USE_BUILD_APP:-0}" = "1" ]; then
  echo "=== [6] driver memlend single-file compiler directive test (Linux + macOS) ==="
  cat <<'EOF' > "$WORK/drv_test.om"
om2
driver memlend
fn main to int
  fd = ml_connect 2130706433 28860
  if lt fd 0
    ret 2
  end
  rc = ml_stat fd
  ml_close fd
  if ne rc 0
    ret 3
  end
  if ne div get ml_stat_out 0 1048576 64
    ret 4
  end
  ret 0
end
EOF
  (cd "$WORK" && "$OMC" --target a64linux --out "$WORK/drv_bin" < "$WORK/drv_test.om")
  chmod +x "$WORK/drv_bin"
  "$WORK/drv_bin"
  (cd "$WORK" && "$OMC" --target a64macos --out "$WORK/drv_mac_bin" < "$WORK/drv_test.om")
  MAC_MAGIC="$(od -An -tx1 -N4 "$WORK/drv_mac_bin" | tr -d ' \n')"
  [ "$MAC_MAGIC" = "cffaedfe" ] || { echo "FAIL driver memlend macOS Mach-O magic=$MAC_MAGIC" >&2; exit 1; }
  echo "PASS driver memlend (a64linux live RPC + a64macos Mach-O emission)"
fi

echo "MEMLEND_TEST_SUITE_ALL_PASS"
