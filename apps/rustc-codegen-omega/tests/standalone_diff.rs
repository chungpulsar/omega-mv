// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Standalone differential parity stress suite for rustc_codegen_omega vs LLVM:
// exercises u128 arithmetic, niches/enums, floats, checked overflow, bitops,
// LL/SC atomics, dyn Trait vtable dispatch, closures, Vec/String, and .data.rel.ro.

use std::sync::atomic::{AtomicU64, Ordering};

static TABLE: &[&str] = &["omega", "kestrel", "aarch64", "pure-om2"];

trait Eval {
    fn score(&self, bias: i64) -> i64;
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
    // 6. Dynamic dispatch (vtable unsize coercion)
    let e1 = Linear { slope: 5, intercept: -3 };
    let e2 = Quad(9);
    let evals: [&dyn Eval; 2] = [&e1, &e2];
    let dsum: i64 = evals.iter().map(|e| e.score(4)).sum();
    // 7. Niche Option/Result + Vec + String + sorting
    let mut words: Vec<String> = TABLE.iter().map(|s| format!("{}:{}", s, s.len())).collect();
    words.sort();
    let joined = words.join(",");

    println!(
        "h128={:032x} ov=({},{},{},{},{},{}) bm={:016x} f=({:.3},{:08x}) atom=({},{},{:?},{:?},{}) dyn={} words={}",
        acc128, ov_a, fa, ov_s, fs, ov_m, fm, bm, fsum, f32bits, prev1, prev2, cas_ok, cas_bad, final_atom, dsum, joined
    );
}
