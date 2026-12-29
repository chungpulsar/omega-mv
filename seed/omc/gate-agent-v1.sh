#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/omc/gate-agent-v1.sh -- Automated qualification gate for Omega 2.1 Self-Describing Compiler (omega.agent.v1).
# Pure POSIX sh + awk + compiled omc binary (zero Python/Node runtime dependency).
#
# Usage:
#   sh seed/omc/gate-agent-v1.sh [--base-omc <baseline_omc>] [path/to/omc]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OS=$(uname -s)
ARCH=$(uname -m)

OMC=""
BASE_OMC=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --base-omc)
      [ "$#" -ge 2 ] || { echo "GATE_AGENT_V1 FAIL missing value for --base-omc" >&2; exit 2; }
      BASE_OMC="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: sh seed/omc/gate-agent-v1.sh [--base-omc <baseline_omc>] [path/to/omc]"
      exit 0 ;;
    -*)
      echo "GATE_AGENT_V1 FAIL unknown option: $1" >&2; exit 2 ;;
    *)
      if [ -z "$OMC" ]; then
        OMC="$1"; shift
      else
        echo "GATE_AGENT_V1 FAIL unexpected extra argument: $1" >&2; exit 2
      fi ;;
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
if [ -n "$BASE_OMC" ]; then
  case "$BASE_OMC" in
    /*) ;;
    *) BASE_OMC="$PWD/$BASE_OMC" ;;
  esac
elif [ -x "$ROOT/seed/out/omc" ] && [ "$OMC" != "$ROOT/seed/out/omc" ]; then
  BASE_OMC="$ROOT/seed/out/omc"
fi

[ -x "$OMC" ] || { echo "GATE_AGENT_V1 FAIL missing executable compiler: $OMC" >&2; exit 2; }

if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
  HOST_TGT="a64macos"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  HOST_TGT="a64linux"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "x86_64" ]; then
  HOST_TGT="x86linux"
else
  echo "GATE_AGENT_V1 NOT_RUN unsupported host $OS-$ARCH" >&2
  exit 3
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-agent-v1.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

CHECKS=0

fail() {
  echo "GATE_AGENT_V1 FAIL $*" >&2
  exit 1
}

pass() {
  CHECKS=$((CHECKS + 1))
  echo "PASS [agent-v1] $*"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

now_ms() {
  if [ "$OS" = "Linux" ]; then
    date +%s%3N 2>/dev/null || echo $(( $(date +%s) * 1000 ))
  else
    echo $(( $(date +%s) * 1000 ))
  fi
}

# Strict RFC-8259 JSON validator implemented in POSIX awk (validates one JSON value per call,
# or every line when mode=jsonl). Zero Python/Node dependency.
cat > "$TMP/json_check.awk" <<'AWK'
function skip_ws() {
  while (pos <= n && substr(s, pos, 1) ~ /[ \t\r\n]/) pos++
}
function parse_str(    c, hex, i) {
  if (substr(s, pos, 1) != "\"") return 0
  pos++
  while (pos <= n) {
    c = substr(s, pos, 1)
    if (c == "\"") { pos++; return 1 }
    if (c == "\\") {
      pos++
      if (pos > n) return 0
      c = substr(s, pos, 1)
      if (c == "\"" || c == "\\" || c == "/" || c ~ /^[bfnrt]$/) { pos++ }
      else if (c == "u") {
        hex = substr(s, pos + 1, 4)
        if (length(hex) != 4 || hex !~ /^[0-9a-fA-F]{4}$/) return 0
        pos += 5
      } else return 0
    } else {
      if (c == "\n" || c == "\r" || c == "\t") return 0
      pos++
    }
  }
  return 0
}
function parse_num(    start) {
  start = pos
  if (substr(s, pos, 1) == "-") pos++
  if (pos > n) return 0
  if (substr(s, pos, 1) == "0") {
    pos++
  } else if (substr(s, pos, 1) ~ /^[1-9]$/) {
    while (pos <= n && substr(s, pos, 1) ~ /^[0-9]$/) pos++
  } else return 0
  if (pos <= n && substr(s, pos, 1) == ".") {
    pos++
    if (pos > n || substr(s, pos, 1) !~ /^[0-9]$/) return 0
    while (pos <= n && substr(s, pos, 1) ~ /^[0-9]$/) pos++
  }
  if (pos <= n && substr(s, pos, 1) ~ /^[eE]$/) {
    pos++
    if (pos <= n && substr(s, pos, 1) ~ /^[+-]$/) pos++
    if (pos > n || substr(s, pos, 1) !~ /^[0-9]$/) return 0
    while (pos <= n && substr(s, pos, 1) ~ /^[0-9]$/) pos++
  }
  return (pos > start)
}
function parse_arr(    first) {
  pos++
  skip_ws()
  if (substr(s, pos, 1) == "]") { pos++; return 1 }
  first = 1
  while (pos <= n) {
    if (!first) {
      if (substr(s, pos, 1) != ",") return 0
      pos++
      skip_ws()
    }
    if (!parse_val()) return 0
    skip_ws()
    first = 0
    if (substr(s, pos, 1) == "]") { pos++; return 1 }
  }
  return 0
}
function parse_obj(    first) {
  pos++
  skip_ws()
  if (substr(s, pos, 1) == "}") { pos++; return 1 }
  first = 1
  while (pos <= n) {
    if (!first) {
      if (substr(s, pos, 1) != ",") return 0
      pos++
      skip_ws()
    }
    if (!parse_str()) return 0
    skip_ws()
    if (substr(s, pos, 1) != ":") return 0
    pos++
    skip_ws()
    if (!parse_val()) return 0
    skip_ws()
    first = 0
    if (substr(s, pos, 1) == "}") { pos++; return 1 }
  }
  return 0
}
function parse_val(    c) {
  skip_ws()
  if (pos > n) return 0
  c = substr(s, pos, 1)
  if (c == "{") return parse_obj()
  if (c == "[") return parse_arr()
  if (c == "\"") return parse_str()
  if (c == "-" || c ~ /^[0-9]$/) return parse_num()
  if (substr(s, pos, 4) == "true") { pos += 4; return 1 }
  if (substr(s, pos, 5) == "false") { pos += 5; return 1 }
  if (substr(s, pos, 4) == "null") { pos += 4; return 1 }
  return 0
}
function check_str(str) {
  s = str
  n = length(s)
  pos = 1
  if (!parse_val()) return 0
  skip_ws()
  return (pos > n)
}
mode == "jsonl" {
  if (!check_str($0)) {
    printf "INVALID JSONL line %d\n", NR > "/dev/stderr"
    bad = 1
    exit 1
  }
  lines++
  next
}
{
  if (NR == 1) buf = $0
  else buf = buf "\n" $0
}
END {
  if (bad) exit 1
  if (mode == "jsonl") {
    if (lines == 0) { print "EMPTY JSONL" > "/dev/stderr"; exit 1 }
    exit 0
  }
  if (!check_str(buf)) {
    print "INVALID JSON" > "/dev/stderr"
    exit 1
  }
}
AWK

check_json() {
  awk -f "$TMP/json_check.awk" "$1" || fail "invalid JSON in $2"
}

check_jsonl() {
  awk -v mode=jsonl -f "$TMP/json_check.awk" "$1" || fail "invalid JSONL in $2"
}

check_no_stale_sha() {
  if grep -Eq '54fab3b6|omega-mv@[0-9a-f]{7,}' "$1"; then
    return 1
  fi
  return 0
}

verify_guidance_smoke() {
  vg_comp="$1"
  vg_src="$2"
  vg_exp_out="$3"
  vg_dir="$4"
  "$vg_comp" --target "$HOST_TGT" --out "$vg_dir/smoke.bin" < "$vg_src" > "$vg_dir/c.out" 2> "$vg_dir/c.err" || return 1
  [ ! -s "$vg_dir/c.out" ] || return 1
  chmod 755 "$vg_dir/smoke.bin"
  if [ "$HOST_TGT" = "a64macos" ]; then
    codesign -s - -f "$vg_dir/smoke.bin" >/dev/null 2>&1 || return 1
  fi
  "$vg_dir/smoke.bin" > "$vg_dir/run.out" 2> "$vg_dir/run.err" || return 1
  cmp -s "$vg_exp_out" "$vg_dir/run.out" || return 1
  return 0
}

verify_cache_identity() {
  vci_bin="$1"
  vci_expected_sha="$2"
  vci_actual=$(sha256_file "$vci_bin")
  [ "$vci_actual" = "$vci_expected_sha" ]
}

# ---------------------------------------------------------------------------
# 1. Empty, network-isolated directory containing ONLY renamed copy `mycomp`
# ---------------------------------------------------------------------------
ISO="$TMP/isolated"
mkdir -p "$ISO"
cp "$OMC" "$ISO/mycomp"
chmod 755 "$ISO/mycomp"
MYCOMP_SHA=$(sha256_file "$ISO/mycomp")
MYCOMP_SZ=$(wc -c < "$ISO/mycomp" | tr -d ' ')
[ "$MYCOMP_SZ" -lt 16777216 ] || fail "binary exceeds 16 MiB cap: $MYCOMP_SZ bytes"

SIZE_DELTA_STR="n/a"
if [ -n "$BASE_OMC" ] && [ -f "$BASE_OMC" ]; then
  BASE_SZ=$(wc -c < "$BASE_OMC" | tr -d ' ')
  DELTA=$((MYCOMP_SZ - BASE_SZ))
  SIZE_DELTA_STR="${DELTA}B (cand=${MYCOMP_SZ}B base=${BASE_SZ}B)"
fi
pass "1 isolated directory contains only renamed binary mycomp (size=${MYCOMP_SZ}B delta=${SIZE_DELTA_STR} sha256=$(printf '%.12s' "$MYCOMP_SHA"))"

# ---------------------------------------------------------------------------
# 2. Discoverable via --help & onboarding JSON compactness + discovery latency
# ---------------------------------------------------------------------------
(cd "$ISO" && env -i ./mycomp --help </dev/null > "$TMP/help.txt" 2>"$TMP/help.err") \
  || fail "2a mycomp --help failed"
grep -Fq -- '--agent' "$TMP/help.txt" || fail "2a --help missing --agent"
grep -Fq -- 'Omega compiler (omc and omgc)' "$TMP/help.txt" || fail "2a --help missing compiler usage banner"
pass "2a mycomp --help advertises --agent and preserves compiler usage banner"

T0=$(now_ms)
(cd "$ISO" && env -i ./mycomp --agent </dev/null > "$TMP/agent.json" 2>"$TMP/agent.err") \
  || fail "2b mycomp --agent failed: $(cat "$TMP/agent.err")"
T1=$(now_ms)
LAT_MS=$((T1 - T0))
AGENT_BYTES=$(wc -c < "$TMP/agent.json" | tr -d ' ')
AGENT_TOKENS=$(( (AGENT_BYTES + 3) / 4 ))
check_json "$TMP/agent.json" "mycomp --agent"
[ "$AGENT_BYTES" -le 3072 ] || fail "2b --agent onboarding JSON too large: ${AGENT_BYTES}B > 3072B"
grep -Fq '"schema":"omega.agent.v1"' "$TMP/agent.json" || fail "2b missing schema omega.agent.v1"
grep -Fq "\"${OS}-${ARCH}\":\"${HOST_TGT}\"" "$TMP/agent.json" || fail "2b missing host target mapping"
grep -Fq '"target_spellings":[' "$TMP/agent.json" || fail "2b missing target_spellings"
grep -Fq '"mode_spellings":[' "$TMP/agent.json" || fail "2b missing mode_spellings"
grep -Fq '"diagnostic_source_sha256":"' "$TMP/agent.json" || fail "2b missing diagnostic_source_sha256"
grep -Fq '"cache_binding":{' "$TMP/agent.json" || fail "2b missing cache_binding"
grep -Fq 'sha256(executable)' "$TMP/agent.json" || fail "2b missing sha256(executable) cache key"
grep -Fq '"expected":{"stdout":"Hello Humanity\n","exit":0}' "$TMP/agent.json" || fail "2b missing expected stdout/exit"
grep -Fq '"tutorial":"A tutorial on how to use Omega is optional and depends on the human'\''s preference."' "$TMP/agent.json" || fail "2b missing neutral optional tutorial note"
! grep -Fq 'first_greeting' "$TMP/agent.json" || fail "2b agent-directing first_greeting must not be present"
! grep -Fq 'In your first response' "$TMP/agent.json" || fail "2b agent-directing greeting prompt must not be present"
! grep -Fq 'hello, world' "$TMP/agent.json" || fail "2b stale hello, world found in --agent JSON"
check_no_stale_sha "$TMP/agent.json" || fail "2b stale SHA found in --agent JSON"
pass "2b mycomp --agent valid compact JSON (${AGENT_BYTES}B ~${AGENT_TOKENS}tok, latency=${LAT_MS}ms)"

# ---------------------------------------------------------------------------
# 3. Portable skill & full spec
# ---------------------------------------------------------------------------
(cd "$ISO" && env -i ./mycomp --agent skill </dev/null > "$TMP/skill.md") \
  || fail "3a --agent skill failed"
cmp -s "$TMP/skill.md" "$ROOT/seed/omc/uni/agent/SKILL.md" \
  || fail "3a --agent skill differs from seed/omc/uni/agent/SKILL.md"
grep -Fq 'sha256sum' "$TMP/skill.md" || fail "3a SKILL.md missing SHA-256 identity reference"
grep -Fq 'Hello Humanity' "$TMP/skill.md" || fail "3a SKILL.md missing Hello Humanity example reference"
grep -Fq "A tutorial on how to use Omega is optional and depends on the human's preference." "$TMP/skill.md" || fail "3a SKILL.md missing neutral optional tutorial note"
! grep -Fq 'Greeting a new user' "$TMP/skill.md" || fail "3a SKILL.md must not direct external agents on greetings"
! grep -Fq 'In your first response' "$TMP/skill.md" || fail "3a SKILL.md must not direct external agents on responses"
! grep -Fq 'Scratch hygiene' "$TMP/skill.md" || fail "3a SKILL.md must not include agent workflow directives"
! grep -Fq 'hello, world' "$TMP/skill.md" || fail "3a stale hello, world found in SKILL.md"
check_no_stale_sha "$TMP/skill.md" || fail "3a stale SHA found in SKILL.md"

(cd "$ISO" && env -i ./mycomp --agent spec </dev/null > "$TMP/spec.md") \
  || fail "3b --agent spec failed"
cmp -s "$TMP/spec.md" "$ROOT/docs/one_layer/OMEGESE.md" \
  || fail "3b --agent spec differs from docs/one_layer/OMEGESE.md"
pass "3 --agent skill and --agent spec byte-exact and zero stale SHAs"

# ---------------------------------------------------------------------------
# 4. Every bundled example / expect / stdout pair
# ---------------------------------------------------------------------------
(cd "$ISO" && env -i ./mycomp --agent example </dev/null > "$TMP/hello.om") \
  || fail "4a --agent example failed"
cmp -s "$TMP/hello.om" "$ROOT/si/harness/examples/hello.om" \
  || fail "4a --agent example != hello.om"
grep -Fq 'Hello Humanity' "$TMP/hello.om" || fail "4a hello.om missing Hello Humanity"
! grep -Fq 'hello, world' "$TMP/hello.om" || fail "4a stale hello, world found in hello.om"
mkdir -p "$TMP/smoke_ok"
verify_guidance_smoke "$ISO/mycomp" "$TMP/hello.om" "$ROOT/si/harness/examples/hello.stdout" "$TMP/smoke_ok" \
  || fail "4a hello.om smoke compile/run failed"

(cd "$ISO" && env -i ./mycomp --agent examples </dev/null > "$TMP/examples.list") \
  || fail "4b --agent examples failed"
sed -n 's@^example si/harness/examples/@@p' "$ROOT/seed/omc/uni/omc-uni.units" > "$TMP/examples.want"
cmp -s "$TMP/examples.list" "$TMP/examples.want" \
  || fail "4b --agent examples differs from omc-uni.units"

EX_COUNT=0
EX_OM_VERIFIED=0
mkdir -p "$TMP/ex_run"
while IFS= read -r asset; do
  [ -n "$asset" ] || continue
  (cd "$ISO" && env -i ./mycomp --agent example "$asset" </dev/null > "$TMP/ex_run/$asset") \
    || fail "4c --agent example $asset failed"
  cmp -s "$TMP/ex_run/$asset" "$ROOT/si/harness/examples/$asset" \
    || fail "4c --agent example $asset byte mismatch"
  EX_COUNT=$((EX_COUNT + 1))
done < "$TMP/examples.list"

# Execute every .om example against its .expect and .stdout fixture
while IFS= read -r asset; do
  case "$asset" in
    *.om)
      base=${asset%.om}
      exp_file="$TMP/ex_run/${base}.expect"
      out_file="$TMP/ex_run/${base}.stdout"
      [ -f "$exp_file" ] || fail "4d missing .expect fixture for $asset"
      want_compile=$(awk '$1=="compile"{print $2}' "$exp_file")
      want_run=$(awk '$1=="exit"{print $2}' "$exp_file")
      want_stderr=$(sed -n 's/^stderr //p' "$exp_file")
      c_rc=0
      (cd "$ISO" && env -i ./mycomp --target "$HOST_TGT" --out "$TMP/ex_run/${base}.bin" < "$TMP/ex_run/$asset" > "$TMP/ex_run/${base}.cout" 2> "$TMP/ex_run/${base}.cerr") || c_rc=$?
      [ "$c_rc" = "$want_compile" ] \
        || fail "4d $asset compile rc=$c_rc expected $want_compile (stderr: $(cat "$TMP/ex_run/${base}.cerr"))"
      if [ "$want_compile" != "0" ] && [ -n "$want_stderr" ] && [ "$HOST_TGT" = "a64linux" ]; then
        grep -Fq "$want_stderr" "$TMP/ex_run/${base}.cerr" \
          || fail "4d $asset stderr mismatch: got '$(cat "$TMP/ex_run/${base}.cerr")' expected '$want_stderr'"
      fi
      if [ "$want_compile" = "0" ] && [ -n "$want_run" ]; then
        chmod 755 "$TMP/ex_run/${base}.bin"
        if [ "$HOST_TGT" = "a64macos" ]; then
          codesign -s - -f "$TMP/ex_run/${base}.bin" >/dev/null 2>&1 || fail "4d codesign failed for $asset"
        fi
        r_rc=0
        "$TMP/ex_run/${base}.bin" > "$TMP/ex_run/${base}.actual" 2>"$TMP/ex_run/${base}.rerr" || r_rc=$?
        [ "$r_rc" = "$want_run" ] \
          || fail "4d $asset run rc=$r_rc expected $want_run"
        if [ -f "$out_file" ]; then
          cmp -s "$out_file" "$TMP/ex_run/${base}.actual" \
            || fail "4d $asset stdout mismatch"
        else
          [ ! -s "$TMP/ex_run/${base}.actual" ] \
            || fail "4d $asset expected empty stdout"
        fi
      fi
      EX_OM_VERIFIED=$((EX_OM_VERIFIED + 1))
      ;;
  esac
done < "$TMP/examples.list"
pass "4 all $EX_COUNT bundled example assets byte-exact and all $EX_OM_VERIFIED .om/.expect/.stdout pairs verified"

# ---------------------------------------------------------------------------
# 5. Complete diagnostic & trap catalog (--agent errors, --agent explain CODE/trap/irwasm/D-site)
# ---------------------------------------------------------------------------
(cd "$ISO" && env -i ./mycomp --agent errors </dev/null > "$TMP/errors.jsonl" 2>"$TMP/errors.err") \
  || fail "5a --agent errors failed"
check_jsonl "$TMP/errors.jsonl" "mycomp --agent errors"
check_no_stale_sha "$TMP/errors.jsonl" || fail "5a stale SHA in --agent errors"
ERR_LINES=$(wc -l < "$TMP/errors.jsonl" | tr -d ' ')
[ "$ERR_LINES" -eq 53 ] || fail "5a expected 53 error/trap/irwasm JSONL lines, got $ERR_LINES"

REG_COUNT=0
while IFS='|' read -r ns code status fixture meaning; do
  [ "$status" != "unused" ] || continue
  case "$ns" in
    omc) key="$code"; kind="compiler" ;;
    irwasm) key="${ns}:${code}"; kind="irwasm" ;;
    *) continue ;;
  esac
  (cd "$ISO" && env -i ./mycomp --agent explain "$key" </dev/null > "$TMP/explain.row" 2>"$TMP/explain.err") \
    || fail "5b --agent explain $key failed: $(cat "$TMP/explain.err")"
  check_json "$TMP/explain.row" "explain $key"
  grep -Fq "\"kind\":\"$kind\",\"code\":$code," "$TMP/explain.row" || fail "5b explain $key bad kind/code"
  grep -Fq "\"meaning\":\"$meaning\",\"fix\":\"" "$TMP/explain.row" || fail "5b explain $key bad meaning/fix"
  grep -Fq '"cause":"' "$TMP/explain.row" || fail "5b explain $key missing cause"
  grep -Fq '"citations":[{' "$TMP/explain.row" || fail "5b explain $key missing citations"
  grep -Fqx -f "$TMP/explain.row" "$TMP/errors.jsonl" || fail "5b explain $key not verbatim in --agent errors"
  REG_COUNT=$((REG_COUNT + 1))
done < "$ROOT/seed/omc/error-codes.reg"
[ "$REG_COUNT" -eq 39 ] || fail "5b expected 39 registered omc+irwasm codes, got $REG_COUNT"

TRAP_COUNT=0
for t in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
  ex=$((100 + t))
  (cd "$ISO" && env -i ./mycomp --agent explain "$ex" </dev/null > "$TMP/trap_ex.row" 2>"$TMP/trap.err") \
    || fail "5c --agent explain $ex failed"
  (cd "$ISO" && env -i ./mycomp --agent explain "trap:$t" </dev/null > "$TMP/trap_t.row" 2>"$TMP/trap.err") \
    || fail "5c --agent explain trap:$t failed"
  cmp -s "$TMP/trap_ex.row" "$TMP/trap_t.row" || fail "5c explain $ex != explain trap:$t"
  check_json "$TMP/trap_ex.row" "explain $ex"
  grep -Fq "\"kind\":\"trap\",\"exit\":$ex,\"trap\":$t,\"name\":\"" "$TMP/trap_ex.row" \
    || fail "5c explain $ex missing trap metadata"
  grep -Fq '"cause":"' "$TMP/trap_ex.row" || fail "5c explain $ex missing cause"
  grep -Fq '"example":{"id":"' "$TMP/trap_ex.row" || fail "5c explain $ex missing example"
  grep -Fq '"citations":[{' "$TMP/trap_ex.row" || fail "5c explain $ex missing citations"
  grep -Fqx -f "$TMP/trap_ex.row" "$TMP/errors.jsonl" || fail "5c explain $ex not in --agent errors"
  TRAP_COUNT=$((TRAP_COUNT + 1))
done

# Backend vs source code 20 distinction
rc=0
(cd "$ISO" && printf bad | env -i ./mycomp --target wasm --mode oir > "$TMP/w.out" 2> "$TMP/w.err") || rc=$?
[ "$rc" = "20" ] && [ ! -s "$TMP/w.out" ] && grep -Fxq 'irwasm: MAGIC' "$TMP/w.err" \
  || fail "5d live irwasm:20 check failed (rc=$rc)"
(cd "$ISO" && env -i ./mycomp --agent explain irwasm:20 </dev/null > "$TMP/w20.json")
(cd "$ISO" && env -i ./mycomp --agent explain 20 </dev/null > "$TMP/c20.json")
grep -Fq '"kind":"irwasm","code":20,"meaning":"MAGIC"' "$TMP/w20.json" || fail "5d irwasm:20 wrong meaning"
grep -Fq '"kind":"compiler","code":20,"meaning":"write to a view or a text"' "$TMP/c20.json" || fail "5d omc:20 wrong meaning"
pass "5 all $REG_COUNT registered omc+irwasm codes and all $TRAP_COUNT traps (101..114 + trap:1..14) verified"

# ---------------------------------------------------------------------------
# 6. Live OMC_DIAGNOSTICS=2 site lookup, D-site samples, dynamic sites, & diaggen
# ---------------------------------------------------------------------------
printf 'fn main to int\nx = 5\nret sub x 5\nend\n' > "$TMP/d_broken.om"
rc=0
(cd "$ISO" && env -i OMC_DIAGNOSTICS=2 ./mycomp --target "$HOST_TGT" --out "$TMP/d_bad.bin" < "$TMP/d_broken.om" 2> "$TMP/d_diag.err") || rc=$?
[ "$rc" = "11" ] && [ ! -e "$TMP/d_bad.bin" ] || fail "6a expected error 11 and no output binary, got rc=$rc"
LIVE_SITE=$(sed -n 's/^omc-diag 2 .*site=\(D[0-9]*\) .*/\1/p' "$TMP/d_diag.err")
LIVE_PIN=$(sed -n 's/^omc-diag 2 .*compiler_source_sha256=\([0-9a-f]*\) .*/\1/p' "$TMP/d_diag.err")
[ -n "$LIVE_SITE" ] && [ -n "$LIVE_PIN" ] || fail "6a missing site or pin in omc-diag 2"
grep -Fq "\"diagnostic_source_sha256\":\"$LIVE_PIN\"" "$TMP/agent.json" \
  || fail "6a diagnostic_source_sha256 mismatch with omc-diag 2"
(cd "$ISO" && env -i ./mycomp --agent explain "$LIVE_SITE" </dev/null > "$TMP/d_site.json")
check_json "$TMP/d_site.json" "explain $LIVE_SITE"
grep -Fq "\"kind\":\"site\",\"site\":\"$LIVE_SITE\"," "$TMP/d_site.json" || fail "6a explain $LIVE_SITE bad header"
grep -Fq '"code":11,' "$TMP/d_site.json" || fail "6a explain $LIVE_SITE bad code"
grep -Fq 'x = int 5' "$TMP/d_site.json" || fail "6a explain $LIVE_SITE missing repair example"
sed 's/x = 5/x = int 5/' "$TMP/d_broken.om" > "$TMP/d_fixed.om"
(cd "$ISO" && env -i ./mycomp --target "$HOST_TGT" --out "$TMP/d_fixed.bin" < "$TMP/d_fixed.om") \
  || fail "6a repaired program failed to compile"
chmod 755 "$TMP/d_fixed.bin"
if [ "$HOST_TGT" = "a64macos" ]; then codesign -s - -f "$TMP/d_fixed.bin" >/dev/null 2>&1; fi
"$TMP/d_fixed.bin" || fail "6a repaired program exited nonzero"

# D-site static sample sweep + ambiguous/dynamic site sweep
for ds in D1 D7 D245 D624 D706 D715; do
  (cd "$ISO" && env -i ./mycomp --agent explain "$ds" </dev/null > "$TMP/ds.json") \
    || fail "6b --agent explain $ds failed"
  check_json "$TMP/ds.json" "explain $ds"
  grep -Fq "\"kind\":\"site\",\"site\":\"$ds\"," "$TMP/ds.json" || fail "6b bad site $ds"
  grep -Fq '"fix":"' "$TMP/ds.json" || fail "6b missing fix on $ds"
done

awk '/^put d2site 0 [0-9]+$/ { id=$4; if (getline != 1) exit 1
  if ($2 !~ /^[0-9]+$/ || (id in code && code[id] != $2)) ambiguous[id]=1
  code[id]=$2
} END { for (id in ambiguous) print "D" id }' "$ROOT/seed/omc/omc.om" > "$TMP/ambig.list"
[ -s "$TMP/ambig.list" ] || fail "6c expected at least one dynamic site (D70) in omc.om"
while IFS= read -r asite; do
  (cd "$ISO" && env -i ./mycomp --agent explain "$asite" </dev/null > "$TMP/asite.json") \
    || fail "6c --agent explain $asite failed"
  check_json "$TMP/asite.json" "explain $asite"
  grep -Fq '"code":null,' "$TMP/asite.json" || fail "6c dynamic site $asite must have code:null"
done < "$TMP/ambig.list"

# Verify diaggen.om reproduces seed/omc/omc.om bit-exact (covers 100% of sites)
{
  printf 'om2\n'
  sed '/^fn sha256 /q' "$ROOT/seed/trace/sha256.om" | sed '$d'
  cat "$ROOT/seed/omc/diaggen.om"
} | "$ISO/mycomp" --target "$HOST_TGT" --out "$TMP/diaggen" || fail "6d diaggen compile failed"
chmod 755 "$TMP/diaggen"
if [ "$HOST_TGT" = "a64macos" ]; then codesign -s - -f "$TMP/diaggen" >/dev/null 2>&1; fi
"$TMP/diaggen" "$ROOT/seed/omc/omc.om" "$ROOT/seed/omc/error-codes.reg" \
  "$ROOT/seed/trace/sha256.om" "$ROOT/seed/omc/diag-runtime.om" > "$TMP/omc.diaggen" \
  || fail "6d diaggen 4-arg run failed"
cmp -s "$TMP/omc.diaggen" "$ROOT/seed/omc/omc.om" || fail "6d diaggen output differs from seed/omc/omc.om"
SITE_TOTAL=$("$TMP/diaggen" "$ROOT/seed/omc/omc.om" "$ROOT/seed/omc/error-codes.reg" \
  "$ROOT/seed/trace/sha256.om" "$ROOT/seed/omc/diag-runtime.om" sites | wc -l | tr -d ' ')
[ "$SITE_TOTAL" -ge 797 ] || fail "6d expected >=797 diagnostic sites, got $SITE_TOTAL"
pass "6 live OMC_DIAGNOSTICS=2 repair ($LIVE_SITE), D-site & dynamic-site checks, diaggen bit-exact ($SITE_TOTAL sites)"

# ---------------------------------------------------------------------------
# 7. Every keyword entry (242), every topic (numbered + 17 conceptual), substring search
# ---------------------------------------------------------------------------
KW_COUNT=0
awk -F'\t' '!/^#/ && NF>=12 { print $1 }' "$ROOT/seed/omc/uni/agent/words.tsv" > "$TMP/words.list"
while IFS= read -r w; do
  [ -n "$w" ] || continue
  (cd "$ISO" && env -i ./mycomp --agent lookup "$w" </dev/null > "$TMP/kw.json" 2>"$TMP/kw.err") \
    || fail "7a --agent lookup $w failed: $(cat "$TMP/kw.err")"
  check_json "$TMP/kw.json" "lookup $w"
  grep -Fq '"kind":"word",' "$TMP/kw.json" || fail "7a lookup $w missing kind:word"
  grep -Fq '"form":"' "$TMP/kw.json" || fail "7a lookup $w missing form"
  grep -Fq '"types":[' "$TMP/kw.json" || fail "7a lookup $w missing types"
  grep -Fq '"result":' "$TMP/kw.json" || fail "7a lookup $w missing result"
  grep -Fq '"citations":[{' "$TMP/kw.json" || fail "7a lookup $w missing citations"
  check_no_stale_sha "$TMP/kw.json" || fail "7a lookup $w contains stale SHA"
  KW_COUNT=$((KW_COUNT + 1))
done < "$TMP/words.list"
[ "$KW_COUNT" -ge 240 ] || fail "7a expected >=240 keywords, got $KW_COUNT"

# Live keyword_scope verification across all scopes
for pair in "add:base" "rotl:om2" "libcall:a64macos" "fwcall:efi" "=:base"; do
  kw_n=${pair%%:*}
  kw_s=${pair#*:}
  (cd "$ISO" && env -i ./mycomp --agent lookup "$kw_n" </dev/null > "$TMP/ks.json")
  grep -Fq "\"keyword_scope\":\"$kw_s\"" "$TMP/ks.json" || fail "7b lookup $kw_n expected scope $kw_s"
done

# Substring search check
(cd "$ISO" && env -i ./mycomp --agent lookup shift </dev/null > "$TMP/srch.json") \
  || fail "7c --agent lookup shift failed"
check_json "$TMP/srch.json" "lookup shift"
grep -Fq '"kind":"search",' "$TMP/srch.json" || fail "7c lookup shift expected kind:search"
grep -Fq '"name":"shl"' "$TMP/srch.json" && grep -Fq '"name":"shr"' "$TMP/srch.json" \
  || fail "7c lookup shift missing shl/shr"

# Every named conceptual topic (via lookup AND topic) + every numbered topic from --agent topics
(cd "$ISO" && env -i ./mycomp --agent topics </dev/null > "$TMP/topics.list") \
  || fail "7d --agent topics failed"
NAMED_TOPICS=0
awk -F'\t' '!/^#/ && NF>=6 { print $1 }' "$ROOT/seed/omc/uni/agent/topics.tsv" > "$TMP/ntopics.list"
while IFS= read -r tid; do
  [ -n "$tid" ] || continue
  (cd "$ISO" && env -i ./mycomp --agent lookup "$tid" </dev/null > "$TMP/tp.json") \
    || fail "7d --agent lookup $tid failed"
  check_json "$TMP/tp.json" "lookup $tid"
  grep -Fq "\"kind\":\"topic\",\"name\":\"$tid\"" "$TMP/tp.json" || fail "7d lookup $tid bad kind"
  (cd "$ISO" && env -i ./mycomp --agent topic "$tid" </dev/null > "$TMP/tp.md") \
    || fail "7d --agent topic $tid failed"
  grep -Fq "# $tid" "$TMP/tp.md" || fail "7d topic $tid missing markdown heading"
  NAMED_TOPICS=$((NAMED_TOPICS + 1))
done < "$TMP/ntopics.list"

NUM_TOPICS=0
awk '/^[0-9]/ { id=$1; sub(/\.$/, "", id); print id }' "$TMP/topics.list" > "$TMP/secids.list"
while IFS= read -r sid; do
  [ -n "$sid" ] || continue
  (cd "$ISO" && env -i ./mycomp --agent topic "$sid" </dev/null > "$TMP/sec.md") \
    || fail "7e --agent topic $sid failed"
  [ -s "$TMP/sec.md" ] || fail "7e --agent topic $sid empty"
  NUM_TOPICS=$((NUM_TOPICS + 1))
done < "$TMP/secids.list"
pass "7 all $KW_COUNT keywords, $NAMED_TOPICS named topics, $NUM_TOPICS spec sections, and substring search verified"

# ---------------------------------------------------------------------------
# 8. One-source-of-truth packaging & MIT SPDX check for seed/omc/uni/agent/*
# ---------------------------------------------------------------------------
AGENT_FILES=0
for af in "$ROOT"/seed/omc/uni/agent/*; do
  [ -f "$af" ] || continue
  rel="seed/omc/uni/agent/$(basename "$af")"
  awk -v p="$rel" '!/^#/ && NF>=2 && $2==p { ok=1 } END { exit(ok?0:1) }' "$ROOT/seed/omc/uni/omc-uni.units" \
    || fail "8 $rel missing from seed/omc/uni/omc-uni.units"
  grep -Fq 'SPDX-License-Identifier: MIT' "$af" || fail "8 $rel missing MIT SPDX header"
  check_no_stale_sha "$af" || fail "8 $rel contains stale hardcoded SHA"
  AGENT_FILES=$((AGENT_FILES + 1))
done
pass "8 all $AGENT_FILES files in seed/omc/uni/agent/ are in omc-uni.units, MIT-licensed, zero stale SHAs"

# ---------------------------------------------------------------------------
# 9. Negative controls (unknown query, missing example, broken guidance, stale ref, mismatched identity)
# ---------------------------------------------------------------------------
# NC1: Unknown queries and invalid codes fail closed rc=2 with empty stdout
for bad_q in "bogus" "explain" "lookup" "topic"; do
  rc=0
  (cd "$ISO" && env -i ./mycomp --agent "$bad_q" </dev/null > "$TMP/nc.out" 2>"$TMP/nc.err") || rc=$?
  [ "$rc" = "2" ] && [ ! -s "$TMP/nc.out" ] && [ -s "$TMP/nc.err" ] \
    || fail "9a NC1 unknown query --agent $bad_q expected rc=2 empty stdout, got rc=$rc"
done
for bad_exp in 0 11x 011 -1 31 100 115 D D0 D999999 trap:0 trap:03 trap:15 irwasm: irwasm:020 irwasm:19 irwasm:20x; do
  rc=0
  (cd "$ISO" && env -i ./mycomp --agent explain "$bad_exp" </dev/null > "$TMP/nc.out" 2>"$TMP/nc.err") || rc=$?
  [ "$rc" = "2" ] && [ ! -s "$TMP/nc.out" ] && [ -s "$TMP/nc.err" ] \
    || fail "9a NC1 explain $bad_exp expected rc=2 empty stdout, got rc=$rc"
done
for bad_lu in zzz_no_such_omega_word "bad space" "a/b"; do
  rc=0
  (cd "$ISO" && env -i ./mycomp --agent lookup "$bad_lu" </dev/null > "$TMP/nc.out" 2>"$TMP/nc.err") || rc=$?
  [ "$rc" = "2" ] && [ ! -s "$TMP/nc.out" ] && [ -s "$TMP/nc.err" ] \
    || fail "9a NC1 lookup '$bad_lu' expected rc=2 empty stdout, got rc=$rc"
done
for bad_tp in 999.999 no_such_topic; do
  rc=0
  (cd "$ISO" && env -i ./mycomp --agent topic "$bad_tp" </dev/null > "$TMP/nc.out" 2>"$TMP/nc.err") || rc=$?
  [ "$rc" = "2" ] && [ ! -s "$TMP/nc.out" ] && [ -s "$TMP/nc.err" ] \
    || fail "9a NC1 topic $bad_tp expected rc=2 empty stdout, got rc=$rc"
done
rc=0
(cd "$ISO" && env -i ./mycomp --agent skill --out forbidden </dev/null > "$TMP/nc.out" 2>"$TMP/nc.err") || rc=$?
[ "$rc" = "2" ] && [ ! -s "$TMP/nc.out" ] && [ ! -e "$ISO/forbidden" ] \
  || fail "9a NC1 --agent skill --out forbidden must fail closed without creating file"

# NC2: Missing example & path traversal
for bad_ex in nonexistent.om ../SKILL.md /etc/passwd; do
  rc=0
  (cd "$ISO" && env -i ./mycomp --agent example "$bad_ex" </dev/null > "$TMP/nc.out" 2>"$TMP/nc.err") || rc=$?
  [ "$rc" = "2" ] && [ ! -s "$TMP/nc.out" ] && [ -s "$TMP/nc.err" ] \
    || fail "9b NC2 example $bad_ex expected rc=2 empty stdout, got rc=$rc"
done

# NC3: Broken guidance detection (wrong expected stdout, legacy hello, world, or broken example must be caught)
mkdir -p "$TMP/nc_broken"
printf 'wrong output\n' > "$TMP/nc_broken/wrong.stdout"
if verify_guidance_smoke "$ISO/mycomp" "$TMP/hello.om" "$TMP/nc_broken/wrong.stdout" "$TMP/nc_broken"; then
  fail "9c NC3 broken guidance (wrong stdout) was NOT caught"
fi
printf 'hello, world\n' > "$TMP/nc_broken/legacy.stdout"
if verify_guidance_smoke "$ISO/mycomp" "$TMP/hello.om" "$TMP/nc_broken/legacy.stdout" "$TMP/nc_broken"; then
  fail "9c NC3 broken guidance (legacy hello, world stdout) was NOT caught"
fi
printf 'fn main to int\nbad_word\nend\n' > "$TMP/nc_broken/bad.om"
if verify_guidance_smoke "$ISO/mycomp" "$TMP/nc_broken/bad.om" "$ROOT/si/harness/examples/hello.stdout" "$TMP/nc_broken"; then
  fail "9c NC3 broken guidance (invalid source) was NOT caught"
fi

# NC4: Stale reference detection
printf '{"citations":[{"ref":"omega-mv@54fab3b6 seed/omc/omc.om:1"}]}\n' > "$TMP/nc_stale.json"
if check_no_stale_sha "$TMP/nc_stale.json"; then
  fail "9d NC4 stale SHA reference was NOT caught"
fi

# NC5: Mismatched compiler identity detection (executable SHA-256 + diagnostic_source_sha256)
if verify_cache_identity "$ISO/mycomp" "0000000000000000000000000000000000000000000000000000000000000000"; then
  fail "9e NC5 mismatched executable SHA-256 was NOT caught"
fi
verify_cache_identity "$ISO/mycomp" "$MYCOMP_SHA" \
  || fail "9e NC5 positive executable SHA-256 identity check failed"
if grep -Fq '"diagnostic_source_sha256":"0000000000000000000000000000000000000000000000000000000000000000"' "$TMP/agent.json"; then
  fail "9e NC5 diagnostic_source_sha256 unexpectedly matched bogus pin"
fi
pass "9 all 5 negative-control classes caught fail-closed (unknown query, missing example, broken guidance, stale ref, mismatched identity)"

echo "GATE_AGENT_V1 PASS checks=$CHECKS host=${OS}-${ARCH} binary_bytes=${MYCOMP_SZ} delta=${SIZE_DELTA_STR} agent_bytes=${AGENT_BYTES} approx_tokens=${AGENT_TOKENS} latency_ms=${LAT_MS} keywords=${KW_COUNT} topics=${NAMED_TOPICS}+${NUM_TOPICS} errors=${ERR_LINES} sites=${SITE_TOTAL}"
