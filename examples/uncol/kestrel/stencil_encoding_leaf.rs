// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Tern leaf compute kernel extracted from stencil-encoding (lib/encoding/src/hex.rs).

const HEX_INVALID: u32 = 255;

fn hex_nibble(b: u8) -> u32 {
    match b {
        b'0'..=b'9' => (b - b'0') as u32,
        b'a'..=b'f' => (b - b'a' + 10) as u32,
        b'A'..=b'F' => (b - b'A' + 10) as u32,
        _ => HEX_INVALID,
    }
}

fn hex_encode_nibble(v: u8, upper: bool) -> u8 {
    match v {
        0..=9 => b'0' + v,
        10..=15 if upper => b'A' + (v - 10),
        10..=15 => b'a' + (v - 10),
        _ => b'?',
    }
}

fn hex_decode_into(src: &[u8], out: &mut [u8]) -> i32 {
    let n = src.len();
    if (n & 1) != 0 {
        return -1;
    }
    let half = n / 2;
    if out.len() < half {
        return -2;
    }
    for i in 0..half {
        let hi = hex_nibble(src[i * 2]);
        let lo = hex_nibble(src[i * 2 + 1]);
        if hi == HEX_INVALID || lo == HEX_INVALID {
            return -3;
        }
        out[i] = ((hi << 4) | lo) as u8;
    }
    half as i32
}

fn hex_encode_into(src: &[u8], out: &mut [u8], upper: bool) -> i32 {
    let n = src.len();
    if out.len() < n * 2 {
        return -1;
    }
    for i in 0..n {
        let b = src[i];
        out[i * 2] = hex_encode_nibble((b >> 4) & 15, upper);
        out[i * 2 + 1] = hex_encode_nibble(b & 15, upper);
    }
    (n * 2) as i32
}

fn utf8_count_codepoints(bytes: &[u8]) -> u32 {
    let mut cnt: u32 = 0;
    for i in 0..bytes.len() {
        if (bytes[i] & 0xc0) != 0x80 {
            cnt = cnt + 1;
        }
    }
    cnt
}

#[no_mangle]
pub extern "C" fn kestrel_encoding_hex_nibble(b: u8) -> u32 {
    hex_nibble(b)
}

#[no_mangle]
pub extern "C" fn kestrel_encoding_checksum() -> u64 {
    let hex_in = b"deadBEEF01234567";
    let mut dec: [u8; 8] = [0; 8];
    let mut enc: [u8; 16] = [0; 16];
    let rc1 = hex_decode_into(hex_in, &mut dec);
    let rc2 = hex_encode_into(&dec, &mut enc, true);
    let bad_odd = b"abc";
    let bad_chr = b"zz";
    let rc3 = hex_decode_into(bad_odd, &mut dec);
    let rc4 = hex_decode_into(bad_chr, &mut dec);
    let utf8_sample: [u8; 8] = [0x41, 0xc3, 0xa9, 0xe2, 0x82, 0xac, 0x21, 0x0a];
    let cps = utf8_count_codepoints(&utf8_sample) as u64;
    let mut acc: u64 = 0;
    for i in 0..8 {
        acc = (acc << 8) | (dec[i] as u64);
    }
    let mut esum: u64 = 0;
    for i in 0..16 {
        esum = esum * 31 + (enc[i] as u64);
    }
    acc ^ esum ^ (cps << 40) ^ ((rc1 as u64) << 32) ^ ((rc2 as u64) << 24) ^ ((rc3 as u64) & 255) ^ (((rc4 as u64) & 255) << 8)
}
