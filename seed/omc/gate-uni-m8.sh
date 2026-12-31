#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-uni-m8.sh -- Fail-closed verification gate for Unified Rung-6 omc (Milestone 8).
# Pure POSIX /bin/sh; self-contained host verification on Linux aarch64 and Darwin arm64.
#
# Usage:
#   sh seed/omc/gate-uni-m8.sh [path/to/omc] [--self-host] [--match-compiler]
#   --match-compiler also binds qualification to the compiler being tested.
#   Ordinary bootstrap runs may start with an older compiler.
#
# Verifies Milestone 8 ("Everything Inside omc"):
#   1. From an empty directory, build the exact catalogue for a64linux, x86linux
#      and a64macos. Check refusals and exercise host-compatible binaries.
#      omc --build-app list + in-memory builds of VFIO/GSP drivers (spark-vfio-boot --selftest,
#      spark-vfio-compute selftest, spark-iort-audit/patch, spark-bar0-ident, spark-vfio-probe),
#      Omega Diffusion (diffusion-parity --audit 19/19, diffusion-gb10, diffusion-av --audit 17/17,
#      diffusion-cpu a64+x86, omav-tool), Native GB10 LLM Engine (llm-gb10),
#      GPU Dev Tools (gpu-prof, gpu-omtrace, gpu-tilelab, gpu-dagsim), and
#      CUDA Shared-Library Emitters (libcuda-emit -> 131072B ET_DYN, libcudart/libcublas/libcublaslt),
#      plus fail-closed negative controls (unknown app, bad target, conflicting flags -> rc=2).
#   2. omc --inspect-cubin [--out <path>] round-trip on SM121 cubin + fail-closed refusals.
#   3. omc --target sm103 [--op <op>] [--out <path>] + stdin recipe + fail-closed refusals.
#   4. omc --gpu-doctor [--out <path>] read-only host diagnostic check.
#   5. Extended driver spark-blas / spark-dnn / spark-math / spark-all + kernel target sm103 +
#      once-only duplicate splice + struct ordering + fail-closed rc=61 negative controls.
#   6. omc --help documentation check + < 16 MiB binary image ceiling check.
#   7. Rung-6 M8 self-host fixpoint via omc_compose (uni_s2 == uni_s3 bit-exact + M8 smoke).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OS=$(uname -s)
ARCH=$(uname -m)

OMC=""
REQUIRE_SELF_HOST=1
MATCH_COMPILER=0
for arg in "$@"; do
  case "$arg" in
    --self-host) REQUIRE_SELF_HOST=1 ;;
    --match-compiler) MATCH_COMPILER=1 ;;
    --allow-skip-self-host) REQUIRE_SELF_HOST=0 ;;
    -*)
      echo "GATE_UNI_M8 FAIL unknown argument: $arg" >&2
      exit 2
      ;;
    *)
      if [ -z "$OMC" ]; then
        OMC="$arg"
      else
        echo "GATE_UNI_M8 FAIL unexpected extra argument: $arg" >&2
        exit 2
      fi
      ;;
  esac
done

if [ -z "$OMC" ]; then
  if [ "$OS" = "Darwin" ] && [ -x "$ROOT/seed/out/omc-macos" ]; then
    OMC="$ROOT/seed/out/omc-macos"
  else
    OMC="$ROOT/seed/out/omc"
  fi
fi

case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

if [ ! -x "$OMC" ]; then
  echo "GATE_UNI_M8 FAIL missing executable compiler: $OMC" >&2
  exit 2
fi

if [ "$OS" = "Darwin" ] && [ "$ARCH" = arm64 ]; then
  HOST_TGT="a64macos"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  HOST_TGT="a64linux"
else
  echo "GATE_UNI_M8 NOT_RUN unsupported host $OS-$ARCH (requires Darwin arm64 or Linux aarch64)" >&2
  exit 3
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-uni-m8.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

CHECKS=0

fail() {
  printf 'GATE_UNI_M8 FAIL %s\n' "$*" >&2
  exit 1
}

# A successful grep can hide an extra line, including a second verdict.
exact_line() {
  printf '%s\n' "$2" | cmp -s - "$1"
}

pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [uni-m8] %s\n' "$*"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

hex_slice() {
  dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -tx1 | tr -d ' \n\r\t'
}

b_u8() {
  printf "\\$(printf '%03o' "$(( $1 & 255 ))")"
}

b_u16() {
  b_u8 "$1"
  b_u8 "$(( $1 >> 8 ))"
}

b_u32() {
  b_u8 "$1"
  b_u8 "$(( $1 >> 8 ))"
  b_u8 "$(( $1 >> 16 ))"
  b_u8 "$(( $1 >> 24 ))"
}

b_u64_lo() {
  b_u32 "$1"
  b_u32 0
}

b_zeros() {
  bz_n="$1"
  bz_i=0
  while [ "$bz_i" -lt "$bz_n" ]; do
    printf '\000'
    bz_i=$((bz_i + 1))
  done
}

ox_header() {
  printf 'OXIR01\000\000'
  b_u32 1
  printf 'omega.x.ir.v1\000\000\000'
  b_u32 "$1"; b_u32 "$2"; b_u32 "$3"
  b_u64_lo "$4"
}

ox_region() {
  b_u8 "$1"; b_u8 "$2"; b_u8 "$3"; b_u8 "$4"
  b_u32 "$5"; b_u32 "$6"; b_u32 "$7"; b_u32 "$8"
  b_u32 "$9"; b_u32 "${10}"; b_u32 "${11}"; b_u32 "${12}"
  b_u32 "${13}"; b_u32 "${14}"; b_u32 "${15}"
}

ox_node() {
  b_u16 "$1"
  b_u8 "$2"; b_u8 "$3"; b_u8 "$4"; b_u8 "$5"; b_u8 "$6"; b_u8 "$7"
  b_u32 "$8"; b_u32 "$9"
  b_zeros 32
}

ox_edge() {
  b_u32 "$1"; b_u32 "$2"
  b_u8 "$3"; b_u8 0; b_u16 0
  b_u32 "$4"
}

# ---------------------------------------------------------------------------
# 1. CRITICAL EMPTY-DIR PROOF: --build-app from an empty directory
# ---------------------------------------------------------------------------
EMPTY="$TMP/empty_dir"
APPS="$TMP/apps"
HOST_APPS="$APPS/$HOST_TGT"
mkdir -p "$EMPTY" "$APPS/a64linux" "$APPS/x86linux" "$APPS/a64macos"

(cd "$EMPTY" && "$OMC" --build-app list) > "$TMP/app_list.txt" 2>"$TMP/app_list.err" \
  || fail "1a --build-app list failed: $(cat "$TMP/app_list.err")"
(cd "$EMPTY" && "$OMC" --build-app list --out "$TMP/app_list_out.txt") \
  > "$TMP/app_list_out.stdout" 2>"$TMP/app_list_out.err" || fail "1a --build-app list --out failed"
[ ! -s "$TMP/app_list_out.stdout" ] || fail "1a --build-app list --out leaked stdout"
[ ! -s "$TMP/app_list.err" ] && [ ! -s "$TMP/app_list_out.err" ] \
  || fail "1a --build-app list leaked stderr"
cmp -s "$TMP/app_list.txt" "$TMP/app_list_out.txt" || fail "1a --build-app list --out mismatch"

# Only the first column of an app row is a name. Reject missing, extra and
# duplicate rows. Omit sort -u so a duplicate cannot hide in the catalogue.
# Each app must build on a64linux. The last two columns are the required
# exit statuses on x86linux and a64macos, respectively.
cat > "$TMP/app_matrix" <<'END_APPS'
spark-iort-audit      0  0
spark-iort-patch      0  0
spark-bar0-ident      0 25
spark-vfio-probe     25 25
spark-vfio-boot      25 25
spark-vfio-compute   25 25
diffusion-gb10        0 25
diffusion-av          0 25
diffusion-cpu         0 25
omav-tool             0  0
diffusion-parity      0 25
llm-gb10              0 25
gpu-prof              0  0
gpu-omtrace           0  2
gpu-tilelab           0  2
gpu-dagsim            0  0
libcuda-emit          0  0
libcudart-emit        0  0
libcublas-emit        0  0
libcublaslt-emit      0  0
rv64-sim              0  0
oxir-check            0  0
pjrt-x86-emit         0  0
ommp-morph            0  0
amd-kfd-launch        0 25
amd-rdna              0  2
amd-serve             0 25
intel-xe-launch       0 25
intel-xe3-launch      0 25
spirv-val             0  0
spirv-run             0  0
multi-vendor-qual     0  0
bridge-shlib          0  0
bridge-native         0  0
bridge-toc            0  0
clr-vm                0  0
omega-mcp 0 25
agent-maintenance-mcp 0 25
agent-qa-mcp 0 25
astra-cortex-mcp 0 25
harness-guard 0 0
harness-law 0 0
harness-pulse 0 0
harness-lint 0 0
harness-cli 0 0
omega-inspector 0 0
aien-supervise 0 25
aien-supervise-root 0 25
aegis-core 0 0
ipl 0 25
ipl-landrec 0 0
release-gate 0 0
omega-router 0 0
zinga 0 0
evidentia-v2 0 0
atlas 0 2
fleet-watch-server 0 25
fleet-watch-agent 0 0
fleet-watch-keygen 0 0
fleet-watch-mirror 0 0
droid-node 0 25
droid-relay 0 0
droid-funnel 0 25
droid-bazinga-bridge 0 25
telepathy-udp 0 0
telepathy-l2 0 0
droid-hub 0 0
droid-compiler-fresh 0 25
droid-harness-fresh 0 25
droid-mcp-fresh 0 25
droid-aegis-mirrors 0 25
droid-services-sites 0 25
droid-workspace-fresh 0 25
omega-stack-init 0 25
ip-shield 0 0
we-the-users 0 0
omega-commons 0 0
omega-fhe 0 0
omega-fhe-check 0 0
omega-zk 0 0
aien-provenance 0 0
halo-zk-blind 0 25
halo-pq-crypto 0 25
halo-exit-server 0 25
halo-exit-client 0 25
memlend-server 0 25
memlend-cli 0 0
hailo-sovereign 0 25
omarc 0 0
omds 0 0
omkc 0 0
aienux-spark-efi 2 2 2
aienux-spark-efi-qemu 2 2 2
aienux-allen-fw 2 2 2
aienux-spark-image 0 0
aienux-imac-image 0 0
aienux-mk-qemu-disk 0 0
aienux-spec-audit 0 0
aienux-allen 0 0
aienux-watchdog 0 2
aienux-nvme 0 2
aienux-rtl8127 0 2
aienux-tcpd 0 2
aienux-immune 0 2
aienux-immune-vaccine 0 2
aienux-atlas 0 0
aienux-debugger 0 0
aienux-pi-register 0 0
aienos-serve 0 0
aienos-hud 2 0 2
aienos-forge-app 2 0 2
aienos-verdant-neural 0 0
aienos-verdant-raster 0 0
aienos-vram 0 0
aienos-aqm 0 0
aienos-cortex 0 2
aienos-cortex-import 0 2
aienos-mind4d 0 2
aienos-mind4d-cli 0 0
aienos-evidentia-store 0 0
aienos-proc 0 2
aienos-ollm 0 2
aienos-ollm-gb10 2 2
aienos-loom 0 0
aienos-immortal 0 0
aienos-halo 0 0
aienos-halo-omsd 0 0
aienos-edge 2 2
aienos-omega-field 0 2
aienos-telepathy-mac 2 0 2
sym 2 2
omega-cg 2 0
gguf-tok 0 0
glm54-serve 0 2
END_APPS
awk '{ print $1 }' "$TMP/app_matrix" > "$TMP/expected"
LC_ALL=C awk '
  /^$/ || /^[A-Z].*:$/ { next }
  /^  [a-z0-9][a-z0-9-]* +[^[:space:]]/ { print $1; next }
  { exit 1 }
' "$TMP/app_list.txt" > "$TMP/listed" || fail "1a malformed --build-app list row"
LC_ALL=C sort "$TMP/expected" > "$TMP/expected.sorted"
LC_ALL=C sort "$TMP/listed" > "$TMP/listed.sorted"
diff -u "$TMP/expected.sorted" "$TMP/listed.sorted" || fail "1a --build-app list changed"
pass "1a --build-app list (exact embedded app names, --out byte-exact)"

# Build from a source-free directory on both hosts. Check each exit status
# directly. A subshell on the left of || suppresses errexit for every command
# in it, so a successful final build used to conceal earlier failures.
printf 'KEEP_APP\n' > "$TMP/keep_app"
check_app() {
  name=$1
  target=$2
  dest="$APPS/$target/$name"
  want=$3
  if [ "$want" -ne 0 ]; then
    cp "$TMP/keep_app" "$dest"
  fi
  rc=0
  (cd "$EMPTY" && "$OMC" --build-app "$name" --target "$target" --out "$dest") \
    </dev/null > "$dest.stdout" 2> "$dest.err" || rc=$?
  [ "$rc" -eq "$want" ] || fail "1a $name $target expected rc=$want got $rc: $(head -c 240 "$dest.err")"
  [ ! -s "$dest.stdout" ] || fail "1a $name $target --out leaked stdout"
  if [ "$want" -ne 0 ]; then
    cmp -s "$TMP/keep_app" "$dest" || fail "1a $name $target refusal changed --out"
    if [ "$want" -eq 2 ]; then
      case "$name" in
        sym) app_diag="omc: Symphony requires a64linux" ;;
        omega-cg) app_diag="omc: omega-cg requires a64linux or a64macos" ;;
        glm54-serve) app_diag="omc: glm54-serve requires a64linux or x86linux" ;;
        gguf-tok) app_diag="omc: gguf-tok requires a64linux, x86linux, or a64macos" ;;
        atlas) app_diag="omc: atlas requires a64linux or x86linux" ;;
        amd-rdna) app_diag="omc: amd-rdna requires a64linux or x86linux" ;;
        gpu-omtrace|gpu-tilelab) app_diag="omc: gpu-omtrace and gpu-tilelab require Linux process calls unavailable on a64macos" ;;
        aienux-*|aienos-*) app_diag="omc: incompatible --target for this embedded Aienux/AienOS app" ;;
        *) fail "1a $name $target missing expected platform diagnostic" ;;
      esac
      exact_line "$dest.err" "$app_diag" || fail "1a $name $target wrong platform diagnostic"
    else
      grep -Eq '^omc: line [1-9][0-9]*: error 25$' "$dest.err" &&
        exact_line "$dest.err" "$(head -n 1 "$dest.err")" \
        || fail "1a $name $target missing unsupported operation diagnostic"
    fi
    rc=0
    (cd "$EMPTY" && "$OMC" --build-app "$name" --target "$target" --out "$dest.absent") \
      </dev/null > "$dest.absent.stdout" 2> "$dest.absent.err" || rc=$?
    [ "$rc" -eq "$want" ] && [ ! -s "$dest.absent.stdout" ] && cmp -s "$dest.err" "$dest.absent.err" \
      || fail "1a $name $target inconsistent refusal with absent output, got rc=$rc"
    [ ! -e "$dest.absent" ] || fail "1a $name $target created output after refusal"
    return 0
  fi

  [ ! -s "$dest.err" ] || fail "1a $name $target unexpected build diagnostic"
  # ELF64 little-endian ET_EXEC and e_machine, or Mach-O 64 arm64 MH_EXECUTE.
  [ -x "$dest" ] && [ "$(wc -c < "$dest")" -gt 64 ] || fail "1a $name $target missing or truncated executable"
  case "$target:$(hex_slice "$dest" 0 20)" in
    a64linux:7f454c46020101??????????????????0200b700) ;;
    x86linux:7f454c46020101??????????????????02003e00) ;;
    a64macos:cffaedfe0c000001????????02000000????????) ;;
    *) fail "1a $name $target wrong executable header" ;;
  esac
  if [ "$target" = a64linux ] && [ "$OS" = Linux ]; then
    (cd "$EMPTY" && "$OMC" --build-app "$name" --out "$dest.default") \
      </dev/null > "$dest.default.stdout" 2> "$dest.default.err" || fail "1a $name default build failed"
    [ ! -s "$dest.default.stdout" ] || fail "1a $name default --out leaked stdout"
    [ ! -s "$dest.default.err" ] || fail "1a $name default build leaked stderr"
    cmp -s "$dest" "$dest.default" || fail "1a $name default differs from a64linux"
  fi
  if [ "$target" = a64macos ] && [ "$OS" = Darwin ]; then
    codesign --verify --strict "$dest" || fail "1a $name invalid Mach-O signature"
  fi
}
while read -r app x86_rc mac_rc a64_rc; do
  check_app "$app" a64linux "${a64_rc:-0}"
  check_app "$app" x86linux "$x86_rc"
  check_app "$app" a64macos "$mac_rc"
done < "$TMP/app_matrix"
pass "1a source-free app builds and output-preserving refusals (a64linux, x86linux, a64macos)"

# Also exercise the host binaries without any source tree in their cwd.
cd "$EMPTY"
if [ "$HOST_TGT" = a64linux ]; then
  "$HOST_APPS/spark-vfio-boot" --selftest > "$TMP/vboot_st.txt" 2>&1 \
    || fail "1b spark-vfio-boot --selftest failed: $(cat "$TMP/vboot_st.txt")"
  grep -q 'OMEGA_VFIO_GSP_BOOT_SELFTEST: PASS' "$TMP/vboot_st.txt" \
    || fail "1b spark-vfio-boot missing PASS banner"
  "$HOST_APPS/spark-vfio-compute" selftest > "$TMP/vcomp_st.txt" 2>&1 \
    || fail "1b spark-vfio-compute selftest failed: $(cat "$TMP/vcomp_st.txt")"
  grep -q 'OMEGA_VFIO_V6_SELFTEST: PASS' "$TMP/vcomp_st.txt" \
    || fail "1b spark-vfio-compute missing PASS banner"
  pass "1b empty-dir VFIO/GSP build (6/6 built, spark-vfio-boot --selftest & spark-vfio-compute selftest PASS)"

  "$HOST_APPS/diffusion-parity" --audit > "$TMP/dpar_aud.txt" 2>&1 \
    || fail "1c diffusion-parity --audit failed: $(cat "$TMP/dpar_aud.txt")"
  grep -q 'PASS: 19/19 SM121 kernels' "$TMP/dpar_aud.txt" \
    || fail "1c diffusion-parity --audit missing 19/19 PASS"
  "$HOST_APPS/diffusion-av" --audit > "$TMP/dav_aud.txt" 2>&1 \
    || fail "1c diffusion-av --audit failed: $(cat "$TMP/dav_aud.txt")"
  grep -q 'PASS: 17/17 AV SM121 kernels' "$TMP/dav_aud.txt" \
    || fail "1c diffusion-av --audit missing 17/17 PASS"
  rc_av=0
  "$HOST_APPS/diffusion-av" --bogus-flag >/dev/null 2>&1 || rc_av=$?
  [ "$rc_av" -eq 2 ] || fail "1c diffusion-av --bogus-flag expected rc=2 got $rc_av"
  [ "$(wc -c < "$HOST_APPS/diffusion-gb10")" -gt 400000 ] || fail "1c diffusion-gb10 unexpectedly small"
  [ "$(wc -c < "$HOST_APPS/diffusion-cpu")" -gt 400000 ] || fail "1c diffusion-cpu unexpectedly small"
  [ "$(wc -c < "$APPS/x86linux/diffusion-cpu")" -gt 400000 ] || fail "1c diffusion-cpu-x86 unexpectedly small"
  [ "$(wc -c < "$HOST_APPS/omav-tool")" -gt 100000 ] || fail "1c omav-tool unexpectedly small"
  pass "1c empty-dir Omega Diffusion build (5/5 + x86 cross, 19/19 SDXL & 17/17 AV SM121 audits PASS)"

  [ "$(wc -c < "$HOST_APPS/llm-gb10")" -gt 1000000 ] || fail "1d llm-gb10 unexpectedly small"
  pass "1d empty-dir Native GB10 LLM Engine build (llm-gb10 $(wc -c < "$HOST_APPS/llm-gb10" | tr -d ' ') B)"

  "$HOST_APPS/libcuda-emit" --out "$HOST_APPS/libcuda.so.1" > "$TMP/lc_emit.txt" || fail "1f libcuda-emit failed"
  grep -q 'SYNAPSE_LIBCUDA_EMIT: PASS bytes=131072' "$TMP/lc_emit.txt" \
    || fail "1f libcuda-emit missing PASS line"
  [ "$(wc -c < "$HOST_APPS/libcuda.so.1")" -eq 131072 ] || fail "1f libcuda.so.1 expected 131072B"
  [ "$(hex_slice "$HOST_APPS/libcuda.so.1" 0 20)" = "7f454c460201010000000000000000000300b700" ] \
    || fail "1f libcuda.so.1 expected AArch64 ET_DYN"
  pass "1f empty-dir CUDA Shared-Library Emitters (4/4 built, libcuda.so.1 131072B ET_DYN verified)"
fi

"$HOST_APPS/gpu-prof" words 0 0 > "$TMP/prof_out.txt" 2>&1 || fail "1e gpu-prof words 0 0 failed"
grep -q '^537206870$' "$TMP/prof_out.txt" || fail "1e gpu-prof unexpected stamp header"
pass "1e source-free GPU developer tools (gpu-prof words verified on $OS)"

# The embedded scheduler must resolve the same model as tools/dagsim.
# Merely building it missed a trap when the parser header changed.
DAG="$HOST_APPS/gpu-dagsim"
FIX="$ROOT/tests/dagsim/fixtures"
"$DAG" eval "$FIX/valid_tie_80.oev" > "$TMP/dag.tie" || fail "1e gpu-dagsim tie"
exact_line "$TMP/dag.tie" '{"schema":"oev1","tool":"dagsim","offline":true,"gpu_executed":false,"status":"OK","n_ops":2,"n_res":2,"n_deps":1,"makespan_ns":20,"bound_ns":20,"synthetic":1}' \
  || fail "1e gpu-dagsim tie schedule"
"$DAG" eval "$FIX/m1_spark_subset.oev" --asof 2026-10-19 > "$TMP/dag.replay" || fail "1e gpu-dagsim dated replay"
exact_line "$TMP/dag.replay" '{"schema":"oev1","tool":"dagsim","offline":true,"gpu_executed":false,"status":"OK","n_ops":3,"n_res":7,"n_deps":2,"makespan_ns":151756700,"bound_ns":151756700,"synthetic":0}' \
  || fail "1e gpu-dagsim dated schedule"
# Refusal records must be offline, have one status and omit both timing fields.
dag_refusal() {
  dag_rc=0
  "$DAG" eval "$FIX/$1.oev" --asof "$2" > "$TMP/dag.refusal" 2> "$TMP/dag.err" || dag_rc=$?
  [ "$dag_rc" = 1 ] && [ ! -s "$TMP/dag.err" ] &&
    printf '{"schema":"oev1","tool":"dagsim","offline":true,"gpu_executed":false,"status":"REFUSED_%s","n_ops":%s,"n_res":%s,"n_deps":%s}\n' \
      "$3" "$4" "$5" "$6" | cmp -s - "$TMP/dag.refusal" \
    || fail "1e gpu-dagsim expected $3 for $1, got rc=$dag_rc"
}
dag_refusal m1_spark_subset 2026-12-26 STALE 3 7 2
dag_refusal needs_arch244_trace 2026-10-19 UNKNOWN 2 7 1
dag_refusal capacity_two_80 2026-10-19 CAPACITY 3 2 0
dag_refusal inverted_lone 2026-10-19 LIFETIME 3 2 0
dag_rc=0
"$DAG" eval "$FIX/valid_tie_80.oev" --asof 2026-02-29 > "$TMP/dag.date" 2>"$TMP/dag.err" || dag_rc=$?
[ "$dag_rc" = 2 ] && [ ! -s "$TMP/dag.date" ] &&
  exact_line "$TMP/dag.err" 'usage: dagsim eval FILE [--asof YYYY-MM-DD]' \
  || fail "1e gpu-dagsim invalid date"
pass "1e gpu-dagsim offline schedules and refusal controls on $OS"

# 1h: IR, VM and OpenXLA tools
"$HOST_APPS/oxir-check" --selftest > "$TMP/oxchk_st.txt" 2>&1 \
  || fail "1h oxir-check --selftest failed: $(head -c 240 "$TMP/oxchk_st.txt")"
"$HOST_APPS/pjrt-x86-emit" "$HOST_APPS/libomega_pjrt.so" > "$TMP/pjrt_out.txt" 2>&1 \
  || fail "1h pjrt-x86-emit failed: $(head -c 240 "$TMP/pjrt_out.txt")"
grep -q 'OXCHECK_SELFTEST PASS checks=3 neg_controls=11' "$TMP/oxchk_st.txt" \
  || fail "1h oxir-check --selftest failed: $(cat "$TMP/oxchk_st.txt")"
rc_ox=0
(cd "$EMPTY" && "$HOST_APPS/oxir-check" --chips /nonexistent/chips.tsv --selftest >/dev/null 2>&1) || rc_ox=$?
[ "$rc_ox" -eq 60 ] || fail "1h oxir-check explicit bad --chips expected rc=60 got $rc_ox"
[ "$(wc -c < "$HOST_APPS/libomega_pjrt.so")" -eq 16384 ] || fail "1h libomega_pjrt.so expected 16384B"
[ "$(hex_slice "$HOST_APPS/libomega_pjrt.so" 0 20)" = "7f454c4602010100000000000000000003003e00" ] \
  || fail "1h libomega_pjrt.so expected x86-64 ET_DYN"
"$OMC" --print-chips > "$HOST_APPS/chips.tsv" 2>"$TMP/pchips.err" \
  || fail "1h --print-chips failed: $(head -c 240 "$TMP/pchips.err")"
"$OMC" --print-chips --out "$HOST_APPS/chips_out.tsv" > "$TMP/pchips.stdout" 2>"$TMP/pchips_out.err" \
  || fail "1h --print-chips --out failed: $(head -c 240 "$TMP/pchips_out.err")"
"$HOST_APPS/ommp-morph" selftest --chips "$HOST_APPS/chips.tsv" > "$TMP/morph_st.txt" 2>&1 \
  || fail "1h ommp-morph selftest failed: $(head -c 240 "$TMP/morph_st.txt")"
[ ! -s "$TMP/pchips.stdout" ] || fail "1h --print-chips --out leaked stdout"
cmp -s "$HOST_APPS/chips.tsv" "$HOST_APPS/chips_out.tsv" || fail "1h --print-chips --out mismatch"
cmp -s "$ROOT/seed/ng/target/chips.tsv" "$HOST_APPS/chips.tsv" || fail "1h --print-chips differs from seed/ng/target/chips.tsv"
grep -q '^OMMP_SELFTEST PASS ' "$TMP/morph_st.txt" || fail "1h ommp-morph selftest missing PASS: $(cat "$TMP/morph_st.txt")"
pass "1h empty-dir IR/VM/Morph/PJRT apps (oxir-check 3+11, pjrt-x86-emit 16384B, --print-chips + ommp-morph selftest PASS)"

# 1i: Multi-Vendor GPU & Portable Compute built-in apps from empty directory (8 apps)
if [ "$OS" = "Linux" ]; then
  "$HOST_APPS/amd-kfd-launch" --selftest > "$TMP/amd-kfd-launch.test" || fail "1i amd-kfd-launch --selftest failed"
  grep -q 'AMD_KFD_SELFTEST PASS ioctls=9 ebadf=9' "$TMP/amd-kfd-launch.test" || fail "1i amd-kfd-launch unexpected test output"
  "$HOST_APPS/amd-rdna" selftest > "$TMP/rdna.self" || fail "1i amd-rdna selftest failed"
  grep -q 'host=PASS .*hardware=NOT_RUN' "$TMP/rdna.self" || fail "1i amd-rdna missing host result"
  "$HOST_APPS/amd-serve" --dry-http-test > "$TMP/amd-serve.test" || fail "1i amd-serve --dry-http-test failed"
  grep -q 'OMEGA_SERVE_AMD_DRY_TEST PASS' "$TMP/amd-serve.test" || fail "1i amd-serve unexpected test output"
  "$HOST_APPS/glm54-serve" --self-test > "$TMP/glm54-serve.test" || fail "1i glm54-serve --self-test failed"
  grep -q 'GLM54_SERVE_SELFTEST=PASS' "$TMP/glm54-serve.test" || fail "1i glm54-serve unexpected test output"
  "$HOST_APPS/gguf-tok" --self-test > "$TMP/gguf-tok.test" || fail "1i gguf-tok --self-test failed"
  grep -q 'GGUF_TOK_SELFTEST=PASS' "$TMP/gguf-tok.test" || fail "1i gguf-tok unexpected test output"
  "$HOST_APPS/intel-xe-launch" --selftest > "$TMP/intel-xe-launch.test" || fail "1i intel-xe-launch --selftest failed"
  grep -q 'XE_SELFTEST PASS' "$TMP/intel-xe-launch.test" || fail "1i intel-xe-launch unexpected test output"
  "$HOST_APPS/intel-xe3-launch" --selftest > "$TMP/intel-xe3-launch.test" || fail "1i intel-xe3-launch --selftest failed"
  grep -q 'XE3_SELFTEST PASS ioctls=11 ebadf=11 isa=4 batch=2' "$TMP/intel-xe3-launch.test" || fail "1i intel-xe3-launch unexpected test output"
  pass "1i Linux host selftests (amd-kfd/rdna/serve, intel-xe2/xe3)"
fi
"$HOST_APPS/multi-vendor-qual" --selftest > "$TMP/mvq_st.txt" 2>&1 \
  || fail "1i multi-vendor-qual --selftest failed: $(cat "$TMP/mvq_st.txt")"
grep -q '^MULTI_VENDOR_QUAL_SELFTEST PASS ' "$TMP/mvq_st.txt" || fail "1i multi-vendor-qual missing PASS"
"$HOST_APPS/spirv-val" --selftest > "$TMP/spvv_st.txt" 2>&1 \
  || fail "1i spirv-val --selftest failed: $(cat "$TMP/spvv_st.txt")"
"$HOST_APPS/spirv-run" --selftest > "$TMP/spvr_st.txt" 2>&1 \
  || fail "1i spirv-run --selftest failed: $(cat "$TMP/spvr_st.txt")"
grep -q '^SPIRV_VAL_SELFTEST PASS ' "$TMP/spvv_st.txt" || fail "1i spirv-val missing PASS"
grep -q '^SPIRV_RUN_SELFTEST PASS ' "$TMP/spvr_st.txt" || fail "1i spirv-run missing PASS"
pass "1i portable SPIR-V selftests on $OS"

# Exercise the embedded host directory reader too. These are files in a
# private fixture, never a claim about the presence of physical hardware.
MV_ROOT="$TMP/vendor-fixture"
MV_PCI="$MV_ROOT/sys/bus/pci/devices/0000:c1:00.0"
mkdir -p "$MV_PCI" "$MV_ROOT/dev"
printf '0x1002\n' > "$MV_PCI/vendor"
printf '0x120000\n' > "$MV_PCI/class"
check_vendor_result() {
  grep -E '^(SCOPE=|GPU_AMD_PCI |DEV_KFD=|RUNTIME_READY=|VERDICT=)' "$1" > "$TMP/mvq_fields" || return 1
  printf '%s\n' 'SCOPE=HOST_TESTED' 'GPU_AMD_PCI count=1' "DEV_KFD=$2" \
    "RUNTIME_READY=$3" "VERDICT=$4" | cmp -s - "$TMP/mvq_fields"
}
rc=0
"$HOST_APPS/multi-vendor-qual" --root "$MV_ROOT" > "$TMP/mvq_missing" || rc=$?
[ "$rc" = 3 ] && check_vendor_result "$TMP/mvq_missing" absent unavailable \
    'BLOCKED_HARDWARE scope=HOST_TESTED reason=amd_kfd_runtime_unavailable' \
  || fail "1i multi-vendor-qual failed to distinguish a missing runtime on $OS"
: > "$MV_ROOT/dev/kfd"
"$HOST_APPS/multi-vendor-qual" --root "$MV_ROOT" > "$TMP/mvq_ready" &&
  check_vendor_result "$TMP/mvq_ready" present ready NON_NVIDIA_HARDWARE_PRESENT \
  || fail "1i multi-vendor-qual failed the synthetic runtime check on $OS"
pass "1i multi-vendor-qual --root fixtures on $OS (synthetic PCI, missing and present runtime)"

# 1j: Bidirectional C, FFI & Shared-Library Bridge built-in apps from empty directory (3 apps)
if [ "$OS" = "Linux" ]; then
  (
    cd "$EMPTY" &&
    printf 'object\nom2\nexport fn add42 a ulong b ulong to ulong\n  ret add a b\nend\n' | "$OMC" > "$HOST_APPS/br_demo.obj" &&
    printf 'soname\tlibbrdemo.so.1\nexport\tadd42\t999\ncall\tadd42\t42\t19\t23\n' > "$HOST_APPS/br_demo.tsv" &&
    "$HOST_APPS/bridge-shlib" lib "$HOST_APPS/br_demo.tsv" "$HOST_APPS/br_demo.obj" "$HOST_APPS/libbrdemo.so.1" &&
    "$HOST_APPS/bridge-shlib" call "$HOST_APPS/br_demo.tsv" "$HOST_APPS/br_probe" &&
    chmod 755 "$HOST_APPS/br_probe" &&
    "$HOST_APPS/br_probe"
  ) || fail "1j bridge-shlib live ET_DYN link + ld.so probe failed"
  pass "1j bridge-shlib live ET_DYN link and probe on Linux"
else
  pass "1j bridge-shlib, bridge-native and bridge-toc Mach-O builds on Darwin (Linux ET_DYN probe NOT_RUN)"
fi

cd "$ROOT"

# 1k: MCP Servers, Harness & Verification built-in apps from empty directory (10 apps)
if [ "$OS" = "Linux" ]; then
  (
    cd "$EMPTY"
    for a in omega-mcp agent-maintenance-mcp agent-qa-mcp astra-cortex-mcp \
             harness-guard harness-law harness-pulse harness-lint harness-cli omega-inspector; do
      "$OMC" --build-app "$a" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1k MCP/Harness/Inspector empty-dir build failed"
  OMC_PIN_HEX=$(sha256_file "$OMC")
  printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}\n' \
    | "$EMPTY/omega-mcp" --omc "$OMC" > "$TMP/mcp_pos.out" 2>"$TMP/mcp_pos.err" \
    || fail "1k omega-mcp initialize/tools/list failed: $(cat "$TMP/mcp_pos.err")"
  grep -F -q "$OMC_PIN_HEX" "$TMP/mcp_pos.out" || fail "1k omega-mcp missing live pinned omc sha256"
  grep -F -q '"compile"' "$TMP/mcp_pos.out" || fail "1k omega-mcp tools/list missing compile tool"
  rc_mcp=0
  printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n' \
    | "$EMPTY/omega-mcp" --omc /bin/true >/dev/null 2>&1 || rc_mcp=$?
  [ "$rc_mcp" -eq 3 ] || fail "1k omega-mcp wrong --omc expected rc=3 got $rc_mcp"
  mkdir -p "$TMP/mm_root" "$TMP/qa_root"
  printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}\n' \
    | "$EMPTY/agent-maintenance-mcp" --root "$TMP/mm_root" > "$TMP/mm_pos.out" 2>"$TMP/mm_pos.err" \
    || fail "1k agent-maintenance-mcp initialize failed"
  grep -F -q '"serverInfo"' "$TMP/mm_pos.out" || fail "1k agent-maintenance-mcp missing serverInfo"
  printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}\n' \
    | "$EMPTY/agent-qa-mcp" --store "$TMP/qa_root" --agent gate-test > "$TMP/qa_pos.out" 2>"$TMP/qa_pos.err" \
    || fail "1k agent-qa-mcp initialize failed"
  grep -F -q '"serverInfo"' "$TMP/qa_pos.out" || fail "1k agent-qa-mcp missing serverInfo"
  printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n' \
    | "$EMPTY/astra-cortex-mcp" > "$TMP/ac_pos.out" 2>"$TMP/ac_pos.err" \
    || fail "1k astra-cortex-mcp initialize failed"
  grep -F -q '"serverInfo"' "$TMP/ac_pos.out" || fail "1k astra-cortex-mcp missing serverInfo"
  "$EMPTY/harness-law" self-test > "$TMP/hlaw_pos.out" 2>&1 || fail "1k harness-law self-test failed"
  grep -F -q 'PASS' "$TMP/hlaw_pos.out" || fail "1k harness-law self-test missing PASS"
  "$EMPTY/harness-cli" --help > "$TMP/hcli_pos.out" 2>&1 || fail "1k harness-cli --help failed"
  grep -F -q 'Usage: omega' "$TMP/hcli_pos.out" || fail "1k harness-cli --help missing Usage: omega"
  rc_hc=0; "$EMPTY/harness-cli" --bogus-flag-xyz >/dev/null 2>&1 || rc_hc=$?
  [ "$rc_hc" -eq 2 ] || fail "1k harness-cli bad flag expected rc=2 got $rc_hc"
  printf 'om2\nfn main to int\n  ret 0\nend\n' > "$TMP/insp_ok.om"
  "$EMPTY/omega-inspector" scan --strict --json "$TMP/insp_ok.om" | grep -F -q '"verdict":"CLEAN"' \
    || fail "1k omega-inspector CLEAN check failed"
  printf 'om2\nfn main to int\n  ret 0\nend\nconst BAD ulong 1\n' > "$TMP/insp_bad.om"
  rc_in=0; "$EMPTY/omega-inspector" scan --strict --json "$TMP/insp_bad.om" >/dev/null 2>&1 || rc_in=$?
  [ "$rc_in" -ne 0 ] || fail "1k omega-inspector failed to catch decl_after_fn"
  pass "1k empty-dir MCP/Harness/Inspector apps (10/10 built; omega-mcp live-pin+tools, maintenance/qa/astra MCP, harness-law/cli, inspector pos+neg PASS)"
else
  (
    cd "$EMPTY"
    for a in harness-guard harness-law harness-pulse harness-lint harness-cli omega-inspector; do
      "$OMC" --build-app "$a" --target "$HOST_TGT" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1k portable Harness/Inspector empty-dir build failed on $OS"
  "$EMPTY/harness-law" self-test >/dev/null 2>&1 || fail "1k harness-law self-test failed on $OS"
  pass "1k portable Harness/Inspector empty-dir builds PASS on $OS"
fi

# 1l: Sovereign Infrastructure, Governance, Proofs & Fleet Watch built-in apps (13 apps)
if [ "$OS" = "Linux" ]; then
  (
    cd "$EMPTY"
    for a in aien-supervise aien-supervise-root aegis-core ipl ipl-landrec release-gate \
             omega-router zinga evidentia-v2 \
             fleet-watch-server fleet-watch-agent fleet-watch-keygen fleet-watch-mirror; do
      "$OMC" --build-app "$a" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1l Infra/Governance/Proofs/FleetWatch empty-dir build failed"
  HOME="$TMP/sup_home" "$EMPTY/aien-supervise" status > "$TMP/sup_pos.out" 2>&1 \
    || fail "1l aien-supervise status failed"
  rc_sup=0; "$EMPTY/aien-supervise" bogus-verb-xyz >/dev/null 2>&1 || rc_sup=$?
  [ "$rc_sup" -eq 2 ] || fail "1l aien-supervise bad verb expected rc=2 got $rc_sup"
  printf 'INIT 4 100 50\nAGENT 1 1\nVERIFY\nQUIT\n' | "$EMPTY/aegis-core" > "$TMP/ag_pos.out" 2>&1 \
    || fail "1l aegis-core verify failed"
  grep -F -q 'CHAIN OK' "$TMP/ag_pos.out" || fail "1l aegis-core missing CHAIN OK"
  printf 'BOGUS\nQUIT\n' | "$EMPTY/aegis-core" | grep -F -q 'ERR 400' \
    || fail "1l aegis-core missing ERR 400 on BOGUS"
  mkdir -p "$TMP/ipl_store/projects"
  "$EMPTY/ipl" catalog "$TMP/ipl_store" > "$TMP/ipl_pos.out" 2>&1 || fail "1l ipl catalog failed"
  rc_ipl=0; "$EMPTY/ipl" bogus-verb-xyz >/dev/null 2>&1 || rc_ipl=$?
  [ "$rc_ipl" -eq 1 ] || fail "1l ipl bad verb expected rc=1 got $rc_ipl"
  "$EMPTY/ipl-landrec" check name omega-mv >/dev/null 2>&1 || fail "1l ipl-landrec pos failed"
  rc_lr=0; "$EMPTY/ipl-landrec" check branch ../bad.lock >/dev/null 2>&1 || rc_lr=$?
  [ "$rc_lr" -eq 1 ] || fail "1l ipl-landrec neg expected rc=1 got $rc_lr"
  rc_rg=0; "$EMPTY/release-gate" "$TMP/no_such_repo_dir" >/dev/null 2>&1 || rc_rg=$?
  [ "$rc_rg" -eq 1 ] || fail "1l release-gate missing dir expected rc=1 got $rc_rg"
  "$EMPTY/omega-router" --models > "$TMP/rt_pos.out" 2>&1 || fail "1l omega-router --models failed"
  grep -F -q '"data"' "$TMP/rt_pos.out" || fail "1l omega-router --models missing JSON data"
  rc_rt=0; "$EMPTY/omega-router" 99999 >/dev/null 2>&1 || rc_rt=$?
  [ "$rc_rt" -eq 2 ] || fail "1l omega-router bad port expected rc=2 got $rc_rt"
  mkdir -p "$TMP/zg_work"
  "$EMPTY/zinga" keygen "$TMP/zg_work/k.key" "$TMP/zg_work/k.pub" >/dev/null 2>&1 \
    && "$EMPTY/zinga" init "$TMP/zg_work/store" "$TMP/zg_work/k.key" "$TMP/zg_work/k.pub" >/dev/null 2>&1 \
    && "$EMPTY/zinga" verify "$TMP/zg_work/store" > "$TMP/zg_pos.out" 2>&1 \
    || fail "1l zinga keygen/init/verify failed"
  grep -F -q 'ZINGA_VERIFY_PASS' "$TMP/zg_pos.out" || fail "1l zinga missing ZINGA_VERIFY_PASS"
  rc_zg=0; "$EMPTY/zinga" bogus-cmd-xyz >/dev/null 2>&1 || rc_zg=$?
  [ "$rc_zg" -eq 60 ] || fail "1l zinga bad cmd expected rc=60 got $rc_zg"
  "$EMPTY/evidentia-v2" --selftest > "$TMP/ev2_pos.out" 2>&1 || fail "1l evidentia-v2 --selftest failed"
  grep -F -q 'OMEV02_KERNEL_V2_SELFTEST: PASS' "$TMP/ev2_pos.out" || fail "1l evidentia-v2 missing PASS"
  rc_ev=0; "$EMPTY/evidentia-v2" --bogus-flag-xyz >/dev/null 2>&1 || rc_ev=$?
  [ "$rc_ev" -eq 1 ] || fail "1l evidentia-v2 bad flag expected rc=1 got $rc_ev"
  "$EMPTY/fleet-watch-keygen" selftest | grep -F -q 'ED25519_RFC8032_PASS' \
    || fail "1l fleet-watch-keygen selftest failed"
  rc_fm=0; "$EMPTY/fleet-watch-mirror" >/dev/null 2>&1 || rc_fm=$?
  [ "$rc_fm" -eq 2 ] || fail "1l fleet-watch-mirror no-args expected rc=2 got $rc_fm"
  pass "1l empty-dir Sovereign Infra/Governance/Proofs/FleetWatch apps (13/13 built; supervise/aegis/ipl/router/zinga/evidentia-v2/fleet-watch pos+neg PASS)"
else
  (
    cd "$EMPTY"
    for a in aegis-core ipl-landrec release-gate zinga evidentia-v2 fleet-watch-agent; do
      "$OMC" --build-app "$a" --target "$HOST_TGT" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1l portable Infra/Proofs empty-dir build failed on $OS"
  "$EMPTY/evidentia-v2" --selftest >/dev/null 2>&1 || fail "1l evidentia-v2 --selftest failed on $OS"
  pass "1l portable Infra/Proofs empty-dir builds PASS on $OS"
fi

# 1m: Droid Network, Telepathy Mesh, Freshness Droids & One-Shot Bootstrap (14 apps)
if [ "$OS" = "Linux" ]; then
  (
    cd "$EMPTY"
    for a in droid-node droid-relay droid-funnel droid-bazinga-bridge \
             telepathy-udp telepathy-l2 droid-hub \
             droid-compiler-fresh droid-harness-fresh droid-mcp-fresh \
             droid-aegis-mirrors droid-services-sites droid-workspace-fresh \
             omega-stack-init; do
      "$OMC" --build-app "$a" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1m Droid Network/Telepathy/Freshness/StackInit empty-dir build failed"
  "$EMPTY/droid-node" selftest | grep -F -q 'OMDN01 SELFTEST PASS' \
    || fail "1m droid-node selftest failed"
  rc_dn=0; "$EMPTY/droid-node" >/dev/null 2>&1 || rc_dn=$?
  [ "$rc_dn" -eq 2 ] || fail "1m droid-node no-args expected rc=2 got $rc_dn"
  OMBG_SELFTEST=1 "$EMPTY/droid-relay" | grep -F -q 'OMBG01_RELAY_SELFTEST PASS' \
    || fail "1m droid-relay selftest failed"
  "$EMPTY/droid-funnel" flood-test 16 8 "$TMP/df_qt.omqt" | grep -F -q 'OMFN03_FLOOD_PASS' \
    || fail "1m droid-funnel flood-test failed"
  "$EMPTY/droid-bazinga-bridge" selftest | grep -F -q 'BAZINGA_BRIDGE_SELFTEST PASS' \
    || fail "1m droid-bazinga-bridge selftest failed"
  "$EMPTY/telepathy-udp" | grep -F -q 'raddr=' || fail "1m telepathy-udp selftest failed"
  "$EMPTY/telepathy-l2" | grep -F -q 'raddr=' || fail "1m telepathy-l2 selftest failed"
  OMEGA_COCKPIT_TEST=1 "$EMPTY/droid-hub" | grep -F -q 'OMEGA_COCKPIT_SELFTEST PASS' \
    || fail "1m droid-hub selftest failed"
  rc_mf=0; "$EMPTY/droid-mcp-fresh" --repo "$TMP/no_such_repo" --prefix "$TMP/mf_pfx" --state "$TMP/mf_st" --test-bad-qual >/dev/null 2>&1 || rc_mf=$?
  [ "$rc_mf" -eq 10 ] || fail "1m droid-mcp-fresh --test-bad-qual expected rc=10 got $rc_mf"
  # Use the isolated route fixture from test_aegis_mirrors.sh. A busy live
  # mirror lock returns success before the authorization test even runs.
  am="$TMP/mirror-fixture"
  mkdir -p "$am/state" "$am/pending"
  : > "$am/enabled"
  printf '#!/bin/sh\nexit 0\n' > "$am/aegis-ok"
  chmod 755 "$am/aegis-ok"
  rc_am=0
  "$EMPTY/droid-aegis-mirrors" --dry-run --test-unauth --state "$am/state" \
    --pending "$am/pending" --mirrors "$ROOT/si/release/MIRRORS.tsv" \
    --aegis-bin "$am/aegis-ok" > "$am/output" 2>&1 || rc_am=$?
  [ "$rc_am" -eq 10 ] || fail "1m droid-aegis-mirrors --test-unauth expected rc=10 got $rc_am"
  grep -F -q "$(printf '\tDRIFT\trefused_unauth_mirror\t')" "$am/state/aegis-mirrors.tsv" \
    || fail "1m mirror rejection did not reach the unauthorized repository check"
  "$EMPTY/omega-stack-init" --omc "$OMC" --prefix "$TMP/si_dry" --profile all --dry-run > "$TMP/si_dry.out" 2>&1 \
    || fail "1m omega-stack-init --profile all --dry-run failed"
  grep -F -q 'OMEGA_STACK_INIT DRY_RUN profile=all built=42/42' "$TMP/si_dry.out" \
    || fail "1m omega-stack-init dry-run missing 42/42"
  "$EMPTY/omega-stack-init" --omc "$OMC" --prefix "$TMP/si_dry_p" --profile privacy --dry-run > "$TMP/si_dry_p.out" 2>&1 \
    || fail "1m omega-stack-init --profile privacy --dry-run failed"
  grep -F -q 'OMEGA_STACK_INIT DRY_RUN profile=privacy built=11/11' "$TMP/si_dry_p.out" \
    || fail "1m omega-stack-init dry-run missing privacy 11/11"
  "$EMPTY/omega-stack-init" --omc "$OMC" --prefix "$TMP/si_real" --app rv64-sim --app evidentia-v2 --app ip-shield > "$TMP/si_real.out" 2>&1 \
    || fail "1m omega-stack-init real --app build failed: $(cat "$TMP/si_real.out")"
  [ -x "$TMP/si_real/bin/evidentia-v2" ] || fail "1m omega-stack-init missing installed evidentia-v2"
  [ -x "$TMP/si_real/bin/ip-shield" ] || fail "1m omega-stack-init missing installed ip-shield"
  rc_si=0; "$EMPTY/omega-stack-init" --omc "$OMC" --prefix "$TMP/si_neg" --profile bogus-prof >/dev/null 2>&1 || rc_si=$?
  [ "$rc_si" -eq 2 ] || fail "1m omega-stack-init bogus profile expected rc=2 got $rc_si"
  rc_si2=0; "$EMPTY/omega-stack-init" --omc "$OMC" --prefix /tmp/../evil --profile core >/dev/null 2>&1 || rc_si2=$?
  [ "$rc_si2" -eq 2 ] || fail "1m omega-stack-init traversal prefix expected rc=2 got $rc_si2"
  pass "1m empty-dir Droid Network/Telepathy/Freshness/StackInit apps (14/14 built; selftests, freshness negs, omega-stack-init dry+real+neg PASS)"
else
  pass "1m Linux Droid Network/Telepathy/Freshness/StackInit checks skipped on $OS"
fi

# 1n: Individual Privacy, We the Users & Anti-IP-Harvesting built-in apps (11 apps; outside Open Humanity apps stay separate)
if [ "$OS" = "Linux" ]; then
  (
    cd "$EMPTY"
    for a in ip-shield we-the-users \
             omega-commons omega-fhe omega-fhe-check omega-zk aien-provenance \
             halo-zk-blind halo-pq-crypto halo-exit-server halo-exit-client; do
      "$OMC" --build-app "$a" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1n Privacy/We-the-Users/FHE/ZK/Halo empty-dir build failed"
  "$EMPTY/ip-shield" policy > "$TMP/ips_pol.out" 2>&1 || fail "1n ip-shield policy failed"
  grep -F -q 'wetheusers.ai' "$TMP/ips_pol.out" || fail "1n ip-shield policy missing wetheusers.ai"
  "$EMPTY/we-the-users" > "$TMP/wtu_pol.out" 2>&1 || fail "1n we-the-users alias failed"
  cmp -s "$TMP/ips_pol.out" "$TMP/wtu_pol.out" || fail "1n we-the-users output diverged from ip-shield policy"
  mkdir -p "$TMP/ips_work"
  printf 'Sovereign IP artifact\n' > "$TMP/ips_work/doc.txt"
  "$EMPTY/ip-shield" keygen 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60 "$TMP/ips_work/k.key" >/dev/null 2>&1 \
    && "$EMPTY/ip-shield" seal "$TMP/ips_work/doc.txt" "$TMP/ips_work/k.key" "$TMP/ips_work/doc.omip" >/dev/null 2>&1 \
    && "$EMPTY/ip-shield" verify "$TMP/ips_work/doc.omip" "$TMP/ips_work/doc.txt" >/dev/null 2>&1 \
    || fail "1n ip-shield keygen/seal/verify failed"
  printf 'Tampered IP artifact\n' > "$TMP/ips_work/doc_bad.txt"
  rc_iv=0; "$EMPTY/ip-shield" verify "$TMP/ips_work/doc.omip" "$TMP/ips_work/doc_bad.txt" >/dev/null 2>&1 || rc_iv=$?
  [ "$rc_iv" -eq 62 ] || fail "1n ip-shield tampered verify expected rc=62 got $rc_iv"
  "$EMPTY/ip-shield" encrypt "$TMP/ips_work/doc.txt" 00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff "$TMP/ips_work/doc.enc" >/dev/null 2>&1 \
    && "$EMPTY/ip-shield" decrypt "$TMP/ips_work/doc.enc" 00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff "$TMP/ips_work/doc.dec" >/dev/null 2>&1 \
    && cmp -s "$TMP/ips_work/doc.txt" "$TMP/ips_work/doc.dec" \
    || fail "1n ip-shield encrypt/decrypt roundtrip failed"
  rc_id=0; "$EMPTY/ip-shield" decrypt "$TMP/ips_work/doc.enc" ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff "$TMP/ips_work/doc.bad" >/dev/null 2>&1 || rc_id=$?
  [ "$rc_id" -eq 64 ] || fail "1n ip-shield wrong-key decrypt expected rc=64 got $rc_id"
  "$EMPTY/ip-shield" init-tdm "$TMP/ips_work/tdm" >/dev/null 2>&1 \
    && [ -s "$TMP/ips_work/tdm/robots.txt" ] && [ -s "$TMP/ips_work/tdm/.well-known/tdmrep.json" ] \
    || fail "1n ip-shield init-tdm failed"
  rc_it=0; "$EMPTY/ip-shield" init-tdm "$TMP/ips_work/../evil_tdm" >/dev/null 2>&1 || rc_it=$?
  [ "$rc_it" -eq 65 ] || fail "1n ip-shield traversal init-tdm expected rc=65 got $rc_it"
  "$EMPTY/ip-shield" audit "$TMP/ips_work/doc.txt" | grep -F -q 'IP_SHIELD_AUDIT CLEAN' \
    || fail "1n ip-shield clean audit failed"
  "$EMPTY/omega-commons" version | grep -F -q 'omega-commons ' \
    || fail "1n omega-commons version failed"
  "$EMPTY/omega-fhe" selftest | grep -F -q 'roundtrip=exact' \
    || fail "1n omega-fhe selftest failed"
  "$EMPTY/omega-fhe-check" selftest | grep -F -q 'PASS' \
    || fail "1n omega-fhe-check selftest failed"
  "$EMPTY/omega-zk" selftest | grep -F -q 'PASS' \
    || fail "1n omega-zk selftest failed"
  "$EMPTY/aien-provenance" sha256 abc | grep -F -q 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' \
    || fail "1n aien-provenance sha256 failed"
  "$EMPTY/halo-zk-blind" selftest | grep -F -q 'OMEGA-HALO-ZK SELFTEST PASS' \
    || fail "1n halo-zk-blind selftest failed"
  "$EMPTY/halo-pq-crypto" selftest | grep -F -q 'OMEGA-HALO-PQ SELFTEST PASS' \
    || fail "1n halo-pq-crypto selftest failed"
  "$EMPTY/halo-exit-server" selftest | grep -F -q 'OMEGA-HALO-EXIT SELFTEST PASS' \
    || fail "1n halo-exit-server selftest failed"
  "$EMPTY/halo-exit-client" selftest | grep -F -q 'OMEGA-EXIT-CLIENT SELFTEST PASS' \
    || fail "1n halo-exit-client selftest failed"
  pass "1n empty-dir Privacy/We-the-Users/FHE/ZK/Halo apps (11/11 built; ip-shield pos+neg, Commons, FHE, ZK, Provenance, Halo PASS)"
else
  (
    cd "$EMPTY"
    for a in ip-shield we-the-users omega-commons omega-fhe omega-zk aien-provenance; do
      "$OMC" --build-app "$a" --target "$HOST_TGT" --out "$EMPTY/$a" 2>"$TMP/b_${a}.err" || exit 1
      chmod 755 "$EMPTY/$a"
    done
  ) || fail "1n portable Privacy/FHE/ZK empty-dir build failed on $OS"
  "$EMPTY/ip-shield" policy >/dev/null 2>&1 || fail "1n ip-shield policy failed on $OS"
  pass "1n portable Privacy/FHE/ZK empty-dir builds PASS on $OS"
fi

# 1g negative controls for --build-app
rc=0
"$OMC" --build-app nonexistent_app --out "$TMP/neg_app.bin" > "$TMP/neg_app.stdout" 2>"$TMP/neg_app.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1g unknown --build-app expected rc=2 got $rc"
for oh_app in open-humanity-firewall open-humanity-const-gate open-humanity-trace open-humanity-relay open-humanity-cli; do
  rc_oh=0
  "$OMC" --build-app "$oh_app" --out "$TMP/neg_${oh_app}.bin" > "$TMP/neg_${oh_app}.out" 2>"$TMP/neg_${oh_app}.err" || rc_oh=$?
  [ "$rc_oh" -eq 2 ] || fail "1g outside app $oh_app expected rc=2 got $rc_oh"
  [ ! -e "$TMP/neg_${oh_app}.bin" ] || fail "1g outside app $oh_app unexpectedly created output"
done
[ ! -s "$TMP/neg_app.stdout" ] || fail "1g unknown --build-app leaked stdout"
[ ! -e "$TMP/neg_app.bin" ] || fail "1g unknown --build-app created --out"

rc=0
"$OMC" --build-app > "$TMP/neg_app0.stdout" 2>"$TMP/neg_app0.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1g bare --build-app expected rc=2 got $rc"
[ ! -s "$TMP/neg_app0.stdout" ] || fail "1g bare --build-app leaked stdout"

rc=0
"$OMC" --build-app gpu-prof --target sm121 --out "$TMP/neg_apptgt.bin" > "$TMP/neg_apptgt.stdout" 2>"$TMP/neg_apptgt.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1g --build-app --target sm121 expected rc=2 got $rc"
[ ! -s "$TMP/neg_apptgt.stdout" ] || fail "1g --build-app --target sm121 leaked stdout"
[ ! -e "$TMP/neg_apptgt.bin" ] || fail "1g --build-app --target sm121 created --out"

rc=0
"$OMC" --build-app gpu-prof --gpu-doctor > "$TMP/neg_mix.stdout" 2>"$TMP/neg_mix.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1g --build-app --gpu-doctor expected rc=2 got $rc"
[ ! -s "$TMP/neg_mix.stdout" ] || fail "1g --build-app --gpu-doctor leaked stdout"
pass "1g neg --build-app unknown/missing/bad-target/mixed-flag fail closed (rc=2, empty stdout, no --out)"

# ---------------------------------------------------------------------------
# 2. omc --inspect-cubin [--out <path>] + fail-closed negative controls
# ---------------------------------------------------------------------------
"$OMC" --target sm121 --op rope_f32 --cubin --fn my_rope < /dev/null > "$TMP/my_rope.cubin" \
  || fail "2a generating test cubin failed"
"$OMC" --inspect-cubin < "$TMP/my_rope.cubin" > "$TMP/insp.txt" 2>"$TMP/insp.err" \
  || fail "2a --inspect-cubin failed: $(cat "$TMP/insp.err")"
grep -q 'target: sm_121' "$TMP/insp.txt" || fail "2a --inspect-cubin missing target: sm_121"
grep -q 'kernel: my_rope' "$TMP/insp.txt" || fail "2a --inspect-cubin missing kernel: my_rope"
grep -q 'params: 4' "$TMP/insp.txt" || fail "2a --inspect-cubin missing params: 4"
grep -q '\.note\.nv\.tkinfo: present' "$TMP/insp.txt" || fail "2a --inspect-cubin missing tkinfo status"

"$OMC" --inspect-cubin --out "$TMP/insp_out.txt" < "$TMP/my_rope.cubin" > "$TMP/insp_out.stdout" 2>"$TMP/insp_out.err" \
  || fail "2a --inspect-cubin --out failed"
[ ! -s "$TMP/insp_out.stdout" ] || fail "2a --inspect-cubin --out leaked stdout"
cmp -s "$TMP/insp.txt" "$TMP/insp_out.txt" || fail "2a --inspect-cubin --out mismatch"
pass "2a --inspect-cubin round-trip on SM121 cubin + --out byte-exact PASS"

# Negative controls: empty stdin, garbage 32B, non-EM_CUDA ELF -> rc=2, empty stdout, no --out
rc=0
"$OMC" --inspect-cubin --out "$TMP/neg_ci0.txt" < /dev/null > "$TMP/neg_ci0.stdout" 2>"$TMP/neg_ci0.err" || rc=$?
[ "$rc" -eq 2 ] || fail "2b empty --inspect-cubin expected rc=2 got $rc"
[ ! -s "$TMP/neg_ci0.stdout" ] || fail "2b empty --inspect-cubin leaked stdout"
[ ! -e "$TMP/neg_ci0.txt" ] || fail "2b empty --inspect-cubin created --out"

printf 'NOT_A_CUBIN_PAYLOAD_123456789012' > "$TMP/bad_cubin.bin"
rc=0
"$OMC" --inspect-cubin --out "$TMP/neg_ci1.txt" < "$TMP/bad_cubin.bin" > "$TMP/neg_ci1.stdout" 2>"$TMP/neg_ci1.err" || rc=$?
[ "$rc" -eq 2 ] || fail "2b garbage --inspect-cubin expected rc=2 got $rc"
[ ! -s "$TMP/neg_ci1.stdout" ] || fail "2b garbage --inspect-cubin leaked stdout"
[ ! -e "$TMP/neg_ci1.txt" ] || fail "2b garbage --inspect-cubin created --out"

# Host ELF binary (EM_AARCH64, not EM_CUDA) must be refused
rc=0
"$OMC" --inspect-cubin --out "$TMP/neg_ci2.txt" < "$OMC" > "$TMP/neg_ci2.stdout" 2>"$TMP/neg_ci2.err" || rc=$?
[ "$rc" -eq 2 ] || fail "2b non-EM_CUDA ELF expected rc=2 got $rc"
[ ! -s "$TMP/neg_ci2.stdout" ] || fail "2b non-EM_CUDA ELF leaked stdout"
[ ! -e "$TMP/neg_ci2.txt" ] || fail "2b non-EM_CUDA ELF created --out"
pass "2b neg --inspect-cubin empty/garbage/non-EM_CUDA fail closed (rc=2, empty stdout, no --out)"

# ---------------------------------------------------------------------------
# 3. omc --target sm103 [--op <op>] [--out <path>] + negative controls
# ---------------------------------------------------------------------------
"$OMC" --target sm103 --op vecadd_sm103 --out "$TMP/s103_vec.sass" > "$TMP/s103_vec.stdout" 2>"$TMP/s103_vec.err" \
  || fail "3a --target sm103 --op vecadd_sm103 failed: $(cat "$TMP/s103_vec.err")"
[ ! -s "$TMP/s103_vec.stdout" ] || fail "3a sm103 --out leaked stdout"
[ "$(wc -c < "$TMP/s103_vec.sass")" -eq 512 ] || fail "3a vecadd_sm103 expected 512B"

"$OMC" --target sm103 --op gemm_bf16_sm103 --out "$TMP/s103_gemm.sass" 2>"$TMP/s103_gemm.err" \
  || fail "3a --target sm103 --op gemm_bf16_sm103 failed"
[ "$(wc -c < "$TMP/s103_gemm.sass")" -eq 2816 ] || fail "3a gemm_bf16_sm103 expected 2816B"

printf 'op nop_probe\n' | "$OMC" --target sm103 > "$TMP/s103_nop.sass" 2>"$TMP/s103_nop.err" \
  || fail "3a stdin --target sm103 nop_probe failed"
[ "$(wc -c < "$TMP/s103_nop.sass")" -eq 512 ] || fail "3a nop_probe expected 512B"
pass "3a --target sm103 vecadd_sm103 (512B), gemm_bf16_sm103 (2816B), stdin nop_probe (512B) PASS"

rc=0
"$OMC" --target sm103 --op bogus_sm103 --out "$TMP/neg_s103.sass" > "$TMP/neg_s103.stdout" 2>"$TMP/neg_s103.err" || rc=$?
[ "$rc" -eq 2 ] || fail "3b unknown sm103 op expected rc=2 got $rc"
[ ! -s "$TMP/neg_s103.stdout" ] || fail "3b unknown sm103 op leaked stdout"
[ ! -e "$TMP/neg_s103.sass" ] || fail "3b unknown sm103 op created --out"

rc=0
"$OMC" --target sm103 --op vecadd_sm103 --cubin --out "$TMP/neg_s103cb.cubin" > "$TMP/neg_s103cb.stdout" 2>"$TMP/neg_s103cb.err" || rc=$?
[ "$rc" -eq 2 ] || fail "3b --target sm103 --cubin expected rc=2 got $rc"
[ ! -s "$TMP/neg_s103cb.stdout" ] || fail "3b --target sm103 --cubin leaked stdout"
[ ! -e "$TMP/neg_s103cb.cubin" ] || fail "3b --target sm103 --cubin created --out"

# A-P1-06: explicit bad --chips MUST fail closed across --print-chips, CLI & stdin sm103, and gfx942
rc=0
(cd "$EMPTY" && "$OMC" --print-chips --chips /nonexistent/chips.tsv --out "$TMP/neg_pc_ch.tsv" > "$TMP/neg_pc_ch.stdout" 2>"$TMP/neg_pc_ch.err") || rc=$?
[ "$rc" -eq 2 ] || fail "3b --print-chips --chips expected rc=2 got $rc"
[ ! -s "$TMP/neg_pc_ch.stdout" ] || fail "3b --print-chips --chips leaked stdout"
[ ! -e "$TMP/neg_pc_ch.tsv" ] || fail "3b --print-chips --chips created --out"

rc=0
(cd "$EMPTY" && "$OMC" --target sm103 --op vecadd_sm103 --chips /nonexistent/chips.tsv --out "$TMP/neg_s103_ch.sass" > "$TMP/neg_s103_ch.stdout" 2>"$TMP/neg_s103_ch.err") || rc=$?
[ "$rc" -eq 73 ] || fail "3b --target sm103 CLI --chips bad expected rc=73 got $rc"
[ ! -s "$TMP/neg_s103_ch.stdout" ] || fail "3b --target sm103 CLI --chips bad leaked stdout"
[ ! -e "$TMP/neg_s103_ch.sass" ] || fail "3b --target sm103 CLI --chips bad created --out"

rc=0
(cd "$EMPTY" && printf 'op nop_probe\n' | "$OMC" --target sm103 --chips /nonexistent/chips.tsv --out "$TMP/neg_s103s_ch.sass" > "$TMP/neg_s103s_ch.stdout" 2>"$TMP/neg_s103s_ch.err") || rc=$?
[ "$rc" -eq 73 ] || fail "3b --target sm103 stdin --chips bad expected rc=73 got $rc"
[ ! -s "$TMP/neg_s103s_ch.stdout" ] || fail "3b --target sm103 stdin --chips bad leaked stdout"
[ ! -e "$TMP/neg_s103s_ch.sass" ] || fail "3b --target sm103 stdin --chips bad created --out"

rc=0
(cd "$EMPTY" && printf 'K k 8 8 0 0 36 32 0 64 64 7 0xaf0103 0x184 8\nA out 0 8 0\nF 4 1\nB 4 0 23 9 0x17f\nD 4 0 0 0 16\nD 4 1 0 16 7\nI 4 0 1\n' | "$OMC" --target gfx942 --chips /nonexistent/chips.tsv --out "$TMP/neg_gfx_ch.hsaco" > "$TMP/neg_gfx_ch.stdout" 2>"$TMP/neg_gfx_ch.err") || rc=$?
[ "$rc" -eq 73 ] || fail "3b --target gfx942 --chips bad expected rc=73 got $rc"
[ ! -s "$TMP/neg_gfx_ch.stdout" ] || fail "3b --target gfx942 --chips bad leaked stdout"
[ ! -e "$TMP/neg_gfx_ch.hsaco" ] || fail "3b --target gfx942 --chips bad created --out"
pass "3b neg --target sm103/gfx942/--print-chips unknown-op, --cubin, and explicit bad --chips fail closed"

# 3c A-P2-01: Sidecar rollback cleans newly opened failing sidecars while preserving unopened pre-existing files
printf 'KEEP_SENTINEL\n' > "$TMP/keep_hxp.bin"
printf 'KEEP_CERT\n' > "$TMP/keep_cert.bin"
rc=0
"$OMC" --target sm121 --op rope_f32 --out "$TMP/no_such_dir/out.sass" --hxp "$TMP/keep_hxp.bin" --cert "$TMP/keep_cert.bin" < /dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "3c primary open failure unexpectedly succeeded"
[ "$(cat "$TMP/keep_hxp.bin")" = "KEEP_SENTINEL" ] || fail "3c primary open failure clobbered unopened --hxp"
[ "$(cat "$TMP/keep_cert.bin")" = "KEEP_CERT" ] || fail "3c primary open failure clobbered unopened --cert"

rc=0
"$OMC" --target sm121 --op rope_f32 --out "$TMP/rb_out.sass" --hxp "$TMP/rb_hxp.bin" --cert "$TMP/no_such_dir/rb.cert" < /dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "3c cert open failure unexpectedly succeeded"
[ ! -e "$TMP/rb_out.sass" ] || fail "3c cert open failure left orphan --out"
[ ! -e "$TMP/rb_hxp.bin" ] || fail "3c cert open failure left orphan --hxp"

if [ "$OS" = "Linux" ] && (ulimit -f 0) 2>/dev/null; then
  rc=0
  (
    trap '' XFSZ 2>/dev/null || true
    ulimit -f 0 || exit 99
    "$OMC" --target sm121 --op rope_f32 --out "$TMP/fsize_out.sass" --hxp "$TMP/fsize_hxp.bin" --cert "$TMP/fsize_cert.bin" < /dev/null >/dev/null 2>&1
  ) || rc=$?
  [ "$rc" -ne 99 ] || fail "3c could not set file size limit"
  [ "$rc" -ne 0 ] || fail "3c fsize sidecar write failure unexpectedly succeeded"
  [ ! -e "$TMP/fsize_out.sass" ] || fail "3c fsize sidecar write failure left orphan --out"
  [ ! -e "$TMP/fsize_hxp.bin" ] || fail "3c fsize sidecar write failure left partial --hxp"
  [ ! -e "$TMP/fsize_cert.bin" ] || fail "3c fsize sidecar write failure left partial --cert"
fi
pass "3c sidecar rollback preserves unopened pre-existing files and unlinks partial failing sidecars"

# ---------------------------------------------------------------------------
# 4. omc --gpu-doctor [--out <path>]
# ---------------------------------------------------------------------------
"$OMC" --gpu-doctor > "$TMP/gdoc.txt" 2>"$TMP/gdoc.err" \
  || fail "4a --gpu-doctor failed: $(cat "$TMP/gdoc.err")"
grep -q 'mode_a' "$TMP/gdoc.txt" || fail "4a --gpu-doctor missing mode_a"
grep -q 'mode_b' "$TMP/gdoc.txt" || fail "4a --gpu-doctor missing mode_b"
grep -q 'multi_vendor' "$TMP/gdoc.txt" || fail "4a --gpu-doctor missing multi_vendor"
grep -q 'strictly read-only' "$TMP/gdoc.txt" || fail "4a --gpu-doctor missing read-only declaration"

"$OMC" --gpu-doctor --out "$TMP/gdoc_out.txt" > "$TMP/gdoc_out.stdout" 2>"$TMP/gdoc_out.err" \
  || fail "4a --gpu-doctor --out failed"
[ ! -s "$TMP/gdoc_out.stdout" ] || fail "4a --gpu-doctor --out leaked stdout"
cmp -s "$TMP/gdoc.txt" "$TMP/gdoc_out.txt" || fail "4a --gpu-doctor --out mismatch"
pass "4a --gpu-doctor read-only host diagnostic + --out byte-exact PASS"

# ---------------------------------------------------------------------------
# 5. Extended driver directives (spark-blas/dnn/math/all) + kernel target sm103
# ---------------------------------------------------------------------------
if [ "$OS" = "Linux" ]; then
  cat <<'EOF' > "$TMP/m8_drv_blas.om"
om2
driver spark-blas
fn main to int
  b = new uchar 65536 0
  n1 = spark_blas_emit_bf16_gemm b
  if eq n1 0
    ret 10
  end
  n2 = spark_blas_emit_nvfp4_gemm b
  if eq n2 0
    ret 11
  end
  if spark_launch 1 32 32 0
    ret 12
  end
  ret 0
end
EOF
  "$OMC" --target "$HOST_TGT" --out "$TMP/m8_drv_blas" < "$TMP/m8_drv_blas.om" 2>"$TMP/m8_blas.err" \
    || fail "5a driver spark-blas compile failed: $(cat "$TMP/m8_blas.err")"
  chmod 755 "$TMP/m8_drv_blas"
  "$TMP/m8_drv_blas" || fail "5a driver spark-blas runtime failed (rc=$?)"
  pass "5a driver spark-blas (BF16 HMMA + NVFP4 OMMA + spark_nvrm_rt) PASS"

  cat <<'EOF' > "$TMP/m8_drv_dnn.om"
om2
driver spark-dnn
fn main to int
  b = new uchar 65536 0
  n1 = spark_dnn_emit_fa2 b
  if eq n1 0
    ret 10
  end
  n2 = spark_dnn_emit_norm_mlp b
  if eq n2 0
    ret 11
  end
  n3 = spark_blas_emit_bf16_gemm b
  if eq n3 0
    ret 12
  end
  ret 0
end
EOF
  "$OMC" --target "$HOST_TGT" --out "$TMP/m8_drv_dnn" < "$TMP/m8_drv_dnn.om" 2>"$TMP/m8_dnn.err" \
    || fail "5b driver spark-dnn compile failed: $(cat "$TMP/m8_dnn.err")"
  chmod 755 "$TMP/m8_drv_dnn"
  "$TMP/m8_drv_dnn" || fail "5b driver spark-dnn runtime failed (rc=$?)"
  pass "5b driver spark-dnn (FA2 HMMA + fused RMSNorm+MLP + spark_blas + spark_nvrm_rt) PASS"

  cat <<'EOF' > "$TMP/m8_drv_math.om"
om2
driver spark-math
fn main to int
  smath_xorwow_seed 42
  r1 = smath_xorwow_next
  r2 = smath_xorwow_next
  if or eq r1 0 eq r1 r2
    ret 10
  end
  arr = new ulong 4 0
  put arr 0 3
  put arr 1 5
  put arr 2 7
  put arr 3 11
  res = new ulong 4 0
  tot = smath_scan_excl_u64 arr res 4
  if or ne tot 26 ne get res 3 15
    ret 11
  end
  if spark_graph_replay 1000000
    ret 12
  end
  tma = new uchar 128 0
  smath_tma_reset
  smath_tma_set_hdr 4096 9 2 3 0
  smath_tma_set_dim 0 128 64 1
  smath_tma_set_dim 1 128 64 1
  smath_tma_set_stride 0 256
  if ne smath_tma_encode tma 0
    ret 13
  end
  ret 0
end
EOF
  "$OMC" --target "$HOST_TGT" --out "$TMP/m8_drv_math" < "$TMP/m8_drv_math.om" 2>"$TMP/m8_math.err" \
    || fail "5c driver spark-math compile failed: $(cat "$TMP/m8_math.err")"
  chmod 755 "$TMP/m8_drv_math"
  "$TMP/m8_drv_math" || fail "5c driver spark-math runtime failed (rc=$?)"
  pass "5c driver spark-math (XORWOW + prefix-scan + GPU Graph guard + 128B TMA) PASS"

  cat <<'EOF' > "$TMP/m8_drv_all.om"
om2
driver spark-all
driver spark-blas
struct M8Tag v ulong end

kernel k103 target sm103
  op vecadd_sm103
end

fn main to int
  t = new M8Tag 7
  if ne get t v 7
    ret 9
  end
  if ne k103_len 512
    ret 10
  end
  kb = new uchar 512 0
  if ne k103_load kb 512
    ret 11
  end
  b = new uchar 65536 0
  if eq spark_blas_emit_bf16_gemm b 0
    ret 12
  end
  if eq spark_dnn_emit_fa2 b 0
    ret 13
  end
  smath_xorwow_init
  if eq smath_xorwow_next 0
    ret 14
  end
  ret 0
end
EOF
  "$OMC" --target "$HOST_TGT" --out "$TMP/m8_drv_all" < "$TMP/m8_drv_all.om" 2>"$TMP/m8_all.err" \
    || fail "5d driver spark-all + kernel sm103 compile failed: $(cat "$TMP/m8_all.err")"
  chmod 755 "$TMP/m8_drv_all"
  "$TMP/m8_drv_all" || fail "5d driver spark-all + kernel sm103 runtime failed (rc=$?)"
  pass "5d driver spark-all + duplicate once-only splice + struct + kernel target sm103 PASS"

  {
    printf 'om2\n'
    printf 'driver amd-kfd\n'
    printf 'driver intel-xe\n'
    printf 'driver amd-kfd\n'
    printf 'kernel kvadd target gfx942\n'
    cat "$ROOT/gpu/amd/gfx942/vadd.isa"
    printf 'end\n'
    cat <<'EOF_MV'
kernel kxe target intel-xe chip intel-xe2
  op xmx_dpas_bf16
end
text kname_v "vadd"
fn main to int
  r1 = akfd_selftest
  if ne r1 0
    ret r1
  end
  r2 = ixe_selftest
  if ne r2 0
    ret add 100 r2
  end
  buf = new uchar 16384 0
  n = kvadd_load edit buf
  if or eq n 0 ne n kvadd_len
    ret 201
  end
  rp = akfd_elf_parse_mem view buf n kname_v
  if ne rp 0
    ret 202
  end
  if or eq akfd_elf_image_bytes 0 ne akfd_elf_kernarg_size 28
    ret 203
  end
  kb = new uchar 16384 0
  bb = new uchar 320 0
  nx = kxe_load edit kb
  if or eq nx 0 ne nx kxe_len
    ret 204
  end
  nb = ixe_build_batch_custom ixe_va 2 ixe_va 1 IXE_FENCE_MAGIC edit bb
  if or ne nb 320 not ixe_check_batch view bb nb
    ret 205
  end
  ret 0
end
EOF_MV
  } > "$TMP/m8_drv_mv.om"
  "$OMC" --target "$HOST_TGT" --out "$TMP/m8_drv_mv" < "$TMP/m8_drv_mv.om" 2>"$TMP/m8_mv.err" \
    || fail "5f driver amd-kfd + intel-xe single-file compile failed: $(cat "$TMP/m8_mv.err")"
  chmod 755 "$TMP/m8_drv_mv"
  "$TMP/m8_drv_mv" || fail "5f driver amd-kfd + intel-xe runtime failed (rc=$?)"
  pass "5f single-file driver amd-kfd + intel-xe + gfx942 HSACO + intel-xe2 DPAS + duplicate once-only splice PASS"
else
  echo "NOT_RUN [uni-m8] 5a-5d,5f Linux driver runtime checks require Linux (host=$OS)"
fi

# 5e negative controls: unknown driver -> rc=61, unknown sm103 kernel op -> rc=61
cat <<'EOF' > "$TMP/neg_drv_m8.om"
om2
driver spark-bogus
fn main to int
  ret 0
end
EOF
rc=0
"$OMC" --target "$HOST_TGT" --out "$TMP/neg_drv_m8.bin" < "$TMP/neg_drv_m8.om" > "$TMP/neg_drv_m8.stdout" 2>"$TMP/neg_drv_m8.err" || rc=$?
[ "$rc" -eq 61 ] || fail "5e unknown driver expected rc=61 got $rc"
[ ! -s "$TMP/neg_drv_m8.stdout" ] || fail "5e unknown driver leaked stdout"
[ ! -e "$TMP/neg_drv_m8.bin" ] || fail "5e unknown driver created --out"

cat <<'EOF' > "$TMP/neg_k103.om"
om2
kernel kbad target sm103
  op bogus_op
end
fn main to int
  ret 0
end
EOF
rc=0
"$OMC" --target "$HOST_TGT" --out "$TMP/neg_k103.bin" < "$TMP/neg_k103.om" > "$TMP/neg_k103.stdout" 2>"$TMP/neg_k103.err" || rc=$?
[ "$rc" -eq 61 ] || fail "5e unknown kernel sm103 op expected rc=61 got $rc"
[ ! -s "$TMP/neg_k103.stdout" ] || fail "5e unknown kernel sm103 op leaked stdout"
[ ! -e "$TMP/neg_k103.bin" ] || fail "5e unknown kernel sm103 op created --out"
pass "5e neg unknown driver spark-bogus & kernel sm103 bogus_op refused (rc=61, empty stdout, no --out)"

# ---------------------------------------------------------------------------
# 6. Empty-dir standalone matrix: ALL 12 frontends & ALL 18 targets (embedded chips.tsv)
# ---------------------------------------------------------------------------
MAT="$TMP/empty_matrix"
mkdir -p "$MAT"

(
  set -e
  trap 'rc=$?; [ "$rc" -eq 0 ] || fail "6a empty-dir 18-target standalone matrix failed (code=$rc)"' EXIT
  cd "$MAT"
  # 6a: Generate code for all 18 targets from empty directory (no repo files, no chips.tsv on disk)
  printf 'fn main to int\nret 42\nend\n' > "$MAT/ret42.om"
  printf 'fn add2 a int b int to int\nret add a b\nend\n' > "$MAT/add2.om"
  printf 'fn vadd a int b int to int\nret add a b\nend\n' > "$MAT/vadd.om"
  printf 'K empty_k 8 8 0 0 36 32 0 64 64 7 0xaf0103 0x184 8\nA out 0 8 0\nF 4 1\nB 4 0 23 9 0x17f\nD 4 0 0 0 16\nD 4 1 0 16 7\nI 4 0 1\n' > "$MAT/tiny.isa"

  # 6 CPU/firmware/VM targets: a64linux, x86linux, a64macos, a64efi, x86efi, rv64
  "$OMC" --target a64linux --out "$MAT/t_a64l" < "$MAT/ret42.om"
  [ "$(hex_slice "$MAT/t_a64l" 0 4)" = "7f454c46" ] || exit 11
  if [ "$HOST_TGT" = "a64linux" ]; then
    rc_a=0; "$MAT/t_a64l" || rc_a=$?
    [ "$rc_a" -eq 42 ] || exit 12
  fi
  "$OMC" --target x86linux --out "$MAT/t_x86l" < "$MAT/ret42.om"
  [ "$(hex_slice "$MAT/t_x86l" 0 4)" = "7f454c46" ] || exit 13
  "$OMC" --target a64macos --out "$MAT/t_mac" < "$MAT/ret42.om"
  [ "$(hex_slice "$MAT/t_mac" 0 4)" = "cffaedfe" ] || exit 14
  if [ "$HOST_TGT" = a64macos ]; then
    codesign --verify --strict "$MAT/t_mac" || exit 14
    rc_a=0; "$MAT/t_mac" || rc_a=$?
    [ "$rc_a" -eq 42 ] || exit 14
  fi
  printf 'fn main to int\nret 0\nend\n' | "$OMC" --target a64efi --out "$MAT/t_a64e"
  [ "$(hex_slice "$MAT/t_a64e" 0 2)" = "4d5a" ] || exit 15
  printf 'fn main to int\nret 0\nend\n' | "$OMC" --target x86efi --out "$MAT/t_x86e"
  [ "$(hex_slice "$MAT/t_x86e" 0 2)" = "4d5a" ] || exit 16
  "$OMC" --target rv64 --out "$MAT/t_rv64" < "$MAT/ret42.om"
  [ "$(hex_slice "$MAT/t_rv64" 0 4)" = "7f454c46" ] || exit 17
  [ "$(hex_slice "$MAT/t_rv64" 18 2)" = "f300" ] || exit 18
  rc_rv=0; "$HOST_APPS/rv64-sim" "$MAT/t_rv64" || rc_rv=$?
  [ "$rc_rv" -eq 42 ] || exit 19

  # 5 Web/Portable/ML targets: wasm, wgsl, spirv, stablehlo, nki
  "$OMC" --target wasm --out "$MAT/t.wasm" < "$MAT/add2.om"
  [ "$(hex_slice "$MAT/t.wasm" 0 8)" = "0061736d01000000" ] || exit 20
  if command -v node >/dev/null 2>&1; then
    node -e 'const fs=require("fs");const b=fs.readFileSync(process.argv[1]);if(!WebAssembly.validate(b))process.exit(1);WebAssembly.instantiate(b).then(r=>{if(r.instance.exports.add2(19,23)!==42)process.exit(2);});' "$MAT/t.wasm" || exit 21
  else
    echo "NOT_RUN [uni-m8] WebAssembly execution requires Node"
  fi
  "$OMC" --target wgsl --op tsnc_mlp_decode --cert "$MAT/t_wgsl.cert" < /dev/null > "$MAT/t.wgsl"
  grep -q '@compute' "$MAT/t.wgsl" || exit 22
  [ "$(wc -c < "$MAT/t_wgsl.cert")" -eq 96 ] || exit 23
  "$OMC" --target spirv --op fp8_gemv --cert "$MAT/t_spv.cert" < /dev/null > "$MAT/t.spv"
  [ "$(hex_slice "$MAT/t.spv" 0 4)" = "03022307" ] || exit 24
  "$OMC" --target spirv --out "$MAT/t_scalar.spv" < "$MAT/add2.om"
  [ "$(hex_slice "$MAT/t_scalar.spv" 0 4)" = "03022307" ] || exit 24
  "$HOST_APPS/spirv-val" "$MAT/t_scalar.spv" >/dev/null 2>&1 || exit 24
  "$OMC" --target stablehlo --out "$MAT/t.mlir" < "$MAT/vadd.om"
  grep -q 'stablehlo.add' "$MAT/t.mlir" || exit 25
  printf 'fn vadd_u32 a uint b uint to uint\nret add a b\nend\n' | "$OMC" --target nki --out "$MAT/t.nki"
  [ -s "$MAT/t.nki" ] || exit 26

  # 7 GPU & Tile targets (embedded chips.tsv!): sm121, sm103, sm90, intel-xe, gfx942, gfx1201, tile-a64
  "$OMC" --target sm121 --op rope_f32 --cert "$MAT/t_121.cert" < /dev/null > "$MAT/t_121.sass"
  [ "$(wc -c < "$MAT/t_121.sass")" -eq 512 ] || exit 27
  "$OMC" --target sm103 --op vecadd_sm103 --out "$MAT/t_103.sass"
  [ "$(wc -c < "$MAT/t_103.sass")" -eq 512 ] || exit 28
  "$OMC" --target sm90 --op bf16_block_gemm --cert "$MAT/t_90.cert" < /dev/null > "$MAT/t_90.sass"
  [ -s "$MAT/t_90.sass" ] || exit 29
  "$OMC" --target intel-xe --chip intel-xe3-ptl --op xmx_dpas_bf16 --cert "$MAT/t_xe.cert" < /dev/null > "$MAT/t_xe.bin"
  [ -s "$MAT/t_xe.bin" ] || exit 30
  "$OMC" --target gfx942 --out "$MAT/t_gfx.hsaco" < "$MAT/tiny.isa"
  [ "$(hex_slice "$MAT/t_gfx.hsaco" 0 4)" = "7f454c46" ] || exit 31
  "$OMC" --target gfx1201 --chip amd-r9700 --op vadd_f32 --out "$MAT/t_gfx1201.hsaco" </dev/null
  [ "$(hex_slice "$MAT/t_gfx1201.hsaco" 48 4)" = "4e000000" ] || exit 36
  if [ "$OS" = Linux ]; then
    "$HOST_APPS/amd-rdna" replay vadd_f32 "$MAT/t_gfx1201.hsaco" > "$MAT/rdna.replay" || exit 37
    grep -q 'replay=PASS .*values=257 hardware=NOT_RUN' "$MAT/rdna.replay" || exit 38
  fi
  "$OMC" --target tile-a64 --chip grace-x925 --op mxfp4_moe_gemm --cert "$MAT/t_ta64.cert" < /dev/null > "$MAT/t_ta64.bin"
  [ -s "$MAT/t_ta64.bin" ] || exit 32

  # Fail-closed explicit --chips /nonexistent/chips.tsv MUST NOT silently fall back!
  rc_bc=0
  "$OMC" --target sm121 --op rope_f32 --chips /nonexistent/chips.tsv --out "$MAT/bad_ch.sass" < /dev/null > "$MAT/bad_ch.stdout" 2>"$MAT/bad_ch.err" || rc_bc=$?
  [ "$rc_bc" -eq 73 ] || exit 33
  [ ! -s "$MAT/bad_ch.stdout" ] || exit 34
  [ ! -e "$MAT/bad_ch.sass" ] || exit 35
)
pass "6a code generation for 18 targets (a64/x86/macos/efi/rv64+sim/wasm/wgsl/spirv/stablehlo/nki/sm121/sm103/sm90/intel-xe/gfx942/gfx1201/tile-a64) + bad --chips rc=73 PASS"

(
  set -e
  trap 'rc=$?; [ "$rc" -eq 0 ] || fail "6b empty-dir 12-frontend standalone matrix failed (code=$rc)"' EXIT
  cd "$MAT"
  # 6b: All 12 frontends/modes from empty directory (no repo files, no chips.tsv on disk)
  # 1. om1, 2. om2, 3. auto
  printf 'fn main to int\nret 7\nend\n' | "$OMC" --mode om1 --target "$HOST_TGT" --out "$MAT/m_om1"
  [ -s "$MAT/m_om1" ] || exit 41
  printf 'fn main to int\nret 7\nend\n' | "$OMC" --mode om2 --target "$HOST_TGT" --out "$MAT/m_om2"
  [ -s "$MAT/m_om2" ] || exit 42
  printf 'om2\nfn main to int\nret 7\nend\n' | "$OMC" --mode auto --target "$HOST_TGT" --out "$MAT/m_auto"
  [ -s "$MAT/m_auto" ] || exit 43

  # 4. omi (infix frontend -> runnable binary)
  printf 'fn calc(a: ulong, b: ulong) -> ulong {\n  let x = a * 3 + b\n  return x\n}\nfn main() -> int {\n  let r = calc(10, 12)\n  return int(r)\n}\n' | "$OMC" --mode omi --target "$HOST_TGT" --out "$MAT/m_omi"
  rc_omi=0; "$MAT/m_omi" || rc_omi=$?
  [ "$rc_omi" -eq 42 ] || exit 44

  # 5. om-mod (bundle + seal + verify in empty dir)
  printf 'fn f1 to int\nret 1\nend\n' > "$MAT/mod1.om"
  printf 'fn main to int\nret f1\nend\n' > "$MAT/mod2.om"
  "$OMC" --mode om-mod bundle --out "$MAT/mod.bundle.om" "$MAT/mod1.om" "$MAT/mod2.om"
  [ -s "$MAT/mod.bundle.om" ] || exit 45

  # 6. oir (OSC1IR\0 v9 round-trip + --opt + --sem-id, plus v1 -> --mode oir --target wasm)
  printf '\117\123\103\061\111\122\000\011\157\155\145\147\141\056\156\147\056\151\162\056\166\061\000\000\000\000\000\000\000\000\000\000\001\000\000\000\002\000\000\000\000\000\010\000\000\000\001\000\000\000\000\000\000\000\002\000\000\000\001\010\000\000\000\052\000\000\000\000\000\000\000\077\000\000\000\000\000\000\000\000\001\000\000\000' > "$MAT/m_f0.oir"
  "$OMC" --mode oir --opt --sem-id < "$MAT/m_f0.oir" > "$MAT/m_f0.sem"
  grep -Eq '^fn 0 [0-9a-f]{64} ' "$MAT/m_f0.sem" || exit 46

  # 7. oxir (OXIR01\0\0 verified using embedded chips.tsv!)
  {
    ox_header 1 2 1 1
    ox_region 0 0 1 1 16384 0 28 4096 16384 0 2048 12 1 7 2
    ox_node 0 6 1 0 1 0 0 0 32
    ox_node 0 7 0 1 1 0 0 0 32
    ox_edge 0 1 0 0
  } > "$MAT/m_ox.bin"
  "$OMC" --mode oxir --chip sm121 < "$MAT/m_ox.bin" > "$MAT/m_ox.out"
  grep -q '^SEMANTIC_ID=' "$MAT/m_ox.out" || exit 47

  # 8. tile (96B OM3C01 cert using embedded chips.tsv!)
  printf 'chip sm121\nop rope_f32\nobs 1\ndom 1\n' | "$OMC" --mode tile > "$MAT/m_tile.om3c"
  [ "$(wc -c < "$MAT/m_tile.om3c")" -eq 96 ] || exit 48

  # 9. om3 (96B OM3C01 cert)
  printf 'obs 1\ndom 1\nrtrunc 0\n' | "$OMC" --mode om3 > "$MAT/m_om3.om3c"
  [ "$(wc -c < "$MAT/m_om3.om3c")" -eq 96 ] || exit 49

  # 10. om4 (128B OM4C01 cert)
  cat <<'EOF_OM4' | "$OMC" --mode om4 --cert "$MAT/m_om4.om4c" > "$MAT/m_om4.out"
om4cap_version=1
objects=Concept,Relation,Capability,Mechanism,Context,Observation,Composition,Invariant,Evidence,Identity
semantic_id=omega.cap.w4_add_conservation.v1
math_spec=W4.total(W4.add(a,b))=W4.total(a)+W4.total(b)
io_types=W4,W4->W4
operating_domain=tested_hi=1000000;claimed_hi=1000000
tested_domain_hi=1000000
claimed_domain_hi=1000000
preconditions=nonneg_channels
required_observations=255
protected_invariants=aggregate,individual,behavioral,reconstruction
retention_flags=15
parent_retention_bits=3
cand_retention_bits=3
dependencies=omega.profile.2,OMWN01,OMWD01
compatible_realizations=pure_om2_a64
provenance=omega-mv:om4-m5:sample_w4_add
evidence_tier=2
claim_tier=2
self_cert=0
proof_artifact=docs/evidence/om3-m2/native_witness_theorems.omev
proof_sha256=02469fb34a768b959c0130527009081bfde9b067c9b64f9e3d60a00c145eec30
numerical_contract=OMWD01:W4_SCALAR:law_flags=255
omwd_law_flags=255
resource_requirements=stack<=8MiB;mem<=4KiB
resource_budget_bytes=4096
reconstruction=pure_om2_w4_add_v1
EOF_OM4
  [ "$(wc -c < "$MAT/m_om4.om4c")" -eq 128 ] || exit 50

  # 11. lang-strand (units + bounded FSM -> runnable binary)
  cat <<'EOF_LS' | "$OMC" --mode lang-strand --target "$HOST_TGT" --out "$MAT/m_ls"
formula f0 = 10:J + 25:J
state 0 idle
state 1 done
init 0
bound 8
edge 0 1 1 0
EOF_LS
  [ -s "$MAT/m_ls" ] || exit 51

  # 12. mlir (StableHLO MLIR -> 96B OM3C01 using embedded chips.tsv!)
  cat <<'EOF_MLIR' | "$OMC" --mode mlir --chip sm121 --cert "$MAT/m_mlir.om3c" > "$MAT/m_mlir.out"
module {
  func.func public @main(%p0: tensor<8xi32>, %p1: tensor<8xi32>) -> tensor<8xi32> {
    %i0 = stablehlo.add %p0, %p1 : tensor<8xi32>
    func.return %i0 : tensor<8xi32>
  }
}
EOF_MLIR
  [ "$(wc -c < "$MAT/m_mlir.om3c")" -eq 96 ] || exit 52
)
pass "6b empty-dir 12 frontends (om1/om2/omi/om-mod/oir/oxir/tile/om3/om4/lang-strand/mlir/auto) PASS"

# 6c: Wave 3 UNCOL Multi-Language Front Ends (8 built-in + 2 runtime --lang-spec + OM-2 = 11-way SEMANTIC_ID)
if [ -d "$ROOT/examples/uncol" ]; then
  (
    set -e
    trap 'rc=$?; [ "$rc" -eq 0 ] || fail "6c empty-dir Wave 3 UNCOL 11-way front-end matrix failed (code=$rc)"' EXIT
    cd "$MAT"
    "$OMC" --print-langs > "$MAT/langs.tsv" 2>"$TMP/pl.err" || exit 60
    "$OMC" --print-langs --out "$MAT/langs_out.tsv" > "$MAT/pl.stdout" 2>"$TMP/pl_o.err" || exit 61
    [ ! -s "$MAT/pl.stdout" ] || exit 62
    cmp -s "$MAT/langs.tsv" "$MAT/langs_out.tsv" || exit 63
    grep -q '^python	' "$MAT/langs.tsv" || exit 64
    grep -q '^cuda	' "$MAT/langs.tsv" || exit 65
    grep -q '^lean	' "$MAT/langs.tsv" || exit 66

    "$OMC" --mode om2 --emit-ir --out "$MAT/mix_om2.oir" < "$ROOT/examples/uncol/mix.om" || exit 66
    REF_SEM="SEMANTIC_ID=$(sha256_file "$MAT/mix_om2.oir")"
    printf '%s\n' "$REF_SEM" | grep -Eq '^SEMANTIC_ID=[0-9a-f]{64}$' || exit 68
    for pair in "c:c" "rust:rs" "go:go" "zig:zig" "cuda:cu" "lean:lean" "om2:om"; do
      m="${pair%%:*}"; e="${pair#*:}"
      sem=$("$OMC" --mode "$m" --sem-id < "$ROOT/examples/uncol/mix.$e") || exit 67
      [ "$sem" = "$REF_SEM" ] || exit 69
      "$OMC" --mode "$m" --target "$HOST_TGT" --out "$MAT/mix_$m" < "$ROOT/examples/uncol/mix.$e" || exit 70
      rc_u=0; "$MAT/mix_$m" || rc_u=$?
      [ "$rc_u" -eq 241 ] || exit 71
    done
    # Python (signed 64-bit floor-div/mod) & JS (IEEE-754 f64 + ToInt32 bitwise): honest distinct SEMANTIC_ID + exact execution (241)
    PY_SEM=$("$OMC" --mode python --sem-id < "$ROOT/examples/uncol/mix.py") || exit 67
    JS_SEM=$("$OMC" --mode js --sem-id < "$ROOT/examples/uncol/mix.js") || exit 67
    printf '%s\n' "$PY_SEM" | grep -Eq '^SEMANTIC_ID=[0-9a-f]{64}$' || exit 68
    printf '%s\n' "$JS_SEM" | grep -Eq '^SEMANTIC_ID=[0-9a-f]{64}$' || exit 68
    [ "$PY_SEM" != "$REF_SEM" ] && [ "$JS_SEM" != "$REF_SEM" ] && [ "$PY_SEM" != "$JS_SEM" ] || exit 69
    for pair in "python:py" "js:js"; do
      m="${pair%%:*}"; e="${pair#*:}"
      "$OMC" --mode "$m" --target "$HOST_TGT" --out "$MAT/mix_$m" < "$ROOT/examples/uncol/mix.$e" || exit 70
      rc_u=0; "$MAT/mix_$m" || rc_u=$?
      [ "$rc_u" -eq 241 ] || exit 71
      "$OMC" --mode "$m" --target wasm --out "$MAT/mix_${m}.wasm" < "$ROOT/examples/uncol/mix.$e" || exit 74
      if command -v node >/dev/null 2>&1; then
        node -e 'const fs=require("fs");const b=fs.readFileSync(process.argv[1]);if(!WebAssembly.validate(b))process.exit(1);const i=new WebAssembly.Instance(new WebAssembly.Module(b));if(i.exports.main()!==241)process.exit(2);' "$MAT/mix_${m}.wasm" || exit 75
      fi
    done
    for ext in lua swift; do
      sem=$("$OMC" --lang-spec "$ROOT/examples/uncol/${ext}.lang.tsv" --sem-id < "$ROOT/examples/uncol/mix.$ext") || exit 72
      [ "$sem" = "$REF_SEM" ] || exit 73
      "$OMC" --lang-spec "$ROOT/examples/uncol/${ext}.lang.tsv" --target wasm --out "$MAT/mix_${ext}.wasm" < "$ROOT/examples/uncol/mix.$ext" || exit 74
      if command -v node >/dev/null 2>&1; then
        node -e 'const fs=require("fs");const b=fs.readFileSync(process.argv[1]);if(!WebAssembly.validate(b))process.exit(1);const i=new WebAssembly.Instance(new WebAssembly.Module(b));if(i.exports.main()!==241)process.exit(2);' "$MAT/mix_${ext}.wasm" || exit 75
      fi
    done

    # CUDA __global__ -> faithful SM121 cubin/SASS + WGSL + SPIR-V (zero hardcoded rope_f32!)
    "$OMC" --mode cuda --target sm121 --cubin --out "$MAT/cu_vecadd.cubin" < "$ROOT/examples/uncol/vecadd.cu" || exit 76
    "$OMC" --inspect-cubin < "$MAT/cu_vecadd.cubin" > "$MAT/cu_vecadd.insp" || exit 77
    grep -q 'kernel: vecadd' "$MAT/cu_vecadd.insp" || exit 77
    grep -q 'params: 4' "$MAT/cu_vecadd.insp" || exit 77
    "$OMC" --mode cuda --target sm121 --out "$MAT/cu_add.sass" < "$ROOT/examples/uncol/vecadd.cu" || exit 76
    "$OMC" --disasm sm121 < "$MAT/cu_add.sass" > "$MAT/cu_add.dis" || exit 76
    grep -q 'FADD' "$MAT/cu_add.dis" || exit 76
    grep -q '@P0 EXIT' "$MAT/cu_add.dis" || exit 76

    assert_differ() {
      [ -f "$1" ] && [ -r "$1" ] && [ -f "$2" ] && [ -r "$2" ] || return 1
      _afd_err=$(mktemp "${TMPDIR:-/tmp}/omc-m8-cmp.XXXXXX") || return 1
      _afd_rc=0
      cmp -s "$1" "$2" >"$_afd_err" 2>&1 || _afd_rc=$?
      _afd_sz=$(wc -c < "$_afd_err" | tr -d ' ')
      rm -f "$_afd_err"
      [ "$_afd_rc" -eq 1 ] && [ "$_afd_sz" -eq 0 ]
    }

    # Differential CUDA mutations: +, -, *, reversed guard, signed vs unsigned n MUST produce distinct SASS/cubin/WGSL/SPIR-V!
    sed 's/a\[idx\] + b\[idx\]/a[idx] - b[idx]/' "$ROOT/examples/uncol/vecadd.cu" > "$MAT/vecsub.cu"
    sed 's/a\[idx\] + b\[idx\]/a[idx] * b[idx]/' "$ROOT/examples/uncol/vecadd.cu" > "$MAT/vecmul.cu"
    sed 's/if (idx < n)/if (idx >= n)/' "$ROOT/examples/uncol/vecadd.cu" > "$MAT/vecge.cu"
    sed 's/int n)/unsigned int n)/; s/int idx =/unsigned int idx =/' "$ROOT/examples/uncol/vecadd.cu" > "$MAT/vecu32n.cu"
    "$OMC" --mode cuda --target sm121 --cubin --out "$MAT/cu_vecsub.cubin" < "$MAT/vecsub.cu" || exit 76
    "$OMC" --mode cuda --target sm121 --cubin --out "$MAT/cu_vecmul.cubin" < "$MAT/vecmul.cu" || exit 76
    "$OMC" --mode cuda --target sm121 --cubin --out "$MAT/cu_vecge.cubin" < "$MAT/vecge.cu" || exit 76
    "$OMC" --mode cuda --target sm121 --cubin --out "$MAT/cu_vecu32n.cubin" < "$MAT/vecu32n.cu" || exit 76
    assert_differ "$MAT/cu_vecadd.cubin" "$MAT/cu_vecsub.cubin" || exit 77
    assert_differ "$MAT/cu_vecadd.cubin" "$MAT/cu_vecmul.cubin" || exit 77
    assert_differ "$MAT/cu_vecsub.cubin" "$MAT/cu_vecmul.cubin" || exit 77
    assert_differ "$MAT/cu_vecadd.cubin" "$MAT/cu_vecge.cubin" || exit 77
    assert_differ "$MAT/cu_vecadd.cubin" "$MAT/cu_vecu32n.cubin" || exit 77
    grep -q 'ISETP\.GE\.AND ' "$MAT/cu_add.dis" || exit 76
    "$OMC" --mode cuda --target sm121 --out "$MAT/cu_u32n.sass" < "$MAT/vecu32n.cu" || exit 76
    "$OMC" --disasm sm121 < "$MAT/cu_u32n.sass" > "$MAT/cu_u32n.dis" || exit 76
    grep -q 'ISETP\.GE\.U32\.AND ' "$MAT/cu_u32n.dis" || exit 76
    "$OMC" --mode cuda --target sm121 --out "$MAT/cu_mul.sass" < "$MAT/vecmul.cu" || exit 76
    "$OMC" --disasm sm121 < "$MAT/cu_mul.sass" > "$MAT/cu_mul.dis" || exit 76
    grep -q 'FMUL' "$MAT/cu_mul.dis" || exit 76
    "$OMC" --mode cuda --target sm121 --out "$MAT/cu_ge.sass" < "$MAT/vecge.cu" || exit 76
    "$OMC" --disasm sm121 < "$MAT/cu_ge.sass" > "$MAT/cu_ge.dis" || exit 76
    grep -q '@!P0 EXIT' "$MAT/cu_ge.dis" || exit 76

    # 5-parameter axpy.cu -> FFMA + exact params: 5 + distinct 4B CB0 offsets (alpha=0x398, n=0x39c)
    "$OMC" --mode cuda --target sm121 --cubin --out "$MAT/cu_axpy.cubin" < "$ROOT/examples/uncol/axpy.cu" || exit 76
    "$OMC" --inspect-cubin < "$MAT/cu_axpy.cubin" > "$MAT/cu_axpy.insp" || exit 77
    grep -q 'kernel: axpy' "$MAT/cu_axpy.insp" || exit 77
    grep -q 'params: 5' "$MAT/cu_axpy.insp" || exit 77
    "$OMC" --mode cuda --target sm121 --out "$MAT/cu_axpy.sass" < "$ROOT/examples/uncol/axpy.cu" || exit 76
    "$OMC" --disasm sm121 < "$MAT/cu_axpy.sass" > "$MAT/cu_axpy.dis" || exit 76
    grep -q 'FFMA' "$MAT/cu_axpy.dis" || exit 76
    grep -q 'c\[0x0\]\[0x398\]' "$MAT/cu_axpy.dis" || exit 76
    grep -q 'c\[0x0\]\[0x39c\]' "$MAT/cu_axpy.dis" || exit 76

    # WGSL & SPIR-V differential checks (exact kernel name, never rope_f32!)
    "$OMC" --mode cuda --target wgsl --out "$MAT/cu_add.wgsl" < "$ROOT/examples/uncol/vecadd.cu" || exit 78
    "$OMC" --mode cuda --target wgsl --out "$MAT/cu_sub.wgsl" < "$MAT/vecsub.cu" || exit 78
    grep -q '@compute' "$MAT/cu_add.wgsl" || exit 78
    grep -q 'fn vecadd' "$MAT/cu_add.wgsl" || exit 78
    ! grep -q 'rope_f32' "$MAT/cu_add.wgsl" || exit 78
    assert_differ "$MAT/cu_add.wgsl" "$MAT/cu_sub.wgsl" || exit 78

    "$OMC" --mode cuda --target spirv --out "$MAT/cu_add.spv" < "$ROOT/examples/uncol/vecadd.cu" || exit 78
    "$OMC" --mode cuda --target spirv --out "$MAT/cu_sub.spv" < "$MAT/vecsub.cu" || exit 78
    [ "$(hex_slice "$MAT/cu_add.spv" 0 4)" = "03022307" ] || exit 78
    assert_differ "$MAT/cu_add.spv" "$MAT/cu_sub.spv" || exit 78
    if command -v spirv-val >/dev/null 2>&1; then
      spirv-val "$MAT/cu_add.spv" >/dev/null 2>&1 || exit 78
      spirv-val "$MAT/cu_sub.spv" >/dev/null 2>&1 || exit 78
    fi
    # Executable WASM differential oracle on guarded vecadd_u32 (+, -, *, guard-flip) + unguarded StableHLO
    "$OMC" --mode cuda --target wasm --out "$MAT/cu_u32_add.wasm" < "$ROOT/examples/uncol/vecadd_u32.cu" || exit 79
    sed 's/a\[idx\] + b\[idx\]/a[idx] - b[idx]/' "$ROOT/examples/uncol/vecadd_u32.cu" | "$OMC" --mode cuda --target wasm --out "$MAT/cu_u32_sub.wasm" || exit 79
    sed 's/if (idx < n)/if (idx >= n)/' "$ROOT/examples/uncol/vecadd_u32.cu" | "$OMC" --mode cuda --target wasm --out "$MAT/cu_u32_ge.wasm" || exit 79
    if command -v node >/dev/null 2>&1; then
      node -e '
        const fs=require("fs");
        const mk=(p)=>new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(p))).exports.vecadd_u32;
        const fa=mk(process.argv[1]), fsb=mk(process.argv[2]), fge=mk(process.argv[3]);
        if (fa(19,23,10,3)!==42 || fa(19,23,10,12)!==0) process.exit(1);
        if (fsb(23,13,10,3)!==10 || fsb(23,13,10,12)!==0) process.exit(2);
        if (fge(19,23,10,3)!==0 || fge(19,23,10,12)!==42) process.exit(3);
      ' "$MAT/cu_u32_add.wasm" "$MAT/cu_u32_sub.wasm" "$MAT/cu_u32_ge.wasm" || exit 79
    fi
    printf '#include <stdint.h>\n__global__ void vadd_ng(const uint32_t *a, const uint32_t *b, uint32_t *c) { int idx = blockIdx.x * blockDim.x + threadIdx.x; c[idx] = a[idx] + b[idx]; }\n' \
      | "$OMC" --mode cuda --target stablehlo > "$MAT/cu_add.mlir" || exit 79
    grep -Fq 'stablehlo.add' "$MAT/cu_add.mlir" || exit 79

    # Fail-closed unsupported GPU target for CUDA __global__ (sm90 -> rc=61, empty stdout, no --out)
    rc_cg=0
    "$OMC" --mode cuda --target sm90 --out "$MAT/neg_cu_sm90.bin" < "$ROOT/examples/uncol/vecadd.cu" > "$MAT/neg_cu_sm90.stdout" 2>"$MAT/neg_cu_sm90.err" || rc_cg=$?
    [ "$rc_cg" -eq 61 ] || exit 79
    [ ! -s "$MAT/neg_cu_sm90.stdout" ] || exit 79
    [ ! -e "$MAT/neg_cu_sm90.bin" ] || exit 79

    # Fail-closed explicit --chips/--chip/--op with UNCOL modes (R7-A-P1-12 -> rc=2, empty stdout, no --out)
    for bad_c in \
      "--mode cuda --target sm121 --cubin --chips /nonexistent/r7.tsv" \
      "--mode cuda --target sm121 --cubin --chips $ROOT/seed/omc/omc.om" \
      "--mode cuda --target sm121 --cubin --chips $ROOT/seed/ng/target/chips.tsv" \
      "--mode cuda --target wgsl --chips /nonexistent/r7.tsv" \
      "--mode cuda --target spirv --chips /nonexistent/r7.tsv" \
      "--mode cuda --target sm121 --op rope_f32" \
      "--mode c --chip sm121"
    do
      rc_uc=0
      # shellcheck disable=SC2086
      "$OMC" $bad_c --out "$MAT/neg_uc.out" < "$ROOT/examples/uncol/vecadd.cu" > "$MAT/neg_uc.stdout" 2>"$MAT/neg_uc.err" || rc_uc=$?
      [ "$rc_uc" -eq 2 ] || exit 97
      [ ! -s "$MAT/neg_uc.stdout" ] || exit 98
      [ ! -e "$MAT/neg_uc.out" ] || exit 99
    done

    # Fail-closed ambiguous emit + --sem-id combinations (R4-A-NOTE-01 -> rc=2, empty stdout, no --out)
    for combo in "--emit-ir" "--emit-om2"; do
      rc_amb=0
      "$OMC" --mode c "$combo" --sem-id --out "$MAT/neg_amb.out" < "$ROOT/examples/uncol/mix.c" > "$MAT/neg_amb.stdout" 2>"$MAT/neg_amb.err" || rc_amb=$?
      [ "$rc_amb" -eq 2 ] || exit 91
      [ ! -s "$MAT/neg_amb.stdout" ] || exit 92
      [ ! -e "$MAT/neg_amb.out" ] || exit 93
    done
    rc_amb3=0
    "$OMC" --mode lean --emit-evp --sem-id --out "$MAT/neg_amb3.out" < "$ROOT/examples/uncol/ident.lean" > "$MAT/neg_amb3.stdout" 2>"$MAT/neg_amb3.err" || rc_amb3=$?
    [ "$rc_amb3" -eq 2 ] || exit 94
    [ ! -s "$MAT/neg_amb3.stdout" ] || exit 95
    [ ! -e "$MAT/neg_amb3.out" ] || exit 96

    # Lean 4 theorem -> Evidentia .evp (+ fail-closed sorry refusal)
    "$OMC" --mode lean --emit-evp --out "$MAT/ident.evp" < "$ROOT/examples/uncol/ident.lean" || exit 80
    grep -q 'theorem ' "$MAT/ident.evp" || exit 81
    rc_s=0
    printf 'theorem bad : 1 = 1 := by sorry\n' | "$OMC" --mode lean --emit-evp --out "$MAT/bad.evp" > "$MAT/bad_evp.stdout" 2>"$MAT/bad_evp.err" || rc_s=$?
    [ "$rc_s" -eq 61 ] || exit 82
    [ ! -s "$MAT/bad_evp.stdout" ] || exit 83
    [ ! -e "$MAT/bad.evp" ] || exit 84

    # Fail-closed --print-langs --lang-spec (rc=2) & missing --lang-spec (rc=61)
    rc_pl=0
    "$OMC" --print-langs --lang-spec /nonexistent.tsv --out "$MAT/neg_pl.tsv" > "$MAT/neg_pl.stdout" 2>"$MAT/neg_pl.err" || rc_pl=$?
    [ "$rc_pl" -eq 2 ] || exit 85
    [ ! -s "$MAT/neg_pl.stdout" ] || exit 86
    [ ! -e "$MAT/neg_pl.tsv" ] || exit 87
    rc_ms=0
    printf 'fn main() {}\n' | "$OMC" --lang-spec /nonexistent.tsv --out "$MAT/neg_ms.bin" > "$MAT/neg_ms.stdout" 2>"$MAT/neg_ms.err" || rc_ms=$?
    [ "$rc_ms" -eq 61 ] || exit 88
    [ ! -s "$MAT/neg_ms.stdout" ] || exit 89
    [ ! -e "$MAT/neg_ms.bin" ] || exit 90
  )
  pass "6c empty-dir UNCOL 11-lang matrix (9-way u64 identical SEMANTIC_ID + Py/JS f64 + 11/11 exec=241) + CUDA cubin + Lean .evp + neg controls PASS"
fi

# ---------------------------------------------------------------------------
# 7. omc --help & < 16 MiB binary image ceiling
# ---------------------------------------------------------------------------
"$OMC" --help > "$TMP/help.txt" 2>"$TMP/help.err" || fail "7a omc --help failed"
for tok in '--build-app <name|list>' '--build-os <profile|list>' '--print-chips' '--print-langs' '--lang-spec <spec.tsv>' '--inspect-cubin' '--gpu-doctor' '--target sm103' '--disasm sm121' '--cubin' 'driver spark[-nvrm|-blas|-dnn|-math|-all]' 'driver amd-kfd' 'driver intel-xe'; do
  grep -F -q -- "$tok" "$TMP/help.txt" || fail "7a --help missing $tok"
done
OMC_SZ=$(wc -c < "$OMC" | tr -d ' ')
[ "$OMC_SZ" -lt 16777216 ] || fail "7b omc binary ($OMC_SZ B) exceeded 16 MiB ceiling"
pass "7 omc --help complete & image size $OMC_SZ B (< 16 MiB ceiling)"

# ---------------------------------------------------------------------------
# 8. Rung-6 M8 self-host fixpoint via omc_compose (uni_s2 == uni_s3 bit-exact)
# ---------------------------------------------------------------------------
check_host_exe() {
  chmod 755 "$1"
  if [ "$OS" = Darwin ]; then
    codesign --verify --strict "$1" || fail "7 invalid Mach-O signature: $1"
  fi
}

if [ -f seed/omc/uni/omc_compose.om ] && [ -f seed/omc/uni/omc-uni.units ]; then
  "$OMC" --target "$HOST_TGT" --out "$TMP/omc_compose" < seed/omc/uni/omc_compose.om \
    2>"$TMP/p7_comp_build.err" \
    || fail "7a compiling omc_compose.om failed: $(cat "$TMP/p7_comp_build.err")"
  check_host_exe "$TMP/omc_compose"

  "$TMP/omc_compose" --manifest seed/omc/uni/omc-uni.units --target "$HOST_TGT" --out "$TMP/uni.om" \
    2>"$TMP/p7_comp_run.err" \
    || fail "7a omc_compose failed: $(cat "$TMP/p7_comp_run.err")"
  [ -s "$TMP/uni.om" ] || fail "7a omc_compose produced empty uni.om"

  "$OMC" --target "$HOST_TGT" < "$TMP/uni.om" > "$TMP/uni_s1" 2>"$TMP/p7_s1.err" \
    || fail "7b uni_s1 compile failed: $(cat "$TMP/p7_s1.err")"
  check_host_exe "$TMP/uni_s1"

  "$TMP/uni_s1" --target "$HOST_TGT" < "$TMP/uni.om" > "$TMP/uni_s2" 2>"$TMP/p7_s2.err" \
    || fail "7b uni_s2 compile failed: $(cat "$TMP/p7_s2.err")"
  check_host_exe "$TMP/uni_s2"

  "$TMP/uni_s2" --target "$HOST_TGT" < "$TMP/uni.om" > "$TMP/uni_s3" 2>"$TMP/p7_s3.err" \
    || fail "7b uni_s3 compile failed: $(cat "$TMP/p7_s3.err")"
  check_host_exe "$TMP/uni_s3"

  cmp -s "$TMP/uni_s2" "$TMP/uni_s3" \
    || fail "7c Rung-6 M8 self-host fixpoint mismatch: uni_s2 != uni_s3"
  U3_SHA=$(sha256_file "$TMP/uni_s3")
  if [ "$MATCH_COMPILER" = 1 ]; then
    cmp -s "$OMC" "$TMP/uni_s3" \
      || fail "7c compiler does not match its self-build (candidate=$(sha256_file "$OMC") rebuilt=$U3_SHA)"
    echo "GATE_UNI_M8 COMPILER_MATCH sha256=$U3_SHA"
  fi

  # Live M8 smoke on self-hosted uni_s3
  "$TMP/uni_s3" --target sm103 --op vecadd_sm103 > "$TMP/s3_103.sass" \
    || fail "7d uni_s3 --target sm103 failed"
  cmp -s "$TMP/s103_vec.sass" "$TMP/s3_103.sass" || fail "7d uni_s3 sm103 output mismatch"

  "$TMP/uni_s3" --inspect-cubin < "$TMP/my_rope.cubin" > "$TMP/s3_insp.txt" \
    || fail "7d uni_s3 --inspect-cubin failed"
  cmp -s "$TMP/insp.txt" "$TMP/s3_insp.txt" || fail "7d uni_s3 --inspect-cubin mismatch"

  "$TMP/uni_s3" --gpu-doctor > "$TMP/s3_gdoc.txt" || fail "7d uni_s3 --gpu-doctor failed"
  grep -q 'strictly read-only' "$TMP/s3_gdoc.txt" || fail "7d uni_s3 --gpu-doctor missing banner"

  (
    cd "$EMPTY" &&
    "$TMP/uni_s3" --build-app gpu-prof --target "$HOST_TGT" --out "$TMP/s3_prof"
  ) || fail "7d uni_s3 empty-dir --build-app gpu-prof failed"
  check_host_exe "$TMP/s3_prof"
  "$TMP/s3_prof" words 0 0 > "$TMP/s3_prof.txt" || fail "7d uni_s3 gpu-prof failed"
  grep -q '^537206870$' "$TMP/s3_prof.txt" || fail "7d uni_s3 gpu-prof runtime mismatch"

  pass "7 Rung-6 M8 self-host fixpoint bit-exact (sha256=$U3_SHA, sm103/inspect-cubin/gpu-doctor/build-app smoke PASS)"
elif [ "$REQUIRE_SELF_HOST" -eq 1 ] || [ "$MATCH_COMPILER" -eq 1 ]; then
  fail "7 --self-host requested but seed/omc/uni/omc_compose.om or omc-uni.units missing"
else
  echo "SKIP [uni-m8] 7 self-host fixpoint (seed/omc/uni/omc_compose.om not yet present)"
fi

echo "GATE_UNI_M8 PASS checks=$CHECKS host=$OS-$ARCH omc=$OMC"
