// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Tern leaf compute kernel extracted from stencil-math (lib/math/src/{vec2,rect}.rs).

const MATH_SCALE: f64 = 1000.0;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Vec2 {
    pub x: f32,
    pub y: f32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct RectI16 {
    pub x: i16,
    pub y: i16,
    pub w: i16,
    pub h: i16,
}

fn vec2_dot(a: Vec2, b: Vec2) -> f32 {
    a.x * b.x + a.y * b.y
}

fn vec2_perp_dot(a: Vec2, b: Vec2) -> f32 {
    a.x * b.y - a.y * b.x
}

fn vec2_perp(v: Vec2) -> Vec2 {
    Vec2 { x: -v.y, y: v.x }
}

fn clamp_f64(v: f64, lo: f64, hi: f64) -> f64 {
    v.clamp(lo, hi)
}

fn lerp_f64(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

fn rect_contains(r: RectI16, px: i16, py: i16) -> bool {
    px >= r.x && px < (r.x + r.w) && py >= r.y && py < (r.y + r.h)
}

fn batch_dot_f64(xs: &[f64], ys: &[f64]) -> f64 {
    let n = xs.len().min(ys.len());
    let mut acc: f64 = 0.0;
    for i in 0..n {
        acc = acc + xs[i] * ys[i];
    }
    acc
}

#[no_mangle]
pub extern "C" fn kestrel_math_perp_dot_x100(ax: i32, ay: i32, bx: i32, by: i32) -> i32 {
    let a = Vec2 { x: (ax as f32) / 10.0f32, y: (ay as f32) / 10.0f32 };
    let b = Vec2 { x: (bx as f32) / 10.0f32, y: (by as f32) / 10.0f32 };
    let p = vec2_perp(a);
    let d = vec2_dot(p, b) + vec2_perp_dot(a, b);
    (d * 100.0f32) as i32
}

#[no_mangle]
pub extern "C" fn kestrel_math_batch_dot_x1000() -> i64 {
    let xs: [f64; 4] = [1.5, -2.25, 3.75, 4.5];
    let ys: [f64; 4] = [2.0, 4.0, -1.0, 0.5];
    let d = batch_dot_f64(&xs, &ys);
    let c = clamp_f64(lerp_f64(-10.0, 20.0, 0.35), -5.0, 5.0);
    ((d + c) * MATH_SCALE) as i64
}

#[no_mangle]
pub extern "C" fn kestrel_math_checksum() -> u64 {
    let r = RectI16 { x: 10, y: 20, w: 50, h: 40 };
    let mut hits: u64 = 0;
    if rect_contains(r, 10, 20) {
        hits = hits | 1;
    }
    if rect_contains(r, 59, 59) {
        hits = hits | 2;
    }
    if rect_contains(r, 60, 59) {
        hits = hits | 4;
    }
    if rect_contains(r, 9, 20) {
        hits = hits | 8;
    }
    let p = kestrel_math_perp_dot_x100(35, -12, 24, 41) as u64;
    let b = kestrel_math_batch_dot_x1000() as u64;
    (p << 32) ^ b ^ (hits << 8)
}
