#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Focused test for uni_blood.om non-Metal (a64linux / x86linux) GPU bridge slice
# and preservation of the a64macos Metal splice branch.
set -eu

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OMC="${OMC:-$ROOT/seed/out/omc}"
[ -x "$OMC" ] || { echo "FAIL [blood-gpu] missing omc at $OMC" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass() { printf 'PASS [blood-gpu] %s\n' "$1"; }
fail() { printf 'FAIL [blood-gpu] %s\n' "$1" >&2; exit 1; }

# Build a minimal pure-OM-2 driver around uni_blood.om for both non-Metal and Metal-selection checks
cat > "$TMP/drv_nonmac.om" <<'EOF'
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
    if not bf_add_file b_ab ulong b_al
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

cat > "$TMP/drv_mac.om" <<'EOF'
text fake_metal "note FAKE_METAL_SPLICE_SENTINEL\n"
fn main to int
  bf_reset
  b_ab = new uchar 512 0
  b_wb = new uchar 4096 0
  b_al = argread 1 b_ab 0 511
  if le b_al 0
    ret 2
  end
  if not bf_add_file b_ab ulong b_al
    bf_write_err 2
    ret int get bf_st 0
  end
  b_rc = bf_compile_loaded true fake_metal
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

# Build a Blood test program exercising the GpuSys bc_* bridge contract
cat > "$TMP/gpu_probe.blood" <<'EOF'
namespace gp

extern service GpuSys {
  fn bc_last_error(mut buf: Vec<u8>) -> u64
  fn bc_device_open(mut dev: u64, mut q: u64) -> i32
  fn bc_device_info(dev: u64, what: u32) -> u64
  fn bc_buffer_new(dev: u64, blen: u64, mut buf: u64) -> i32
  fn bc_disk_free(path: str, mut bytes: u64) -> i32
  fn bc_pipeline_info(pipe: u64, what: u32) -> u64
  fn bc_release(handle: u64) -> void
}

pub fn main() -> i32 {
  let err: Vec<u8> = Vec.filled(128u64, 0u8)
  let n0 = GpuSys.bc_last_error(mut err)
  if n0 != 0u64 {
    return 10i32
  }

  let pg = GpuSys.bc_device_info(0u64, 5u32)
  if pg != 4096u64 {
    return 11i32
  }

  let d0 = GpuSys.bc_device_info(0u64, 0u32)
  if d0 != 0u64 {
    return 12i32
  }

  let dev: u64 = 99u64
  let q: u64 = 99u64
  let rc_open = GpuSys.bc_device_open(mut dev, mut q)
  if rc_open != -1i32 {
    return 13i32
  }
  if dev != 99u64 || q != 99u64 {
    return 14i32
  }

  let n1 = GpuSys.bc_last_error(mut err)
  if n1 == 0u64 {
    return 15i32
  }

  let short_err: Vec<u8> = Vec.filled(10u64, 0u8)
  let n_short = GpuSys.bc_last_error(mut short_err)
  if n_short != 10u64 {
    return 16i32
  }

  let empty_err: Vec<u8> = []
  let n_empty = GpuSys.bc_last_error(mut empty_err)
  if n_empty != 0u64 {
    return 17i32
  }

  let buf: u64 = 0u64
  if GpuSys.bc_buffer_new(0u64, 64u64, mut buf) != -1i32 {
    return 18i32
  }
  let free_b: u64 = 0u64
  if GpuSys.bc_disk_free("/tmp", mut free_b) != -1i32 {
    return 19i32
  }
  if GpuSys.bc_pipeline_info(0u64, 0u32) != 0u64 {
    return 20i32
  }
  GpuSys.bc_release(0u64)

  let n2 = GpuSys.bc_last_error(mut err)
  if n2 == 0u64 {
    return 21i32
  }
  // Confirm error message starts with "bc_disk_free" (b=98, c=99, _=95, d=100, i=105, s=115, k=107)
  if err[0u64] != 98u8 || err[1u64] != 99u8 || err[2u64] != 95u8 || err[3u64] != 100u8 {
    return 22i32
  }
  if err[4u64] != 105u8 || err[5u64] != 115u8 || err[6u64] != 107u8 {
    return 23i32
  }
  return 0i32
}
EOF

# 1. Compile drivers
cat "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/drv_nonmac.om" | "$OMC" --out "$TMP/bf_nonmac" 2>"$TMP/nonmac_b.err" \
  || fail "1a nonmac driver build failed: $(cat "$TMP/nonmac_b.err")"
chmod +x "$TMP/bf_nonmac"

cat "$ROOT/seed/omc/uni/uni_blood.om" "$TMP/drv_mac.om" | "$OMC" --out "$TMP/bf_mac" 2>"$TMP/mac_b.err" \
  || fail "1b mac driver build failed: $(cat "$TMP/mac_b.err")"
chmod +x "$TMP/bf_mac"
pass "1 drivers compiled with seed/out/omc"

# 2. Emit OM-2 for non-Metal and verify stub header + error helper emitted
"$TMP/bf_nonmac" "$TMP/gpu_probe.blood" > "$TMP/gpu_nonmac.om2" 2>"$TMP/nonmac_e.err" \
  || fail "2a nonmac emit failed: $(cat "$TMP/nonmac_e.err")"
grep -q '^global br_bc_err uchar 128$' "$TMP/gpu_nonmac.om2" || fail "2a missing br_bc_err global"
grep -q '^fn br_bc_set_err ' "$TMP/gpu_nonmac.om2" || fail "2a missing br_bc_set_err"
pass "2 non-Metal OM-2 emitted ($(wc -l < "$TMP/gpu_nonmac.om2") lines)"

# 3. Verify Metal branch still splices Metal + bf_cg_bc_mac (NOT stub header)
"$TMP/bf_mac" "$TMP/gpu_probe.blood" > "$TMP/gpu_mac.om2" 2>"$TMP/mac_e.err" \
  || fail "3a mac emit failed: $(cat "$TMP/mac_e.err")"
grep -q 'FAKE_METAL_SPLICE_SENTINEL' "$TMP/gpu_mac.om2" || fail "3a missing Metal splice"
if grep -q '^global br_bc_err uchar 128$' "$TMP/gpu_mac.om2"; then
  fail "3a stub header leaked into Metal emit"
fi
pass "3 a64macos Metal branch preserved (zero stub leak)"

# 4. Native PHYSICAL execution on a64linux
{ printf 'target a64linux\n'; cat "$TMP/gpu_nonmac.om2"; } | "$OMC" --out "$TMP/probe_a64" 2>"$TMP/a64_b.err" \
  || fail "4a a64linux probe compile failed: $(cat "$TMP/a64_b.err")"
chmod +x "$TMP/probe_a64"
"$TMP/probe_a64" || fail "4b a64linux probe exited $?"
pass "4 PHYSICAL a64linux probe passed (rc=0)"

# 5. EMULATED execution on x86linux via qemu-x86_64
if command -v qemu-x86_64 >/dev/null 2>&1; then
  { printf 'target x86linux\n'; cat "$TMP/gpu_nonmac.om2"; } | "$OMC" --out "$TMP/probe_x86" 2>"$TMP/x86_b.err" \
    || fail "5a x86linux probe compile failed: $(cat "$TMP/x86_b.err")"
  chmod +x "$TMP/probe_x86"
  qemu-x86_64 "$TMP/probe_x86" || fail "5b EMULATED x86linux probe exited $?"
  pass "5 EMULATED x86linux probe passed (rc=0 under qemu-x86_64)"
else
  printf 'NOTE [blood-gpu] 5 skipped: qemu-x86_64 not installed\n'
fi

pass "ALL CHECKS PASSED"
