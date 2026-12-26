// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Lowers Rust std::simd (simd_*) and AArch64 NEON LLVM intrinsics into real
// Pure-OM-2 AArch64 AdvSIMD / NEON ORCG01 ops (opcodes 70/71) with exact
// split-vector (256-bit -> 2x128-bit) and scalar fallback for exotic shapes.

use rustc_abi::{BackendRepr, Primitive};
use rustc_middle::mir;
use rustc_middle::ty::layout::TyAndLayout;
use rustc_middle::ty::{self, GenericArgs};
use rustc_span::Spanned;

use crate::mir_lower::{FnLowerCx, int_width_signed};
use crate::omir::{OmirAbi, OmirModule, SK_EXTERN, SL_GLOBAL};

/// Returns (lane_count, elem_bytes, is_signed, is_float) for a SIMD vector layout.
pub fn simd_shape<'tcx>(cx: &FnLowerCx<'_, 'tcx>, layout: TyAndLayout<'tcx>) -> (usize, u8, u8, bool) {
    if layout.ty.is_simd() {
        let (count, elem_ty) = layout.ty.simd_size_and_type(cx.tcx);
        let ely = cx.layout_of(elem_ty);
        let ew = (ely.size.bytes() as u8).max(1);
        let is_fp = elem_ty.is_floating_point();
        let sgn = if matches!(elem_ty.kind(), ty::Int(_)) { 1 } else { 0 };
        return (count as usize, ew, sgn, is_fp);
    }
    match layout.backend_repr {
        BackendRepr::SimdVector { element, count } => {
            let (ew, sgn, is_fp) = match element.primitive() {
                Primitive::Int(i, s) => (i.size().bytes() as u8, if s.is_signed() { 1 } else { 0 }, false),
                Primitive::Float(f) => (f.size().bytes() as u8, 0, true),
                Primitive::Pointer(_) => (8, 0, false),
                Primitive::Bool => (1, 0, false),
            };
            (count.as_u64() as usize, ew, sgn, is_fp)
        }
        _ => {
            let sz = layout.size.bytes() as usize;
            (sz, 1, 0, false)
        }
    }
}

/// Maps (lane_count, elem_bytes) to ORCG01 NEON shape code if natively 64-bit or 128-bit:
/// 0=.2S, 1=.4S, 2=.2D, 3=.8B, 4=.16B, 5=.4H, 6=.8H.
fn neon_shape(n: usize, ew: u8) -> Option<u8> {
    match (n, ew) {
        (2, 4) => Some(0),
        (4, 4) => Some(1),
        (2, 8) => Some(2),
        (8, 1) => Some(3),
        (16, 1) => Some(4),
        (4, 2) => Some(5),
        (8, 2) => Some(6),
        _ => None,
    }
}

/// Emits a real AArch64 NEON binary/unary op on 64-bit, 128-bit, or 256-bit (2x128-bit split) vectors.
fn try_emit_neon_bin<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    out_s: u32,
    lhs: u32,
    rhs: u32,
    sub: u8,
    n: usize,
    ew: u8,
) -> bool {
    if let Some(sh) = neon_shape(n, ew) {
        cx.cur_bb().neon_bin(out_s, lhs, rhs, sub, sh);
        return true;
    }
    let total = n * (ew as usize);
    if total == 32 {
        if let Some(sh) = neon_shape(n / 2, ew) {
            let l0 = cx.func.add_local(16, 16);
            let l1 = cx.func.add_local(16, 16);
            let r0 = cx.func.add_local(16, 16);
            let r1 = cx.func.add_local(16, 16);
            let o0 = cx.func.add_local(16, 16);
            let o1 = cx.func.add_local(16, 16);
            cx.cur_bb().copy_slot(l0, 0, lhs, 0, 16);
            cx.cur_bb().copy_slot(l1, 0, lhs, 16, 16);
            cx.cur_bb().copy_slot(r0, 0, rhs, 0, 16);
            cx.cur_bb().copy_slot(r1, 0, rhs, 16, 16);
            cx.cur_bb().neon_bin(o0, l0, r0, sub, sh);
            cx.cur_bb().neon_bin(o1, l1, r1, sub, sh);
            cx.cur_bb().copy_slot(out_s, 0, o0, 0, 16);
            cx.cur_bb().copy_slot(out_s, 16, o1, 0, 16);
            return true;
        }
    }
    false
}

fn try_emit_neon_tern<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    out_s: u32,
    a: u32,
    b: u32,
    c: u32,
    sub: u8,
    n: usize,
    ew: u8,
) -> bool {
    if let Some(sh) = neon_shape(n, ew) {
        cx.cur_bb().neon_tern(out_s, a, b, c, sub, sh);
        return true;
    }
    let total = n * (ew as usize);
    if total == 32 {
        if let Some(sh) = neon_shape(n / 2, ew) {
            let a0 = cx.func.add_local(16, 16);
            let a1 = cx.func.add_local(16, 16);
            let b0 = cx.func.add_local(16, 16);
            let b1 = cx.func.add_local(16, 16);
            let c0 = cx.func.add_local(16, 16);
            let c1 = cx.func.add_local(16, 16);
            let o0 = cx.func.add_local(16, 16);
            let o1 = cx.func.add_local(16, 16);
            cx.cur_bb().copy_slot(a0, 0, a, 0, 16);
            cx.cur_bb().copy_slot(a1, 0, a, 16, 16);
            cx.cur_bb().copy_slot(b0, 0, b, 0, 16);
            cx.cur_bb().copy_slot(b1, 0, b, 16, 16);
            cx.cur_bb().copy_slot(c0, 0, c, 0, 16);
            cx.cur_bb().copy_slot(c1, 0, c, 16, 16);
            cx.cur_bb().neon_tern(o0, a0, b0, c0, sub, sh);
            cx.cur_bb().neon_tern(o1, a1, b1, c1, sub, sh);
            cx.cur_bb().copy_slot(out_s, 0, o0, 0, 16);
            cx.cur_bb().copy_slot(out_s, 16, o1, 0, 16);
            return true;
        }
    }
    false
}

fn eval_const_u64<'tcx>(cx: &FnLowerCx<'_, 'tcx>, op: &mir::Operand<'tcx>) -> Option<u64> {
    if let mir::Operand::Constant(c) = op {
        let mc = cx.monomorphize(c.const_);
        return mc.try_eval_bits(cx.tcx, cx.typing_env).map(|v| v as u64);
    }
    None
}

fn emit_scalar_cmp_lanes<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    out_s: u32,
    lhs: u32,
    rhs: u32,
    pred: u8,
    n: usize,
    ew: u8,
    sgn: u8,
    is_fp: bool,
    dw: u8,
) {
    let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
    let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
    let c = cx.func.add_local(1, 1);
    let m1 = cx.func.add_local(dw as u32, (dw as u32).min(8));
    let z = cx.func.add_local(dw as u32, (dw as u32).min(8));
    let lane_out = cx.func.add_local(dw as u32, (dw as u32).min(8));
    cx.cur_bb().const_int(m1, dw, u64::MAX);
    cx.cur_bb().const_int(z, dw, 0);
    for i in 0..n {
        let soff = (i * ew as usize) as u32;
        let doff = (i * dw as usize) as u32;
        cx.cur_bb().copy_slot(a, 0, lhs, soff, ew as u32);
        cx.cur_bb().copy_slot(b, 0, rhs, soff, ew as u32);
        if is_fp {
            cx.cur_bb().fcmp(c, a, b, pred, ew);
        } else {
            cx.cur_bb().cmp(c, a, b, pred, ew, sgn);
        }
        let bt = cx.func.add_block();
        let bf = cx.func.add_block();
        let bd = cx.func.add_block();
        cx.cur_bb().br_cond(c, bt, bf);
        cx.cur_bb_idx = bt;
        cx.cur_bb().copy_slot(lane_out, 0, m1, 0, dw as u32);
        cx.cur_bb().br(bd);
        cx.cur_bb_idx = bf;
        cx.cur_bb().copy_slot(lane_out, 0, z, 0, dw as u32);
        cx.cur_bb().br(bd);
        cx.cur_bb_idx = bd;
        cx.cur_bb().copy_slot(out_s, doff, lane_out, 0, dw as u32);
    }
}

pub fn lower_simd_intrinsic<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    module: &mut OmirModule,
    name: &str,
    gen_args: GenericArgs<'tcx>,
    args: &[Spanned<mir::Operand<'tcx>>],
    dest: mir::Place<'tcx>,
    target: Option<mir::BasicBlock>,
) -> bool {
    let tcx = cx.tcx;
    let dst_p = cx.lower_place(module, dest);
    let dsz = dst_p.layout.size.bytes() as u32;
    let dal = (dst_p.layout.align.bytes() as u32).max(1).min(16);

    match name {
        "simd_eq" | "simd_ne" | "simd_lt" | "simd_le" | "simd_gt" | "simd_ge" => {
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, sgn, is_fp) = simd_shape(cx, cx.layout_of(lty));
            let (_, dw, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);

            let mut used_neon = false;
            if dw == ew {
                if is_fp {
                    used_neon = match name {
                        "simd_eq" => try_emit_neon_bin(cx, out_s, lhs, rhs, 8, n, ew),
                        "simd_gt" => try_emit_neon_bin(cx, out_s, lhs, rhs, 9, n, ew),
                        "simd_ge" => try_emit_neon_bin(cx, out_s, lhs, rhs, 10, n, ew),
                        "simd_lt" => try_emit_neon_bin(cx, out_s, rhs, lhs, 9, n, ew),
                        "simd_le" => try_emit_neon_bin(cx, out_s, rhs, lhs, 10, n, ew),
                        "simd_ne" => {
                            let tmp = cx.func.add_local(dsz.max(16), dal);
                            if try_emit_neon_bin(cx, tmp, lhs, rhs, 8, n, ew) {
                                try_emit_neon_bin(cx, out_s, tmp, tmp, 27, n, ew)
                            } else {
                                false
                            }
                        }
                        _ => false,
                    };
                } else {
                    let (gt_sub, ge_sub) = if sgn != 0 { (29, 30) } else { (31, 32) };
                    used_neon = match name {
                        "simd_eq" => try_emit_neon_bin(cx, out_s, lhs, rhs, 28, n, ew),
                        "simd_gt" => try_emit_neon_bin(cx, out_s, lhs, rhs, gt_sub, n, ew),
                        "simd_ge" => try_emit_neon_bin(cx, out_s, lhs, rhs, ge_sub, n, ew),
                        "simd_lt" => try_emit_neon_bin(cx, out_s, rhs, lhs, gt_sub, n, ew),
                        "simd_le" => try_emit_neon_bin(cx, out_s, rhs, lhs, ge_sub, n, ew),
                        "simd_ne" => {
                            let tmp = cx.func.add_local(dsz.max(16), dal);
                            if try_emit_neon_bin(cx, tmp, lhs, rhs, 28, n, ew) {
                                try_emit_neon_bin(cx, out_s, tmp, tmp, 27, n, ew)
                            } else {
                                false
                            }
                        }
                        _ => false,
                    };
                }
            }
            if !used_neon {
                let pred = match name {
                    "simd_eq" => 0, "simd_ne" => 1, "simd_lt" => 2,
                    "simd_le" => 3, "simd_gt" => 4, _ => 5,
                };
                emit_scalar_cmp_lanes(cx, out_s, lhs, rhs, pred, n, ew, sgn, is_fp, dw);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_bitmask" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, _, _) = simd_shape(cx, cx.layout_of(sty));
            let out_s = cx.func.add_local(dsz.max(8), 8);
            let lane = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let z = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let nz = cx.func.add_local(1, 1);
            let nz64 = cx.func.add_local(8, 8);
            let sh = cx.func.add_local(8, 8);
            let bit = cx.func.add_local(8, 8);
            let acc = cx.func.add_local(8, 8);
            cx.cur_bb().const_int(z, ew, 0);
            cx.cur_bb().const_int(acc, 8, 0);
            for i in 0..n.min(64) {
                cx.cur_bb().copy_slot(lane, 0, src, (i * ew as usize) as u32, ew as u32);
                cx.cur_bb().cmp(nz, lane, z, 1, ew, 0);
                cx.cur_bb().cast_int(nz64, nz, 1, 0, 8, 0);
                cx.cur_bb().const_int(sh, 8, i as u64);
                cx.cur_bb().int_bin(28, bit, nz64, sh, 8, 0);
                cx.cur_bb().int_bin(26, acc, acc, bit, 8, 0);
            }
            cx.cur_bb().copy_slot(out_s, 0, acc, 0, dsz);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_and" | "simd_or" | "simd_xor" | "simd_add" | "simd_sub" | "simd_mul"
        | "simd_div" | "simd_rem" | "simd_shl" | "simd_shr"
        | "simd_fmin" | "simd_fmax" | "simd_minimum_number_nsz" | "simd_maximum_number_nsz"
        | "simd_saturating_add" | "simd_saturating_sub" => {
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, sgn, is_fp) = simd_shape(cx, cx.layout_of(lty));
            let out_s = cx.func.add_local(dsz.max(16), dal);

            let neon_sub: Option<u8> = if is_fp {
                match name {
                    "simd_add" => Some(0),
                    "simd_sub" => Some(1),
                    "simd_mul" => Some(2),
                    "simd_div" => Some(3),
                    "simd_fmax" | "simd_maximum_number_nsz" => Some(4),
                    "simd_fmin" | "simd_minimum_number_nsz" => Some(5),
                    _ => None,
                }
            } else {
                match name {
                    "simd_add" => Some(20),
                    "simd_sub" => Some(21),
                    "simd_mul" if ew <= 4 => Some(22),
                    "simd_and" => Some(23),
                    "simd_or" => Some(24),
                    "simd_xor" => Some(25),
                    "simd_saturating_add" => Some(if sgn != 0 { 41 } else { 39 }),
                    "simd_saturating_sub" => Some(if sgn != 0 { 42 } else { 40 }),
                    _ => None,
                }
            };

            let used_neon = neon_sub.map_or(false, |sub| try_emit_neon_bin(cx, out_s, lhs, rhs, sub, n, ew));
            if !used_neon {
                let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
                let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
                let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
                for i in 0..n {
                    let off = (i * ew as usize) as u32;
                    cx.cur_bb().copy_slot(a, 0, lhs, off, ew as u32);
                    cx.cur_bb().copy_slot(b, 0, rhs, off, ew as u32);
                    if is_fp {
                        if name == "simd_rem" {
                            let sym = module.intern_sym(if ew == 8 { "fmod" } else { "fmodf" }, SK_EXTERN, SL_GLOBAL);
                            let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                            cx.cur_bb().call_direct(sym, r, &df, &[(a, df.clone()), (b, df.clone())]);
                        } else if name == "simd_fmin" || name == "simd_minimum_number_nsz" {
                            let sym = module.intern_sym(if ew == 8 { "fmin" } else { "fminf" }, SK_EXTERN, SL_GLOBAL);
                            let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                            cx.cur_bb().call_direct(sym, r, &df, &[(a, df.clone()), (b, df.clone())]);
                        } else if name == "simd_fmax" || name == "simd_maximum_number_nsz" {
                            let sym = module.intern_sym(if ew == 8 { "fmax" } else { "fmaxf" }, SK_EXTERN, SL_GLOBAL);
                            let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                            cx.cur_bb().call_direct(sym, r, &df, &[(a, df.clone()), (b, df.clone())]);
                        } else {
                            let op = match name {
                                "simd_add" => 40, "simd_sub" => 41, "simd_mul" => 42, _ => 43,
                            };
                            cx.cur_bb().fbin(op, r, a, b, ew);
                        }
                    } else if name == "simd_saturating_add" || name == "simd_saturating_sub" {
                        let ovf_op = if name == "simd_saturating_add" { 33 } else { 34 };
                        let pair = cx.func.add_local(ew as u32 + 1, (ew as u32).min(8));
                        cx.cur_bb().ovf(ovf_op, pair, ew as u32, a, b, ew, sgn);
                        let ov = cx.func.add_local(1, 1);
                        cx.cur_bb().copy_slot(ov, 0, pair, ew as u32, 1);
                        let b_sat = cx.func.add_block();
                        let b_ok = cx.func.add_block();
                        let b_dn = cx.func.add_block();
                        cx.cur_bb().br_cond(ov, b_sat, b_ok);
                        cx.cur_bb_idx = b_sat;
                        if sgn == 0 {
                            cx.cur_bb().const_int(r, ew, if name == "simd_saturating_add" { u64::MAX } else { 0 });
                        } else {
                            let bits = (ew as u32) * 8;
                            let smax = (1u64 << (bits - 1)).wrapping_sub(1);
                            let smin = 1u64 << (bits - 1);
                            let z = cx.func.add_local(ew as u32, (ew as u32).min(8));
                            let neg_rhs = cx.func.add_local(1, 1);
                            cx.cur_bb().const_int(z, ew, 0);
                            cx.cur_bb().cmp(neg_rhs, b, z, 2, ew, 1);
                            let b_min = cx.func.add_block();
                            let b_max = cx.func.add_block();
                            if name == "simd_saturating_add" {
                                cx.cur_bb().br_cond(neg_rhs, b_min, b_max);
                            } else {
                                cx.cur_bb().br_cond(neg_rhs, b_max, b_min);
                            }
                            cx.cur_bb_idx = b_min;
                            cx.cur_bb().const_int(r, ew, smin);
                            cx.cur_bb().br(b_dn);
                            cx.cur_bb_idx = b_max;
                            cx.cur_bb().const_int(r, ew, smax);
                        }
                        cx.cur_bb().br(b_dn);
                        cx.cur_bb_idx = b_ok;
                        cx.cur_bb().copy_slot(r, 0, pair, 0, ew as u32);
                        cx.cur_bb().br(b_dn);
                        cx.cur_bb_idx = b_dn;
                    } else {
                        let op = match name {
                            "simd_add" => 20, "simd_sub" => 21, "simd_mul" => 22,
                            "simd_div" => 23, "simd_rem" => 24,
                            "simd_and" => 25, "simd_or" => 26, "simd_xor" => 27,
                            "simd_shl" => 28, _ => 29,
                        };
                        cx.cur_bb().int_bin(op, r, a, b, ew, sgn);
                    }
                    cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_fabs" | "simd_fsqrt" | "simd_neg"
        | "simd_floor" | "simd_ceil" | "simd_round" | "simd_trunc" | "simd_round_ties_even" => {
            let src = cx.eval_operand(module, &args[0].node);
            let (n, ew, _, is_fp) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let sub = if is_fp {
                match name {
                    "simd_fabs" => 11,
                    "simd_neg" => 12,
                    "simd_fsqrt" => 13,
                    "simd_floor" => 14,
                    "simd_ceil" => 15,
                    "simd_round" => 16,
                    "simd_trunc" => 17,
                    _ => 18,
                }
            } else if name == "simd_fabs" {
                47
            } else {
                48
            };
            if !try_emit_neon_bin(cx, out_s, src, src, sub, n, ew) {
                let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
                let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
                for i in 0..n {
                    let off = (i * ew as usize) as u32;
                    cx.cur_bb().copy_slot(a, 0, src, off, ew as u32);
                    if is_fp {
                        match name {
                            "simd_fabs" => cx.cur_bb().funary(46, r, a, ew),
                            "simd_neg" => cx.cur_bb().funary(44, r, a, ew),
                            "simd_fsqrt" => cx.cur_bb().funary(47, r, a, ew),
                            _ => {
                                let cfn = match name {
                                    "simd_floor" => if ew == 8 { "floor" } else { "floorf" },
                                    "simd_ceil" => if ew == 8 { "ceil" } else { "ceilf" },
                                    "simd_round" => if ew == 8 { "round" } else { "roundf" },
                                    "simd_trunc" => if ew == 8 { "trunc" } else { "truncf" },
                                    _ => if ew == 8 { "rint" } else { "rintf" },
                                };
                                let sym = module.intern_sym(cfn, SK_EXTERN, SL_GLOBAL);
                                let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                                cx.cur_bb().call_direct(sym, r, &df, &[(a, df.clone())]);
                            }
                        }
                    } else {
                        cx.cur_bb().neg(r, a, ew);
                    }
                    cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_fma" | "simd_relaxed_fma" => {
            let x = cx.eval_operand(module, &args[0].node);
            let y = cx.eval_operand(module, &args[1].node);
            let z = cx.eval_operand(module, &args[2].node);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            if !try_emit_neon_tern(cx, out_s, z, x, y, 0, n, ew) {
                let sym = module.intern_sym(if ew == 8 { "fma" } else { "fmaf" }, SK_EXTERN, SL_GLOBAL);
                let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                let a = cx.func.add_local(ew as u32, ew as u32);
                let b = cx.func.add_local(ew as u32, ew as u32);
                let c = cx.func.add_local(ew as u32, ew as u32);
                let r = cx.func.add_local(ew as u32, ew as u32);
                for i in 0..n {
                    let off = (i * ew as usize) as u32;
                    cx.cur_bb().copy_slot(a, 0, x, off, ew as u32);
                    cx.cur_bb().copy_slot(b, 0, y, off, ew as u32);
                    cx.cur_bb().copy_slot(c, 0, z, off, ew as u32);
                    cx.cur_bb().call_direct(sym, r, &df, &[(a, df.clone()), (b, df.clone()), (c, df.clone())]);
                    cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_select" => {
            let mask = cx.eval_operand(module, &args[0].node);
            let yes = cx.eval_operand(module, &args[1].node);
            let no = cx.eval_operand(module, &args[2].node);
            let mty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (_, mw, _, _) = simd_shape(cx, cx.layout_of(mty));
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            if mw == ew && try_emit_neon_tern(cx, out_s, mask, yes, no, 1, n, ew) {
                // Real AArch64 BSL!
            } else {
                let ml = cx.func.add_local(mw as u32, (mw as u32).min(8));
                let z = cx.func.add_local(mw as u32, (mw as u32).min(8));
                let cond = cx.func.add_local(1, 1);
                let chosen = cx.func.add_local(ew as u32, (ew as u32).min(8));
                cx.cur_bb().const_int(z, mw, 0);
                for i in 0..n {
                    cx.cur_bb().copy_slot(ml, 0, mask, (i * mw as usize) as u32, mw as u32);
                    cx.cur_bb().cmp(cond, ml, z, 1, mw, 0);
                    let bt = cx.func.add_block();
                    let bf = cx.func.add_block();
                    let bd = cx.func.add_block();
                    cx.cur_bb().br_cond(cond, bt, bf);
                    cx.cur_bb_idx = bt;
                    cx.cur_bb().copy_slot(chosen, 0, yes, (i * ew as usize) as u32, ew as u32);
                    cx.cur_bb().br(bd);
                    cx.cur_bb_idx = bf;
                    cx.cur_bb().copy_slot(chosen, 0, no, (i * ew as usize) as u32, ew as u32);
                    cx.cur_bb().br(bd);
                    cx.cur_bb_idx = bd;
                    cx.cur_bb().copy_slot(out_s, (i * ew as usize) as u32, chosen, 0, ew as u32);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_select_bitmask" => {
            let mask = cx.eval_operand(module, &args[0].node);
            let yes = cx.eval_operand(module, &args[1].node);
            let no = cx.eval_operand(module, &args[2].node);
            let mty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let mly = cx.layout_of(mty);
            let msz = mly.size.bytes() as u8;
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let m64 = cx.func.add_local(8, 8);
            if msz <= 8 {
                cx.cur_bb().cast_int(m64, mask, msz, 0, 8, 0);
            }
            let bit = cx.func.add_local(8, 8);
            let one = cx.func.add_local(8, 8);
            let z = cx.func.add_local(8, 8);
            let cond = cx.func.add_local(1, 1);
            let chosen = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().const_int(z, 8, 0);
            for i in 0..n {
                cx.cur_bb().const_int(one, 8, 1u64 << (i % 64));
                cx.cur_bb().int_bin(25, bit, m64, one, 8, 0);
                cx.cur_bb().cmp(cond, bit, z, 1, 8, 0);
                let bt = cx.func.add_block();
                let bf = cx.func.add_block();
                let bd = cx.func.add_block();
                cx.cur_bb().br_cond(cond, bt, bf);
                cx.cur_bb_idx = bt;
                cx.cur_bb().copy_slot(chosen, 0, yes, (i * ew as usize) as u32, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bf;
                cx.cur_bb().copy_slot(chosen, 0, no, (i * ew as usize) as u32, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bd;
                cx.cur_bb().copy_slot(out_s, (i * ew as usize) as u32, chosen, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_reduce_all" | "simd_reduce_any" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, _, _) = simd_shape(cx, cx.layout_of(sty));
            let acc = cx.func.add_local(1, 1);
            let lane = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let z = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let nz = cx.func.add_local(1, 1);
            cx.cur_bb().const_int(z, ew, 0);
            cx.cur_bb().const_int(acc, 1, if name == "simd_reduce_all" { 1 } else { 0 });
            let bop = if name == "simd_reduce_all" { 25 } else { 26 };
            for i in 0..n {
                cx.cur_bb().copy_slot(lane, 0, src, (i * ew as usize) as u32, ew as u32);
                cx.cur_bb().cmp(nz, lane, z, 1, ew, 0);
                cx.cur_bb().int_bin(bop, acc, acc, nz, 1, 0);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, acc, 1);
        }
        "simd_reduce_add_ordered" | "simd_reduce_add_unordered"
        | "simd_reduce_mul_ordered" | "simd_reduce_mul_unordered"
        | "simd_reduce_and" | "simd_reduce_or" | "simd_reduce_xor"
        | "simd_reduce_min" | "simd_reduce_max" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, sgn, is_fp) = simd_shape(cx, cx.layout_of(sty));
            let acc = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let lane = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let start_idx = if args.len() >= 2 && name.ends_with("_ordered") {
                let init = cx.eval_operand(module, &args[1].node);
                cx.cur_bb().copy_slot(acc, 0, init, 0, ew as u32);
                0
            } else {
                cx.cur_bb().copy_slot(acc, 0, src, 0, ew as u32);
                1
            };
            for i in start_idx..n {
                cx.cur_bb().copy_slot(lane, 0, src, (i * ew as usize) as u32, ew as u32);
                if is_fp {
                    if name.contains("add") {
                        cx.cur_bb().fbin(40, acc, acc, lane, ew);
                    } else if name.contains("mul") {
                        cx.cur_bb().fbin(42, acc, acc, lane, ew);
                    } else {
                        let cfn = if name.ends_with("min") {
                            if ew == 8 { "fmin" } else { "fminf" }
                        } else {
                            if ew == 8 { "fmax" } else { "fmaxf" }
                        };
                        let sym = module.intern_sym(cfn, SK_EXTERN, SL_GLOBAL);
                        let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                        cx.cur_bb().call_direct(sym, acc, &df, &[(acc, df.clone()), (lane, df.clone())]);
                    }
                } else if name.ends_with("min") || name.ends_with("max") {
                    let pred = if name.ends_with("min") { 2 } else { 4 };
                    let cond = cx.func.add_local(1, 1);
                    cx.cur_bb().cmp(cond, lane, acc, pred, ew, sgn);
                    let bt = cx.func.add_block();
                    let bd = cx.func.add_block();
                    cx.cur_bb().br_cond(cond, bt, bd);
                    cx.cur_bb_idx = bt;
                    cx.cur_bb().copy_slot(acc, 0, lane, 0, ew as u32);
                    cx.cur_bb().br(bd);
                    cx.cur_bb_idx = bd;
                } else {
                    let op = if name.contains("add") { 20 }
                        else if name.contains("mul") { 22 }
                        else if name.ends_with("and") { 25 }
                        else if name.ends_with("or") { 26 }
                        else { 27 };
                    cx.cur_bb().int_bin(op, acc, acc, lane, ew, sgn);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, acc, ew as u32);
        }
        "simd_cast" | "simd_as" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, sw, ssgn, sfp) = simd_shape(cx, cx.layout_of(sty));
            let (_, dw, dsgn, dfp) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let a = cx.func.add_local(sw as u32, (sw as u32).min(8));
            let r = cx.func.add_local(dw as u32, (dw as u32).min(8));
            for i in 0..n {
                cx.cur_bb().copy_slot(a, 0, src, (i * sw as usize) as u32, sw as u32);
                match (sfp, dfp) {
                    (false, false) => cx.cur_bb().cast_int(r, a, sw, ssgn, dw, dsgn),
                    (false, true) => cx.cur_bb().cast_i2f(r, a, sw, ssgn, dw),
                    (true, false) => cx.cur_bb().cast_f2i(r, a, sw, dw, dsgn),
                    (true, true) => cx.cur_bb().cast_f2f(r, a, sw, dw),
                }
                cx.cur_bb().copy_slot(out_s, (i * dw as usize) as u32, r, 0, dw as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_splat" => {
            let val = cx.eval_operand(module, &args[0].node);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            for i in 0..n {
                cx.cur_bb().copy_slot(out_s, (i * ew as usize) as u32, val, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_extract" => {
            let vec = cx.eval_operand(module, &args[0].node);
            let idx = cx.eval_operand(module, &args[1].node);
            let vty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (_, ew, _, _) = simd_shape(cx, cx.layout_of(vty));
            let idx64 = cx.func.add_local(8, 8);
            cx.cur_bb().cast_int(idx64, idx, 4, 0, 8, 0);
            let vptr = cx.func.add_local(8, 8);
            let eptr = cx.func.add_local(8, 8);
            cx.cur_bb().addr_local(vptr, vec, 0);
            cx.cur_bb().ptr_add(eptr, vptr, idx64, ew as u64, 0);
            let out_s = cx.func.add_local(dsz.max(8), dsz.min(8).max(1));
            cx.cur_bb().load(out_s, eptr, 0, dsz);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_insert" => {
            let vec = cx.eval_operand(module, &args[0].node);
            let idx = cx.eval_operand(module, &args[1].node);
            let val = cx.eval_operand(module, &args[2].node);
            let (_, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            cx.cur_bb().copy_slot(out_s, 0, vec, 0, dsz);
            let idx64 = cx.func.add_local(8, 8);
            cx.cur_bb().cast_int(idx64, idx, 4, 0, 8, 0);
            let vptr = cx.func.add_local(8, 8);
            let eptr = cx.func.add_local(8, 8);
            cx.cur_bb().addr_local(vptr, out_s, 0);
            cx.cur_bb().ptr_add(eptr, vptr, idx64, ew as u64, 0);
            cx.cur_bb().store(eptr, 0, val, ew as u32);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_shuffle" | "simd_shuffle_const_generic" => {
            let v1 = cx.eval_operand(module, &args[0].node);
            let v2 = cx.eval_operand(module, &args[1].node);
            let vty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (in_n, ew, _, _) = simd_shape(cx, cx.layout_of(vty));
            let (out_n, _, _, _) = simd_shape(cx, dst_p.layout);
            let indices = if name == "simd_shuffle_const_generic" {
                let c = gen_args.const_at(2);
                let mc = cx.monomorphize(c);
                extract_shuffle_indices_const(cx, mc, out_n)
            } else {
                extract_shuffle_indices(cx, &args[2].node, out_n)
            };
            let out_s = cx.func.add_local(dsz.max(16), dal);
            for (i, &idx) in indices.iter().enumerate() {
                let idx_u = idx as usize;
                let (src_s, lane_i) = if idx_u < in_n { (v1, idx_u) } else { (v2, idx_u - in_n) };
                if lane_i < in_n {
                    cx.cur_bb().copy_slot(
                        out_s,
                        (i * ew as usize) as u32,
                        src_s,
                        (lane_i * ew as usize) as u32,
                        ew as u32,
                    );
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_arith_offset" => {
            let ptrs = cx.eval_operand(module, &args[0].node);
            let offs = cx.eval_operand(module, &args[1].node);
            let pty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let elem_stride = match pty.kind() {
                ty::Adt(_, _) => {
                    let ety = pty.simd_size_and_type(tcx).1;
                    ety.builtin_deref(true).map_or(1, |inner| cx.layout_of(inner).size.bytes())
                }
                _ => 1,
            };
            let (n, pw, _, _) = simd_shape(cx, dst_p.layout);
            let oty = cx.monomorphize(args[1].node.ty(cx.body, tcx));
            let (_, ow, osgn, _) = simd_shape(cx, cx.layout_of(oty));
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let p = cx.func.add_local(8, 8);
            let o = cx.func.add_local(ow as u32, (ow as u32).min(8));
            let o64 = cx.func.add_local(8, 8);
            let r = cx.func.add_local(8, 8);
            for i in 0..n {
                cx.cur_bb().copy_slot(p, 0, ptrs, (i * pw as usize) as u32, 8);
                cx.cur_bb().copy_slot(o, 0, offs, (i * ow as usize) as u32, ow as u32);
                cx.cur_bb().cast_int(o64, o, ow, osgn, 8, osgn);
                cx.cur_bb().ptr_add(r, p, o64, elem_stride, osgn);
                cx.cur_bb().copy_slot(out_s, (i * pw as usize) as u32, r, 0, 8);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_masked_load" => {
            let mask = cx.eval_operand(module, &args[0].node);
            let ptr = cx.eval_operand(module, &args[1].node);
            let def_v = cx.eval_operand(module, &args[2].node);
            let mty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (_, mw, _, _) = simd_shape(cx, cx.layout_of(mty));
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let ml = cx.func.add_local(mw as u32, (mw as u32).min(8));
            let z = cx.func.add_local(mw as u32, (mw as u32).min(8));
            let cond = cx.func.add_local(1, 1);
            let lane = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().const_int(z, mw, 0);
            for i in 0..n {
                cx.cur_bb().copy_slot(ml, 0, mask, (i * mw as usize) as u32, mw as u32);
                cx.cur_bb().cmp(cond, ml, z, 1, mw, 0);
                let bt = cx.func.add_block();
                let bf = cx.func.add_block();
                let bd = cx.func.add_block();
                cx.cur_bb().br_cond(cond, bt, bf);
                cx.cur_bb_idx = bt;
                cx.cur_bb().load(lane, ptr, (i * ew as usize) as i64, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bf;
                cx.cur_bb().copy_slot(lane, 0, def_v, (i * ew as usize) as u32, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bd;
                cx.cur_bb().copy_slot(out_s, (i * ew as usize) as u32, lane, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_masked_store" => {
            let mask = cx.eval_operand(module, &args[0].node);
            let ptr = cx.eval_operand(module, &args[1].node);
            let vals = cx.eval_operand(module, &args[2].node);
            let mty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let vty = cx.monomorphize(args[2].node.ty(cx.body, tcx));
            let (_, mw, _, _) = simd_shape(cx, cx.layout_of(mty));
            let (n, ew, _, _) = simd_shape(cx, cx.layout_of(vty));
            let ml = cx.func.add_local(mw as u32, (mw as u32).min(8));
            let z = cx.func.add_local(mw as u32, (mw as u32).min(8));
            let cond = cx.func.add_local(1, 1);
            let lane = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().const_int(z, mw, 0);
            for i in 0..n {
                cx.cur_bb().copy_slot(ml, 0, mask, (i * mw as usize) as u32, mw as u32);
                cx.cur_bb().cmp(cond, ml, z, 1, mw, 0);
                let bt = cx.func.add_block();
                let bd = cx.func.add_block();
                cx.cur_bb().br_cond(cond, bt, bd);
                cx.cur_bb_idx = bt;
                cx.cur_bb().copy_slot(lane, 0, vals, (i * ew as usize) as u32, ew as u32);
                cx.cur_bb().store(ptr, (i * ew as usize) as i64, lane, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bd;
            }
        }
        "simd_bswap" | "simd_bitreverse" | "simd_ctlz" | "simd_cttz" | "simd_ctpop" => {
            let src = cx.eval_operand(module, &args[0].node);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            if name == "simd_ctpop" && ew == 1 && try_emit_neon_bin(cx, out_s, src, src, 60, n, ew) {
                // Real AArch64 CNT!
            } else {
                let sub = match name {
                    "simd_ctpop" => 0, "simd_ctlz" => 1, "simd_cttz" => 2,
                    "simd_bswap" => 3, _ => 4,
                };
                let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
                let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
                for i in 0..n {
                    let off = (i * ew as usize) as u32;
                    cx.cur_bb().copy_slot(a, 0, src, off, ew as u32);
                    cx.cur_bb().bitop(sub, r, a, 0, ew);
                    cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        _ => return false,
    }

    if let Some(t) = target {
        let b = cx.bb_map[&t];
        cx.cur_bb().br(b);
    }
    true
}

fn extract_shuffle_indices<'tcx>(
    cx: &FnLowerCx<'_, 'tcx>,
    op: &mir::Operand<'tcx>,
    n: usize,
) -> Vec<u32> {
    let mut out = Vec::with_capacity(n);
    let mir::Operand::Constant(c) = op else {
        panic!("simd_shuffle index must be constant");
    };
    let mc = cx.monomorphize(c.const_);
    let cv = mc.eval(cx.tcx, cx.typing_env, c.span).expect("eval simd_shuffle indices");
    match cv {
        mir::ConstValue::Indirect { alloc_id, offset } => {
            let alloc = cx.tcx.global_alloc(alloc_id).unwrap_memory();
            let off = offset.bytes() as usize;
            let bytes = alloc.inner().inspect_with_uninit_and_ptr_outside_interpreter(off..off + n * 4);
            for i in 0..n {
                out.push(u32::from_le_bytes(bytes[i * 4..i * 4 + 4].try_into().unwrap()));
            }
        }
        mir::ConstValue::Scalar(mir::interpret::Scalar::Int(si)) => {
            let bits = si.to_bits(si.size());
            for i in 0..n {
                out.push(((bits >> (i * 32)) & 0xffffffff) as u32);
            }
        }
        _ => panic!("unsupported simd_shuffle index const: {:?}", cv),
    }
    out
}

fn extract_shuffle_indices_const<'tcx>(
    cx: &FnLowerCx<'_, 'tcx>,
    c: ty::Const<'tcx>,
    n: usize,
) -> Vec<u32> {
    let mut out = Vec::with_capacity(n);
    let vt = c.to_value().valtree;
    let ty::ValTreeKind::Branch(elems) = &*vt else {
        panic!("unsupported simd_shuffle_const_generic valtree: {:?}", vt);
    };
    for elem in elems.iter().take(n) {
        if let ty::ValTreeKind::Leaf(si) = &*elem.to_value().valtree {
            out.push(si.to_u32());
        } else {
            panic!("unsupported simd_shuffle_const_generic leaf: {:?}", elem);
        }
    }
    let _ = cx;
    out
}

pub fn lower_llvm_intrinsic<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    module: &mut OmirModule,
    llvm_name: &str,
    args: &[Spanned<mir::Operand<'tcx>>],
    dest: mir::Place<'tcx>,
    target: Option<mir::BasicBlock>,
) -> bool {
    let _tcx = cx.tcx;
    let dst_p = cx.lower_place(module, dest);
    let dsz = dst_p.layout.size.bytes() as u32;
    let dal = (dst_p.layout.align.bytes() as u32).max(1).min(16);

    if llvm_name.contains("aarch64.isb")
        || llvm_name.contains("aarch64.dsb")
        || llvm_name.contains("aarch64.dmb")
        || llvm_name.contains("aarch64.hint")
    {
        cx.cur_bb().fence();
    } else if let Some(rest) = llvm_name.strip_prefix("llvm.aarch64.neon.") {
        let handled = lower_aarch64_neon_llvm(cx, module, rest, args, &dst_p, dsz, dal);
        if !handled {
            return false;
        }
    } else if let Some(crest) = llvm_name.strip_prefix("llvm.aarch64.crypto.") {
        let cop = crest.split('.').next().unwrap_or(crest);
        let out_s = cx.func.add_local(16, 16);
        match cop {
            "sha256h" | "sha256h2" | "sha256su1" => {
                let a = cx.eval_operand(module, &args[0].node);
                let b = cx.eval_operand(module, &args[1].node);
                let c = cx.eval_operand(module, &args[2].node);
                let sub = match cop { "sha256h" => 3, "sha256h2" => 4, _ => 5 };
                cx.cur_bb().neon_tern(out_s, a, b, c, sub, 1);
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            }
            "sha256su0" => {
                let a = cx.eval_operand(module, &args[0].node);
                let b = cx.eval_operand(module, &args[1].node);
                cx.cur_bb().neon_bin(out_s, a, b, 67, 1);
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            }
            "sha512h" | "sha512h2" | "sha512su1" => {
                let a = cx.eval_operand(module, &args[0].node);
                let b = cx.eval_operand(module, &args[1].node);
                let c = cx.eval_operand(module, &args[2].node);
                let sub = match cop { "sha512h" => 6, "sha512h2" => 7, _ => 8 };
                cx.cur_bb().neon_tern(out_s, a, b, c, sub, 2);
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            }
            "sha512su0" => {
                let a = cx.eval_operand(module, &args[0].node);
                let b = cx.eval_operand(module, &args[1].node);
                cx.cur_bb().neon_bin(out_s, a, b, 68, 2);
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            }
            _ => return false,
        }
    } else if let Some(crest) = llvm_name.strip_prefix("llvm.aarch64.crc32") {
        let sub: Option<u8> = match crest {
            "b" => Some(0), "h" => Some(1), "w" => Some(2), "x" => Some(3),
            "cb" => Some(4), "ch" => Some(5), "cw" => Some(6), "cx" => Some(7),
            _ => None,
        };
        if let Some(sub) = sub {
            let crc = cx.eval_operand(module, &args[0].node);
            let val = cx.eval_operand(module, &args[1].node);
            let out_s = cx.func.add_local(4, 4);
            cx.cur_bb().crc32(out_s, crc, val, sub);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 4);
        } else {
            return false;
        }
    } else if llvm_name.starts_with("llvm.ctpop") {
        let src = cx.eval_operand(module, &args[0].node);
        let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
        let out_s = cx.func.add_local(dsz.max(16), dal);
        if !(ew == 1 && try_emit_neon_bin(cx, out_s, src, src, 60, n, ew)) {
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, src, off, ew as u32);
                cx.cur_bb().bitop(0, r, a, 0, ew);
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
            }
        }
        cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
    } else {
        let _ = int_width_signed;
        return false;
    }

    if let Some(t) = target {
        let b = cx.bb_map[&t];
        cx.cur_bb().br(b);
    }
    true
}

fn lower_aarch64_neon_llvm<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    module: &mut OmirModule,
    rest: &str,
    args: &[Spanned<mir::Operand<'tcx>>],
    dst_p: &crate::mir_lower::PlaceAddr<'tcx>,
    dsz: u32,
    dal: u32,
) -> bool {
    let tcx = cx.tcx;
    let op_name = rest.split('.').next().unwrap_or(rest);

    let direct_sub: Option<(u8, bool)> = match op_name {
        "umaxp" => Some((33, false)),
        "uminp" => Some((34, false)),
        "smaxp" => Some((35, false)),
        "sminp" => Some((36, false)),
        "addp" => Some((37, false)),
        "faddp" => Some((19, false)),
        "uqadd" => Some((39, false)),
        "uqsub" => Some((40, false)),
        "sqadd" => Some((41, false)),
        "sqsub" => Some((42, false)),
        "smax" => Some((49, false)),
        "smin" => Some((50, false)),
        "umax" => Some((51, false)),
        "umin" => Some((52, false)),
        "fmaxnm" => Some((4, false)),
        "fminnm" => Some((5, false)),
        "fmax" => Some((6, false)),
        "fmin" => Some((7, false)),
        "tbl1" | "qtbl1" => Some((46, false)),
        "abs" => Some((47, true)),
        "frintm" => Some((14, true)),
        "frintp" => Some((15, true)),
        "frinta" => Some((16, true)),
        "frintz" => Some((17, true)),
        "frintn" => Some((18, true)),
        "fcvtzs" => Some((61, true)),
        "fcvtzu" => Some((62, true)),
        "sqdmulh" => Some((65, false)),
        "sqrdmulh" => Some((66, false)),
        "urhadd" => Some((69, false)),
        "uhadd" => Some((70, false)),
        "srhadd" => Some((71, false)),
        "shadd" => Some((72, false)),
        _ => None,
    };

    if let Some((sub, is_unary)) = direct_sub {
        let lhs = cx.eval_operand(module, &args[0].node);
        let rhs = if is_unary { lhs } else { cx.eval_operand(module, &args[1].node) };
        let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
        let out_s = cx.func.add_local(dsz.max(16), dal);
        if try_emit_neon_bin(cx, out_s, lhs, rhs, sub, n, ew) {
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
    }

    if matches!(op_name, "faddv" | "fmaxv" | "fminv" | "fmaxnmv" | "fminnmv") {
        let src = cx.eval_operand(module, &args[0].node);
        let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
        let (n, ew, _, _) = simd_shape(cx, cx.layout_of(sty));
        let acc = cx.func.add_local(ew as u32, ew as u32);
        let lane = cx.func.add_local(ew as u32, ew as u32);
        cx.cur_bb().copy_slot(acc, 0, src, 0, ew as u32);
        for i in 1..n {
            cx.cur_bb().copy_slot(lane, 0, src, (i * ew as usize) as u32, ew as u32);
            if op_name == "faddv" {
                cx.cur_bb().fbin(40, acc, acc, lane, ew);
            } else {
                let cfn = if op_name.contains("min") {
                    if ew == 8 { "fmin" } else { "fminf" }
                } else {
                    if ew == 8 { "fmax" } else { "fmaxf" }
                };
                let sym = module.intern_sym(cfn, SK_EXTERN, SL_GLOBAL);
                let df = OmirAbi::Direct { sz: ew, is_fp: 1, ext: 0 };
                cx.cur_bb().call_direct(sym, acc, &df, &[(acc, df.clone()), (lane, df.clone())]);
            }
        }
        cx.cur_bb().store(dst_p.ptr_slot, 0, acc, ew as u32);
        return true;
    }

    if matches!(op_name, "umaxv" | "uminv" | "smaxv" | "sminv" | "addv") {
        let src = cx.eval_operand(module, &args[0].node);
        let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
        let (n, ew, _, _) = simd_shape(cx, cx.layout_of(sty));
        let out_s = cx.func.add_local(dsz.max(8), dsz.min(8).max(1));
        if matches!(op_name, "umaxv" | "uminv" | "addv") {
            if let Some(sh) = neon_shape(n, ew) {
                let sub = match op_name { "umaxv" => 43, "uminv" => 44, _ => 45 };
                cx.cur_bb().neon_bin(out_s, src, src, sub, sh);
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
                return true;
            }
        }
        let sgn = if op_name.starts_with('s') { 1 } else { 0 };
        let acc = cx.func.add_local(ew as u32, (ew as u32).min(8));
        let lane = cx.func.add_local(ew as u32, (ew as u32).min(8));
        cx.cur_bb().copy_slot(acc, 0, src, 0, ew as u32);
        for i in 1..n {
            cx.cur_bb().copy_slot(lane, 0, src, (i * ew as usize) as u32, ew as u32);
            if op_name == "addv" {
                cx.cur_bb().int_bin(20, acc, acc, lane, ew, 0);
            } else {
                let pred = if op_name.contains("min") { 2 } else { 4 };
                let cond = cx.func.add_local(1, 1);
                cx.cur_bb().cmp(cond, lane, acc, pred, ew, sgn);
                let bt = cx.func.add_block();
                let bd = cx.func.add_block();
                cx.cur_bb().br_cond(cond, bt, bd);
                cx.cur_bb_idx = bt;
                cx.cur_bb().copy_slot(acc, 0, lane, 0, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bd;
            }
        }
        cx.cur_bb().cast_int(out_s, acc, ew, sgn, dsz as u8, sgn);
        cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        return true;
    }

    match op_name {
        "uaddlp" | "saddlp" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, _, _) = simd_shape(cx, cx.layout_of(sty));
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let sub = if op_name == "uaddlp" { 73 } else { 74 };
            if try_emit_neon_bin(cx, out_s, src, src, sub, n, ew) {
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
                return true;
            }
        }
        "vsli" | "sli" => {
            let va = cx.eval_operand(module, &args[0].node);
            let vb = cx.eval_operand(module, &args[1].node);
            let sh_val = eval_const_u64(cx, &args[2].node).unwrap_or(0);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let bits = (ew as u64) * 8;
            let low_mask = if sh_val >= bits { u64::MAX } else { (1u64 << sh_val) - 1 };
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let m = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let sh_s = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let t1 = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let t2 = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().const_int(m, ew, low_mask);
            cx.cur_bb().const_int(sh_s, ew, sh_val);
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, va, off, ew as u32);
                cx.cur_bb().copy_slot(b, 0, vb, off, ew as u32);
                cx.cur_bb().int_bin(25, t1, a, m, ew, 0);
                cx.cur_bb().int_bin(28, t2, b, sh_s, ew, 0);
                cx.cur_bb().int_bin(26, r, t1, t2, ew, 0);
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "vsri" | "sri" => {
            let va = cx.eval_operand(module, &args[0].node);
            let vb = cx.eval_operand(module, &args[1].node);
            let sh_val = eval_const_u64(cx, &args[2].node).unwrap_or(0);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let bits = (ew as u64) * 8;
            let hi_mask = if sh_val >= bits { u64::MAX } else { !((1u64 << (bits - sh_val)) - 1) };
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let m = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let sh_s = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let t1 = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let t2 = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().const_int(m, ew, hi_mask);
            cx.cur_bb().const_int(sh_s, ew, sh_val);
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, va, off, ew as u32);
                cx.cur_bb().copy_slot(b, 0, vb, off, ew as u32);
                cx.cur_bb().int_bin(25, t1, a, m, ew, 0);
                cx.cur_bb().int_bin(29, t2, b, sh_s, ew, 0);
                cx.cur_bb().int_bin(26, r, t1, t2, ew, 0);
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "umull" | "smull" => {
            let sgn: u8 = if op_name == "smull" { 1 } else { 0 };
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, sw, _, _) = simd_shape(cx, cx.layout_of(lty));
            let (_, dw, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let a = cx.func.add_local(sw as u32, (sw as u32).min(8));
            let b = cx.func.add_local(sw as u32, (sw as u32).min(8));
            let aw = cx.func.add_local(dw as u32, (dw as u32).min(8));
            let bw = cx.func.add_local(dw as u32, (dw as u32).min(8));
            let r = cx.func.add_local(dw as u32, (dw as u32).min(8));
            for i in 0..n {
                cx.cur_bb().copy_slot(a, 0, lhs, (i * sw as usize) as u32, sw as u32);
                cx.cur_bb().copy_slot(b, 0, rhs, (i * sw as usize) as u32, sw as u32);
                cx.cur_bb().cast_int(aw, a, sw, sgn, dw, sgn);
                cx.cur_bb().cast_int(bw, b, sw, sgn, dw, sgn);
                cx.cur_bb().int_bin(22, r, aw, bw, dw, sgn);
                cx.cur_bb().copy_slot(out_s, (i * dw as usize) as u32, r, 0, dw as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "rbit" => {
            let src = cx.eval_operand(module, &args[0].node);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, src, off, ew as u32);
                cx.cur_bb().bitop(4, r, a, 0, ew);
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "sshl" | "ushl" => {
            let sgn: u8 = if op_name == "sshl" { 1 } else { 0 };
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let (n, ew, _, _) = simd_shape(cx, dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let sh = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let sh8 = cx.func.add_local(1, 1);
            let z = cx.func.add_local(1, 1);
            let neg = cx.func.add_local(1, 1);
            let amt = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().const_int(z, 1, 0);
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, lhs, off, ew as u32);
                cx.cur_bb().copy_slot(sh, 0, rhs, off, ew as u32);
                cx.cur_bb().cast_int(sh8, sh, ew, 1, 1, 1);
                cx.cur_bb().cmp(neg, sh8, z, 2, 1, 1);
                let b_r = cx.func.add_block();
                let b_l = cx.func.add_block();
                let b_d = cx.func.add_block();
                cx.cur_bb().br_cond(neg, b_r, b_l);
                cx.cur_bb_idx = b_r;
                let neg_sh = cx.func.add_local(1, 1);
                cx.cur_bb().neg(neg_sh, sh8, 1);
                cx.cur_bb().cast_int(amt, neg_sh, 1, 0, ew, 0);
                cx.cur_bb().int_bin(29, r, a, amt, ew, sgn);
                cx.cur_bb().br(b_d);
                cx.cur_bb_idx = b_l;
                cx.cur_bb().cast_int(amt, sh8, 1, 0, ew, 0);
                cx.cur_bb().int_bin(28, r, a, amt, ew, sgn);
                cx.cur_bb().br(b_d);
                cx.cur_bb_idx = b_d;
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "ld1x2" | "ld1x3" | "ld1x4" => {
            let ptr = cx.eval_operand(module, &args[0].node);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            cx.cur_bb().load(out_s, ptr, 0, dsz);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "st1x2" | "st1x3" | "st1x4" => {
            let k: usize = match op_name { "st1x2" => 2, "st1x3" => 3, _ => 4 };
            let ptr = cx.eval_operand(module, &args[k].node);
            let vty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let vsz = cx.layout_of(vty).size.bytes() as u32;
            for j in 0..k {
                let v = cx.eval_operand(module, &args[j].node);
                cx.cur_bb().store(ptr, (j as i64) * (vsz as i64), v, vsz);
            }
            return true;
        }
        "tbl2" | "qtbl2" => {
            let t0 = cx.eval_operand(module, &args[0].node);
            let t1 = cx.eval_operand(module, &args[1].node);
            let idxs = cx.eval_operand(module, &args[2].node);
            let (n, _, _, _) = simd_shape(cx, dst_p.layout);
            let tbl = cx.func.add_local(32, 16);
            cx.cur_bb().copy_slot(tbl, 0, t0, 0, 16);
            cx.cur_bb().copy_slot(tbl, 16, t1, 0, 16);
            let tbl_ptr = cx.func.add_local(8, 8);
            cx.cur_bb().addr_local(tbl_ptr, tbl, 0);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let idx_b = cx.func.add_local(1, 1);
            let idx64 = cx.func.add_local(8, 8);
            let lim = cx.func.add_local(1, 1);
            let in_r = cx.func.add_local(1, 1);
            let ep = cx.func.add_local(8, 8);
            let out_b = cx.func.add_local(1, 1);
            cx.cur_bb().const_int(lim, 1, 32);
            for i in 0..n {
                cx.cur_bb().copy_slot(idx_b, 0, idxs, i as u32, 1);
                cx.cur_bb().cmp(in_r, idx_b, lim, 2, 1, 0);
                let b_ok = cx.func.add_block();
                let b_z = cx.func.add_block();
                let b_dn = cx.func.add_block();
                cx.cur_bb().br_cond(in_r, b_ok, b_z);
                cx.cur_bb_idx = b_ok;
                cx.cur_bb().cast_int(idx64, idx_b, 1, 0, 8, 0);
                cx.cur_bb().ptr_add(ep, tbl_ptr, idx64, 1, 0);
                cx.cur_bb().load(out_b, ep, 0, 1);
                cx.cur_bb().br(b_dn);
                cx.cur_bb_idx = b_z;
                cx.cur_bb().const_int(out_b, 1, 0);
                cx.cur_bb().br(b_dn);
                cx.cur_bb_idx = b_dn;
                cx.cur_bb().copy_slot(out_s, i as u32, out_b, 0, 1);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "ld2" | "ld3" | "ld4" => {
            let k: usize = match op_name { "ld2" => 2, "ld3" => 3, _ => 4 };
            let ptr = cx.eval_operand(module, &args[0].node);
            let out_s = cx.func.add_local(dsz.max(16), dal);
            let vsz = (dsz as usize) / k;
            let ew: usize = if rest.contains("i8") { 1 } else if rest.contains("i16") { 2 }
                else if rest.contains("i32") || rest.contains("f32") { 4 } else { 8 };
            let lanes = vsz / ew;
            let tmp = cx.func.add_local(ew as u32, (ew as u32).min(8));
            for i in 0..lanes {
                for j in 0..k {
                    let src_off = ((i * k + j) * ew) as i64;
                    let dst_off = (j * vsz + i * ew) as u32;
                    cx.cur_bb().load(tmp, ptr, src_off, ew as u32);
                    cx.cur_bb().copy_slot(out_s, dst_off, tmp, 0, ew as u32);
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return true;
        }
        "st2" | "st3" | "st4" => {
            let k: usize = match op_name { "st2" => 2, "st3" => 3, _ => 4 };
            let mut vecs = Vec::with_capacity(k);
            for j in 0..k {
                vecs.push(cx.eval_operand(module, &args[j].node));
            }
            let ptr = cx.eval_operand(module, &args[k].node);
            let vty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (lanes, ew, _, _) = simd_shape(cx, cx.layout_of(vty));
            let tmp = cx.func.add_local(ew as u32, (ew as u32).min(8));
            for i in 0..lanes {
                for j in 0..k {
                    cx.cur_bb().copy_slot(tmp, 0, vecs[j], (i * ew as usize) as u32, ew as u32);
                    cx.cur_bb().store(ptr, ((i * k + j) * ew as usize) as i64, tmp, ew as u32);
                }
            }
            return true;
        }
        _ => {}
    }
    false
}
