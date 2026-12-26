#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/wasm/gate-v7-front.sh -- Fail-closed verification gate for Rung-6 OSC1IR v7 frontend.
# Host-only verification. Node is a read-only WebAssembly & OSC1IR oracle, never a generator.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

OMC="${1:-$ROOT/seed/out/omc}"
[ -x "$OMC" ] || { echo "GATE_V7_FRONT FAIL missing compiler: $OMC" >&2; exit 2; }
command -v node >/dev/null || { echo "GATE_V7_FRONT NOT_RUN requires node" >&2; exit 3; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/gate-v7-front.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

fail() {
  printf 'GATE_V7_FRONT FAIL %s\n' "$*" >&2
  exit 1
}

CHECKS=0
pass() {
  CHECKS=$((CHECKS + 1))
  printf 'PASS [%d] %s\n' "$CHECKS" "$*"
}

echo "=== 1. omega-inspector strict scan ==="
if command -v omega-inspector >/dev/null; then
  omega-inspector scan seed/wasm/v7_front_lib.om --strict --json > "$TMP/scan_lib.json" || fail "omega-inspector v7_front_lib.om"
  omega-inspector scan seed/wasm/v7_wasm_cli.om --strict --json > "$TMP/scan_cli.json" || fail "omega-inspector v7_wasm_cli.om"
  pass "omega-inspector --strict CLEAN (v7_front_lib.om + v7_wasm_cli.om)"
fi

echo "=== 2. Build standalone Rung-6 v7_wasm compiler ==="
{ printf 'om2\n'; cat seed/wasm/v7_front_lib.om seed/wasm/irwasm_lib.om seed/wasm/v7_wasm_cli.om; } > "$TMP/v7_wasm.om"
"$OMC" --out "$TMP/v7_wasm" < "$TMP/v7_wasm.om" 2> "$TMP/build.err" || fail "compile v7_wasm: $(cat "$TMP/build.err")"
[ ! -s "$TMP/build.err" ] || fail "v7_wasm compile stderr non-empty"
chmod +x "$TMP/v7_wasm"
pass "built standalone v7_wasm ($(wc -c < "$TMP/v7_wasm") bytes)"

echo "=== 3. Verify v1 scalar preservation (w7_needs_v7 == false + byte-exact v1 wasm) ==="
cat > "$TMP/probe_needs.om" <<'EOF'
om2
EOF
cat seed/wasm/v7_front_lib.om >> "$TMP/probe_needs.om"
cat >> "$TMP/probe_needs.om" <<'EOF'
global pn_buf uchar 65536
fn main to int
  u_tot = ulong 0
  while true bound 10000
    u_r = read 0 pn_buf 0 65536
    if lt u_r 0
      ret 2
    end
    if eq u_r 0
      break
    end
    u_c = ulong u_r
    w7_ens_in add u_tot u_c
    for u_i ulong u_c bound 65536
      put w7_in add u_tot u_i get pn_buf u_i
    end
    u_tot = add u_tot u_c
  end
  put w7_in_len 0 u_tot
  if w7_needs_v7
    ret 1
  end
  ret 0
end
EOF
"$OMC" --out "$TMP/probe_needs" < "$TMP/probe_needs.om" || fail "compile probe_needs"
chmod +x "$TMP/probe_needs"
for v1src in seed/wasm/integers.unit.om seed/wasm/control.unit.om seed/wasm/mutant.unit.om; do
  "$TMP/probe_needs" < "$v1src" || fail "w7_needs_v7 falsely returned true on v1 unit $v1src"
  "$OMC" --target wasm --out "$TMP/v1_a.wasm" < "$v1src" || fail "v1 omc --target wasm $v1src"
  "$OMC" --target wasm --out "$TMP/v1_b.wasm" < "$v1src" || fail "v1 omc --target wasm (2) $v1src"
  cmp "$TMP/v1_a.wasm" "$TMP/v1_b.wasm" || fail "v1 wasm nondeterministic on $v1src"
done
pass "v1 scalar units bypass v7 (w7_needs_v7=false) and preserve deterministic v1 wasm"

echo "=== 4. Positive v7 tests: all scalar regions, text, 63-byte exports, oracle parity ==="
cat > "$TMP/pos_all.om" <<'EOF'
om2
target wasm
const SEED uint 0x12345678
const NEG_BIAS int -7
global reg_u8 uchar 16
global reg_u16 ushort 8
global reg_u32 uint 8
global reg_u64 ulong 8
global reg_i32 int 8
global reg_i64 long 8
global region_name_with_exact_63_bytes_0123456789abcdefghijklmnopqrstu ulong 4
text greeting "OMEGA"

fn helper_callee u_x ulong to ulong
  ret mul u_x 3
end

fn helper_caller u_x ulong to ulong
  ret add helper_callee u_x ulong get greeting 0
end

fn function_name_with_exact_63_bytes_0123456789abcdefghijklmnopqrs u_idx ulong u_v ulong to ulong
  put region_name_with_exact_63_bytes_0123456789abcdefghijklmnopqrstu u_idx u_v
  put reg_u8 0 uchar and u_v 255
  put reg_u16 1 ushort and u_v 65535
  put reg_u32 2 SEED
  put reg_i32 3 NEG_BIAS
  put reg_i64 4 long -1000
  put reg_u64 5 rotr u_v 4
  u_s = ulong 0
  for u_i ulong 4 bound 4
    u_s = add u_s get region_name_with_exact_63_bytes_0123456789abcdefghijklmnopqrstu u_i
  end
  ret add u_s ulong get reg_u8 0
end

fn read_oob u_i ulong to ulong
  ret get reg_u64 u_i
end

fn write_oob u_i ulong u_v ulong to void
  put reg_u64 u_i u_v
end

fn bounded_loop u_n ulong to ulong
  u_i = ulong 0
  u_acc = ulong 0
  while lt u_i u_n bound 5
    u_acc = add u_acc u_i
    u_i = add u_i 1
  end
  ret u_acc
end
EOF

"$TMP/probe_needs" < "$TMP/pos_all.om" && fail "w7_needs_v7 returned false on v7 unit"
"$TMP/v7_wasm" --emit-ir --out "$TMP/pos_all.ir" "$TMP/pos_all.om" || fail "emit v7 ir"
node seed/wasm/v7/oracle.js check "$TMP/pos_all.ir" > "$TMP/pos_all.chk" || fail "oracle check failed"
grep -qx 'ACCEPT v7' "$TMP/pos_all.chk" || fail "expected ACCEPT v7, got: $(cat "$TMP/pos_all.chk")"

"$TMP/v7_wasm" --target wasm --out "$TMP/pos_all_1.wasm" "$TMP/pos_all.om" || fail "emit wasm 1"
"$TMP/v7_wasm" --target wasm --out "$TMP/pos_all_2.wasm" "$TMP/pos_all.om" || fail "emit wasm 2"
cmp "$TMP/pos_all_1.wasm" "$TMP/pos_all_2.wasm" || fail "v7 wasm nondeterministic"

cat > "$TMP/pos_all.script" <<'EOF'
call helper_caller 10
call function_name_with_exact_63_bytes_0123456789abcdefghijklmnopqrs 2 257
call read_oob 5
call read_oob 8
call read_oob 9
call write_oob 8 42
call bounded_loop 5
call bounded_loop 6
region reg_u8
region greeting
EOF

node seed/wasm/v7/oracle.js run "$TMP/pos_all.ir" "$TMP/pos_all.script" > "$TMP/pos_all.oracle" || fail "oracle run"
node seed/wasm/v7run.js "$TMP/pos_all_1.wasm" "$TMP/pos_all.script" > "$TMP/pos_all.wasm.out" || fail "v7run"
diff -u "$TMP/pos_all.oracle" "$TMP/pos_all.wasm.out" || fail "oracle vs wasm parity mismatch"
grep -q '^read_oob TRAP$' "$TMP/pos_all.wasm.out" || fail "OOB read did not trap"
grep -q '^write_oob TRAP$' "$TMP/pos_all.wasm.out" || fail "OOB write did not trap"
grep -q '^bounded_loop TRAP$' "$TMP/pos_all.wasm.out" || fail "loop bound did not trap"
pass "v7 positive + OOB traps + loop bound trap match oracle.js 100% (2x deterministic)"

cat > "$TMP/fwd_rec.om" <<'EOF'
om2
target wasm
global acc ulong 1
fn forward_entry u_n ulong to ulong
  ret rec_sum u_n
end
fn rec_sum u_n ulong to ulong
  if eq u_n 0
    ret get acc 0
  end
  put acc 0 add get acc 0 u_n
  ret rec_sum sub u_n 1
end
EOF
"$TMP/v7_wasm" --target wasm --out "$TMP/fwd_rec.wasm" "$TMP/fwd_rec.om" || fail "compile fwd_rec"
node -e '
const fs = require("fs");
const ex = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[1])), {}).exports;
if (ex.forward_entry(5n) !== 15n) process.exit(1);
' "$TMP/fwd_rec.wasm" || fail "fwd_rec execution mismatch"
pass "forward call + recursion over v7 global region verified live in Node (forward_entry(5)=15)"

echo "=== 5. Negative controls (invalid decls fail closed: empty stdout, no --out file) ==="
run_neg() {
  name="$1"
  body="$2"
  printf '%s\n' "$body" > "$TMP/neg_$name.om"
  rm -f "$TMP/neg_$name.wasm" "$TMP/neg_$name.stdout" "$TMP/neg_$name.stderr"
  if "$TMP/v7_wasm" --target wasm --out "$TMP/neg_$name.wasm" "$TMP/neg_$name.om" > "$TMP/neg_$name.stdout" 2> "$TMP/neg_$name.stderr"; then
    fail "negative control $name unexpectedly succeeded"
  fi
  [ ! -e "$TMP/neg_$name.wasm" ] || fail "negative control $name created --out file"
  [ ! -s "$TMP/neg_$name.stdout" ] || fail "negative control $name wrote to stdout"
  [ -s "$TMP/neg_$name.stderr" ] || fail "negative control $name wrote no diagnostic on stderr"
}

run_neg zero_count 'global z uchar 0
fn f to void
  ret
end'

run_neg huge_count 'global big uchar 16777217
fn f to void
  ret
end'

run_neg bool_region 'global b bool 4
fn f to void
  ret
end'

run_neg dot_region 'global bad.name uchar 4
fn f to void
  ret
end'

run_neg dup_region 'global dup uchar 4
global dup uchar 4
fn f to void
  ret
end'

run_neg long_fn_64 'fn a234567890123456789012345678901234567890123456789012345678901234 to void
  ret
end'

run_neg long_reg_64 'global r234567890123456789012345678901234567890123456789012345678901234 uchar 4
fn f to void
  ret
end'

run_neg write_text 'text ro "hi"
fn f to void
  put ro 0 65
end'

run_neg fn_memory 'global h uchar 64
fn memory to void
  ret
end'

run_neg fn_reg_clash 'global heap uchar 64
fn region.heap to void
  ret
end'

run_neg missing_ret 'global h uchar 64
fn f to ulong
  u_x = ulong 1
end'

pass "11/11 negative controls refused fail-closed (empty stdout, no --out file)"

echo "=== 6. Zero-collision Unified Rung-6 omc-uni.units composition check ==="
"$OMC" --out "$TMP/omc_compose" < seed/omc/uni/omc_compose.om || fail "build omc_compose"
chmod +x "$TMP/omc_compose"
if grep -qx "raw seed/wasm/v7_front_lib.om" seed/omc/uni/omc-uni.units; then
  cp seed/omc/uni/omc-uni.units "$TMP/omc-uni-v7.units"
else
  awk '{print} /^raw seed\/wasm\/irwasm_lib.om$/ {print "raw seed/wasm/v7_front_lib.om"}' \
    seed/omc/uni/omc-uni.units > "$TMP/omc-uni-v7.units"
fi
"$TMP/omc_compose" --manifest "$TMP/omc-uni-v7.units" --out "$TMP/omc_uni_v7.om" || fail "compose omc-uni-v7"
"$OMC" --out "$TMP/omc_uni_v7" < "$TMP/omc_uni_v7.om" || fail "compile composed omc-uni-v7"
pass "v7_front_lib.om composes cleanly into omc-uni.units with zero collisions"

echo "=== 7. Mutation self-checks on v7_front_lib.om (3 mutants) ==="
# Mutant 1: Allow zero-count global (eq u_cnt 0 removed)
sed 's/if or eq u_cnt 0 gt u_cnt W7_MAX_COUNT/if gt u_cnt W7_MAX_COUNT/' seed/wasm/v7_front_lib.om > "$TMP/mut1_lib.om"
cmp -s seed/wasm/v7_front_lib.om "$TMP/mut1_lib.om" && fail "mutant 1 sed no-op"
{ printf 'om2\n'; cat "$TMP/mut1_lib.om" seed/wasm/irwasm_lib.om seed/wasm/v7_wasm_cli.om; } > "$TMP/mut1.om"
"$OMC" --out "$TMP/mut1" < "$TMP/mut1.om" || fail "compile mut1"
chmod +x "$TMP/mut1"
"$TMP/mut1" --emit-ir --out "$TMP/mut1.ir" "$TMP/neg_zero_count.om" || fail "mut1 should have accepted zero_count"
if node seed/wasm/v7/oracle.js check "$TMP/mut1.ir" >/dev/null 2>&1; then
  fail "mut1 zero_count IR unexpectedly passed oracle"
fi
pass "mutant M1_V7_ZERO_COUNT caught by zero_count negative control + oracle"

# Mutant 2: Emit wrong opcode 31 instead of 30 for RLOAD
sed 's/w7_append_ins 30 0 u_dst u_ir W7_NONE u_ri/w7_append_ins 31 0 u_dst u_ir W7_NONE u_ri/' seed/wasm/v7_front_lib.om > "$TMP/mut2_lib.om"
cmp -s seed/wasm/v7_front_lib.om "$TMP/mut2_lib.om" && fail "mutant 2 sed no-op"
{ printf 'om2\n'; cat "$TMP/mut2_lib.om" seed/wasm/irwasm_lib.om seed/wasm/v7_wasm_cli.om; } > "$TMP/mut2.om"
"$OMC" --out "$TMP/mut2" < "$TMP/mut2.om" || fail "compile mut2"
chmod +x "$TMP/mut2"
if "$TMP/mut2" --target wasm --out "$TMP/mut2.wasm" "$TMP/pos_all.om" >/dev/null 2>&1; then
  fail "mut2 bad RLOAD opcode unexpectedly succeeded"
fi
pass "mutant M2_V7_BAD_RLOAD_OP caught by irwasm_lib validation"

# Mutant 3: Truncate valid name cap from 63 to 8
sed 's/if or eq u_n 0 gt u_n 63/if or eq u_n 0 gt u_n 8/' seed/wasm/v7_front_lib.om > "$TMP/mut3_lib.om"
cmp -s seed/wasm/v7_front_lib.om "$TMP/mut3_lib.om" && fail "mutant 3 sed no-op"
{ printf 'om2\n'; cat "$TMP/mut3_lib.om" seed/wasm/irwasm_lib.om seed/wasm/v7_wasm_cli.om; } > "$TMP/mut3.om"
"$OMC" --out "$TMP/mut3" < "$TMP/mut3.om" || fail "compile mut3"
chmod +x "$TMP/mut3"
if "$TMP/mut3" --target wasm --out "$TMP/mut3.wasm" "$TMP/pos_all.om" >/dev/null 2>&1; then
  fail "mut3 8-byte name cap unexpectedly accepted 63-byte exports"
fi
pass "mutant M3_V7_NAME_CAP_8 caught by 63-byte export test"

printf 'GATE_V7_FRONT PASS checks=%d\n' "$CHECKS"
