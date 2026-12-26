// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Lowers Rust core::intrinsics calls into ORCG01 instructions.

use rustc_middle::mir;
use rustc_middle::ty::{self, GenericArgs};
use rustc_span::Spanned;

use crate::mir_lower::{FnLowerCx, int_width_signed};
use crate::omir::{OmirAbi, OmirModule, SK_EXTERN, SL_GLOBAL};

pub fn lower_intrinsic<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    module: &mut OmirModule,
    name: &str,
    gen_args: GenericArgs<'tcx>,
    args: &[Spanned<mir::Operand<'tcx>>],
    dest: mir::Place<'tcx>,
    target: Option<mir::BasicBlock>,
) -> bool {
    let tcx = cx.tcx;
    match name {
        "abort" | "abort_immediate" | "unreachable" => {
            cx.cur_bb().trap();
            return true;
        }
        "assume" | "forget" | "cold_path" | "assert_inhabited" | "assert_zero_valid"
        | "assert_mem_uninitialized_valid" | "const_deallocate" | "prefetch_read_data"
        | "prefetch_write_data" | "prefetch_read_instruction" | "prefetch_write_instruction" => {
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "black_box" | "likely" | "unlikely" => {
            if let Some(arg) = args.first() {
                let s = cx.eval_operand(module, &arg.node);
                let dst_p = cx.lower_place(module, dest);
                let sz = dst_p.layout.size.bytes() as u32;
                if sz > 0 {
                    cx.cur_bb().store(dst_p.ptr_slot, 0, s, sz);
                }
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "ub_checks" | "contract_checks" => {
            let dst_p = cx.lower_place(module, dest);
            let tmp = cx.func.add_local(1, 1);
            let val = if name == "ub_checks" && tcx.sess.ub_checks() { 1 } else { 0 };
            cx.cur_bb().const_int(tmp, 1, val);
            cx.cur_bb().store(dst_p.ptr_slot, 0, tmp, 1);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "needs_drop" => {
            let ty = gen_args.type_at(0);
            let v = if ty.needs_drop(tcx, cx.typing_env) { 1u64 } else { 0u64 };
            let dst_p = cx.lower_place(module, dest);
            let tmp = cx.func.add_local(1, 1);
            cx.cur_bb().const_int(tmp, 1, v);
            cx.cur_bb().store(dst_p.ptr_slot, 0, tmp, 1);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "size_of" | "min_align_of" | "pref_align_of" => {
            let ty = gen_args.type_at(0);
            let ly = cx.layout_of(ty);
            let v = if name == "size_of" { ly.size.bytes() } else { ly.align.bytes() };
            let dst_p = cx.lower_place(module, dest);
            let tmp = cx.func.add_local(8, 8);
            cx.cur_bb().const_int(tmp, 8, v);
            cx.cur_bb().store(dst_p.ptr_slot, 0, tmp, 8);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "size_of_val" | "align_of_val" => {
            let ty = gen_args.type_at(0);
            let ly = cx.layout_of(ty);
            let dst_p = cx.lower_place(module, dest);
            let out_s = cx.func.add_local(8, 8);
            if !ly.is_unsized() {
                let v = if name == "size_of_val" { ly.size.bytes() } else { ly.align.bytes() };
                cx.cur_bb().const_int(out_s, 8, v);
            } else {
                let ptr_slot = cx.eval_operand(module, &args[0].node);
                let meta_slot = cx.func.add_local(8, 8);
                cx.cur_bb().copy_slot(meta_slot, 0, ptr_slot, 8, 8);
                match ty.kind() {
                    ty::Str | ty::Slice(_) => {
                        let elem = match ty.kind() {
                            ty::Str => tcx.types.u8,
                            ty::Slice(e) => e,
                            _ => unreachable!(),
                        };
                        let ely = cx.layout_of(elem);
                        if name == "align_of_val" {
                            cx.cur_bb().const_int(out_s, 8, ely.align.bytes());
                        } else {
                            let st = cx.func.add_local(8, 8);
                            cx.cur_bb().const_int(st, 8, ely.size.bytes());
                            cx.cur_bb().int_bin(22, out_s, meta_slot, st, 8, 0);
                        }
                    }
                    ty::Dynamic(..) => {
                        // VTable layout on 64-bit: [0]=drop_in_place, [8]=size, [16]=align
                        let voff = if name == "size_of_val" { 8 } else { 16 };
                        cx.cur_bb().load(out_s, meta_slot, voff, 8);
                    }
                    _ => {
                        let tail = tcx.struct_tail_for_codegen(ty, cx.typing_env);
                        let tly = cx.layout_of(tail);
                        if matches!(tail.kind(), ty::Dynamic(..)) {
                            let voff = if name == "size_of_val" { 8 } else { 16 };
                            let tail_v = cx.func.add_local(8, 8);
                            cx.cur_bb().load(tail_v, meta_slot, voff, 8);
                            if name == "align_of_val" {
                                let ha = cx.func.add_local(8, 8);
                                cx.cur_bb().const_int(ha, 8, ly.align.bytes());
                                cx.emit_max_u64(out_s, ha, tail_v);
                            } else {
                                let hs = cx.func.add_local(8, 8);
                                cx.cur_bb().const_int(hs, 8, ly.size.bytes());
                                let sum = cx.func.add_local(8, 8);
                                cx.cur_bb().int_bin(20, sum, hs, tail_v, 8, 0);
                                let ta = cx.func.add_local(8, 8);
                                cx.cur_bb().load(ta, meta_slot, 16, 8);
                                let ha = cx.func.add_local(8, 8);
                                cx.cur_bb().const_int(ha, 8, ly.align.bytes());
                                let al = cx.func.add_local(8, 8);
                                cx.emit_max_u64(al, ha, ta);
                                cx.emit_align_up_u64(out_s, sum, al);
                            }
                        } else {
                            let elem = match tail.kind() {
                                ty::Str => tcx.types.u8,
                                ty::Slice(e) => e,
                                _ => {
                                    let _ = tly;
                                    tcx.types.u8
                                }
                            };
                            let ely = cx.layout_of(elem);
                            let total_align = ly.align.bytes().max(ely.align.bytes());
                            if name == "align_of_val" {
                                cx.cur_bb().const_int(out_s, 8, total_align);
                            } else {
                                let st = cx.func.add_local(8, 8);
                                cx.cur_bb().const_int(st, 8, ely.size.bytes());
                                let tsz = cx.func.add_local(8, 8);
                                cx.cur_bb().int_bin(22, tsz, meta_slot, st, 8, 0);
                                let hs = cx.func.add_local(8, 8);
                                cx.cur_bb().const_int(hs, 8, ly.size.bytes());
                                let sum = cx.func.add_local(8, 8);
                                cx.cur_bb().int_bin(20, sum, hs, tsz, 8, 0);
                                let al = cx.func.add_local(8, 8);
                                cx.cur_bb().const_int(al, 8, total_align);
                                cx.emit_align_up_u64(out_s, sum, al);
                            }
                        }
                    }
                }
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 8);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "vtable_size" | "vtable_align" => {
            let vptr = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let out_s = cx.func.add_local(8, 8);
            let off = if name == "vtable_size" { 8 } else { 16 };
            cx.cur_bb().load(out_s, vptr, off, 8);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 8);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "transmute" | "transmute_unchecked" => {
            let src = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let sz = dst_p.layout.size.bytes() as u32;
            if sz > 0 {
                cx.cur_bb().store(dst_p.ptr_slot, 0, src, sz);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "copy_nonoverlapping" | "copy" => {
            let ty = gen_args.type_at(0);
            let ely = cx.layout_of(ty);
            let src_ptr = cx.eval_operand(module, &args[0].node);
            let dst_ptr = cx.eval_operand(module, &args[1].node);
            let cnt = cx.eval_operand(module, &args[2].node);
            let nbytes = cx.func.add_local(8, 8);
            let stride = cx.func.add_local(8, 8);
            cx.cur_bb().const_int(stride, 8, ely.size.bytes());
            cx.cur_bb().int_bin(22, nbytes, cnt, stride, 8, 0);
            if name == "copy" {
                // Use libc memmove for potentially overlapping copy
                let sym = module.intern_sym("memmove", SK_EXTERN, SL_GLOBAL);
                let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
                let ret_s = cx.func.add_local(8, 8);
                cx.cur_bb().call_direct(
                    sym,
                    ret_s,
                    &d8,
                    &[(dst_ptr, d8.clone()), (src_ptr, d8.clone()), (nbytes, d8.clone())],
                );
            } else {
                cx.cur_bb().memcpy(dst_ptr, src_ptr, nbytes);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "write_bytes" => {
            let ty = gen_args.type_at(0);
            let ely = cx.layout_of(ty);
            let dst_ptr = cx.eval_operand(module, &args[0].node);
            let val = cx.eval_operand(module, &args[1].node);
            let cnt = cx.eval_operand(module, &args[2].node);
            let nbytes = cx.func.add_local(8, 8);
            let stride = cx.func.add_local(8, 8);
            cx.cur_bb().const_int(stride, 8, ely.size.bytes());
            cx.cur_bb().int_bin(22, nbytes, cnt, stride, 8, 0);
            cx.cur_bb().memset(dst_ptr, val, nbytes);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "compare_bytes" => {
            let a = cx.eval_operand(module, &args[0].node);
            let b = cx.eval_operand(module, &args[1].node);
            let n = cx.eval_operand(module, &args[2].node);
            let dst_p = cx.lower_place(module, dest);
            let sym = module.intern_sym("memcmp", SK_EXTERN, SL_GLOBAL);
            let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
            let d4 = OmirAbi::Direct { sz: 4, is_fp: 0, ext: 2 };
            let ret_s = cx.func.add_local(4, 4);
            cx.cur_bb().call_direct(sym, ret_s, &d4, &[(a, d8.clone()), (b, d8.clone()), (n, d8)]);
            cx.cur_bb().store(dst_p.ptr_slot, 0, ret_s, 4);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "raw_eq" => {
            let ty = gen_args.type_at(0);
            let ly = cx.layout_of(ty);
            let a = cx.eval_operand(module, &args[0].node);
            let b = cx.eval_operand(module, &args[1].node);
            let dst_p = cx.lower_place(module, dest);
            let out_s = cx.func.add_local(1, 1);
            if ly.size.bytes() == 0 {
                cx.cur_bb().const_int(out_s, 1, 1);
            } else {
                let n = cx.func.add_local(8, 8);
                cx.cur_bb().const_int(n, 8, ly.size.bytes());
                let sym = module.intern_sym("memcmp", SK_EXTERN, SL_GLOBAL);
                let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
                let d4 = OmirAbi::Direct { sz: 4, is_fp: 0, ext: 2 };
                let ret_s = cx.func.add_local(4, 4);
                cx.cur_bb().call_direct(sym, ret_s, &d4, &[(a, d8.clone()), (b, d8.clone()), (n, d8)]);
                let z = cx.func.add_local(4, 4);
                cx.cur_bb().const_int(z, 4, 0);
                cx.cur_bb().cmp(out_s, ret_s, z, 0, 4, 1);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 1);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "arith_offset" | "offset" => {
            let base = cx.eval_operand(module, &args[0].node);
            let idx = cx.eval_operand(module, &args[1].node);
            let ptr_ty = args[0].node.ty(cx.body, tcx);
            let ptr_ty = cx.monomorphize(ptr_ty);
            let pointee = ptr_ty.builtin_deref(true).unwrap();
            let stride = cx.layout_of(pointee).size.bytes();
            let dst_p = cx.lower_place(module, dest);
            let out_s = cx.func.add_local(8, 8);
            cx.cur_bb().ptr_add(out_s, base, idx, stride, 1);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 8);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "ptr_offset_from" | "ptr_offset_from_unsigned" => {
            let a = cx.eval_operand(module, &args[0].node);
            let b = cx.eval_operand(module, &args[1].node);
            let ty = gen_args.type_at(0);
            let stride = cx.layout_of(ty).size.bytes().max(1);
            let diff = cx.func.add_local(8, 8);
            cx.cur_bb().int_bin(21, diff, a, b, 8, 1);
            let dst_p = cx.lower_place(module, dest);
            let out_s = cx.func.add_local(8, 8);
            if stride == 1 {
                cx.cur_bb().copy_slot(out_s, 0, diff, 0, 8);
            } else {
                let st = cx.func.add_local(8, 8);
                cx.cur_bb().const_int(st, 8, stride);
                let sgn = if name == "ptr_offset_from" { 1 } else { 0 };
                cx.cur_bb().int_bin(23, out_s, diff, st, 8, sgn);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 8);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "ctpop" | "ctlz" | "ctlz_nonzero" | "cttz" | "cttz_nonzero" | "bswap" | "bitreverse"
        | "rotate_left" | "rotate_right" => {
            let sub = match name {
                "ctpop" => 0,
                "ctlz" | "ctlz_nonzero" => 1,
                "cttz" | "cttz_nonzero" => 2,
                "bswap" => 3,
                "bitreverse" => 4,
                "rotate_left" => 5,
                "rotate_right" => 6,
                _ => unreachable!(),
            };
            let src = cx.eval_operand(module, &args[0].node);
            let amt = if sub >= 5 { cx.eval_operand(module, &args[1].node) } else { 0 };
            let sty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (w, _) = int_width_signed(cx.layout_of(sty));
            let dst_p = cx.lower_place(module, dest);
            let dsz = dst_p.layout.size.bytes() as u32;
            let out_s = cx.func.add_local((w as u32).max(8), 8);
            cx.cur_bb().bitop(sub, out_s, src, amt, w);
            if dsz != w as u32 {
                let ext_s = cx.func.add_local(dsz.max(8), 8);
                cx.cur_bb().cast_int(ext_s, out_s, w, 0, dsz as u8, 0);
                cx.cur_bb().store(dst_p.ptr_slot, 0, ext_s, dsz);
            } else {
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "wrapping_add" | "wrapping_sub" | "wrapping_mul" | "unchecked_add" | "unchecked_sub"
        | "unchecked_mul" | "unchecked_div" | "unchecked_rem" | "unchecked_shl"
        | "unchecked_shr" | "exact_div" | "disjoint_bitor" => {
            let op = match name {
                "wrapping_add" | "unchecked_add" => 20,
                "wrapping_sub" | "unchecked_sub" => 21,
                "wrapping_mul" | "unchecked_mul" => 22,
                "unchecked_div" | "exact_div" => 23,
                "unchecked_rem" => 24,
                "disjoint_bitor" => 26,
                "unchecked_shl" => 28,
                "unchecked_shr" => 29,
                _ => unreachable!(),
            };
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (w, sgn) = int_width_signed(cx.layout_of(lty));
            let dst_p = cx.lower_place(module, dest);
            let out_s = cx.func.add_local(w as u32, (w as u32).min(16));
            cx.emit_int_bin(module, op, out_s, lhs, rhs, w, sgn);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "add_with_overflow" | "sub_with_overflow" | "mul_with_overflow" => {
            let op = match name {
                "add_with_overflow" => 33,
                "sub_with_overflow" => 34,
                "mul_with_overflow" => 35,
                _ => unreachable!(),
            };
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (w, sgn) = int_width_signed(cx.layout_of(lty));
            let dst_p = cx.lower_place(module, dest);
            let ovf_off = dst_p.layout.fields.offset(1).bytes() as u32;
            let val_off = dst_p.layout.fields.offset(0).bytes() as u32;
            let dsz = dst_p.layout.size.bytes() as u32;
            let out_s = cx.func.add_local(dsz.max(16), 16);
            if val_off == 0 {
                cx.cur_bb().ovf(op, out_s, ovf_off, lhs, rhs, w, sgn);
            } else {
                let tmp = cx.func.add_local(w as u32 + 8, 16);
                cx.cur_bb().ovf(op, tmp, w as u32, lhs, rhs, w, sgn);
                cx.cur_bb().copy_slot(out_s, val_off, tmp, 0, w as u32);
                cx.cur_bb().copy_slot(out_s, ovf_off, tmp, w as u32, 1);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "saturating_add" | "saturating_sub" => {
            let op = if name == "saturating_add" { 33 } else { 34 };
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (w, sgn) = int_width_signed(cx.layout_of(lty));
            let dst_p = cx.lower_place(module, dest);
            let tmp = cx.func.add_local(w as u32 + 8, 16);
            cx.cur_bb().ovf(op, tmp, w as u32, lhs, rhs, w, sgn);
            let ovf_s = cx.func.add_local(1, 1);
            cx.cur_bb().copy_slot(ovf_s, 0, tmp, w as u32, 1);
            let res_s = cx.func.add_local(w as u32, (w as u32).min(16));
            cx.cur_bb().copy_slot(res_s, 0, tmp, 0, w as u32);
            let bb_ovf = cx.func.add_block();
            let bb_done = cx.func.add_block();
            cx.cur_bb().br_cond(ovf_s, bb_ovf, bb_done);
            cx.cur_bb_idx = bb_ovf;
            if sgn == 0 {
                let sat: u128 = if name == "saturating_add" { u128::MAX } else { 0 };
                if w == 16 {
                    cx.cur_bb().const_128(res_s, sat);
                } else {
                    cx.cur_bb().const_int(res_s, w, sat as u64);
                }
            } else {
                // Signed saturation: if result >= 0 (wrapped positive from negative), min; else max
                let zero = cx.func.add_local(w as u32, (w as u32).min(16));
                if w == 16 { cx.cur_bb().const_128(zero, 0); } else { cx.cur_bb().const_int(zero, w, 0); }
                let is_neg = cx.func.add_local(1, 1);
                cx.cur_bb().cmp(is_neg, res_s, zero, 2, w, 1);
                let bb_pos = cx.func.add_block();
                let bb_neg = cx.func.add_block();
                cx.cur_bb().br_cond(is_neg, bb_neg, bb_pos);
                let bits = (w as u32) * 8;
                let max_v: u128 = (1u128 << (bits - 1)) - 1;
                let min_v: u128 = 1u128 << (bits - 1);
                cx.cur_bb_idx = bb_neg;
                if w == 16 { cx.cur_bb().const_128(res_s, max_v); } else { cx.cur_bb().const_int(res_s, w, max_v as u64); }
                cx.cur_bb().br(bb_done);
                cx.cur_bb_idx = bb_pos;
                if w == 16 { cx.cur_bb().const_128(res_s, min_v); } else { cx.cur_bb().const_int(res_s, w, min_v as u64); }
            }
            cx.cur_bb().br(bb_done);
            cx.cur_bb_idx = bb_done;
            cx.cur_bb().store(dst_p.ptr_slot, 0, res_s, w as u32);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "select_unpredictable" => {
            let cond = cx.eval_operand(module, &args[0].node);
            let tv = cx.eval_operand(module, &args[1].node);
            let fv = cx.eval_operand(module, &args[2].node);
            let dst_p = cx.lower_place(module, dest);
            let sz = dst_p.layout.size.bytes() as u32;
            let bt = cx.func.add_block();
            let bf = cx.func.add_block();
            let bd = cx.func.add_block();
            cx.cur_bb().br_cond(cond, bt, bf);
            cx.cur_bb_idx = bt;
            if sz > 0 { cx.cur_bb().store(dst_p.ptr_slot, 0, tv, sz); }
            cx.cur_bb().br(bd);
            cx.cur_bb_idx = bf;
            if sz > 0 { cx.cur_bb().store(dst_p.ptr_slot, 0, fv, sz); }
            cx.cur_bb().br(bd);
            cx.cur_bb_idx = bd;
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "three_way_compare" => {
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let lty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let (w, sgn) = int_width_signed(cx.layout_of(lty));
            let dst_p = cx.lower_place(module, dest);
            let is_lt = cx.func.add_local(1, 1);
            let is_gt = cx.func.add_local(1, 1);
            cx.cur_bb().cmp(is_lt, lhs, rhs, 2, w, sgn);
            cx.cur_bb().cmp(is_gt, lhs, rhs, 4, w, sgn);
            let out_s = cx.func.add_local(1, 1);
            cx.cur_bb().int_bin(21, out_s, is_gt, is_lt, 1, 1);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 1);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "float_to_int_unchecked" => {
            let src = cx.eval_operand(module, &args[0].node);
            let fty = cx.monomorphize(args[0].node.ty(cx.body, tcx));
            let wf = cx.layout_of(fty).size.bytes() as u8;
            let dst_p = cx.lower_place(module, dest);
            let (wt, st) = int_width_signed(dst_p.layout);
            let out_s = cx.func.add_local(wt as u32, (wt as u32).min(8));
            cx.cur_bb().cast_f2i(out_s, src, wf, wt, st);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, wt as u32);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "fabs" | "fabsf32" | "fabsf64" | "sqrtf32" | "sqrtf64" => {
            let src = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let w = dst_p.layout.size.bytes() as u8;
            let op = if name.starts_with("sqrt") { 47 } else { 46 };
            let out_s = cx.func.add_local(w as u32, w as u32);
            cx.cur_bb().funary(op, out_s, src, w);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "caller_location" => {
            let dst_p = cx.lower_place(module, dest);
            let s = if let Some(cs) = cx.caller_loc_slot {
                cs
            } else {
                let cval = tcx.span_as_caller_location(cx.body.span);
                cx.emit_const_value(module, cval, dst_p.layout)
            };
            cx.cur_bb().store(dst_p.ptr_slot, 0, s, 8);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "type_name" => {
            let ty = gen_args.type_at(0);
            let name_str = format!("{}", ty);
            let dst_p = cx.lower_place(module, dest);
            let alloc_sym = cx.alloc_cx.emit_raw_rodata(module, name_str.as_bytes());
            let out_s = cx.func.add_local(16, 8);
            let p_s = cx.func.add_local(8, 8);
            let l_s = cx.func.add_local(8, 8);
            cx.cur_bb().addr_sym(p_s, alloc_sym, 0);
            cx.cur_bb().const_int(l_s, 8, name_str.len() as u64);
            cx.cur_bb().copy_slot(out_s, 0, p_s, 0, 8);
            cx.cur_bb().copy_slot(out_s, 8, l_s, 0, 8);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, 16);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "ptr_metadata" => {
            let src = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let dsz = dst_p.layout.size.bytes() as u32;
            if dsz > 0 {
                let m = cx.func.add_local(dsz, dsz.min(8));
                cx.cur_bb().copy_slot(m, 0, src, 8, dsz);
                cx.cur_bb().store(dst_p.ptr_slot, 0, m, dsz);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "aggregate_raw_ptr" => {
            let data = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let dsz = dst_p.layout.size.bytes() as u32;
            let out_s = cx.func.add_local(dsz.max(8), 8);
            cx.cur_bb().copy_slot(out_s, 0, data, 0, 8);
            if dsz == 16 && args.len() > 1 {
                let meta = cx.eval_operand(module, &args[1].node);
                cx.cur_bb().copy_slot(out_s, 8, meta, 0, 8);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "atomic_fence" | "atomic_singlethreadfence" => {
            cx.cur_bb().fence();
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "catch_unwind" | "try" => {
            let try_fn = cx.eval_operand(module, &args[0].node);
            let data_ptr = cx.eval_operand(module, &args[1].node);
            let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
            cx.cur_bb().call_indirect(try_fn, 0, &OmirAbi::Ignore, &[(data_ptr, d8)]);
            let dst_p = cx.lower_place(module, dest);
            let z = cx.func.add_local(4, 4);
            cx.cur_bb().const_int(z, 4, 0);
            cx.cur_bb().store(dst_p.ptr_slot, 0, z, 4);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "volatile_load" | "unaligned_volatile_load" => {
            let ptr = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let dsz = dst_p.layout.size.bytes() as u32;
            if dsz > 0 {
                let out_s = cx.func.add_local(dsz, (dst_p.layout.align.bytes() as u32).max(1).min(16));
                cx.cur_bb().load(out_s, ptr, 0, dsz);
                cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "volatile_store" | "unaligned_volatile_store" | "nontemporal_store" => {
            let ptr = cx.eval_operand(module, &args[0].node);
            let val = cx.eval_operand(module, &args[1].node);
            let vty = cx.monomorphize(args[1].node.ty(cx.body, tcx));
            let vsz = cx.layout_of(vty).size.bytes() as u32;
            if vsz > 0 {
                cx.cur_bb().store(ptr, 0, val, vsz);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "volatile_copy_memory" | "volatile_copy_nonoverlapping_memory" => {
            let dst_ptr = cx.eval_operand(module, &args[0].node);
            let src_ptr = cx.eval_operand(module, &args[1].node);
            let count = cx.eval_operand(module, &args[2].node);
            let ety = gen_args.type_at(0);
            let esz = cx.layout_of(ety).size.bytes();
            if esz > 0 {
                let bytes = cx.func.add_local(8, 8);
                let esz_s = cx.func.add_local(8, 8);
                cx.cur_bb().const_int(esz_s, 8, esz);
                cx.cur_bb().int_bin(22, bytes, count, esz_s, 8, 0);
                let sym = module.intern_sym("memmove", SK_EXTERN, SL_GLOBAL);
                let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
                cx.cur_bb().call_direct(sym, 0, &d8, &[(dst_ptr, d8.clone()), (src_ptr, d8.clone()), (bytes, d8.clone())]);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "volatile_set_memory" => {
            let dst_ptr = cx.eval_operand(module, &args[0].node);
            let val = cx.eval_operand(module, &args[1].node);
            let count = cx.eval_operand(module, &args[2].node);
            let ety = gen_args.type_at(0);
            let esz = cx.layout_of(ety).size.bytes();
            if esz > 0 {
                let bytes = cx.func.add_local(8, 8);
                let esz_s = cx.func.add_local(8, 8);
                cx.cur_bb().const_int(esz_s, 8, esz);
                cx.cur_bb().int_bin(22, bytes, count, esz_s, 8, 0);
                cx.cur_bb().memset(dst_ptr, val, bytes);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "is_val_statically_known" => {
            let dst_p = cx.lower_place(module, dest);
            let z = cx.func.add_local(1, 1);
            cx.cur_bb().const_int(z, 1, 0);
            cx.cur_bb().store(dst_p.ptr_slot, 0, z, 1);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "typed_swap_nonoverlapping" => {
            let p1 = cx.eval_operand(module, &args[0].node);
            let p2 = cx.eval_operand(module, &args[1].node);
            let ety = gen_args.type_at(0);
            let ly = cx.layout_of(ety);
            let sz = ly.size.bytes() as u32;
            if sz > 0 {
                let al = (ly.align.bytes() as u32).max(1).min(16);
                let t1 = cx.func.add_local(sz, al);
                let t2 = cx.func.add_local(sz, al);
                cx.cur_bb().load(t1, p1, 0, sz);
                cx.cur_bb().load(t2, p2, 0, sz);
                cx.cur_bb().store(p1, 0, t2, sz);
                cx.cur_bb().store(p2, 0, t1, sz);
            }
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "fadd_fast" | "fsub_fast" | "fmul_fast" | "fdiv_fast" | "frem_fast"
        | "fadd_algebraic" | "fsub_algebraic" | "fmul_algebraic" | "fdiv_algebraic" | "frem_algebraic" => {
            let lhs = cx.eval_operand(module, &args[0].node);
            let rhs = cx.eval_operand(module, &args[1].node);
            let dst_p = cx.lower_place(module, dest);
            let w = dst_p.layout.size.bytes() as u8;
            let out_s = cx.func.add_local(w as u32, w as u32);
            if name.starts_with("frem_") {
                let sym = module.intern_sym(if w == 8 { "fmod" } else { "fmodf" }, SK_EXTERN, SL_GLOBAL);
                let df = OmirAbi::Direct { sz: w, is_fp: 1, ext: 0 };
                cx.cur_bb().call_direct(sym, out_s, &df, &[(lhs, df.clone()), (rhs, df.clone())]);
            } else {
                let op = if name.starts_with("fadd_") { 40 }
                    else if name.starts_with("fsub_") { 41 }
                    else if name.starts_with("fmul_") { 42 }
                    else { 43 };
                cx.cur_bb().fbin(op, out_s, lhs, rhs, w);
            }
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "floorf32" | "floorf64" | "ceilf32" | "ceilf64" | "truncf32" | "truncf64"
        | "roundf32" | "roundf64" | "round_ties_even_f32" | "round_ties_even_f64"
        | "sinf32" | "sinf64" | "cosf32" | "cosf64" | "expf32" | "expf64"
        | "exp2f32" | "exp2f64" | "logf32" | "logf64" | "log2f32" | "log2f64"
        | "log10f32" | "log10f64" => {
            let src = cx.eval_operand(module, &args[0].node);
            let dst_p = cx.lower_place(module, dest);
            let w = dst_p.layout.size.bytes() as u8;
            let cfn = match name {
                "floorf32" => "floorf", "floorf64" => "floor",
                "ceilf32" => "ceilf", "ceilf64" => "ceil",
                "truncf32" => "truncf", "truncf64" => "trunc",
                "roundf32" => "roundf", "roundf64" => "round",
                "round_ties_even_f32" => "rintf", "round_ties_even_f64" => "rint",
                "sinf32" => "sinf", "sinf64" => "sin",
                "cosf32" => "cosf", "cosf64" => "cos",
                "expf32" => "expf", "expf64" => "exp",
                "exp2f32" => "exp2f", "exp2f64" => "exp2",
                "logf32" => "logf", "logf64" => "log",
                "log2f32" => "log2f", "log2f64" => "log2",
                "log10f32" => "log10f", _ => "log10",
            };
            let sym = module.intern_sym(cfn, SK_EXTERN, SL_GLOBAL);
            let df = OmirAbi::Direct { sz: w, is_fp: 1, ext: 0 };
            let out_s = cx.func.add_local(w as u32, w as u32);
            cx.cur_bb().call_direct(sym, out_s, &df, &[(src, df.clone())]);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let b = cx.bb_map[&t];
                cx.cur_bb().br(b);
            }
            return true;
        }
        "copysignf32" | "copysignf64" | "powf32" | "powf64"
        | "minnumf32" | "minnumf64" | "maxnumf32" | "maxnumf64"
        | "minimumf32" | "minimumf64" | "maximumf32" | "maximumf64"
        | "minimum_number_nsz_f32" | "minimum_number_nsz_f64"
        | "maximum_number_nsz_f32" | "maximum_number_nsz_f64" => {
            let a = cx.eval_operand(module, &args[0].node);
            let b = cx.eval_operand(module, &args[1].node);
            let dst_p = cx.lower_place(module, dest);
            let w = dst_p.layout.size.bytes() as u8;
            let cfn = if name.starts_with("copysign") { if w == 8 { "copysign" } else { "copysignf" } }
                else if name.starts_with("pow") { if w == 8 { "pow" } else { "powf" } }
                else if name.starts_with("min") { if w == 8 { "fmin" } else { "fminf" } }
                else { if w == 8 { "fmax" } else { "fmaxf" } };
            let sym = module.intern_sym(cfn, SK_EXTERN, SL_GLOBAL);
            let df = OmirAbi::Direct { sz: w, is_fp: 1, ext: 0 };
            let out_s = cx.func.add_local(w as u32, w as u32);
            cx.cur_bb().call_direct(sym, out_s, &df, &[(a, df.clone()), (b, df.clone())]);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let bb = cx.bb_map[&t];
                cx.cur_bb().br(bb);
            }
            return true;
        }
        "fmaf32" | "fmaf64" | "fmuladdf32" | "fmuladdf64" => {
            let a = cx.eval_operand(module, &args[0].node);
            let b = cx.eval_operand(module, &args[1].node);
            let c = cx.eval_operand(module, &args[2].node);
            let dst_p = cx.lower_place(module, dest);
            let w = dst_p.layout.size.bytes() as u8;
            let sym = module.intern_sym(if w == 8 { "fma" } else { "fmaf" }, SK_EXTERN, SL_GLOBAL);
            let df = OmirAbi::Direct { sz: w, is_fp: 1, ext: 0 };
            let out_s = cx.func.add_local(w as u32, w as u32);
            cx.cur_bb().call_direct(sym, out_s, &df, &[(a, df.clone()), (b, df.clone()), (c, df.clone())]);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let bb = cx.bb_map[&t];
                cx.cur_bb().br(bb);
            }
            return true;
        }
        "powif32" | "powif64" => {
            let a = cx.eval_operand(module, &args[0].node);
            let exp_i = cx.eval_operand(module, &args[1].node);
            let dst_p = cx.lower_place(module, dest);
            let w = dst_p.layout.size.bytes() as u8;
            let exp_f = cx.func.add_local(w as u32, w as u32);
            cx.cur_bb().cast_i2f(exp_f, exp_i, 4, 1, w);
            let sym = module.intern_sym(if w == 8 { "pow" } else { "powf" }, SK_EXTERN, SL_GLOBAL);
            let df = OmirAbi::Direct { sz: w, is_fp: 1, ext: 0 };
            let out_s = cx.func.add_local(w as u32, w as u32);
            cx.cur_bb().call_direct(sym, out_s, &df, &[(a, df.clone()), (exp_f, df.clone())]);
            cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
            if let Some(t) = target {
                let bb = cx.bb_map[&t];
                cx.cur_bb().br(bb);
            }
            return true;
        }
        _ if name.starts_with("simd_") => {
            return crate::simd::lower_simd_intrinsic(cx, module, name, gen_args, args, dest, target);
        }
        _ if name.starts_with("atomic_") => {
            return lower_atomic_intrinsic(cx, module, name, gen_args, args, dest, target);
        }
        _ => {}
    }
    false
}

fn lower_atomic_intrinsic<'tcx>(
    cx: &mut FnLowerCx<'_, 'tcx>,
    module: &mut OmirModule,
    name: &str,
    gen_args: GenericArgs<'tcx>,
    args: &[Spanned<mir::Operand<'tcx>>],
    dest: mir::Place<'tcx>,
    target: Option<mir::BasicBlock>,
) -> bool {
    let ty = gen_args.type_at(0);
    let w = cx.layout_of(ty).size.bytes() as u8;
    let dst_p = cx.lower_place(module, dest);
    if name.starts_with("atomic_load") {
        let ptr = cx.eval_operand(module, &args[0].node);
        let out_s = cx.func.add_local(w as u32, (w as u32).min(8));
        cx.cur_bb().atomic_load(out_s, ptr, w);
        cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
    } else if name.starts_with("atomic_store") {
        let ptr = cx.eval_operand(module, &args[0].node);
        let val = cx.eval_operand(module, &args[1].node);
        cx.cur_bb().atomic_store(ptr, val, w);
    } else if name.starts_with("atomic_cxchg") {
        let ptr = cx.eval_operand(module, &args[0].node);
        let exp = cx.eval_operand(module, &args[1].node);
        let newv = cx.eval_operand(module, &args[2].node);
        let dsz = dst_p.layout.size.bytes() as u32;
        let ok_off = dst_p.layout.fields.offset(1).bytes() as u32;
        let out_s = cx.func.add_local(dsz.max(16), 8);
        cx.cur_bb().atomic_cxchg(out_s, ok_off, ptr, exp, newv, w);
        cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
    } else {
        let sub = if name.starts_with("atomic_xchg") {
            0
        } else if name.starts_with("atomic_xadd") {
            1
        } else if name.starts_with("atomic_xsub") {
            2
        } else if name.starts_with("atomic_and") {
            3
        } else if name.starts_with("atomic_nand") {
            4
        } else if name.starts_with("atomic_or") {
            5
        } else if name.starts_with("atomic_xor") {
            6
        } else {
            return false;
        };
        let ptr = cx.eval_operand(module, &args[0].node);
        let val = cx.eval_operand(module, &args[1].node);
        let out_s = cx.func.add_local(w as u32, (w as u32).min(8));
        cx.cur_bb().atomic_rmw(sub, out_s, ptr, val, w);
        cx.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
    }
    if let Some(t) = target {
        let b = cx.bb_map[&t];
        cx.cur_bb().br(b);
    }
    true
}
