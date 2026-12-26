#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Mode A (Zero-Reboot Easy) 1-command launcher for Spark + MacBook + Hailo OMML01 memory lending.
set -euo pipefail

SPARK_IP="${SPARK_IP:-192.168.1.108}"
SPARK_PORT="${SPARK_PORT:-14318}"
DAV_PORT="${DAV_PORT:-14319}"
NBD_PORT="${NBD_PORT:-14320}"
POOL_MB="${POOL_MB:-32768}"
MAC_HOST="${MAC_HOST:-macbook}"

SRV_BIN="${SRV_BIN:-$HOME/.local/bin/memlend-server}"
CLI_BIN="${CLI_BIN:-$HOME/.local/bin/memlend-cli}"
HAILO_BIN="${HAILO_BIN:-$HOME/.local/bin/hailo-sovereign}"

usage() {
  cat <<'EOF'
usage: memlend-easy.sh <command> [args...]

Commands:
  status                         Check Spark memlend-server, omega-router, and local binaries
  spark-start [mb]               Start Spark demand-paged RAM lender (default 32768 MiB, zero reboot)
  spark-stop                     Stop Spark memlend-server cleanly
  mac-mount                      Mount Spark WebDAV RAM drive on MacBook at ~/SparkRAM
  mac-bench [mb]                 Run live OMML01 read/write/CAS/dedup benchmark from MacBook (default 16 MiB)
  hailo-doctor                   Inspect local Hailo-8/8L or Hailo-10H (8 GiB RAM) hardware
  hailo-join <sip> <sp> <mip> <mp> <mb>  Register node + Hailo tier into Spark OMML01 peer mesh
EOF
}

cmd="${1:-status}"
shift || true

case "$cmd" in
  status)
    echo "=== Spark memlend-server ==="
    pgrep -a memlend-server || echo "  NOT_RUNNING"
    if [ -x "$CLI_BIN" ]; then
      "$CLI_BIN" stat 127.0.0.1 "$SPARK_PORT" || true
      "$CLI_BIN" peers 127.0.0.1 "$SPARK_PORT" || true
    fi
    echo "=== Spark omega-router ==="
    if ss -tln 2>/dev/null | grep -q '127.0.0.1:18090'; then
      echo "  omega-router :18090 LISTENING"
    else
      echo "  omega-router :18090 NOT_LISTENING"
    fi
    if ss -tln 2>/dev/null | grep -q '127.0.0.1:18091'; then
      echo "  gpu-worker :18091 LISTENING"
    else
      echo "  gpu-worker :18091 IDLE_DOWN (expected)"
    fi
    ;;
  spark-start)
    mb="${1:-$POOL_MB}"
    if [ ! -x "$SRV_BIN" ]; then
      echo "FAIL: missing $SRV_BIN (build with omc --build-app memlend-server)" >&2
      exit 1
    fi
    if pgrep -x memlend-server >/dev/null 2>&1; then
      echo "memlend-server already running:"
      pgrep -a memlend-server
      exit 0
    fi
    setsid -f "$SRV_BIN" --mb "$mb" --port "$SPARK_PORT" --dav-port "$DAV_PORT" --nbd-port "$NBD_PORT" \
      >/tmp/memlend-server.log 2>&1 </dev/null
    sleep 1
    pgrep -a memlend-server
    if [ -x "$CLI_BIN" ]; then
      "$CLI_BIN" stat 127.0.0.1 "$SPARK_PORT"
    fi
    ;;
  spark-stop)
    pkill -x memlend-server || true
    echo "memlend-server stopped"
    ;;
  mac-mount)
    ssh -o BatchMode=yes -o ConnectTimeout=5 "$MAC_HOST" \
      "mkdir -p ~/SparkRAM && (mount | grep -q '/SparkRAM' || /sbin/mount_webdav http://${SPARK_IP}:${DAV_PORT}/ ~/SparkRAM) && mount | grep '/SparkRAM'"
    ;;
  mac-bench)
    mb="${1:-16}"
    ssh -o BatchMode=yes -o ConnectTimeout=5 "$MAC_HOST" \
      "~/memlend-mac stat ${SPARK_IP} ${SPARK_PORT} && ~/memlend-mac bench ${SPARK_IP} ${SPARK_PORT} ${mb}"
    ;;
  hailo-doctor)
    if [ ! -x "$HAILO_BIN" ]; then
      echo "FAIL: missing $HAILO_BIN (build with omc --build-app hailo-sovereign)" >&2
      exit 1
    fi
    "$HAILO_BIN" doctor
    ;;
  hailo-join)
    if [ ! -x "$HAILO_BIN" ]; then
      echo "FAIL: missing $HAILO_BIN (build with omc --build-app hailo-sovereign)" >&2
      exit 1
    fi
    "$HAILO_BIN" join "$@"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
