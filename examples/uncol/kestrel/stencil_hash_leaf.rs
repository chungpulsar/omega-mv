// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Tern leaf compute kernel extracted from stencil-hash (lib/hash/src/lib.rs).
// Pure Rust leaf subset: const, #[repr(C)] struct, &[u8] slices, for..len, wrapping_mul, match.

const FNV32_OFFSET: u32 = 0x811c_9dc5;
const FNV32_PRIME: u32 = 0x0100_0193;
const FNV64_OFFSET: u64 = 0xcbf2_9ce4_8422_2325;
const FNV64_PRIME: u64 = 0x0000_0100_0000_01b3;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Fnv32 {
    pub state: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Fnv64 {
    pub state: u64,
}

fn fnv32_write(st: Fnv32, bytes: &[u8]) -> Fnv32 {
    let mut h: u32 = st.state;
    for i in 0..bytes.len() {
        h = (h ^ (bytes[i] as u32)).wrapping_mul(FNV32_PRIME);
    }
    Fnv32 { state: h }
}

fn fnv64_write(st: Fnv64, bytes: &[u8]) -> Fnv64 {
    let mut h: u64 = st.state;
    for i in 0..bytes.len() {
        h = (h ^ (bytes[i] as u64)).wrapping_mul(FNV64_PRIME);
    }
    Fnv64 { state: h }
}

fn fnv1a_32(bytes: &[u8]) -> u32 {
    let s0 = Fnv32 { state: FNV32_OFFSET };
    let s1 = fnv32_write(s0, bytes);
    s1.state
}

fn fnv1a_64(bytes: &[u8]) -> u64 {
    let s0 = Fnv64 { state: FNV64_OFFSET };
    let s1 = fnv64_write(s0, bytes);
    s1.state
}

fn fnv32_chunked(p1: &[u8], p2: &[u8]) -> u32 {
    let s0 = Fnv32 { state: FNV32_OFFSET };
    let s1 = fnv32_write(s0, p1);
    let s2 = fnv32_write(s1, p2);
    s2.state
}

fn fnv64_chunked(p1: &[u8], p2: &[u8]) -> u64 {
    let s0 = Fnv64 { state: FNV64_OFFSET };
    let s1 = fnv64_write(s0, p1);
    let s2 = fnv64_write(s1, p2);
    s2.state
}

#[no_mangle]
pub extern "C" fn kestrel_hash_fnv32_vec(which: u32) -> u32 {
    let a = b"a";
    let fb = b"foobar";
    let p1 = b"foo";
    let p2 = b"bar";
    match which {
        0 => FNV32_OFFSET,
        1 => fnv1a_32(a),
        2 => fnv1a_32(fb),
        3 => fnv32_chunked(p1, p2),
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn kestrel_hash_fnv64_vec(which: u32) -> u64 {
    let a = b"a";
    let fb = b"foobar";
    let p1 = b"foo";
    let p2 = b"bar";
    match which {
        0 => FNV64_OFFSET,
        1 => fnv1a_64(a),
        2 => fnv1a_64(fb),
        3 => fnv64_chunked(p1, p2),
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn kestrel_hash_checksum() -> u64 {
    let h32_a = kestrel_hash_fnv32_vec(1) as u64;
    let h32_fb = kestrel_hash_fnv32_vec(2) as u64;
    let h32_ch = kestrel_hash_fnv32_vec(3) as u64;
    let h64_a = kestrel_hash_fnv64_vec(1);
    let h64_fb = kestrel_hash_fnv64_vec(2);
    let h64_ch = kestrel_hash_fnv64_vec(3);
    let mut eq_flag: u64 = 0;
    if h32_fb == h32_ch && h64_fb == h64_ch {
        eq_flag = 1;
    }
    ((h32_a << 32) | h32_fb) ^ h64_a ^ h64_fb ^ eq_flag
}
