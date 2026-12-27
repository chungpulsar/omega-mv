#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
#
# Fair head-to-head benchmark & semantic parity harness:
#   upstream Dewdrop (dew v0.7.0)  vs  Pure-Omega UNCOL (omc <file>.dew)
#
# Usage:
#   bash bench/dew_vs_omega/run.sh [OMC] [DEW] [OUT_DIR]
#   Default OMC:     $ROOT/seed/out/omc
#   Default DEW:     /tmp/dew-referee-v070/dewdrop-linux-aarch64/dew
#   Default OUT_DIR: /tmp/dew-vs-omega-bench

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OMC="${1:-$ROOT/seed/out/omc}"
DEW="${2:-/tmp/dew-referee-v070/dewdrop-linux-aarch64/dew}"
OUT_DIR="${3:-/tmp/dew-vs-omega-bench}"
WL_DIR="$ROOT/bench/dew_vs_omega/workloads"
EX_DIR="$ROOT/examples/uncol"
RUNS=5

mkdir -p "$OUT_DIR"

[ -x "$OMC" ] || { echo "ERROR: OMC not executable: $OMC" >&2; exit 2; }
[ -x "$DEW" ] || { echo "ERROR: DEW not executable: $DEW" >&2; exit 2; }

HAS_QEMU_X86=0; command -v qemu-x86_64 >/dev/null 2>&1 && HAS_QEMU_X86=1
HAS_QEMU_RV64=0; command -v qemu-riscv64 >/dev/null 2>&1 && HAS_QEMU_RV64=1
HAS_NODE=0; command -v node >/dev/null 2>&1 && HAS_NODE=1

# All 6 workloads; compute subset excludes hello.dew
ALL_WL=(hello fib35 prime_sieve_scalar collatz_sum gcd_loop wrap_shift)
COMPUTE_WL=(fib35 prime_sieve_scalar collatz_sum gcd_loop wrap_shift)

median_ms() {
  # Reads integer millisecond samples on stdin, prints median
  sort -n | awk '
    { a[NR] = $1 }
    END {
      if (NR == 0) { print "NA"; exit }
      mid = int((NR + 1) / 2)
      print a[mid]
    }
  '
}

time_cmd_ms() {
  local t0 t1
  t0=$(date +%s%N)
  set +e
  "$@" >/dev/null 2>&1
  set -e
  t1=$(date +%s%N)
  echo $(( (t1 - t0) / 1000000 ))
}

run_exit() {
  local rc=0
  set +e
  "$@" >/dev/null 2>&1
  rc=$?
  set -e
  echo "$rc"
}

run_wasm_node() {
  local wasm_path="$1"
  local kind="$2" # omc | dew
  node -e '
const fs = require("fs");
const path = process.argv[1];
const kind = process.argv[2];
const bytes = fs.readFileSync(path);
const mod = new WebAssembly.Module(bytes);
const imports = {};
if (kind === "dew") {
  const mem = new WebAssembly.Memory({ initial: 16 });
  imports.rt = {
    mark: () => 0,
    restore: () => {},
    memory: mem,
    numeric_trap: (code) => { throw new Error("dew numeric_trap " + code); },
    trap: (code) => { throw new Error("dew trap " + code); },
    panic: (code) => { throw new Error("dew panic " + code); }
  };
  for (const imp of WebAssembly.Module.imports(mod)) {
    if (!imports[imp.module]) imports[imp.module] = {};
    if (imports[imp.module][imp.name] === undefined) {
      if (imp.kind === "memory") imports[imp.module][imp.name] = mem;
      else if (imp.kind === "function") imports[imp.module][imp.name] = () => 0;
    }
  }
}
const inst = new WebAssembly.Instance(mod, imports);
const fn = inst.exports.main || inst.exports._start;
if (typeof fn !== "function") process.exit(98);
const t0 = process.hrtime.bigint();
const r = Number(fn()) & 255;
const t1 = process.hrtime.bigint();
const ms = Number((t1 - t0) / 1000000n);
console.log(r + " " + ms);
' "$wasm_path" "$kind"
}

check_macho_magic() {
  local path="$1"
  node -e '
const fs = require("fs");
const b = fs.readFileSync(process.argv[1]);
if (b.length < 32) { console.log("BAD_LEN"); process.exit(1); }
const magic = b.readUInt32LE(0);
const cputype = b.readUInt32LE(4);
if (magic === 0xfeedfacf && cputype === 0x0100000c) console.log("OK");
else { console.log("BAD_0x" + magic.toString(16)); process.exit(1); }
' "$path"
}

echo "=== Dew v0.7.0 vs Omega UNCOL Benchmark ==="
echo "OMC: $OMC ($(sha256sum "$OMC" | awk '{print substr($1,1,16)}')...)"
echo "DEW: $DEW ($("$DEW" --version 2>&1 | head -n1))"
echo "OUT: $OUT_DIR"
echo "DATE_UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

SUMMARY="$OUT_DIR/summary.tsv"
printf "section\tworkload\ttarget\tscope\tmetric\tdew_val\tomc_val\tstatus\n" > "$SUMMARY"

PASS_CNT=0
FAIL_CNT=0

record() {
  local sec="$1" wl="$2" tgt="$3" scope="$4" met="$5" dv="$6" ov="$7" st="$8"
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$sec" "$wl" "$tgt" "$scope" "$met" "$dv" "$ov" "$st" >> "$SUMMARY"
  if [ "$st" = "PASS" ]; then PASS_CNT=$((PASS_CNT + 1)); fi
  if [ "$st" = "FAIL" ]; then FAIL_CNT=$((FAIL_CNT + 1)); fi
}

echo "--- 1. Native a64linux Parity, Compile Latency, Binary Size, Runtime (PHYSICAL) ---"
printf "%-20s %-6s %-6s %-7s %-10s %-10s %-9s %-9s %-8s\n" \
  "workload" "dew_rc" "omc_rc" "parity" "dew_bytes" "omc_bytes" "dew_c_ms" "omc_c_ms" "scope"
for wl in "${ALL_WL[@]}"; do
  src="$WL_DIR/$wl.dew"
  dew_bin="$OUT_DIR/${wl}.dew.a64"
  omc_bin="$OUT_DIR/${wl}.omc.a64"

  # Compile latency (median of $RUNS)
  dew_c_samples=""
  for _ in $(seq 1 "$RUNS"); do
    dew_c_samples+="$(time_cmd_ms "$DEW" build --no-auto-stdlib -o "$dew_bin" "$src")"$'\n'
  done
  dew_c_ms="$(printf "%s" "$dew_c_samples" | median_ms)"

  omc_c_samples=""
  omc_ok=1
  for _ in $(seq 1 "$RUNS"); do
    t0=$(date +%s%N)
    if ! timeout 30s "$OMC" "$src" --target a64linux --out "$omc_bin" >"$OUT_DIR/${wl}.omc.log" 2>&1; then
      omc_ok=0
      break
    fi
    t1=$(date +%s%N)
    omc_c_samples+="$(( (t1 - t0) / 1000000 ))"$'\n'
  done

  dew_rc="$(run_exit "$dew_bin")"
  dew_sz="$(stat -c%s "$dew_bin")"

  if [ "$omc_ok" -eq 1 ] && [ -s "$omc_bin" ]; then
    chmod +x "$omc_bin"
    omc_c_ms="$(printf "%s" "$omc_c_samples" | median_ms)"
    omc_rc="$(run_exit "$omc_bin")"
    omc_sz="$(stat -c%s "$omc_bin")"
    if [ "$dew_rc" = "$omc_rc" ]; then st="PASS"; else st="FAIL"; fi
  else
    omc_c_ms="ERR"
    omc_rc="ERR"
    omc_sz="ERR"
    st="FAIL"
  fi

  printf "%-20s %-6s %-6s %-7s %-10s %-10s %-9s %-9s %-8s\n" \
    "$wl" "$dew_rc" "$omc_rc" "$st" "$dew_sz" "$omc_sz" "${dew_c_ms}ms" "${omc_c_ms}ms" "PHYSICAL"
  record "parity" "$wl" "a64linux" "PHYSICAL" "exit_code" "$dew_rc" "$omc_rc" "$st"
  record "size" "$wl" "a64linux" "PHYSICAL" "bytes" "$dew_sz" "$omc_sz" "$st"
  record "compile" "$wl" "a64linux" "PHYSICAL" "median_ms" "$dew_c_ms" "$omc_c_ms" "$st"
done

echo ""
echo "--- 2. Native a64linux Runtime Execution Speed (PHYSICAL, median of $RUNS) ---"
printf "%-20s %-10s %-10s %-10s\n" "workload" "dew_run" "omc_run" "status"
for wl in "${COMPUTE_WL[@]}"; do
  dew_bin="$OUT_DIR/${wl}.dew.a64"
  omc_bin="$OUT_DIR/${wl}.omc.a64"
  dew_r_samples=""
  for _ in $(seq 1 "$RUNS"); do
    dew_r_samples+="$(time_cmd_ms "$dew_bin")"$'\n'
  done
  dew_r_ms="$(printf "%s" "$dew_r_samples" | median_ms)"

  if [ -x "$omc_bin" ]; then
    omc_r_samples=""
    for _ in $(seq 1 "$RUNS"); do
      omc_r_samples+="$(time_cmd_ms "$omc_bin")"$'\n'
    done
    omc_r_ms="$(printf "%s" "$omc_r_samples" | median_ms)"
    st="PASS"
  else
    omc_r_ms="ERR"
    st="FAIL"
  fi
  printf "%-20s %-10s %-10s %-10s\n" "$wl" "${dew_r_ms}ms" "${omc_r_ms}ms" "$st"
  record "runtime" "$wl" "a64linux" "PHYSICAL" "median_ms" "$dew_r_ms" "$omc_r_ms" "$st"
done

echo ""
echo "--- 3. Cross-Target Parity & Size (x86linux, a64macos, rv64, wasm) ---"
printf "%-20s %-10s %-12s %-6s %-6s %-8s %-8s\n" "workload" "target" "scope" "ref_rc" "omc_rc" "omc_sz" "status"
for wl in "${ALL_WL[@]}"; do
  src="$WL_DIR/$wl.dew"
  dew_bin="$OUT_DIR/${wl}.dew.a64"
  ref_rc="$(run_exit "$dew_bin")"

  # x86linux (EMULATED via qemu-x86_64)
  omc_x86="$OUT_DIR/${wl}.omc.x86"
  if [ "$HAS_QEMU_X86" -eq 1 ] && timeout 30s "$OMC" "$src" --target x86linux --out "$omc_x86" >"$OUT_DIR/${wl}.x86.log" 2>&1; then
    chmod +x "$omc_x86"
    x86_rc="$(run_exit qemu-x86_64 "$omc_x86")"
    x86_sz="$(stat -c%s "$omc_x86")"
    if [ "$x86_rc" = "$ref_rc" ]; then st="PASS"; else st="FAIL"; fi
  elif [ "$HAS_QEMU_X86" -eq 0 ]; then
    x86_rc="NA"; x86_sz="NA"; st="NOT_RUN"
  else
    x86_rc="ERR"; x86_sz="ERR"; st="FAIL"
  fi
  printf "%-20s %-10s %-12s %-6s %-6s %-8s %-8s\n" "$wl" "x86linux" "EMULATED" "$ref_rc" "$x86_rc" "$x86_sz" "$st"
  record "xtarget" "$wl" "x86linux" "EMULATED" "exit_code" "$ref_rc" "$x86_rc" "$st"

  # a64macos (STRUCTURAL Mach-O 64-bit arm64 magic check)
  omc_mac="$OUT_DIR/${wl}.omc.macho"
  if timeout 30s "$OMC" "$src" --target a64macos --out "$omc_mac" >"$OUT_DIR/${wl}.mac.log" 2>&1 && [ -s "$omc_mac" ]; then
    mac_sz="$(stat -c%s "$omc_mac")"
    if [ "$HAS_NODE" -eq 1 ]; then
      mac_chk="$(check_macho_magic "$omc_mac" 2>&1 || true)"
      if [ "$mac_chk" = "OK" ]; then st="PASS"; else st="FAIL"; fi
    else
      mac_chk="NO_NODE"; st="NOT_RUN"
    fi
  else
    mac_sz="ERR"; mac_chk="ERR"; st="FAIL"
  fi
  printf "%-20s %-10s %-12s %-6s %-6s %-8s %-8s\n" "$wl" "a64macos" "STRUCTURAL" "macho" "$mac_chk" "$mac_sz" "$st"
  record "xtarget" "$wl" "a64macos" "STRUCTURAL" "magic_check" "macho" "$mac_chk" "$st"

  # rv64 (EMULATED via qemu-riscv64)
  omc_rv="$OUT_DIR/${wl}.omc.rv64"
  if [ "$HAS_QEMU_RV64" -eq 1 ] && timeout 30s "$OMC" "$src" --target rv64 --out "$omc_rv" >"$OUT_DIR/${wl}.rv64.log" 2>&1; then
    chmod +x "$omc_rv"
    rv_rc="$(run_exit qemu-riscv64 "$omc_rv")"
    rv_sz="$(stat -c%s "$omc_rv")"
    if [ "$rv_rc" = "$ref_rc" ]; then st="PASS"; else st="FAIL"; fi
  elif [ "$HAS_QEMU_RV64" -eq 0 ]; then
    rv_rc="NA"; rv_sz="NA"; st="NOT_RUN"
  else
    rv_rc="ERR"; rv_sz="ERR"; st="FAIL"
  fi
  printf "%-20s %-10s %-12s %-6s %-6s %-8s %-8s\n" "$wl" "rv64" "EMULATED" "$ref_rc" "$rv_rc" "$rv_sz" "$st"
  record "xtarget" "$wl" "rv64" "EMULATED" "exit_code" "$ref_rc" "$rv_rc" "$st"

  # wasm (EMULATED via Node.js, compare dew wasm32-wasi vs omc wasm)
  omc_wasm="$OUT_DIR/${wl}.omc.wasm"
  dew_wasm="$OUT_DIR/${wl}.dew.wasm"
  dew_w_rc="NA"; dew_w_sz="NA"
  if "$DEW" compile --no-auto-stdlib --target=wasm32-wasi -o "$dew_wasm" "$src" >"$OUT_DIR/${wl}.dew.wasm.log" 2>&1 && [ -s "$dew_wasm" ]; then
    dew_w_sz="$(stat -c%s "$dew_wasm")"
    if [ "$HAS_NODE" -eq 1 ]; then
      dew_w_out="$(run_wasm_node "$dew_wasm" dew 2>"$OUT_DIR/${wl}.dew.node.err" || echo "ERR NA")"
      dew_w_rc="${dew_w_out%% *}"
    fi
  fi
  if [ "$HAS_NODE" -eq 1 ] && timeout 30s "$OMC" "$src" --target wasm --out "$omc_wasm" >"$OUT_DIR/${wl}.wasm.log" 2>&1 && [ -s "$omc_wasm" ]; then
    omc_w_sz="$(stat -c%s "$omc_wasm")"
    omc_w_out="$(run_wasm_node "$omc_wasm" omc 2>"$OUT_DIR/${wl}.omc.node.err" || echo "ERR NA")"
    omc_w_rc="${omc_w_out%% *}"
    if [ "$omc_w_rc" = "$ref_rc" ]; then st="PASS"; else st="FAIL"; fi
  elif [ "$HAS_NODE" -eq 0 ]; then
    omc_w_rc="NA"; omc_w_sz="NA"; st="NOT_RUN"
  else
    omc_w_rc="ERR"; omc_w_sz="ERR"; st="FAIL"
  fi
  printf "%-20s %-10s %-12s %-6s %-6s %-8s %-8s\n" "$wl" "wasm" "EMULATED" "$dew_w_rc" "$omc_w_rc" "$omc_w_sz" "$st"
  record "xtarget" "$wl" "wasm" "EMULATED" "exit_code" "$dew_w_rc" "$omc_w_rc" "$st"
  record "size" "$wl" "wasm" "EMULATED" "bytes" "$dew_w_sz" "$omc_w_sz" "$st"
done

echo ""
echo "--- 4. Cross-Language SEMANTIC_ID SHA-256 Equality ---"
NG="${NG:-}"
if [ -z "$NG" ] && [ -f "$ROOT/seed/ng/ng.units" ]; then
  if (printf 'om2\n'; awk '{print $2}' "$ROOT/seed/ng/ng.units" | xargs cat | sed '/^om2$/d') | timeout 30s "$OMC" > "$OUT_DIR/ng" 2>"$OUT_DIR/ng.err"; then
    chmod +x "$OUT_DIR/ng"
    NG="$OUT_DIR/ng"
  fi
fi

UNCOL_CLI="$OUT_DIR/uncol_a64"
if [ -f "$ROOT/seed/uncol/uncol_front.om" ] && [ -f "$ROOT/seed/uncol/uncol_cli_test.om" ]; then
  sed -e 's/text uc_t_m_ln "lean"/text uc_t_m_ln "lean"\ntext uc_t_m_dew "dew"/' \
      -e 's/ret UF_LANG_LEAN/ret UF_LANG_LEAN\n  end\n  if uc_t_eq u_al uc_t_m_dew\n    ret UF_LANG_DEW/' \
      "$ROOT/seed/uncol/uncol_cli_test.om" > "$OUT_DIR/cli_dew.om"
  if (printf 'om2\n'; cat "$ROOT/seed/uncol/uncol_front.om" "$OUT_DIR/cli_dew.om") | timeout 30s "$OMC" > "$UNCOL_CLI" 2>"$OUT_DIR/uncol.err"; then
    chmod +x "$UNCOL_CLI"
  else
    UNCOL_CLI=""
  fi
else
  UNCOL_CLI=""
fi

if [ -n "$NG" ] && [ -x "$NG" ] && [ -n "$UNCOL_CLI" ] && [ -x "$UNCOL_CLI" ]; then
  for base in mix gcd; do
    ref_sem=""
    if [ ! -f "$EX_DIR/${base}.dew" ]; then
      echo "$base: NOT_RUN (missing $EX_DIR/${base}.dew)"
      record "sem_id" "$base" "oir" "STATIC" "sha256" "MISSING" "MISSING" "NOT_RUN"
      continue
    fi
    for ext in dew c rs go zig; do
      f="$EX_DIR/${base}.${ext}"
      mode="$ext"
      [ "$ext" = "rs" ] && mode="rust"
      if [ ! -f "$f" ]; then
        echo "  $base.$ext: MISSING"
        continue
      fi
      omf="$OUT_DIR/${base}_${ext}.om"
      oirf="$OUT_DIR/${base}_${ext}.oir"
      if ! timeout 20s "$UNCOL_CLI" --mode "$mode" < "$f" > "$omf" 2>"$OUT_DIR/${base}_${ext}.err"; then
        echo "  $base.$ext: FRONT_ERR"
        record "sem_id" "${base}.${ext}" "oir" "STATIC" "sha256" "ERR" "ERR" "FAIL"
        continue
      fi
      if ! (printf '@ng front-ir\n'; cat "$omf") | timeout 20s "$NG" > "$oirf" 2>>"$OUT_DIR/${base}_${ext}.err"; then
        echo "  $base.$ext: OIR_ERR"
        record "sem_id" "${base}.${ext}" "oir" "STATIC" "sha256" "ERR" "ERR" "FAIL"
        continue
      fi
      sem="$(timeout 20s "$OMC" --mode oir --sem-id < "$oirf" 2>>"$OUT_DIR/${base}_${ext}.err" | awk '{printf "%s:%s", $2, $3}')"
      if [ -z "$ref_sem" ]; then
        ref_sem="$sem"
        st="PASS"
      elif [ "$sem" = "$ref_sem" ]; then
        st="PASS"
      else
        st="FAIL"
      fi
      printf "  %-10s sem_id=%s status=%s\n" "${base}.${ext}" "$sem" "$st"
      record "sem_id" "${base}.${ext}" "oir" "STATIC" "sha256" "$ref_sem" "$sem" "$st"
    done
  done
else
  echo "SEMANTIC_ID: NOT_RUN (ng or uncol_cli binary unavailable)"
  record "sem_id" "all" "oir" "STATIC" "sha256" "NA" "NA" "NOT_RUN"
fi

echo ""
echo "=== Summary: PASS=$PASS_CNT FAIL=$FAIL_CNT ==="
echo "Receipt TSV: $SUMMARY"
if [ "$FAIL_CNT" -gt 0 ]; then
  exit 1
fi
