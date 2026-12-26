// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Tern leaf compute kernel extracted from stencil-color (lib/color/src/{pixel,transfer}.rs).

const SRGB_DECODE_THRESH: f64 = 0.040_45;
const SRGB_ENCODE_THRESH: f64 = 0.003_130_8;
const SRGB_LINEAR_SLOPE: f64 = 12.92;

#[repr(C)]
pub struct Rgb8 {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

#[repr(C)]
pub struct Rgba8 {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub a: u8,
}

fn rgb8_from_u32(rgb: u32) -> Rgb8 {
    Rgb8 {
        r: ((rgb >> 16) & 255) as u8,
        g: ((rgb >> 8) & 255) as u8,
        b: (rgb & 255) as u8,
    }
}

fn rgb8_to_u32(c: Rgb8) -> u32 {
    ((c.r as u32) << 16) | ((c.g as u32) << 8) | (c.b as u32)
}

fn premul_channel(c: u8, a: u8) -> u8 {
    (((c as u32) * (a as u32) + 127) / 255) as u8
}

fn rgba8_premul(c: Rgba8) -> Rgba8 {
    Rgba8 {
        r: premul_channel(c.r, c.a),
        g: premul_channel(c.g, c.a),
        b: premul_channel(c.b, c.a),
        a: c.a,
    }
}

fn blend_scanline(dst: &mut [u8], src: &[u8], alpha: u8) -> u32 {
    let n = dst.len().min(src.len());
    let inv: u32 = 255 - (alpha as u32);
    let a: u32 = alpha as u32;
    let mut sum: u32 = 0;
    for i in 0..n {
        let out = (((src[i] as u32) * a + (dst[i] as u32) * inv + 127) / 255) as u8;
        dst[i] = out;
        sum = sum + (out as u32);
    }
    sum
}

fn srgb_decode_linear_leg(ch: f64) -> f64 {
    let mag = ch.abs();
    if mag <= SRGB_DECODE_THRESH {
        ch / SRGB_LINEAR_SLOPE
    } else if ch < 0.0 {
        -(SRGB_DECODE_THRESH / SRGB_LINEAR_SLOPE)
    } else {
        SRGB_DECODE_THRESH / SRGB_LINEAR_SLOPE
    }
}

fn srgb_encode_linear_leg(ch: f64) -> f64 {
    let mag = ch.abs();
    if mag <= SRGB_ENCODE_THRESH {
        ch * SRGB_LINEAR_SLOPE
    } else if ch < 0.0 {
        -(SRGB_ENCODE_THRESH * SRGB_LINEAR_SLOPE)
    } else {
        SRGB_ENCODE_THRESH * SRGB_LINEAR_SLOPE
    }
}

#[no_mangle]
pub extern "C" fn kestrel_color_rgb_roundtrip(rgb: u32) -> u32 {
    let c = rgb8_from_u32(rgb);
    rgb8_to_u32(c)
}

#[no_mangle]
pub extern "C" fn kestrel_color_premul_pack(r: u8, g: u8, b: u8, a: u8) -> u32 {
    let c = Rgba8 { r: r, g: g, b: b, a: a };
    let p = rgba8_premul(c);
    ((p.r as u32) << 24) | ((p.g as u32) << 16) | ((p.b as u32) << 8) | (p.a as u32)
}

#[no_mangle]
pub extern "C" fn kestrel_color_scanline_sum(alpha: u8) -> u32 {
    let mut dst: [u8; 8] = [10, 20, 40, 80, 120, 160, 200, 240];
    let src: [u8; 8] = [250, 210, 170, 130, 90, 50, 30, 10];
    blend_scanline(&mut dst, &src, alpha)
}

#[no_mangle]
pub extern "C" fn kestrel_color_srgb_low_x1e6(milli: i32) -> i64 {
    let ch = (milli as f64) / 1000.0;
    let lin = srgb_decode_linear_leg(ch);
    let rt = srgb_encode_linear_leg(lin);
    (rt * 1000000.0) as i64
}

#[no_mangle]
pub extern "C" fn kestrel_color_checksum() -> u64 {
    let r1 = kestrel_color_rgb_roundtrip(0x0012_ab34) as u64;
    let r2 = kestrel_color_premul_pack(200, 100, 50, 128) as u64;
    let r3 = kestrel_color_scanline_sum(96) as u64;
    let r4 = kestrel_color_srgb_low_x1e6(-25) as u64;
    let r5 = kestrel_color_srgb_low_x1e6(35) as u64;
    (r1 << 32) ^ r2 ^ (r3 << 16) ^ r4 ^ (r5 << 7)
}
