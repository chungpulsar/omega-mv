#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# seed/uncol/test_uncol_blood.sh -- Fail-closed verification gate for the Pure Seeded OM-2
# Blood 0.0.22 UNCOL front end (`seed/omc/uni/uni_blood.om` + Unified Rung-6 `omc --mode blood`).
# Pure POSIX /bin/sh.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OMC="${1:-$ROOT/seed/out/omc}"
case "$OMC" in
  /*) ;;
  *) OMC="$PWD/$OMC" ;;
esac

[ -x "$OMC" ] || { echo "BLOOD_GATE FAIL missing executable compiler: $OMC" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/blood-gate.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
cd "$ROOT"

PASS_CNT=0
NEG_CNT=0

fail() {
  printf 'BLOOD_GATE FAIL %s\n' "$*" >&2
  exit 1
}

pass() {
  PASS_CNT=$((PASS_CNT + 1))
  printf 'PASS [blood] %s\n' "$*"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# ---------------------------------------------------------------------------
# Stage 1: Symbol hygiene, omega-inspector audit, --print-langs & CLI guards
# ---------------------------------------------------------------------------
awk '!/^#/ && NF >= 2 && $1 != "chip-sm121" && $1 !~ /^(source|zsource|zasset):/ && $2 != "seed/omc/uni/uni_blood.om" { print $2 }' \
  "$ROOT/seed/omc/uni/omc-uni.units" > "$TMP/uni_files.txt"
awk '/^(fn|const|global|text|struct|layout) / { print $2 }' "$ROOT/seed/omc/uni/uni_blood.om" \
  | sort -u > "$TMP/bf_syms.txt"
: > "$TMP/other_syms.txt"
while IFS= read -r ufile; do
  [ -f "$ufile" ] || continue
  awk '/^(fn|const|global|text|struct|layout) / { print $2 }' "$ufile" >> "$TMP/other_syms.txt"
done < "$TMP/uni_files.txt"
sort -u "$TMP/other_syms.txt" > "$TMP/other_syms.sorted"
comm -12 "$TMP/bf_syms.txt" "$TMP/other_syms.sorted" > "$TMP/collisions.txt"
[ ! -s "$TMP/collisions.txt" ] || fail "1a symbol collisions: $(cat "$TMP/collisions.txt")"
pass "1a 0 symbol collisions ($(wc -l < "$TMP/bf_syms.txt") bf_/BF_ symbols vs omc-uni.units)"

if command -v omega-inspector >/dev/null 2>&1; then
  for uf in seed/omc/uni/uni_cli.om seed/omc/uni/uni_dispatch.om seed/omc/uni/uni_uncol.om; do
    INSP=$(omega-inspector scan "$ROOT/$uf" --strict --json 2>&1) \
      || fail "1b omega-inspector --strict failed on $uf: $INSP"
    echo "$INSP" | grep -q '"verdict":"CLEAN"' || fail "1b $uf not CLEAN: $INSP"
  done
  INSP_BF=$(omega-inspector scan "$ROOT/seed/omc/uni/uni_blood.om" --json 2>&1) \
    || fail "1b omega-inspector failed on uni_blood.om: $INSP_BF"
  echo "$INSP_BF" | grep -q '"verdict":"CLEAN"' || fail "1b uni_blood.om not CLEAN: $INSP_BF"
  for fld in decl_after_fn unbounded_while reg_over param_over6 nested_new long_ident witt_xor_guard zeon_retry_trap err16_syntax err11_ambig err9_params err25_target; do
    echo "$INSP_BF" | grep -q "\"${fld}\":0" || fail "1b uni_blood.om ${fld} != 0: $INSP_BF"
  done
  pass "1b omega-inspector CLEAN (0 hazards) on uni_blood.om + --strict CLEAN on uni_cli/uni_dispatch/uni_uncol"
fi

"$OMC" --print-langs > "$TMP/langs.tsv" 2>"$TMP/langs.err" || fail "1c --print-langs failed"
[ "$(wc -l < "$TMP/langs.tsv")" -eq 12 ] || fail "1c --print-langs expected 12 lines, got $(wc -l < "$TMP/langs.tsv")"
pass "1c --print-langs preserved at 12 lines (header + 11 langs incl. dew)"

# CLI negative controls
rc=0
"$OMC" --blood-pkg /nonexistent/pkg.blood < /dev/null > "$TMP/neg_cli1.out" 2>"$TMP/neg_cli1.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1d expected rc=2 for --blood-pkg without --mode blood, got $rc"
NEG_CNT=$((NEG_CNT + 1))

rc=0
"$OMC" --mode blood --blood-pkg /nonexistent/pkg.blood < /dev/null > "$TMP/neg_cli2.out" 2>"$TMP/neg_cli2.err" || rc=$?
[ "$rc" -eq 61 ] || fail "1e expected rc=61 for missing --blood-pkg file, got $rc"
[ ! -s "$TMP/neg_cli2.out" ] || fail "1e expected empty stdout on refused --blood-pkg"
NEG_CNT=$((NEG_CNT + 1))

rc=0
"$OMC" --mode blood -badflag < /dev/null > "$TMP/neg_cli3.out" 2>"$TMP/neg_cli3.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1f expected rc=2 for unknown -badflag under --mode blood, got $rc"
NEG_CNT=$((NEG_CNT + 1))

rc=0
"$OMC" --mode blood "" < /dev/null > "$TMP/neg_cli4.out" 2>"$TMP/neg_cli4.err" || rc=$?
[ "$rc" -eq 2 ] || fail "1g expected rc=2 for empty positional arg under --mode blood, got $rc"
NEG_CNT=$((NEG_CNT + 1))
pass "1d-1g CLI negative controls (4/4 fail-closed, incl. empty-arg guard)"

# ---------------------------------------------------------------------------
# Stage 2: Blood 0.0.22 feature parity suite (stdin + --emit-om2 + Linux exec)
# ---------------------------------------------------------------------------
cat > "$TMP/features.blood" <<'EOF'
namespace feat

pub const BASE: u64 = 10u64

@derive(Copy, Show)
pub enum Color { Red, Green, Blue }

pub enum Outcome {
    Ok { val: u64 },
    Err { msg: str },
}

@derive(Copy)
pub struct Pair {
    pub x: u64,
    pub y: u64,
}

pub struct Counter {
    pub n: u64,
}

pub fn Counter.inc(mut c: Counter, d: u64) {
    c.n += d
}

pub struct GpuError { pub message: str }

priv fn checked_div(a: u64, b: u64) -> u64 fails { GpuError } {
    if b == 0u64 {
        fail GpuError { message: "div0" }
    }
    a / b
}

priv fn add_out(a: u64, mut out: u64) {
    out += a
}

priv fn run_all() -> i32 needs { std.sys.Stdio } {
    // @derive(Copy) value isolation on mutated Copy struct
    let a = Pair { x: 7u64, y: 11u64 }
    let b = a
    b.x = 99u64
    assert(a.x == 7u64)
    assert(b.x == 99u64)

    // mut receiver method + mut out-param
    let ctr = Counter { n: BASE }
    ctr.inc(5u64)
    let acc: u64 = 3u64
    add_out(ctr.n, mut acc)

    // Vec, sort_by, comprehension, slice, for/continue/break
    let nums: Vec<u64> = [x * 3u64 for x in 0u64..5u64]
    let s_sum: u64 = 0u64
    for k in 0u64..=5u64 {
        if k == 2u64 { continue }
        if k == 5u64 { break }
        s_sum += k
    }
    let sl = nums[1u64..4u64]
    assert(sl.len() == 3u64)
    assert(sl[0u64] == 3u64 && sl[2u64] == 9u64)

    let rev: Vec<u32> = [4u32, 1u32, 3u32, 2u32]
    std.slice.sort_by(mut rev, |p, q| {
        if p > q { .Less } else if p < q { .Greater } else { .Equal }
    })
    assert(rev[0u64] == 4u32 && rev[3u64] == 1u32)

    // Map<str, u32>
    let m: Map<str, u32> = Map.new()
    m.insert("alpha", 42u32)
    let mv = m.lookup("alpha") ?? 0u32
    assert(mv == 42u32)

    // Special literal chars (~, ", \, newline) + interpolation + Show
    let tilde = "a~b\"c\\d"
    let col = Color.Green
    let msg = "acc=$acc sum=$s_sum col=${std.text.show(col)} lit=$tilde"

    // match (payload enum, multi-pattern, str, Option)
    let o1: Outcome = .Ok { val: 77u64 }
    let ov = match o1 {
        .Ok { val } => val,
        .Err { msg: _ } => 0u64,
    }
    let mp = match ov {
        1u64 | 77u64 => 100u64,
        _ => 0u64,
    }
    assert(mp == 100u64)

    // try / catch / fail / ? + let-tuple + let-else + is .Some
    let qv = try { checked_div(20u64, 0u64)? } catch {
        GpuError { message } => {
            assert(message == "div0")
            55u64
        }
    }
    let (t0, t1) = (12u64, 34u64)
    let opt: Option<u64> = .Some(t0 + t1)
    let unwrapped: u64 = 0u64
    if opt is .Some(v) {
        unwrapped = v
    }
    let .Some(u2) = opt else { return 9i32 }
    assert(unwrapped == 46u64 && u2 == 46u64)

    // std.bytes.Reader + std.json + std.num
    let bb = std.bytes.Bytes.new()
    bb.push_u32_le(0x12345678u32)
    let rdr = std.bytes.Reader.new(bb.view_of())
    let .Some(w0) = rdr.u32_le() else { return 8i32 }
    assert(w0 == 0x12345678u32 && rdr.remaining() == 0u64)

    let jv: Vec<str> = try { std.json.decode("[\"x\",\"y\"]")? } catch { _ => [] }
    assert(jv.len() == 2u64 && jv[1u64] == "y")
    let p32 = try { std.num.parse_u32("1234")? } catch { _ => 0u32 }
    assert(p32 == 1234u32)

    let _ = try { std.sys.Stdio.println("$msg qv=$qv w0=$w0")? } catch { _ => () }
    0i32
}

pub fn main() -> i32 needs { std.sys.Stdio } {
    run_all()
}
EOF

"$OMC" --mode blood --emit-om2 < "$TMP/features.blood" > "$TMP/features.om2" 2>"$TMP/feat_emit.err" \
  || fail "2a --mode blood --emit-om2 failed: $(cat "$TMP/feat_emit.err")"
head -n 1 "$TMP/features.om2" | grep -qx 'om2' || fail "2a --emit-om2 missing om2 header"
pass "2a --mode blood --emit-om2 ($(wc -l < "$TMP/features.om2") lines)"

"$OMC" --mode blood --target a64linux --out "$TMP/features.bin" < "$TMP/features.blood" 2>"$TMP/feat_build.err" \
  || fail "2b --mode blood --target a64linux build failed: $(cat "$TMP/feat_build.err")"
chmod +x "$TMP/features.bin"
"$TMP/features.bin" > "$TMP/features.out" 2>"$TMP/features.err" \
  || fail "2b features.bin exited nonzero: $(cat "$TMP/features.err")"
EXPECTED_FEAT='acc=18 sum=8 col=Color.Green lit=a~b"c\d qv=55 w0=305419896'
ACTUAL_FEAT=$(cat "$TMP/features.out")
[ "$ACTUAL_FEAT" = "$EXPECTED_FEAT" ] \
  || fail "2b feature output mismatch: got '$ACTUAL_FEAT', expected '$EXPECTED_FEAT'"
pass "2b Blood 0.0.22 native AArch64 feature suite exact parity ($ACTUAL_FEAT)"

# ---------------------------------------------------------------------------
# Stage 2c: Value semantics against the output of Blood 0.0.28's own compiler
#           (seed/uncol/blood_semantics.txt; a "may" case may be refused, never wrong)
# ---------------------------------------------------------------------------
SEM_FILE="$ROOT/seed/uncol/blood_semantics.txt"
mkdir "$TMP/sem"
awk -v d="$TMP/sem" '
  /^\/\/# / {
    if (f != "") { close(f) }
    n = $2; print n, $3, $4 > (d "/list"); f = d "/" n ".blood"; part = 1
    print "namespace t" > f; next
  }
  part == 0 { next }
  part == 1 && $0 == "//>" {
    print "\nfn p(s: str) needs { std.sys.Stdio } {" > f
    print "    let _ = try { std.sys.Stdio.write_out(\"$s\\n\")? } catch { _ => () }\n}\n" > f
    print "pub fn main() -> u8 {\n    provide { std.sys.Host } { run() }\n    0\n}\n" > f
    print "fn run() needs { std.sys.Stdio } {" > f
    part = 2; next
  }
  part == 2 && $0 == "//<" { print "}" > f; close(f); f = d "/" n ".want"; printf "" > f; part = 3; next }
  { print > f }
' "$SEM_FILE"
SEM_OK=0
SEM_REF=0
while read -r sname smode sexit; do
  rc=0
  "$OMC" --mode blood --target a64linux --out "$TMP/sem/$sname.bin" "$TMP/sem/$sname.blood" 2>"$TMP/sem/$sname.err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 61 ] || fail "2c $sname: compiler exited $rc: $(cat "$TMP/sem/$sname.err")"
    [ "$smode" = may ] || fail "2c $sname: refused: $(cat "$TMP/sem/$sname.err")"
    SEM_REF=$((SEM_REF + 1))
    continue
  fi
  chmod +x "$TMP/sem/$sname.bin"
  rc=0
  { "$TMP/sem/$sname.bin" > "$TMP/sem/$sname.got"; } 2>/dev/null || rc=$?
  if [ "$sexit" = trap ]; then
    [ "$rc" -ge 100 ] || fail "2c $sname: expected a trap, got exit $rc"
  else
    [ "$rc" -eq 0 ] || fail "2c $sname: exited $rc"
  fi
  cmp -s "$TMP/sem/$sname.got" "$TMP/sem/$sname.want" \
    || fail "2c $sname: wrong output: got '$(head -c 300 "$TMP/sem/$sname.got")', Blood prints '$(head -c 300 "$TMP/sem/$sname.want")'"
  rm -f "$TMP/sem/$sname.bin"
  SEM_OK=$((SEM_OK + 1))
done < "$TMP/sem/list"
[ "$SEM_OK" -ge 370 ] || fail "2c only $SEM_OK cases ran"
pass "2c value semantics: $SEM_OK programs print exactly the expected Blood output, $SEM_REF refused, 0 wrong"

# ---------------------------------------------------------------------------
# Stage 2d: Programs of several files: equal names in different namespaces, and size
# ---------------------------------------------------------------------------
cat > "$TMP/ns_a.blood" <<'EOF'
namespace na
pub struct Bad { pub message: str }
pub enum Kind { A, B }
pub const LIM: u64 = 5
pub struct Opt { pub lim: u64 = LIM }
pub fn who() -> str { "a" }
pub fn f(x: u64) -> u64 fails { Bad } { if x > 2 { fail Bad { message: "a$x" } }; x }
pub fn g(k: Kind) -> u64 { match k { Kind.A => 1u64, Kind.B => 2u64 } }
EOF
cat > "$TMP/ns_b.blood" <<'EOF'
namespace nb
pub struct Bad { pub message: str, pub code: u64 }
pub struct Kind { pub k: u64 }
pub const LIM: u64 = 9
pub fn who() -> str { "b" }
pub fn f(x: u64) -> u64 fails { Bad } { if x > 2 { fail Bad { message: "b$x", code: 7 } }; x }
pub fn mk() -> Kind { Kind { k: 3u64 } }
EOF
ns_main() {
  cat <<'EOF'
namespace nc
const LIM: u64 = 77
fn p(s: str) needs { std.sys.Stdio } { let _ = try { std.sys.Stdio.write_out("$s\n")? } catch { _ => () } }
fn h(x: u64) -> str {
    let r = try { let a = na.f(x)?; let b = nb.f(a + 2u64)?; a + b } catch {
        na.Bad { message } => { return "na:$message" },
        nb.Bad { code } => { return "nb:$code" },
    }
    "ok$r"
}
EOF
  printf 'fn run() needs { std.sys.Stdio } { %s }\npub fn main() -> u8 { provide { std.sys.Host } { run() } 0 }\n' "$1"
}
ns_main 'let o = na.Opt { }; p("${na.who()} ${nb.who()} ${na.LIM} ${nb.LIM} $LIM ${o.lim} ${na.g(.B)} ${nb.mk().k} ${h(0u64)} ${h(1u64)} ${h(5u64)}")' \
  > "$TMP/ns_c.blood"
"$OMC" --mode blood --target a64linux --out "$TMP/ns.bin" "$TMP/ns_a.blood" "$TMP/ns_b.blood" "$TMP/ns_c.blood" 2>"$TMP/ns.err" \
  || fail "2d equal names: build failed: $(cat "$TMP/ns.err")"
chmod +x "$TMP/ns.bin"
NS_GOT=$("$TMP/ns.bin") || fail "2d equal names: exited nonzero"
[ "$NS_GOT" = 'a b 5 9 77 5 2 3 ok2 nb:7 na:a5' ] || fail "2d equal names: got '$NS_GOT'"

check_ns_refuse() {
  ns_main "$3" | sed 's/^const LIM.*//' > "$TMP/ns_r.blood"
  rc=0
  "$OMC" --mode blood --emit-om2 "$TMP/ns_a.blood" "$TMP/ns_b.blood" "$TMP/ns_r.blood" > "$TMP/ns_r.out" 2>"$TMP/ns_r.err" || rc=$?
  [ "$rc" -eq 61 ] || fail "2d $1: expected rc=61, got $rc"
  [ ! -s "$TMP/ns_r.out" ] || fail "2d $1: expected empty stdout on refusal"
  grep -q "$2" "$TMP/ns_r.err" || fail "2d $1: missing diagnostic '$2' in $(cat "$TMP/ns_r.err")"
  NEG_CNT=$((NEG_CNT + 1))
}
check_ns_refuse ambig_fn "function name exists in more than one namespace" 'p(who())'
check_ns_refuse ambig_const "constant name exists in more than one namespace" 'p("$LIM")'
check_ns_refuse ambig_type "type name exists in more than one namespace" 'let b = Bad { message: "x" }; p(b.message)'
check_ns_refuse other_ns "unresolved type or symbol" 'p("${na.mk().k}")'

# 160 files, 1600 functions, 480 structs and 320 constants in one program, with long literals
awk -v d="$TMP" 'BEGIN {
  for (f = 0; f < 160; f++) {
    o = d "/big_" f ".blood"; print "namespace big" f > o
    for (s = 0; s < 3; s++) print "pub struct S" s " { pub a: u64, pub b: str }" > o
    print "pub const K: u64 = " f "\npub const T: Vec<u64> = [K, 1, 2]" > o
    for (i = 0; i < 10; i++) print "pub fn f" i "(x: u64) -> u64 { let s = S" (i % 3) " { a: x + K, b: \"s" f "_" i "\" }; s.a + s.b.len() + " i " }" > o
    close(o)
  }
  o = d "/big_main.blood"; print "namespace bigmain" > o
  printf "const L: Vec<u64> = [0" > o; for (i = 1; i < 3000; i++) printf ", %d", i > o; print "]" > o
  printf "pub fn main() -> u8 {\n    let n: u64 = 0\n" > o
  for (f = 0; f < 160; f++) for (i = 0; i < 10; i++) { print "    n += big" f ".f" i "(1u64)" > o; w += 1 + f + length("s" f "_" i) + i }
  printf "    let v: Vec<u64> = [0" > o; for (i = 1; i < 2000; i++) printf ", %d", i > o; print "]" > o
  printf "    let t: str = \"" > o; for (i = 0; i < 20000; i++) printf "ab" > o; print "\"" > o
  print "    if n != " w "u64 { return 1u8 }\n    if v[1999] != 1999 || L[2999] != 2999 || big159.T[0] != 159 { return 2u8 }\n    if t.len() == 40000 { 0u8 } else { 3u8 }\n}" > o
}'
"$OMC" --mode blood --target a64linux --out "$TMP/big.bin" "$TMP"/big_*.blood 2>"$TMP/big.err" \
  || fail "2d large program: build failed: $(cat "$TMP/big.err")"
chmod +x "$TMP/big.bin"
rc=0
"$TMP/big.bin" || rc=$?
[ "$rc" -eq 0 ] || fail "2d large program: exited $rc"
awk 'BEGIN { print "namespace m"; for (i = 0; i < 4100; i++) print "fn f" i "() { }"; print "pub fn main() -> u8 { 0u8 }" }' > "$TMP/toomany.blood"
rc=0
"$OMC" --mode blood --emit-om2 "$TMP/toomany.blood" > "$TMP/toomany.out" 2>"$TMP/toomany.err" || rc=$?
[ "$rc" -eq 61 ] && [ ! -s "$TMP/toomany.out" ] && grep -q "too many functions (at most 4096" "$TMP/toomany.err" \
  || fail "2d function limit: rc=$rc: $(cat "$TMP/toomany.err")"
NEG_CNT=$((NEG_CNT + 1))
pass "2d equal names in different namespaces (1 program, 4 refusals) + 161 files with 1601 functions in one program"

# ---------------------------------------------------------------------------
# Stage 3: Compile-time zero-.Net capability sealing (negative + positive)
# ---------------------------------------------------------------------------
cat > "$TMP/pkg_nonet.blood" <<'EOF'
package {
    name: "sealed",
    entry: "sealed.main",
    // .Net in comment must NOT grant .Net
    note_str: ".Net",
    caps: [.Stdio, .Fs],
}
EOF

cat > "$TMP/pkg_withnet.blood" <<'EOF'
package {
    name: "netok",
    entry: "netok.main",
    caps: [.Stdio, .Net],
}
EOF

cat > "$TMP/use_sys_net.blood" <<'EOF'
namespace sealed
pub fn main() -> i32 {
    let _ = std.sys.Net.connect("127.0.0.1")
    0i32
}
EOF

cat > "$TMP/use_std_net.blood" <<'EOF'
namespace sealed
pub fn main() -> i32 {
    let _ = std.net.Tcp.open("127.0.0.1")
    0i32
}
EOF

cat > "$TMP/use_net_ok.blood" <<'EOF'
namespace netok
pub fn main() -> i32 {
    let _ = std.sys.Net.connect("127.0.0.1")
    0i32
}
EOF

rc=0
"$OMC" --mode blood --blood-pkg "$TMP/pkg_nonet.blood" "$TMP/use_sys_net.blood" --emit-om2 \
  > "$TMP/n1.out" 2>"$TMP/n1.err" || rc=$?
[ "$rc" -eq 61 ] || fail "3a expected rc=61 for std.sys.Net without .Net cap, got $rc"
[ ! -s "$TMP/n1.out" ] || fail "3a expected empty stdout on .Net refusal"
grep -q "capability .Net is not granted" "$TMP/n1.err" || fail "3a missing .Net diagnostic: $(cat "$TMP/n1.err")"
NEG_CNT=$((NEG_CNT + 1))

rc=0
"$OMC" --mode blood --blood-pkg "$TMP/pkg_nonet.blood" "$TMP/use_std_net.blood" --emit-om2 \
  > "$TMP/n2.out" 2>"$TMP/n2.err" || rc=$?
[ "$rc" -eq 61 ] || fail "3b expected rc=61 for std.net without .Net cap, got $rc"
[ ! -s "$TMP/n2.out" ] || fail "3b expected empty stdout on std.net refusal"
grep -q "capability .Net is not granted" "$TMP/n2.err" || fail "3b missing .Net diagnostic: $(cat "$TMP/n2.err")"
NEG_CNT=$((NEG_CNT + 1))

rc=0
"$OMC" --mode blood --emit-om2 < "$TMP/use_sys_net.blood" > "$TMP/n3.out" 2>"$TMP/n3.err" || rc=$?
[ "$rc" -eq 61 ] || fail "3c expected rc=61 for default-sealed stdin std.sys.Net, got $rc"
grep -q "capability .Net is not granted" "$TMP/n3.err" || fail "3c missing .Net diagnostic"
NEG_CNT=$((NEG_CNT + 1))

# With .Net granted the seal must open. The network library itself is not lowered, so the call is
# then refused as unsupported (it used to compile to a call that silently did nothing).
rc=0
"$OMC" --mode blood --blood-pkg "$TMP/pkg_withnet.blood" "$TMP/use_net_ok.blood" --emit-om2 \
  > "$TMP/p1.out" 2>"$TMP/p1.err" || rc=$?
[ "$rc" -eq 61 ] || fail "3d expected rc=61 for the unlowered std.sys.Net call, got $rc"
[ ! -s "$TMP/p1.out" ] || fail "3d expected empty stdout for the unlowered std.sys.Net call"
if grep -q "capability .Net is not granted" "$TMP/p1.err"; then fail "3d .Net refused although granted"; fi
NEG_CNT=$((NEG_CNT + 1))
pass "3a-3d compile-time .Net sealing (3/3 refused rc=61 incl. comment/string spoof + 1/1 seal opened by the grant)"

# ---------------------------------------------------------------------------
# Stage 3b: Static access safety (live_view, use_after_move, read-only param)
#           and trait/impl support (positive + negative controls)
# ---------------------------------------------------------------------------
check_blood_refuse() {
  tag="$1"
  pat="$2"
  src="$3"
  printf 'namespace s3b\n%s\n' "$src" > "$TMP/${tag}.blood"
  rc=0
  "$OMC" --mode blood --emit-om2 < "$TMP/${tag}.blood" > "$TMP/${tag}.out" 2>"$TMP/${tag}.err" || rc=$?
  [ "$rc" -eq 61 ] || fail "3b ${tag}: expected rc=61, got $rc (err: $(cat "$TMP/${tag}.err"))"
  [ ! -s "$TMP/${tag}.out" ] || fail "3b ${tag}: expected empty stdout on refusal"
  grep -q "$pat" "$TMP/${tag}.err" || fail "3b ${tag}: missing diagnostic '$pat' in $(cat "$TMP/${tag}.err")"
  NEG_CNT=$((NEG_CNT + 1))
}

check_blood_refuse "stale_view" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = v[0u64..1u64]; v.push(9u64); let x = s[0u64]; if x == 1u64 { 0u8 } else { 1u8 } }'
check_blood_refuse "stale_view_of" "while a view of it is still live" \
  'pub fn main() -> u8 { let b = std.bytes.Bytes.new(); b.push_byte(1u8); let s = b.view_of(); b.push_byte(2u8); let _ = s.len(); 0u8 }'
check_blood_refuse "stale_view_loop" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = v[0u64..1u64]; let i: u64 = 0u64; while i < 2u64 { let _ = s[0u64]; v.push(9u64); i += 1u64 }; 0u8 }'
check_blood_refuse "stale_view_call" "while a view of it is still live" \
  'priv fn g(s: [u64], mut v: Vec<u64>) -> u64 { v.push(9u64); s[0u64] } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let s = v[0u64..1u64]; let _ = g(s, mut v); 0u8 }'
check_blood_refuse "stale_view_idx" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = v[0u64..1u64]; v[0u64] = 9u64; let _ = s[0u64]; 0u8 }'
check_blood_refuse "use_after_move" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let w = move v; let _ = v.len(); let _ = w.len(); 0u8 }'
check_blood_refuse "move_ro_param" "cannot move out of immutable parameter" \
  'priv fn f(v: Vec<u64>) -> u64 { let w = move v; w.len() } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let _ = f(v); 0u8 }'
check_blood_refuse "ro_param_push" "cannot mutate immutable parameter" \
  'priv fn f(v: Vec<u64>) { v.push(1u64) } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; f(v); 0u8 }'
check_blood_refuse "ro_param_field" "cannot mutate immutable parameter" \
  'pub struct S { pub x: u64 } priv fn f(s: S) { s.x = 2u64 } pub fn main() -> u8 { let s = S { x: 1u64 }; f(s); 0u8 }'
check_blood_refuse "ro_param_idx" "cannot mutate immutable parameter" \
  'priv fn f(v: Vec<u64>) { v[0u64] = 2u64 } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; f(v); 0u8 }'
check_blood_refuse "ro_param_scalar" "cannot mutate immutable parameter" \
  'priv fn f(x: u64) -> u64 { x = 2u64; x } pub fn main() -> u8 { let _ = f(1u64); 0u8 }'
check_blood_refuse "ro_param_pass_mut" "cannot mutate immutable parameter" \
  'priv fn g(mut v: Vec<u64>) { v.push(1u64) } priv fn f(v: Vec<u64>) { g(mut v) } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; f(v); 0u8 }'
check_blood_refuse "unknown_trait" "unknown trait in impl" \
  'pub struct S { pub x: u64 } impl NoSuch for S { fn bar(s: S) -> u64 { s.x } } pub fn main() -> u8 { 0u8 }'
check_blood_refuse "impl_no_for" "expected .for. in impl" \
  'pub struct S { pub x: u64 } impl S { fn bar(s: S) -> u64 { s.x } } pub fn main() -> u8 { 0u8 }'
check_blood_refuse "ambig_trait_dot" "ambiguous trait method call" \
  'pub trait A { fn id(s: Self) -> u64 } pub trait B { fn id(s: Self) -> u64 } pub struct S { pub x: u64 } impl A for S { fn id(s: S) -> u64 { 1u64 } } impl B for S { fn id(s: S) -> u64 { 2u64 } } pub fn main() -> u8 { let s = S { x: 0u64 }; let _ = s.id(); 0u8 }'
check_blood_refuse "missing_req_trait" "missing required trait method" \
  'pub trait Foo { fn req(s: Self) -> u64 } pub struct S { pub x: u64 } impl Foo for S {} pub fn main() -> u8 { 0u8 }'
check_blood_refuse "wrong_sig_trait" "signature does not match trait" \
  'pub trait Foo { fn req(s: Self, a: u64) -> u64 } pub struct S { pub x: u64 } impl Foo for S { fn req(s: S) -> u64 { s.x } } pub fn main() -> u8 { 0u8 }'
check_blood_refuse "inline_slice_alias" "while a view of it is still live" \
  'priv fn g(s: [u64], mut v: Vec<u64>) -> u64 { v.push(9u64); s[0u64] } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let _ = g(v[0u64..1u64], mut v); 0u8 }'
check_blood_refuse "if_view_prov" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let w: Vec<u64> = [3u64, 4u64]; let s = if true { v[0u64..1u64] } else { w[0u64..1u64] }; w.push(9u64); let _ = s[0u64]; 0u8 }'
check_blood_refuse "block_view_prov" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = { v[0u64..1u64] }; v.push(9u64); let _ = s[0u64]; 0u8 }'
check_blood_refuse "tuple_view_prov" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let (s, _) = (v[0u64..1u64], 1u64); v.push(9u64); let _ = s[0u64]; 0u8 }'
check_blood_refuse "double_mut_borrow" "aliased mutable arguments in call" \
  'priv fn g(mut a: Vec<u64>, mut b: Vec<u64>) { a.push(1u64); b.push(2u64) } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; g(mut v, mut v); 0u8 }'
check_blood_refuse "double_mut_scalar" "aliased mutable arguments in call" \
  'priv fn g(mut a: u64, mut b: u64) { a = 1u64; b = 2u64 } pub fn main() -> u8 { let x: u64 = 0u64; g(mut x, mut x); 0u8 }'
check_blood_refuse "move_param_nokw" "use of moved value" \
  'priv fn tk(move v: Vec<u64>) -> u64 { v.len() } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let _ = tk(v); let _ = v.len(); 0u8 }'
check_blood_refuse "std_mem_take_ro" "cannot mutate immutable parameter" \
  'priv fn f(v: Vec<u64>) -> u64 { let w = std.mem.take(v); w.len() } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let _ = f(v); 0u8 }'
check_blood_refuse "div_if_keeps_mv" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let w = move v; if true { return 0u8 } else { return 1u8 }; let _ = v.len(); 0u8 }'
check_blood_refuse "defer_uam" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64]; defer { let _ = v.len() }; let w = move v; let _ = w.len(); 0u8 }'
check_blood_refuse "a1_while_cont_uam" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let i: u64 = 0u64; while i < 2u64 { i += 1u64; let w = move v; let _ = w.len(); continue }; 0u8 }'
check_blood_refuse "a2_while_cont_view" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = v[0u64..1u64]; let i: u64 = 0u64; while i < 2u64 { let _ = s[0u64]; v.push(9u64); i += 1u64; continue }; 0u8 }'
check_blood_refuse "a3_if_cont_then_break" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let i: u64 = 0u64; while i < 2u64 { if i == 0u64 { let w = move v; let _ = w.len(); i += 1u64; continue }; break }; 0u8 }'
check_blood_refuse "b1_if_break_uam" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64]; while true { if true { let w = move v; let _ = w.len(); break } }; let _ = v.len(); 0u8 }'
check_blood_refuse "b2_if_break_view" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = v[0u64..1u64]; while true { if true { v.push(9u64); break } }; let _ = s[0u64]; 0u8 }'
check_blood_refuse "b3_loop_if_break_uam" "use of moved value" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64]; loop { if true { let w = move v; let _ = w.len(); break } }; let _ = v.len(); 0u8 }'
check_blood_refuse "d1_recv_move_uam" "use of moved value" \
  'pub struct S { pub x: u64 } pub fn S.consume(move s: S) -> u64 { s.x } pub fn main() -> u8 { let s = S { x: 1u64 }; let _ = s.consume(); let _ = s.x; 0u8 }'
check_blood_refuse "d2_recv_move_ro" "cannot move out of immutable parameter" \
  'pub struct S { pub x: u64 } pub fn S.consume(move s: S) -> u64 { s.x } priv fn f(s: S) -> u64 { s.consume() } pub fn main() -> u8 { let s = S { x: 1u64 }; let _ = f(s); 0u8 }'
check_blood_refuse "f1_view_and_move" "while a view of it is still live" \
  'priv fn g(s: [u64], move v: Vec<u64>) -> u64 { s[0u64] + v.len() } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let s = v[0u64..1u64]; let _ = g(s, move v); 0u8 }'
check_blood_refuse "f2_vec_imm_mut" "aliased mutable arguments in call" \
  'priv fn g(a: Vec<u64>, mut b: Vec<u64>) -> u64 { b.push(1u64); a.len() } pub fn main() -> u8 { let v: Vec<u64> = [1u64]; let _ = g(v, mut v); 0u8 }'
check_blood_refuse "f5_match_view_prov" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = match true { true => v[0u64..1u64], false => v[1u64..2u64] }; v.push(9u64); let _ = s[0u64]; 0u8 }'
check_blood_refuse "f7_try_view_prov" "while a view of it is still live" \
  'pub fn main() -> u8 { let v: Vec<u64> = [1u64, 2u64]; let s = try { v[0u64..1u64] } catch { _ => v[1u64..2u64] }; v.push(9u64); let _ = s[0u64]; 0u8 }'

cat > "$TMP/safety_trait_ok.blood" <<'EOF'
namespace s3b_ok

pub trait Val
{
    fn val(s: Self) -> u64
    fn def_bonus(s: Self) -> u64
    {
        10u64
    }
}

pub trait Bump {
    fn bump(mut s: Self, d: u64)
}

pub trait TagA {
    fn tag(s: Self) -> u64
}

pub trait TagB {
    fn tag(s: Self) -> u64
}

pub struct Boxed {
    pub x: u64,
}

impl Val for Boxed {
    fn val(s: Self) -> u64 { s.x }
}

impl Bump for Boxed {
    fn bump(mut s: Boxed, d: u64) { s.x += d }
}

impl TagA for Boxed {
    fn tag(s: Boxed) -> u64 { s.x + 1u64 }
}

impl TagB for Boxed {
    fn tag(s: Boxed) -> u64 { s.x + 2u64 }
}

priv fn take_owned(move v: Vec<u64>) -> u64 {
    v.push(99u64)
    v.len()
}

priv fn mutate_ok(mut v: Vec<u64>) {
    v.push(7u64)
}

pub struct PairV {
    pub a: Vec<u64>,
    pub b: Vec<u64>,
}

priv fn scalar_imm_mut(x: u64, mut y: u64) -> u64 {
    y = x + 3u64
    y
}

priv fn pair_disjoint(a: Vec<u64>, mut b: Vec<u64>) {
    b.push(a.len())
}

pub fn main() -> u8 {
    // Dead view before mutation (NLL) + rebind after mutation + owned .slice() copy
    let v: Vec<u64> = [1u64, 2u64]
    let s = v[0u64..1u64]
    let a = s[0u64]
    let owned_cp = v.slice(0u64, 1u64)
    v.push(9u64)
    s = v[1u64..3u64]
    let b = s[1u64]
    assert(a == 1u64 && b == 9u64 && owned_cp[0u64] == 1u64)

    // Rebind after move + owned move param + mut param
    let w = move v
    v = [4u64]
    mutate_ok(mut v)
    let n1 = take_owned(move w)
    assert(v.len() == 2u64 && n1 == 4u64)

    // Valid while/for move-then-break loops (single iteration)
    let lm1: Vec<u64> = [5u64]
    while true {
        let m1 = move lm1
        assert(m1.len() == 1u64)
        break
    }
    let lm2: Vec<u64> = [6u64]
    for _i in 0u64..3u64 {
        let m2 = move lm2
        assert(m2.len() == 1u64)
        break
    }

    // trait + impl with Self, Allman default body, multi-trait dispatch (TagA.tag vs TagB.tag)
    let bx = Boxed { x: 3u64 }
    bx.bump(4u64)
    let r = bx.val() + Val.val(bx) + bx.def_bonus()
    assert(r == 24u64)
    assert(TagA.tag(bx) == 8u64 && TagB.tag(bx) == 9u64)
    let sc: u64 = 4u64
    assert(scalar_imm_mut(sc, mut sc) == 7u64 && sc == 7u64)
    let pv = PairV { a: [1u64], b: [2u64] }
    pair_disjoint(pv.a, mut pv.b)
    assert(pv.b.len() == 2u64)
    0u8
}
EOF

"$OMC" --mode blood --target a64linux --out "$TMP/safety_trait_ok.bin" < "$TMP/safety_trait_ok.blood" 2>"$TMP/s3b_ok.err" \
  || fail "3b safety_trait_ok build failed: $(cat "$TMP/s3b_ok.err")"
chmod +x "$TMP/safety_trait_ok.bin"
"$TMP/safety_trait_ok.bin" || fail "3b safety_trait_ok.bin exited nonzero"
pass "3b static access safety + trait/impl (37/37 negative controls refused rc=61 + positive native AArch64 suite PASS)"

# ---------------------------------------------------------------------------
# Stage 4: Unmodified upstream pkg/gguf v0.0.22 native compilation & parse
# ---------------------------------------------------------------------------
GGUF_DIR="${BLOOD_GGUF_DIR:-$ROOT/examples/macos/omega-vs-blood/upstream_gguf}"
if [ -f "$GGUF_DIR/gguf.blood" ] && [ -f "$GGUF_DIR/gguf_kv.blood" ]; then
cat > "$TMP/gguf_harness.blood" <<'EOF'
namespace gguf_check

priv fn push_u64_le(mut b: std.bytes.Bytes, v: u64) {
    b.push_u32_le((v & 0xFFFFFFFFu64).to_u32())
    b.push_u32_le((v >> 32u64).to_u32())
}

priv fn push_gguf_str(mut b: std.bytes.Bytes, s: str) {
    let raw = std.bytes.of_str(s)
    push_u64_le(mut b, raw.len())
    b.push_bytes(raw)
}

pub fn main() -> i32 needs { std.sys.Stdio } {
    let b = std.bytes.Bytes.new()
    // Magic "GGUF"
    b.push_byte(71u8); b.push_byte(71u8); b.push_byte(85u8); b.push_byte(70u8)
    b.push_u32_le(3u32)      // version 3
    push_u64_le(mut b, 0u64) // tensor_count = 0
    push_u64_le(mut b, 2u64) // kv_count = 2
    // KV 0: general.architecture = "llama" (type 8 = String)
    push_gguf_str(mut b, "general.architecture")
    b.push_u32_le(8u32)
    push_gguf_str(mut b, "llama")
    // KV 1: llama.block_count = 28 (type 4 = Uint32)
    push_gguf_str(mut b, "llama.block_count")
    b.push_u32_le(4u32)
    b.push_u32_le(28u32)
    // Pad to 32-byte alignment
    while b.len() < 128u64 { b.push_byte(0u8) }

    let raw = b.view_of()
    let info = gguf.inspect(raw, raw.len())
    assert(info.is_ok())
    let arch = gguf.get_str(raw, "general.architecture") ?? "none"
    let blocks = gguf.get_u32(raw, "llama.block_count") ?? 0u32
    let z = std.bytes.Bytes.with_capacity(0u64)
    z.push_byte(7u8)
    assert(z.len() == 1u64)
    let .Some(lay) = gguf.block_layout(2u32) else { return 2i32 }
    assert(arch == "llama" && blocks == 28u32 && lay.elements == 32u64 && lay.bytes == 18u64)
    let _ = try { std.sys.Stdio.println("gguf_ok arch=$arch blocks=$blocks q4_0=${lay.elements}/${lay.bytes}")? } catch { _ => () }
    0i32
}
EOF

"$OMC" --mode blood --target a64linux "$GGUF_DIR/gguf.blood" "$GGUF_DIR/gguf_kv.blood" "$TMP/gguf_harness.blood" \
  --out "$TMP/gguf_check.bin" 2>"$TMP/gguf.err" \
  || fail "4 unmodified pkg/gguf build failed: $(cat "$TMP/gguf.err")"
chmod +x "$TMP/gguf_check.bin"
GGUF_OUT=$("$TMP/gguf_check.bin") || fail "4 gguf_check.bin exited nonzero"
[ "$GGUF_OUT" = "gguf_ok arch=llama blocks=28 q4_0=32/18" ] \
  || fail "4 gguf_check output mismatch: '$GGUF_OUT'"
pass "4 unmodified pkg/gguf v0.0.22 native AArch64 parse ($GGUF_OUT)"
else
  echo "SKIP [blood] 4 upstream pkg/gguf not present at $GGUF_DIR (set BLOOD_GGUF_DIR to enable)"
fi

# ---------------------------------------------------------------------------
# Stage 5: Full unmodified blood.cpp + pkg/gguf -> Mach-O arm64 determinism & audit
# ---------------------------------------------------------------------------
BCPP_DIR="${BLOOD_CPP_DIR:-}"
if [ -z "$BCPP_DIR" ] && [ -d "$ROOT/../blood.cpp/src" ] && [ -f "$ROOT/../blood.cpp/src/package.blood" ]; then
  BCPP_DIR="$ROOT/../blood.cpp"
fi
if [ -n "$BCPP_DIR" ] && [ -d "$BCPP_DIR/src" ] && [ -f "$BCPP_DIR/src/package.blood" ]; then
  if [ -f "$ROOT/examples/macos/omega-vs-blood/UPSTREAM_SHA256.txt" ]; then
    # Verify unmodified upstream_gguf files match pinned SHA-256 manifest
    for gname in gguf.blood gguf_kv.blood package.blood; do
      WANT=$(awk -v f="upstream_gguf/$gname" '$2 == f || $2 ~ ("/" f "$") { print $1; exit }' \
        "$ROOT/examples/macos/omega-vs-blood/UPSTREAM_SHA256.txt")
      if [ -n "$WANT" ]; then
        GOT=$(sha256_file "$GGUF_DIR/$gname")
        [ "$GOT" = "$WANT" ] || fail "5a upstream_gguf/$gname SHA-256 mismatch: $GOT != $WANT"
      fi
    done
    pass "5a upstream pkg/gguf SHA-256 matches UPSTREAM_SHA256.txt"
  fi

  "$OMC" --mode blood --target a64macos --blood-pkg "$BCPP_DIR/src/package.blood" \
    "$BCPP_DIR"/src/*.blood "$GGUF_DIR/gguf.blood" "$GGUF_DIR/gguf_kv.blood" \
    --out "$TMP/omega_blood_1" 2>"$TMP/bcpp1.err" \
    || fail "5b full blood.cpp Mach-O build #1 failed: $(cat "$TMP/bcpp1.err")"
  "$OMC" --mode blood --target a64macos --blood-pkg "$BCPP_DIR/src/package.blood" \
    "$BCPP_DIR"/src/*.blood "$GGUF_DIR/gguf.blood" "$GGUF_DIR/gguf_kv.blood" \
    --out "$TMP/omega_blood_2" 2>"$TMP/bcpp2.err" \
    || fail "5b full blood.cpp Mach-O build #2 failed: $(cat "$TMP/bcpp2.err")"

  SHA1=$(sha256_file "$TMP/omega_blood_1")
  SHA2=$(sha256_file "$TMP/omega_blood_2")
  [ "$SHA1" = "$SHA2" ] || fail "5b nondeterministic Mach-O build: $SHA1 != $SHA2"
  MAC_SZ=$(wc -c < "$TMP/omega_blood_1" | tr -d ' ')
  MAC_MAG=$(od -An -tx1 -N 4 "$TMP/omega_blood_1" | tr -d ' \n')
  [ "$MAC_MAG" = "cffaedfe" ] || fail "5b bad Mach-O magic: $MAC_MAG"
  # 330,432 B before value semantics were checked; overflow checks on signed and narrow integers, value
  # copies and exact float text cost two 16 KiB pages.
  [ "$MAC_SZ" -lt 365000 ] || fail "5b Mach-O size $MAC_SZ >= 365000 B cap (blood_cpp baseline 667030)"

  # Zero network framework / BSD socket imports in emitted Mach-O
  if grep -aEq 'CFNetwork|Network\.framework|NSURLSession|libcurl|getaddrinfo' "$TMP/omega_blood_1"; then
    fail "5c unexpected network symbol/framework string in omega_blood Mach-O"
  fi
  pass "5b-5c full unmodified blood.cpp Mach-O arm64 deterministic (${MAC_SZ} B < 365000 B vs 667030 B ref, sha256=${SHA1}, zero network symbols)"
else
  printf 'NOTE [blood] 5 skipped: BLOOD_CPP_DIR (%s) not present on this host\n' "$BCPP_DIR"
fi

# ---------------------------------------------------------------------------
# Stage 6: Rule 24 Mutation Self-Check (15 plausible compiler mutants in $TMP)
# ---------------------------------------------------------------------------
cat > "$TMP/mut_drv.om" <<'EOF'
fn main to int
  bf_reset
  b_ac = ulong argcnt
  b_ab = new uchar 512 0
  b_wb = new uchar 4096 0
  b_mt = new uchar 4 0
  b_i = ulong 1
  while lt b_i b_ac bound 64
    b_al = argread b_i b_ab 0 511
    if le b_al 0
      b_i = add b_i 1
      continue
    end
    b_u = ulong b_al
    if and eq b_u 5 and eq get b_ab 0 45 and eq get b_ab 1 45 and eq get b_ab 2 112 and eq get b_ab 3 107 eq get b_ab 4 103
      b_i = add b_i 1
      b_al2 = argread b_i b_ab 0 511
      if gt b_al2 0
        if not bf_load_pkg_file b_ab ulong b_al2
          bf_write_err 2
          ret int get bf_st 0
        end
      end
      b_i = add b_i 1
      continue
    end
    if not bf_add_file b_ab b_u
      bf_write_err 2
      ret int get bf_st 0
    end
    b_i = add b_i 1
  end
  b_rc = bf_compile_loaded false part b_mt 0 0
  if ne b_rc 0
    bf_write_err 2
    ret int b_rc
  end
  b_hl = get bf_hlen 0
  b_off = ulong 0
  while lt b_off b_hl bound 1000000
    b_want = sub b_hl b_off
    if gt b_want 4096
      b_want = ulong 4096
    end
    b_k = ulong 0
    while lt b_k b_want bound 4096
      put b_wb b_k get bf_hdr add b_off b_k
      b_k = add b_k 1
    end
    b_w = write 1 b_wb 0 b_want
    if le b_w 0
      ret 2
    end
    b_off = add b_off ulong b_w
  end
  ret 0
end
EOF

build_mut_drv() {
  msrc="$1"
  mbin="$2"
  cat "$msrc" "$TMP/mut_drv.om" | "$OMC" > "$mbin" 2>"$TMP/mut_build.err" \
    || fail "6 mutant driver build failed: $(cat "$TMP/mut_build.err")"
  chmod +x "$mbin"
}

MUT_KILLED=0

# Does a mutant driver get semantics case $2 wrong (refusing it counts as caught)?
sem_mutant_caught() {
  "$1" "$TMP/sem/$2.blood" > "$TMP/ms.om2" 2>/dev/null || return 0
  "$OMC" < "$TMP/ms.om2" > "$TMP/ms.bin" 2>/dev/null || return 0
  chmod +x "$TMP/ms.bin"
  "$TMP/ms.bin" > "$TMP/ms.out" 2>/dev/null || return 0
  ! cmp -s "$TMP/ms.out" "$TMP/sem/$2.want"
}

# Mutant M1: Bypass .Net sealing in bf_audit_net_caps
awk '
  /^fn bf_audit_net_caps to void$/ { in_fn=1; print; next }
  in_fn && /^  if ne get bf_st 2 0$/ { print "  if true"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m1.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m1.om" && fail "6 M1 sed/awk had no effect"
build_mut_drv "$TMP/bf_m1.om" "$TMP/drv_m1"
rc_m1=0
"$TMP/drv_m1" --pkg "$TMP/pkg_nonet.blood" "$TMP/use_sys_net.blood" > "$TMP/m1.out" 2>"$TMP/m1.err" || rc_m1=$?
if grep -q "capability .Net is not granted" "$TMP/m1.err"; then fail "6 M1 mutant unexpectedly still refused .Net"; fi
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M2: Break BF_N_SLICE lowering for buf[a..b]
awk '
  /if eq ulong get bf_nk b_idx BF_N_RANGE/ && !done {
    sub(/if eq ulong get bf_nk b_idx BF_N_RANGE/, "if false")
    done=1
  }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m2.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m2.om" && fail "6 M2 awk had no effect"
build_mut_drv "$TMP/bf_m2.om" "$TMP/drv_m2"
m2_caught=0
if "$TMP/drv_m2" "$TMP/features.blood" > "$TMP/m2.om2" 2>"$TMP/m2.err"; then
  if "$OMC" < "$TMP/m2.om2" > "$TMP/m2.bin" 2>"$TMP/m2c.err"; then
    chmod +x "$TMP/m2.bin"
    if ! "$TMP/m2.bin" > "$TMP/m2.out" 2>"$TMP/m2r.err" || [ "$(cat "$TMP/m2.out")" != "$EXPECTED_FEAT" ]; then
      m2_caught=1
    fi
  else
    m2_caught=1
  fi
else
  m2_caught=1
fi
[ "$m2_caught" -eq 1 ] || fail "6 M2 (broken BF_N_SLICE) SURVIVED feature suite!"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M3: Break Base85+LZ77 payload decoding offset in br_b85_lz
awk '
  /d = sub c 35\\n/ && !done {
    sub(/d = sub c 35\\n/, "d = sub c 36\\n")
    done=1
  }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m3.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m3.om" && fail "6 M3 awk had no effect"
build_mut_drv "$TMP/bf_m3.om" "$TMP/drv_m3"
m3_caught=0
if "$TMP/drv_m3" "$TMP/features.blood" > "$TMP/m3.om2" 2>"$TMP/m3.err"; then
  if "$OMC" < "$TMP/m3.om2" > "$TMP/m3.bin" 2>"$TMP/m3c.err"; then
    chmod +x "$TMP/m3.bin"
    if ! "$TMP/m3.bin" > "$TMP/m3.out" 2>"$TMP/m3r.err" || [ "$(cat "$TMP/m3.out")" != "$EXPECTED_FEAT" ]; then
      m3_caught=1
    fi
  else
    m3_caught=1
  fi
else
  m3_caught=1
fi
[ "$m3_caught" -eq 1 ] || fail "6 M3 (broken Base85+LZ77 decode) SURVIVED feature suite!"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M4: A stored value (field, element, assignment) keeps sharing its storage with the place it came from
awk '
  /^fn bf_emit_store_nd / { in_fn=1; print; next }
  in_fn && /if bf_store_shares b_nd/ {
    print "    if false"
    in_fn=0
    next
  }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m4.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m4.om" && fail "6 M4 awk had no effect"
build_mut_drv "$TMP/bf_m4.om" "$TMP/drv_m4"
sem_mutant_caught "$TMP/drv_m4" fx_struct_alias && m4_caught=1 || m4_caught=0
[ "$m4_caught" -eq 1 ] || fail "6 M4 (stored values share storage) SURVIVED the semantics cases!"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M5: Break explicit br_w header-zero initialization invariant in br_seq_new
awk '
  /put br_w add h 1 0\\n/ && !done {
    sub(/put br_w add h 1 0\\n/, "put br_w add h 1 999999\\n")
    done=1
  }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m5.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m5.om" && fail "6 M5 awk had no effect"
build_mut_drv "$TMP/bf_m5.om" "$TMP/drv_m5"
m5_caught=0
if "$TMP/drv_m5" "$GGUF_DIR/gguf.blood" "$GGUF_DIR/gguf_kv.blood" "$TMP/gguf_harness.blood" > "$TMP/m5.om2" 2>"$TMP/m5.err"; then
  if "$OMC" < "$TMP/m5.om2" > "$TMP/m5.bin" 2>"$TMP/m5c.err"; then
    chmod +x "$TMP/m5.bin"
    if ! "$TMP/m5.bin" > "$TMP/m5.out" 2>"$TMP/m5r.err" || [ "$(cat "$TMP/m5.out")" != "gguf_ok arch=llama blocks=28 q4_0=32/18" ]; then
      m5_caught=1
    fi
  else
    m5_caught=1
  fi
else
  m5_caught=1
fi
[ "$m5_caught" -eq 1 ] || fail "6 M5 (broken br_seq_new header-init invariant) SURVIVED gguf suite!"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M6: Bypass bf_sa_stale check in bf_sa_check_use
awk '
  /^fn bf_sa_check_use / { in_fn=1; print; next }
  in_fn && /if ne get bf_sa_stale b_lv 0/ { print "  if false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m6.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m6.om" && fail "6 M6 awk had no effect"
build_mut_drv "$TMP/bf_m6.om" "$TMP/drv_m6"
rc_m6=0
"$TMP/drv_m6" "$TMP/stale_view.blood" > "$TMP/m6.out" 2>"$TMP/m6.err" || rc_m6=$?
[ "$rc_m6" -ne 61 ] || fail "6 M6 mutant unexpectedly still refused stale_view"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M7: Bypass bf_sa_moved check in bf_sa_check_use
awk '
  /^fn bf_sa_check_use / { in_fn=1; print; next }
  in_fn && /if ne get bf_sa_moved b_lv 0/ { print "  if false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m7.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m7.om" && fail "6 M7 awk had no effect"
build_mut_drv "$TMP/bf_m7.om" "$TMP/drv_m7"
rc_m7=0
"$TMP/drv_m7" "$TMP/use_after_move.blood" > "$TMP/m7.out" 2>"$TMP/m7.err" || rc_m7=$?
[ "$rc_m7" -ne 61 ] || fail "6 M7 mutant unexpectedly still refused use_after_move"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M8: Bypass bf_sa_ro check in bf_sa_mutate
awk '
  /^fn bf_sa_mutate / { in_fn=1; print; next }
  in_fn && /if ne get bf_sa_ro b_lv 0/ { print "  if false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m8.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m8.om" && fail "6 M8 awk had no effect"
build_mut_drv "$TMP/bf_m8.om" "$TMP/drv_m8"
rc_m8=0
"$TMP/drv_m8" "$TMP/ro_param_push.blood" > "$TMP/m8.out" 2>"$TMP/m8.err" || rc_m8=$?
[ "$rc_m8" -ne 61 ] || fail "6 M8 mutant unexpectedly still refused ro_param_push"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M9: Break trait impl lookup in bf_parse_impl_body
awk '
  /^fn bf_parse_impl_body / { in_fn=1; print; next }
  in_fn && /if eq b_tr 0/ { print "  if true"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m9.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m9.om" && fail "6 M9 awk had no effect"
build_mut_drv "$TMP/bf_m9.om" "$TMP/drv_m9"
rc_m9=0
"$TMP/drv_m9" "$TMP/safety_trait_ok.blood" > "$TMP/m9.out" 2>"$TMP/m9.err" || rc_m9=$?
[ "$rc_m9" -ne 0 ] || fail "6 M9 mutant unexpectedly still compiled safety_trait_ok"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M10: Ignore trait id in bf_find_trait_fn (re-introduces multi-trait collision)
awk '
  /^fn bf_find_trait_fn / { in_fn=1; print; next }
  in_fn && /and eq get bf_fn_tr b_i b_tr1 / { sub(/and eq get bf_fn_tr b_i b_tr1 /, ""); in_fn=0; print; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m10.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m10.om" && fail "6 M10 awk had no effect"
build_mut_drv "$TMP/bf_m10.om" "$TMP/drv_m10"
m10_caught=0
if "$TMP/drv_m10" "$TMP/safety_trait_ok.blood" > "$TMP/m10.om2" 2>"$TMP/m10.err"; then
  if "$OMC" < "$TMP/m10.om2" > "$TMP/m10.bin" 2>"$TMP/m10c.err"; then
    chmod +x "$TMP/m10.bin"
    if ! "$TMP/m10.bin" >/dev/null 2>&1; then
      m10_caught=1
    fi
  else
    m10_caught=1
  fi
else
  m10_caught=1
fi
[ "$m10_caught" -eq 1 ] || fail "6 M10 (multi-trait dispatch collision) SURVIVED safety_trait_ok!"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M11: Bypass same-call double-mut aliasing check in bf_sa_cf_finish
awk '
  /^fn bf_sa_cf_finish / { in_fn=1; print; next }
  in_fn && /if ne and b_f2 1 0/ { print "          if false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m11.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m11.om" && fail "6 M11 awk had no effect"
build_mut_drv "$TMP/bf_m11.om" "$TMP/drv_m11"
rc_m11=0
"$TMP/drv_m11" "$TMP/double_mut_scalar.blood" > "$TMP/m11.out" 2>"$TMP/m11.err" || rc_m11=$?
[ "$rc_m11" -ne 61 ] || fail "6 M11 mutant unexpectedly still refused double_mut_scalar"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M12: Bypass bf_sa_has_cont check in bf_sa_is_loop_exit (re-introduces A3 bug)
awk '
  /^fn bf_sa_is_loop_exit / { in_fn=1; print; next }
  in_fn && /if bf_sa_has_cont b_nd/ { print "  if false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m12.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m12.om" && fail "6 M12 awk had no effect"
build_mut_drv "$TMP/bf_m12.om" "$TMP/drv_m12"
rc_m12=0
"$TMP/drv_m12" "$TMP/a3_if_cont_then_break.blood" > "$TMP/m12.out" 2>"$TMP/m12.err" || rc_m12=$?
[ "$rc_m12" -ne 61 ] || fail "6 M12 mutant unexpectedly still refused a3_if_cont_then_break"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M13: Bypass dot-call move receiver check in bf_sa_expand_call (re-introduces D1 bug)
awk '
  /^fn bf_sa_expand_call / { in_fn=1; print; next }
  in_fn && /b_recv_mov = true/ { print "              b_recv_mov = false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m13.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m13.om" && fail "6 M13 awk had no effect"
build_mut_drv "$TMP/bf_m13.om" "$TMP/drv_m13"
rc_m13=0
"$TMP/drv_m13" "$TMP/d1_recv_move_uam.blood" > "$TMP/m13.out" 2>"$TMP/m13.err" || rc_m13=$?
[ "$rc_m13" -ne 61 ] || fail "6 M13 mutant unexpectedly still refused d1_recv_move_uam"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M14: Bypass imm+mut same-root aliasing check in bf_sa_cf_finish (re-introduces F2 bug)
awk '
  /^fn bf_sa_cf_finish / { in_fn=1; print; next }
  in_fn && /if and ne and b_f1 2 0 ne and b_f2 2 0/ { print "          if false"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m14.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m14.om" && fail "6 M14 awk had no effect"
build_mut_drv "$TMP/bf_m14.om" "$TMP/drv_m14"
rc_m14=0
"$TMP/drv_m14" "$TMP/f2_vec_imm_mut.blood" > "$TMP/m14.out" 2>"$TMP/m14.err" || rc_m14=$?
[ "$rc_m14" -ne 61 ] || fail "6 M14 mutant unexpectedly still refused f2_vec_imm_mut"
MUT_KILLED=$((MUT_KILLED + 1))

# Mutant M15: `let r = place` shares storage although r is changed later
awk '
  /^fn bf_let_share / { in_fn=1; print; next }
  in_fn && /if not bf_mutates_name/ { print "  if true"; in_fn=0; next }
  { print }
' "$ROOT/seed/omc/uni/uni_blood.om" > "$TMP/bf_m15.om"
cmp -s "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/bf_m15.om" && fail "6 M15 awk had no effect"
build_mut_drv "$TMP/bf_m15.om" "$TMP/drv_m15"
sem_mutant_caught "$TMP/drv_m15" pl_elem_str || fail "6 M15 (shared let) SURVIVED the semantics cases!"
MUT_KILLED=$((MUT_KILLED + 1))

pass "6 Rule 24 mutation self-check (${MUT_KILLED}/15 mutants caught: M1..M5 core, M6 stale-view, M7 use-after-move, M8 ro-param, M9 trait-impl, M10 multi-trait-dispatch, M11 double-mut-alias, M12 loop-cont, M13 recv-move, M14 imm-mut-alias, M15 shared-let)"

# Stage 7: every .blood target (x86, Arm, Apple, NVIDIA, AMD, Intel, SPIR-V, WebGPU) builds with this compiler
sh "$ROOT/seed/uncol/test_blood_targets.sh" "$OMC" || fail "7 .blood target checks failed"
pass "7 every .blood target builds"

printf 'BLOOD_GATE PASS checks=%d neg_controls=%d mutants_caught=%d/15\n' "$PASS_CNT" "$NEG_CNT" "$MUT_KILLED"
