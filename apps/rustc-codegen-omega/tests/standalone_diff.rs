// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Standalone differential parity stress suite for rustc_codegen_omega vs LLVM:
// exercises u128 arithmetic, niches/enums, floats, checked overflow, bitops,
// LL/SC atomics, dyn Trait vtable dispatch + Arc<dyn> upcasting + TypeId/Any,
// thread_local! TLSIE, real AArch64 NEON/AdvSIMD + CRC32 + SHA256, closures
// mutating address-taken bools, 5-byte Result locals, Vec/String, and .data.rel.ro.

use std::any::Any;
use std::convert::TryInto;
use std::cell::Cell;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

static TABLE: &[&str] = &["omega", "kestrel", "aarch64", "pure-om2"];

thread_local! {
    static TLS_ACC: Cell<u64> = const { Cell::new(0x1234_5678_9abc_def0) };
}

trait Eval {
    fn score(&self, bias: i64) -> i64;
}

trait SubEval: Eval {
    fn tag(&self) -> i64;
}

struct Linear {
    slope: i64,
    intercept: i64,
}

impl Eval for Linear {
    fn score(&self, bias: i64) -> i64 {
        self.slope * 7 + self.intercept + bias
    }
}

impl SubEval for Linear {
    fn tag(&self) -> i64 {
        42
    }
}

struct Quad(i64);

impl Eval for Quad {
    fn score(&self, bias: i64) -> i64 {
        self.0 * self.0 + bias
    }
}

fn fnv1a_128(bytes: &[u8]) -> u128 {
    let mut h: u128 = 0x6c62272e07bb014262b821756295c58d;
    for &b in bytes {
        h ^= b as u128;
        h = h.wrapping_mul(0x0000000001000000000000000000013b);
    }
    h
}

fn bitop_mix(x: u16, y: u64) -> u64 {
    let tz: u32 = x.trailing_zeros();
    let lz: u32 = x.leading_zeros();
    let ones: u32 = y.count_ones();
    let sw: u64 = y.swap_bytes();
    let rl: u64 = y.rotate_left(13);
    let rr: u64 = y.rotate_right(7);
    (tz as u64)
        .wrapping_add((lz as u64) << 8)
        .wrapping_add((ones as u64) << 16)
        ^ sw
        ^ rl
        ^ rr
}

#[cfg(target_arch = "aarch64")]
#[inline(never)]
fn neon_crypto_crc_mix() -> (u32, u64, u32, u32) {
    use std::arch::aarch64::*;
    unsafe {
        let a = vld1q_f32([1.25f32, -2.5, 3.75, 4.0].as_ptr());
        let b = vld1q_f32([0.5f32, 4.0, -1.25, 2.5].as_ptr());
        let c = vld1q_f32([10.0f32, 20.0, 30.0, 40.0].as_ptr());
        let sum = vaddq_f32(a, b);
        let fma = vfmaq_f32(c, sum, b);
        let mut out_f = [0.0f32; 4];
        vst1q_f32(out_f.as_mut_ptr(), fma);
        let f_hash = out_f[0].to_bits()
            ^ out_f[1].to_bits().rotate_left(7)
            ^ out_f[2].to_bits().rotate_left(13)
            ^ out_f[3].to_bits().rotate_left(19);

        let m = vld1q_u8([0xf0, 0x0f, 0xaa, 0x55, 0xff, 0x00, 0xcc, 0x33, 0x81, 0x7e, 0x18, 0xe7, 0x5a, 0xa5, 0x01, 0xfe].as_ptr());
        let u1 = vld1q_u8([1, 9, 3, 7, 5, 11, 13, 2, 17, 4, 23, 6, 29, 8, 31, 10].as_ptr());
        let u2 = vld1q_u8([8, 2, 6, 4, 10, 1, 12, 14, 3, 18, 5, 24, 7, 30, 9, 32].as_ptr());
        let sel = vbslq_u8(m, u1, u2);
        let pmax = vpmaxq_u8(sel, u1);
        let mut out_b = [0u8; 16];
        vst1q_u8(out_b.as_mut_ptr(), pmax);
        let mut b_hash: u64 = 0;
        for (i, &v) in out_b.iter().enumerate() {
            b_hash ^= (v as u64).wrapping_shl(((i * 5) % 56) as u32);
        }

        let crc = crc_helper(0x1234_5678, 0xdead_beef_cafe_babe);
        let sha = sha_helper();
        (f_hash, b_hash, crc, sha)
    }
}

#[cfg(target_arch = "aarch64")]
#[target_feature(enable = "crc")]
#[inline(never)]
unsafe fn crc_helper(seed: u32, data: u64) -> u32 {
    use std::arch::aarch64::*;
    let c1 = __crc32w(seed, data as u32);
    __crc32d(c1, data ^ 0x55aa_55aa_55aa_55aa)
}

#[cfg(target_arch = "aarch64")]
#[target_feature(enable = "sha2")]
#[inline(never)]
unsafe fn sha_helper() -> u32 {
    use std::arch::aarch64::*;
    let s0 = vld1q_u32([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a].as_ptr());
    let s1 = vld1q_u32([0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19].as_ptr());
    let wk = vld1q_u32([0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5].as_ptr());
    let r = vsha256hq_u32(s0, s1, wk);
    let mut out = [0u32; 4];
    vst1q_u32(out.as_mut_ptr(), r);
    out[0] ^ out[1] ^ out[2] ^ out[3]
}

#[inline(never)]
fn run_closure_flag<F: FnOnce()>(f: F) {
    f();
}

#[inline(never)]
fn small_result_stack_check(slice: &[u8]) -> (u64, u32) {
    let guard_a: u64 = 0x1122_3344_5566_7788;
    let r: Result<[u8; 4], _> = slice.try_into();
    let guard_b: u64 = 0x8877_6655_4433_2211;
    let v = match r {
        Ok(arr) => u32::from_le_bytes(arr),
        Err(_) => 0,
    };
    (guard_a ^ guard_b, v)
}

fn main() {
    // 1. 128-bit arithmetic + .data.rel.ro slice table
    let mut acc128: u128 = 0;
    for s in TABLE {
        acc128 ^= fnv1a_128(s.as_bytes());
    }
    // 2. Checked overflow (add, sub, mul)
    let (ov_a, fa) = u64::MAX.overflowing_add(5);
    let (ov_s, fs) = 3u64.overflowing_sub(10);
    let (ov_m, fm) = (1i64 << 60).overflowing_mul(16);
    // 3. Bitops (especially u16 -> u32 cttz/ctlz zero-extension)
    let bm = bitop_mix(0x0080, 0x0123_4567_89ab_cdef) ^ bitop_mix(0, 0xdead_beef_cafe_babe);
    // 4. Floating point (f32 + f64 + casts)
    let fsum: f64 = (1.5f64 + 2.25f64) * 4.0f64 - (9.0f64.sqrt());
    let f32bits: u32 = (3.5f32 / 0.5f32 + (-1.25f32).abs()).to_bits();
    // 5. LL/SC atomics (load, store, fetch_add, fetch_xor, compare_exchange)
    let atom = AtomicU64::new(100);
    let prev1 = atom.fetch_add(23, Ordering::SeqCst);
    let prev2 = atom.fetch_xor(0x0f, Ordering::AcqRel);
    let cas_ok = atom.compare_exchange(123 ^ 0x0f, 999, Ordering::SeqCst, Ordering::Acquire);
    let cas_bad = atom.compare_exchange(42, 777, Ordering::SeqCst, Ordering::Acquire);
    let final_atom = atom.load(Ordering::Acquire);
    // 6. Dynamic dispatch: &dyn, Box<dyn>, Arc<dyn SubEval> -> Arc<dyn Eval> upcast, TypeId/Any
    let e1 = Linear { slope: 5, intercept: -3 };
    let e2 = Quad(9);
    let evals: [&dyn Eval; 2] = [&e1, &e2];
    let dsum: i64 = evals.iter().map(|e| e.score(4)).sum();
    let boxed: Box<dyn Eval> = Box::new(Quad(6));
    let bscore = boxed.score(2);
    drop(boxed);
    let sub_arc: Arc<dyn SubEval> = Arc::new(Linear { slope: 3, intercept: 1 });
    let sub_tag = sub_arc.tag();
    let up_arc: Arc<dyn Eval> = sub_arc;
    let upscore = up_arc.score(5);
    let any_box: Box<dyn Any> = Box::new(0xfeed_face_u32);
    let any_val = any_box.downcast_ref::<u32>().copied().unwrap_or(0);
    // 7. Niche Option/Result + Vec + String + sorting
    let mut words: Vec<String> = TABLE.iter().map(|s| format!("{}:{}", s, s.len())).collect();
    words.sort();
    let joined = words.join(",");
    // 8. Real AArch64 NEON + CRC32 + SHA256
    #[cfg(target_arch = "aarch64")]
    let (nf, nb, ncrc, nsha) = neon_crypto_crc_mix();
    #[cfg(not(target_arch = "aarch64"))]
    let (nf, nb, ncrc, nsha) = (0u32, 0u64, 0u32, 0u32);
    // 9. TLS (thread_local! via TLSIE)
    let tls_before = TLS_ACC.with(|c| c.get());
    TLS_ACC.with(|c| c.set(tls_before.wrapping_add(0x42)));
    let tls_after = TLS_ACC.with(|c| c.get());
    // 10. Address-taken mutable bool mutated in closure (guard against const-fold bug)
    let mut handled = false;
    run_closure_flag(|| {
        handled = true;
    });
    assert!(handled, "closure mutation lost");
    // 11. 5-byte Result<[u8; 4], _> local stack-slot alignment check
    let (sguard, sval) = small_result_stack_check(&[0x78, 0x56, 0x34, 0x12]);

    println!(
        "h128={:032x} ov=({},{},{},{},{},{}) bm={:016x} f=({:.3},{:08x}) atom=({},{},{:?},{:?},{}) dyn=({},{},{},{},{:08x}) neon=({:08x},{:016x},{:08x},{:08x}) tls=({:016x},{:016x}) cl={} stk=({:016x},{:08x}) words={}",
        acc128, ov_a, fa, ov_s, fs, ov_m, fm, bm, fsum, f32bits, prev1, prev2, cas_ok, cas_bad, final_atom,
        dsum, bscore, sub_tag, upscore, any_val, nf, nb, ncrc, nsha, tls_before, tls_after, handled, sguard, sval, joined
    );
}
