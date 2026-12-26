// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Lowers portable Rust simd_* intrinsics and AArch64 NEON/barrier LLVM intrinsics
// into bit-exact scalar lane OMIR01 sequences (zero LLVM dependency).

use rustc_abi::{BackendRepr, Primitive};
use rustc_middle::mir;
use rustc_middle::ty::layout::TyAndLayout;
use rustc_middle::ty::{self, GenericArgs};
use rustc_span::Spanned;

use crate::mir_lower::{FnLowerCx, int_width_signed};
use crate::omir::OmirModule;

fn simd_shape<'tcx>(ly: TyAndLayout<'tcx>) -> (usize, u8, u8, bool) {
    match ly.backend_repr {
        BackendRepr::SimdVector { element, count } => {
            let (w, sgn, is_fp) = match element.primitive() {
                Primitive::Bool => (1, 0, false),
                Primitive::Int(i, s) => (i.size().bytes() as u8, if s.is_signed() { 1 } else { 0 }, false),
                Primitive::Float(f) => (f.size().bytes() as u8, 0, true),
                Primitive::Pointer(_) => (8, 0, false),
            };
            (count.as_u64() as usize, w, sgn, is_fp)
        }
        _ => {
            let sz = ly.size.bytes() as usize;
            (sz, 1, 0, false)
        }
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

    match name {
        "simd_eq" | "simd_ne" | "simd_lt" | "simd_le" | "simd_gt" | "simd_ge" => {
            let pred = match name {
                "simd_eq" => 0, "simd_ne" => 1, "simd_lt" => 2,
                "simd_le" => 3, "simd_gt" => 4, _ => 5,
            };
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, sgn, is_fp) = simd_shape(cx.layout_of(lty));
            let (_, dw, _, _) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let c = cx.func.add_local(1, 1);
            let z = cx.func.add_local(dw as u32, (dw as u32).min(8));
            let c_ext = cx.func.add_local(dw as u32, (dw as u32).min(8));
            let lane_out = cx.func.add_local(dw as u32, (dw as u32).min(8));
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
                // mask = 0 - (c as dw): 0 if false, 0xff..ff if true
                cx.cur_bb().cast_int(c_ext, c, 1, 0, dw, 0);
                cx.cur_bb().int_bin(21, lane_out, z, c_ext, dw, 0);
                cx.cur_bb().copy_slot(out_s, doff, lane_out, 0, dw as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_bitmask" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, _, _) = simd_shape(cx.layout_of(sty));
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
        | "simd_shl" | "simd_shr" => {
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, sgn, is_fp) = simd_shape(cx.layout_of(lty));
            let out_s = cx.func.add_local(dsz.max(16), 16);
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, lhs, off, ew as u32);
                cx.cur_bb().copy_slot(b, 0, rhs, off, ew as u32);
                if is_fp {
                    let op = match name {
                        "simd_add" => 40, "simd_sub" => 41, "simd_mul" => 42, _ => 43,
                    };
                    cx.cur_bb().fbin(op, r, a, b, ew);
                } else {
                    let op = match name {
                        "simd_add" => 20, "simd_sub" => 21, "simd_mul" => 22,
                        "simd_and" => 25, "simd_or" => 26, "simd_xor" => 27,
                        "simd_shl" => 28, _ => 29,
                    };
                    cx.cur_bb().int_bin(op, r, a, b, ew, sgn);
                }
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_splat" => {
            let val = cx.eval_operand(module, &args[0].node);
            let (n, ew, _, _) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
            for i in 0..n {
                cx.cur_bb().copy_slot(out_s, (i * ew as usize) as u32, val, 0, ew as u32);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_extract" => {
            let vec = cx.eval_operand(module, &args[0].node);
            let idx = cx.eval_operand(module, &args[1].node);
            let vty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (_, ew, _, _) = simd_shape(cx.layout_of(vty));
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
            let (_, ew, _, _) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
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
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (ln, ew, _, _) = simd_shape(cx.layout_of(lty));
            let (dn, _, _, _) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
            // Extract constant shuffle indices either from args[2] or from const generic param
            let indices: Vec<u32> = if args.len() >= 3 {
                let idx_op = &args[2].node;
                if let mir::Operand::Constant(c) = idx_op {
                    let mc = cx.monomorphize(c.const_);
                    let cv = mc.eval(tcx, cx.typing_env, c.span).unwrap();
                    extract_u32_array(tcx, cv, dn)
                } else {
                    panic!("simd_shuffle requires constant index array")
                }
            } else {
                // simd_shuffle_const_generic<T, U, const IDX: [u32; N]>
                let c_param = gen_args.const_at(2);
                let valtree = c_param.to_value();
                extract_u32_array(tcx, tcx.valtree_to_const_val(valtree), dn)
            };
            for (di, &si) in indices.iter().enumerate().take(dn) {
                let si = si as usize;
                let (src_slot, lane_idx) = if si < ln { (lhs, si) } else { (rhs, si - ln) };
                cx.cur_bb().copy_slot(
                    out_s,
                    (di * ew as usize) as u32,
                    src_slot,
                    (lane_idx * ew as usize) as u32,
                    ew as u32,
                );
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_cast" | "simd_as" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, sw, ssgn, sfp) = simd_shape(cx.layout_of(sty));
            let (_, dw, dsgn, dfp) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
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
        "simd_select" | "simd_select_bitmask" => {
            let mask = cx.eval_operand(module, &args[0].node);
            let tv = cx.eval_operand(module, &args[1].node);
            let fv = cx.eval_operand(module, &args[2].node);
            let mty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (_, mw, _, _) = simd_shape(cx.layout_of(mty));
            let (n, ew, _, _) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
            let ml = cx.func.add_local(mw as u32, (mw as u32).min(8));
            let mz = cx.func.add_local(mw as u32, (mw as u32).min(8));
            let cond = cx.func.add_local(1, 1);
            cx.cur_bb().const_int(mz, mw, 0);
            for i in 0..n {
                cx.cur_bb().copy_slot(ml, 0, mask, (i * mw as usize) as u32, mw as u32);
                cx.cur_bb().cmp(cond, ml, mz, 1, mw, 0);
                let bt = cx.func.add_block();
                let bf = cx.func.add_block();
                let bd = cx.func.add_block();
                cx.cur_bb().br_cond(cond, bt, bf);
                let off = (i * ew as usize) as u32;
                cx.cur_bb_idx = bt;
                cx.cur_bb().copy_slot(out_s, off, tv, off, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bf;
                cx.cur_bb().copy_slot(out_s, off, fv, off, ew as u32);
                cx.cur_bb().br(bd);
                cx.cur_bb_idx = bd;
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
        }
        "simd_reduce_or" | "simd_reduce_and" | "simd_reduce_xor" | "simd_reduce_add_ordered"
        | "simd_reduce_any" | "simd_reduce_all" => {
            let src = cx.eval_operand(module, &args[0].node);
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (n, ew, sgn, is_fp) = simd_shape(cx.layout_of(sty));
            let acc = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let cur = cx.func.add_local(ew as u32, (ew as u32).min(8));
            cx.cur_bb().copy_slot(acc, 0, src, 0, ew as u32);
            let op = match name {
                "simd_reduce_or" | "simd_reduce_any" => 26,
                "simd_reduce_and" | "simd_reduce_all" => 25,
                "simd_reduce_xor" => 27,
                _ => 20,
            };
            for i in 1..n {
                cx.cur_bb().copy_slot(cur, 0, src, (i * ew as usize) as u32, ew as u32);
                if is_fp && op == 20 {
                    cx.cur_bb().fbin(40, acc, acc, cur, ew);
                } else {
                    cx.cur_bb().int_bin(op, acc, acc, cur, ew, sgn);
                }
            }
            if name == "simd_reduce_any" || name == "simd_reduce_all" {
                let z = cx.func.add_local(ew as u32, (ew as u32).min(8));
                let res = cx.func.add_local(1, 1);
                cx.cur_bb().const_int(z, ew, 0);
                cx.cur_bb().cmp(res, acc, z, 1, ew, 0);
                cx.cur_bb().store(dst_p.ptr_slot, 0, res, 1);
            } else {
                cx.cur_bb().store(dst_p.ptr_slot, 0, acc, dsz);
            }
        }
        "simd_bswap" | "simd_bitreverse" | "simd_ctlz" | "simd_cttz" | "simd_ctpop" => {
            let sub = match name {
                "simd_ctpop" => 0, "simd_ctlz" => 1, "simd_cttz" => 2,
                "simd_bswap" => 3, _ => 4,
            };
            let src = cx.eval_operand(module, &args[0].node);
            let (n, ew, _, _) = simd_shape(dst_p.layout);
            let out_s = cx.func.add_local(dsz.max(16), 16);
            let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
            let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
            for i in 0..n {
                let off = (i * ew as usize) as u32;
                cx.cur_bb().copy_slot(a, 0, src, off, ew as u32);
                cx.cur_bb().bitop(sub, r, a, 0, ew);
                cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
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

fn extract_u32_array<'tcx>(tcx: ty::TyCtxt<'tcx>, cv: mir::ConstValue, n: usize) -> Vec<u32> {
    let mut out = Vec::with_capacity(n);
    match cv {
        mir::ConstValue::Indirect { alloc_id, offset } => {
            let alloc = tcx.global_alloc(alloc_id).unwrap_memory();
            let raw = alloc.inner().inspect_with_uninit_and_ptr_outside_interpreter(
                offset.bytes() as usize..(offset.bytes() as usize + n * 4),
            );
            for i in 0..n {
                out.push(u32::from_le_bytes(raw[i * 4..i * 4 + 4].try_into().unwrap()));
            }
        }
        mir::ConstValue::Scalar(rustc_middle::mir::interpret::Scalar::Int(si)) => {
            let bits = si.to_bits(si.size());
            for i in 0..n {
                out.push(((bits >> (i * 32)) & 0xffffffff) as u32);
            }
        }
        _ => panic!("unsupported simd_shuffle index const: {:?}", cv),
    }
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
    let tcx = cx.tcx;
    let dst_p = cx.lower_place(module, dest);
    let dsz = dst_p.layout.size.bytes() as u32;

    if llvm_name.contains("aarch64.isb")
        || llvm_name.contains("aarch64.dsb")
        || llvm_name.contains("aarch64.dmb")
        || llvm_name.contains("aarch64.hint")
    {
        cx.cur_bb().fence();
    } else if llvm_name.starts_with("llvm.aarch64.neon.umull")
        || llvm_name.starts_with("llvm.aarch64.neon.smull")
    {
        let sgn: u8 = if llvm_name.contains(".smull") { 1 } else { 0 };
        let lhs = cx.eval_operand(module, &args[0].node);
        let rhs = cx.eval_operand(module, &args[1].node);
        let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
        let (n, sw, _, _) = simd_shape(cx.layout_of(lty));
        let (_, dw, _, _) = simd_shape(dst_p.layout);
        let out_s = cx.func.add_local(dsz.max(16), 16);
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
    } else if llvm_name.starts_with("llvm.aarch64.neon.rbit") {
        let src = cx.eval_operand(module, &args[0].node);
        let (n, ew, _, _) = simd_shape(dst_p.layout);
        let out_s = cx.func.add_local(dsz.max(16), 16);
        let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
        let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
        for i in 0..n {
            let off = (i * ew as usize) as u32;
            cx.cur_bb().copy_slot(a, 0, src, off, ew as u32);
            cx.cur_bb().bitop(4, r, a, 0, ew);
            cx.cur_bb().copy_slot(out_s, off, r, 0, ew as u32);
        }
        cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
    } else if llvm_name.starts_with("llvm.aarch64.neon.addp") {
        let lhs = cx.eval_operand(module, &args[0].node);
        let rhs = cx.eval_operand(module, &args[1].node);
        let (n, ew, sgn, is_fp) = simd_shape(dst_p.layout);
        let out_s = cx.func.add_local(dsz.max(16), 16);
        let a = cx.func.add_local(ew as u32, (ew as u32).min(8));
        let b = cx.func.add_local(ew as u32, (ew as u32).min(8));
        let r = cx.func.add_local(ew as u32, (ew as u32).min(8));
        for i in 0..n {
            let (src_s, pair_i) = if i < n / 2 { (lhs, i * 2) } else { (rhs, (i - n / 2) * 2) };
            cx.cur_bb().copy_slot(a, 0, src_s, (pair_i * ew as usize) as u32, ew as u32);
            cx.cur_bb().copy_slot(b, 0, src_s, ((pair_i + 1) * ew as usize) as u32, ew as u32);
            if is_fp {
                cx.cur_bb().fbin(40, r, a, b, ew);
            } else {
                cx.cur_bb().int_bin(20, r, a, b, ew, sgn);
            }
            cx.cur_bb().copy_slot(out_s, (i * ew as usize) as u32, r, 0, ew as u32);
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
