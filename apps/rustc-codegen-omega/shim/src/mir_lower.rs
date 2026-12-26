// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Lowers monomorphized rustc MIR bodies (rvalues, statements, terminators, calls) into ORCG01.

use std::collections::HashMap;

use rustc_abi::{BackendRepr, ExternAbi, FieldIdx, Primitive};
use rustc_middle::mir::{
    self, BinOp, CastKind, NonDivergingIntrinsic, Rvalue, StatementKind, TerminatorKind, UnOp,
};
use rustc_middle::ty::adjustment::PointerCoercion;
use rustc_middle::ty::layout::{LayoutCx, TyAndLayout};
use rustc_middle::ty::{self, Instance, InstanceKind, ShimKind, Ty, TyCtxt, TypingEnv};
use rustc_span::Spanned;
use rustc_target::callconv::FnAbi;

use crate::abi::arg_abi_to_omir;
use crate::alloc::AllocCx;
use crate::intrinsics::lower_intrinsic;
use crate::omir::{OmirAbi, OmirBlock, OmirFunc, OmirModule, SK_EXTERN, SL_GLOBAL};

pub struct PlaceAddr<'tcx> {
    pub ptr_slot: u32,
    pub meta_slot: Option<u32>,
    pub layout: TyAndLayout<'tcx>,
}

pub fn int_width_signed<'tcx>(layout: TyAndLayout<'tcx>) -> (u8, u8) {
    let w = (layout.size.bytes() as u8).max(1);
    let sgn = match layout.backend_repr {
        BackendRepr::Scalar(s) => match s.primitive() {
            Primitive::Int(_, signed) => if signed.is_signed() { 1 } else { 0 },
            _ => 0,
        },
        _ => 0,
    };
    (w, sgn)
}

pub fn is_float_layout<'tcx>(layout: TyAndLayout<'tcx>) -> bool {
    matches!(layout.backend_repr, BackendRepr::Scalar(s) if matches!(s.primitive(), Primitive::Float(_)))
}

pub struct FnLowerCx<'a, 'tcx> {
    pub tcx: TyCtxt<'tcx>,
    pub typing_env: TypingEnv<'tcx>,
    pub instance: Instance<'tcx>,
    pub body: &'tcx mir::Body<'tcx>,
    pub alloc_cx: &'a mut AllocCx<'tcx>,
    pub func: OmirFunc,
    pub local_slots: Vec<u32>,
    pub bb_map: HashMap<mir::BasicBlock, u32>,
    pub cur_bb_idx: u32,
    pub caller_loc_slot: Option<u32>,
}

impl<'a, 'tcx> FnLowerCx<'a, 'tcx> {
    pub fn cur_bb(&mut self) -> &mut OmirBlock {
        &mut self.func.blocks[self.cur_bb_idx as usize]
    }

    pub fn monomorphize<T: ty::TypeFoldable<TyCtxt<'tcx>> + Copy>(&self, v: T) -> T {
        self.instance.instantiate_mir_and_normalize_erasing_regions(
            self.tcx,
            self.typing_env,
            ty::EarlyBinder::bind(self.tcx, v),
        )
    }

    pub fn layout_of(&self, ty: Ty<'tcx>) -> TyAndLayout<'tcx> {
        let ty = self.monomorphize(ty);
        self.tcx
            .layout_of(self.typing_env.as_query_input(ty))
            .unwrap_or_else(|e| panic!("omega-cg layout_of({:?}) failed: {:?}", ty, e))
    }

    pub fn emit_max_u64(&mut self, dst: u32, a: u32, b: u32) {
        let cond = self.func.add_local(1, 1);
        self.cur_bb().cmp(cond, a, b, 4, 8, 0);
        let ba = self.func.add_block();
        let bb = self.func.add_block();
        let bd = self.func.add_block();
        self.cur_bb().br_cond(cond, ba, bb);
        self.cur_bb_idx = ba;
        self.cur_bb().copy_slot(dst, 0, a, 0, 8);
        self.cur_bb().br(bd);
        self.cur_bb_idx = bb;
        self.cur_bb().copy_slot(dst, 0, b, 0, 8);
        self.cur_bb().br(bd);
        self.cur_bb_idx = bd;
    }

    pub fn emit_align_up_u64(&mut self, dst: u32, val: u32, align: u32) {
        let one = self.func.add_local(8, 8);
        let mask = self.func.add_local(8, 8);
        let nmask = self.func.add_local(8, 8);
        let sum = self.func.add_local(8, 8);
        self.cur_bb().const_int(one, 8, 1);
        self.cur_bb().int_bin(21, mask, align, one, 8, 0);
        self.cur_bb().int_bin(20, sum, val, mask, 8, 0);
        self.cur_bb().not(nmask, mask, 8, 0);
        self.cur_bb().int_bin(25, dst, sum, nmask, 8, 0);
    }

    pub fn emit_int_bin(
        &mut self,
        module: &mut OmirModule,
        op: u8,
        dst: u32,
        lhs: u32,
        rhs: u32,
        w: u8,
        sgn: u8,
    ) {
        if w == 16 && (op == 23 || op == 24) {
            let helper = match (op, sgn) {
                (23, 0) => "__udivti3",
                (23, _) => "__divti3",
                (24, 0) => "__umodti3",
                _ => "__modti3",
            };
            let sym = module.intern_sym(helper, SK_EXTERN, SL_GLOBAL);
            let d16 = OmirAbi::Direct { sz: 16, is_fp: 0, ext: 0 };
            self.cur_bb().call_direct(sym, dst, &d16, &[(lhs, d16.clone()), (rhs, d16.clone())]);
            return;
        }
        self.cur_bb().int_bin(op, dst, lhs, rhs, w, sgn);
    }

    pub fn lower_rvalue(
        &mut self,
        module: &mut OmirModule,
        dest: mir::Place<'tcx>,
        rv: &Rvalue<'tcx>,
    ) {
        let dst_p = self.lower_place(module, dest);
        let dsz = dst_p.layout.size.bytes() as u32;
        match rv {
            Rvalue::Use(op, _) => {
                let s = self.eval_operand(module, op);
                if dsz > 0 {
                    self.cur_bb().store(dst_p.ptr_slot, 0, s, dsz);
                }
            }
            Rvalue::CopyForDeref(p) => {
                let pa = self.lower_place(module, *p);
                let sz = pa.layout.size.bytes() as u32;
                if sz > 0 {
                    let tmp = self.func.add_local(sz, (pa.layout.align.bytes() as u32).max(1).min(16));
                    self.cur_bb().load(tmp, pa.ptr_slot, 0, sz);
                    self.cur_bb().store(dst_p.ptr_slot, 0, tmp, sz);
                }
            }
            Rvalue::Repeat(op, cnt) => {
                let val = self.eval_operand(module, op);
                let c = self.monomorphize(*cnt);
                let n = c.try_to_target_usize(self.tcx).unwrap_or(0);
                let elem_ty = self.monomorphize(op.ty(self.body, self.tcx));
                let esz = self.layout_of(elem_ty).size.bytes();
                if esz > 0 && n > 0 {
                    if esz == 1 && n >= 16 {
                        let len_s = self.func.add_local(8, 8);
                        self.cur_bb().const_int(len_s, 8, n);
                        self.cur_bb().memset(dst_p.ptr_slot, val, len_s);
                    } else {
                        for i in 0..n {
                            self.cur_bb().store(dst_p.ptr_slot, (i * esz) as i64, val, esz as u32);
                        }
                    }
                }
            }
            Rvalue::Ref(_, _, place) | Rvalue::RawPtr(_, place) => {
                let pa = self.lower_place(module, *place);
                self.cur_bb().store(dst_p.ptr_slot, 0, pa.ptr_slot, 8);
                if let Some(ms) = pa.meta_slot {
                    self.cur_bb().store(dst_p.ptr_slot, 8, ms, 8);
                }
            }
            Rvalue::Reborrow(_, _, place) => {
                let s = self.eval_operand(module, &mir::Operand::Copy(*place));
                if dsz > 0 {
                    self.cur_bb().store(dst_p.ptr_slot, 0, s, dsz);
                }
            }
            Rvalue::ThreadLocalRef(def_id) => {
                let tmp = self.func.add_local(8, 8);
                if !def_id.is_local() && self.tcx.needs_thread_local_shim(*def_id) {
                    let shim_inst = Instance {
                        def: InstanceKind::Shim(ShimKind::ThreadLocal(*def_id)),
                        args: ty::GenericArgs::empty(),
                    };
                    let sym = self.alloc_cx.sym_for_instance(module, shim_inst);
                    let ret_abi = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
                    self.cur_bb().call_direct(sym, tmp, &ret_abi, &[]);
                } else {
                    let sym = self.alloc_cx.sym_for_static(module, *def_id);
                    self.cur_bb().tls_addr(tmp, sym);
                }
                self.cur_bb().store(dst_p.ptr_slot, 0, tmp, 8);
            }
            Rvalue::Discriminant(place) => {
                let pa = self.lower_place(module, *place);
                let tmp = self.func.add_local(dsz.max(1), (dsz.max(1)).min(16));
                self.emit_read_discriminant(tmp, dst_p.layout, &pa);
                if dsz > 0 {
                    self.cur_bb().store(dst_p.ptr_slot, 0, tmp, dsz);
                }
            }
            Rvalue::UnaryOp(uop, op) => {
                let src = self.eval_operand(module, op);
                let sty = self.monomorphize(op.ty(self.body, self.tcx));
                let sly = self.layout_of(sty);
                match uop {
                    UnOp::PtrMetadata => {
                        if dsz > 0 {
                            let tmp = self.func.add_local(dsz, dsz.min(8));
                            self.cur_bb().copy_slot(tmp, 0, src, 8, dsz);
                            self.cur_bb().store(dst_p.ptr_slot, 0, tmp, dsz);
                        }
                    }
                    UnOp::Neg => {
                        let tmp = self.func.add_local(dsz.max(1), (dsz.max(1)).min(16));
                        if is_float_layout(sly) {
                            self.cur_bb().funary(44, tmp, src, dsz as u8);
                        } else {
                            self.cur_bb().neg(tmp, src, dsz as u8);
                        }
                        self.cur_bb().store(dst_p.ptr_slot, 0, tmp, dsz);
                    }
                    UnOp::Not => {
                        let tmp = self.func.add_local(dsz.max(1), (dsz.max(1)).min(16));
                        let is_bool = if sty.is_bool() { 1 } else { 0 };
                        self.cur_bb().not(tmp, src, dsz as u8, is_bool);
                        self.cur_bb().store(dst_p.ptr_slot, 0, tmp, dsz);
                    }
                }
            }
            Rvalue::BinaryOp(bop, pair) => {
                let (lhs_op, rhs_op) = &**pair;
                self.lower_binop(module, &dst_p, *bop, lhs_op, rhs_op);
            }
            Rvalue::Cast(kind, op, dst_ty) => {
                self.lower_cast(module, &dst_p, *kind, op, self.monomorphize(*dst_ty));
            }
            Rvalue::Aggregate(kind, fields) => {
                self.lower_aggregate(module, &dst_p, &**kind, fields);
            }
            Rvalue::WrapUnsafeBinder(op, _) => {
                let s = self.eval_operand(module, op);
                if dsz > 0 {
                    self.cur_bb().store(dst_p.ptr_slot, 0, s, dsz);
                }
            }
        }
    }

    fn lower_binop(
        &mut self,
        module: &mut OmirModule,
        dst_p: &PlaceAddr<'tcx>,
        bop: BinOp,
        lhs_op: &mir::Operand<'tcx>,
        rhs_op: &mir::Operand<'tcx>,
    ) {
        let lhs = self.eval_operand(module, lhs_op);
        let rhs = self.eval_operand(module, rhs_op);
        let lty = self.monomorphize(lhs_op.ty(self.body, self.tcx));
        let lly = self.layout_of(lty);
        let dsz = dst_p.layout.size.bytes() as u32;

        if matches!(bop, BinOp::Offset) {
            let pointee = lty.builtin_deref(true).unwrap();
            let stride = self.layout_of(pointee).size.bytes();
            let out_s = self.func.add_local(8, 8);
            self.cur_bb().ptr_add(out_s, lhs, rhs, stride, 1);
            self.cur_bb().store(dst_p.ptr_slot, 0, out_s, 8);
            return;
        }
        if matches!(bop, BinOp::AddWithOverflow | BinOp::SubWithOverflow | BinOp::MulWithOverflow) {
            let op = match bop {
                BinOp::AddWithOverflow => 33,
                BinOp::SubWithOverflow => 34,
                _ => 35,
            };
            let (w, sgn) = int_width_signed(lly);
            let ovf_off = dst_p.layout.fields.offset(1).bytes() as u32;
            let val_off = dst_p.layout.fields.offset(0).bytes() as u32;
            let out_s = self.func.add_local(dsz.max(16), 16);
            if val_off == 0 {
                self.cur_bb().ovf(op, out_s, ovf_off, lhs, rhs, w, sgn);
            } else {
                let tmp = self.func.add_local(w as u32 + 8, 16);
                self.cur_bb().ovf(op, tmp, w as u32, lhs, rhs, w, sgn);
                self.cur_bb().copy_slot(out_s, val_off, tmp, 0, w as u32);
                self.cur_bb().copy_slot(out_s, ovf_off, tmp, w as u32, 1);
            }
            self.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
            return;
        }
        if lly.size.bytes() == 16 && matches!(lty.kind(), ty::RawPtr(..)) {
            let pred = match bop {
                BinOp::Eq => 0, BinOp::Ne => 1, BinOp::Lt => 2, BinOp::Le => 3, BinOp::Gt => 4, _ => 5,
            };
            let out_s = self.func.add_local(1, 1);
            let p1 = self.func.add_local(8, 8);
            let p2 = self.func.add_local(8, 8);
            let m1 = self.func.add_local(8, 8);
            let m2 = self.func.add_local(8, 8);
            self.cur_bb().copy_slot(p1, 0, lhs, 0, 8);
            self.cur_bb().copy_slot(p2, 0, rhs, 0, 8);
            self.cur_bb().copy_slot(m1, 0, lhs, 8, 8);
            self.cur_bb().copy_slot(m2, 0, rhs, 8, 8);
            let peq = self.func.add_local(1, 1);
            self.cur_bb().cmp(peq, p1, p2, 0, 8, 0);
            let b_eq = self.func.add_block();
            let b_ne = self.func.add_block();
            let b_dn = self.func.add_block();
            self.cur_bb().br_cond(peq, b_eq, b_ne);
            self.cur_bb_idx = b_eq;
            self.cur_bb().cmp(out_s, m1, m2, pred, 8, 0);
            self.cur_bb().br(b_dn);
            self.cur_bb_idx = b_ne;
            self.cur_bb().cmp(out_s, p1, p2, pred, 8, 0);
            self.cur_bb().br(b_dn);
            self.cur_bb_idx = b_dn;
            self.cur_bb().store(dst_p.ptr_slot, 0, out_s, 1);
            return;
        }
        if is_float_layout(lly) {
            let w = lly.size.bytes() as u8;
            match bop {
                BinOp::Add | BinOp::Sub | BinOp::Mul | BinOp::Div => {
                    let op = match bop { BinOp::Add => 40, BinOp::Sub => 41, BinOp::Mul => 42, _ => 43 };
                    let out_s = self.func.add_local(w as u32, w as u32);
                    self.cur_bb().fbin(op, out_s, lhs, rhs, w);
                    self.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
                }
                BinOp::Rem => {
                    let sym = module.intern_sym(if w == 8 { "fmod" } else { "fmodf" }, SK_EXTERN, SL_GLOBAL);
                    let df = OmirAbi::Direct { sz: w, is_fp: 1, ext: 0 };
                    let out_s = self.func.add_local(w as u32, w as u32);
                    self.cur_bb().call_direct(sym, out_s, &df, &[(lhs, df.clone()), (rhs, df.clone())]);
                    self.cur_bb().store(dst_p.ptr_slot, 0, out_s, w as u32);
                }
                BinOp::Eq | BinOp::Ne | BinOp::Lt | BinOp::Le | BinOp::Gt | BinOp::Ge => {
                    let pred = match bop {
                        BinOp::Eq => 0, BinOp::Ne => 1, BinOp::Lt => 2, BinOp::Le => 3, BinOp::Gt => 4, _ => 5,
                    };
                    let out_s = self.func.add_local(1, 1);
                    self.cur_bb().fcmp(out_s, lhs, rhs, pred, w);
                    self.cur_bb().store(dst_p.ptr_slot, 0, out_s, 1);
                }
                _ => panic!("unsupported float binop {:?}", bop),
            }
            return;
        }
        let (w, sgn) = int_width_signed(lly);
        if matches!(bop, BinOp::Cmp) {
            let is_lt = self.func.add_local(1, 1);
            let is_gt = self.func.add_local(1, 1);
            self.cur_bb().cmp(is_lt, lhs, rhs, 2, w, sgn);
            self.cur_bb().cmp(is_gt, lhs, rhs, 4, w, sgn);
            let out_s = self.func.add_local(1, 1);
            self.cur_bb().int_bin(21, out_s, is_gt, is_lt, 1, 1);
            self.cur_bb().store(dst_p.ptr_slot, 0, out_s, 1);
            return;
        }
        if matches!(bop, BinOp::Eq | BinOp::Ne | BinOp::Lt | BinOp::Le | BinOp::Gt | BinOp::Ge) {
            let pred = match bop {
                BinOp::Eq => 0, BinOp::Ne => 1, BinOp::Lt => 2, BinOp::Le => 3, BinOp::Gt => 4, _ => 5,
            };
            let out_s = self.func.add_local(1, 1);
            self.cur_bb().cmp(out_s, lhs, rhs, pred, w, sgn);
            self.cur_bb().store(dst_p.ptr_slot, 0, out_s, 1);
            return;
        }
        let op = match bop {
            BinOp::Add | BinOp::AddUnchecked => 20,
            BinOp::Sub | BinOp::SubUnchecked => 21,
            BinOp::Mul | BinOp::MulUnchecked => 22,
            BinOp::Div => 23,
            BinOp::Rem => 24,
            BinOp::BitAnd => 25,
            BinOp::BitOr => 26,
            BinOp::BitXor => 27,
            BinOp::Shl | BinOp::ShlUnchecked => 28,
            BinOp::Shr | BinOp::ShrUnchecked => 29,
            _ => panic!("unsupported binop {:?}", bop),
        };
        let rhs_use = if op == 28 || op == 29 {
            let rty = self.monomorphize(rhs_op.ty(self.body, self.tcx));
            let (rw, _) = int_width_signed(self.layout_of(rty));
            if rw != w {
                let r2 = self.func.add_local(w as u32, (w as u32).min(16));
                self.cur_bb().cast_int(r2, rhs, rw, 0, w, 0);
                r2
            } else {
                rhs
            }
        } else {
            rhs
        };
        let out_s = self.func.add_local(w as u32, (w as u32).min(16));
        self.emit_int_bin(module, op, out_s, lhs, rhs_use, w, sgn);
        self.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
    }

    fn lower_cast(
        &mut self,
        module: &mut OmirModule,
        dst_p: &PlaceAddr<'tcx>,
        kind: CastKind,
        op: &mir::Operand<'tcx>,
        dst_ty: Ty<'tcx>,
    ) {
        let src_ty = self.monomorphize(op.ty(self.body, self.tcx));
        let sly = self.layout_of(src_ty);
        let dly = dst_p.layout;
        let dsz = dly.size.bytes() as u32;

        match kind {
            CastKind::PointerCoercion(PointerCoercion::ReifyFnPointer(_), _)
            | CastKind::PointerCoercion(PointerCoercion::ClosureFnPointer(_), _) => {
                let inst = match src_ty.kind() {
                    ty::FnDef(def_id, args) => Instance::resolve_for_fn_ptr(
                        self.tcx,
                        self.typing_env,
                        def_id,
                        args.no_bound_vars().unwrap(),
                    )
                    .unwrap(),
                    ty::Closure(def_id, args) => {
                        Instance::resolve_closure(self.tcx, def_id, args, ty::ClosureKind::FnOnce)
                    }
                    _ => panic!("ReifyFnPointer on {:?}", src_ty),
                };
                let sym = self.alloc_cx.sym_for_instance(module, inst);
                let tmp = self.func.add_local(8, 8);
                self.cur_bb().addr_sym(tmp, sym, 0);
                self.cur_bb().store(dst_p.ptr_slot, 0, tmp, 8);
            }
            CastKind::PointerCoercion(PointerCoercion::Unsize, _) => {
                let src = self.eval_operand(module, op);
                let tmp = self.func.add_local(dsz.max(1), (dly.align.bytes() as u32).max(1).min(16));
                self.emit_unsize_coerce(module, tmp, 0, src, 0, src_ty, dst_ty);
                if dsz > 0 {
                    self.cur_bb().store(dst_p.ptr_slot, 0, tmp, dsz);
                }
            }
            CastKind::PointerCoercion(PointerCoercion::ArrayToPointer, _) => {
                let src = self.eval_operand(module, op);
                self.cur_bb().store(dst_p.ptr_slot, 0, src, 8);
            }
            CastKind::PointerCoercion(_, _)
            | CastKind::PtrToPtr
            | CastKind::FnPtrToPtr
            | CastKind::PointerExposeProvenance
            | CastKind::PointerWithExposedProvenance
            | CastKind::Transmute
            | CastKind::BoxDerefTransmute
            | CastKind::Subtype => {
                let src = self.eval_operand(module, op);
                let copy_sz = (sly.size.bytes().min(dly.size.bytes())) as u32;
                if copy_sz > 0 {
                    self.cur_bb().store(dst_p.ptr_slot, 0, src, copy_sz);
                }
            }
            CastKind::IntToInt => {
                let src = self.eval_operand(module, op);
                let (wf, sf) = int_width_signed(sly);
                let (wt, st) = int_width_signed(dly);
                let tmp = self.func.add_local(wt as u32, (wt as u32).min(16));
                self.cur_bb().cast_int(tmp, src, wf, sf, wt, st);
                self.cur_bb().store(dst_p.ptr_slot, 0, tmp, wt as u32);
            }
            CastKind::IntToFloat => {
                let src = self.eval_operand(module, op);
                let (wf, sf) = int_width_signed(sly);
                let wt = dly.size.bytes() as u8;
                let tmp = self.func.add_local(wt as u32, wt as u32);
                self.cur_bb().cast_i2f(tmp, src, wf, sf, wt);
                self.cur_bb().store(dst_p.ptr_slot, 0, tmp, wt as u32);
            }
            CastKind::FloatToInt => {
                let src = self.eval_operand(module, op);
                let wf = sly.size.bytes() as u8;
                let (wt, st) = int_width_signed(dly);
                let tmp = self.func.add_local(wt as u32, (wt as u32).min(8));
                self.cur_bb().cast_f2i(tmp, src, wf, wt, st);
                self.cur_bb().store(dst_p.ptr_slot, 0, tmp, wt as u32);
            }
            CastKind::FloatToFloat => {
                let src = self.eval_operand(module, op);
                let wf = sly.size.bytes() as u8;
                let wt = dly.size.bytes() as u8;
                let tmp = self.func.add_local(wt as u32, wt as u32);
                self.cur_bb().cast_f2f(tmp, src, wf, wt);
                self.cur_bb().store(dst_p.ptr_slot, 0, tmp, wt as u32);
            }
        }
    }

    fn lower_aggregate(
        &mut self,
        module: &mut OmirModule,
        dst_p: &PlaceAddr<'tcx>,
        kind: &mir::AggregateKind<'tcx>,
        fields: &rustc_index::IndexSlice<FieldIdx, mir::Operand<'tcx>>,
    ) {
        if matches!(kind, mir::AggregateKind::RawPtr(_, _)) {
            let dsz = dst_p.layout.size.bytes() as u32;
            if let Some(data_op) = fields.get(FieldIdx::from_usize(0)) {
                let s = self.eval_operand(module, data_op);
                self.cur_bb().store(dst_p.ptr_slot, 0, s, 8);
            }
            if dsz == 16 {
                if let Some(meta_op) = fields.get(FieldIdx::from_usize(1)) {
                    let m = self.eval_operand(module, meta_op);
                    self.cur_bb().store(dst_p.ptr_slot, 8, m, 8);
                }
            }
            return;
        }
        let lcx = LayoutCx::new(self.tcx, self.typing_env);
        let (target_ly, variant_opt, active_field) = match kind {
            mir::AggregateKind::Adt(_, vidx, _, _, af) => {
                (dst_p.layout.for_variant(&lcx, *vidx), Some(*vidx), *af)
            }
            _ => (dst_p.layout, None, None),
        };
        for (idx, op) in fields.iter_enumerated() {
            let s = self.eval_operand(module, op);
            let fidx = active_field.map_or(idx.as_usize(), |f| f.as_usize());
            let fl = target_ly.field(&lcx, fidx);
            let fsz = fl.size.bytes() as u32;
            if fsz > 0 {
                let foff = target_ly.fields.offset(fidx).bytes() as i64;
                self.cur_bb().store(dst_p.ptr_slot, foff, s, fsz);
            }
        }
        if active_field.is_none() {
            if let Some(vidx) = variant_opt {
                self.emit_set_discriminant(dst_p, vidx);
            }
        }
    }

    fn lower_call(
        &mut self,
        module: &mut OmirModule,
        func_op: &mir::Operand<'tcx>,
        args: &[Spanned<mir::Operand<'tcx>>],
        dest: mir::Place<'tcx>,
        target: Option<mir::BasicBlock>,
        call_span: rustc_span::Span,
    ) {
        let fn_ty = self.monomorphize(func_op.ty(self.body, self.tcx));
        let is_rust_call = fn_ty.fn_sig(self.tcx).abi() == ExternAbi::RustCall;
        if let ty::FnDef(def_id, gen_args) = fn_ty.kind() {
            let gen_args = gen_args.no_bound_vars().unwrap();
            if let Some(inst) = Instance::try_resolve(self.tcx, self.typing_env, def_id, gen_args)
                .ok()
                .flatten()
            {
                if matches!(inst.def, InstanceKind::Shim(ShimKind::DropGlue(_, None))) {
                    if let Some(t) = target {
                        let b = self.bb_map[&t];
                        self.cur_bb().br(b);
                    } else {
                        self.cur_bb().trap();
                    }
                    return;
                }
                if matches!(inst.def, InstanceKind::LlvmIntrinsic(_)) {
                    let sym_name = self.tcx.codegen_fn_attrs(def_id).symbol_name
                        .map(|s| s.as_str().to_string())
                        .unwrap_or_else(|| self.tcx.item_name(def_id).as_str().to_string());
                    if crate::simd::lower_llvm_intrinsic(self, module, &sym_name, args, dest, target) {
                        return;
                    }
                    panic!("omega-cg: unhandled LLVM intrinsic `{}`", sym_name);
                }
                if matches!(inst.def, InstanceKind::Intrinsic(_)) {
                    let iname = self.tcx.item_name(def_id);
                    if lower_intrinsic(self, module, iname.as_str(), inst.args, args, dest, target) {
                        return;
                    }
                    if self.tcx.intrinsic(def_id).map_or(false, |i| i.must_be_overridden) {
                        panic!("omega-cg: unhandled must_be_overridden intrinsic `{}`", iname.as_str());
                    }
                }
                let fn_abi = self
                    .tcx
                    .fn_abi_of_instance(self.typing_env.as_query_input((inst, ty::List::empty())))
                    .expect("fn_abi_of_instance");
                let needs_loc = inst.def.requires_caller_location(self.tcx);
                let call_args = self.marshal_call_args(module, fn_abi, args, is_rust_call, needs_loc, call_span);
                let dst_p = self.lower_place(module, dest);
                let dsz = dst_p.layout.size.bytes() as u32;
                let ret_slot = self.func.add_local(dsz.max(1), (dst_p.layout.align.bytes() as u32).max(1).min(16));
                let ret_abi = arg_abi_to_omir(&fn_abi.ret);
                if let InstanceKind::Virtual(_, vtable_idx) = inst.def {
                    let self_slot = self.eval_operand(module, &args[0].node);
                    let vtable_ptr = self.func.add_local(8, 8);
                    self.cur_bb().copy_slot(vtable_ptr, 0, self_slot, 8, 8);
                    let fn_ptr = self.func.add_local(8, 8);
                    self.cur_bb().load(fn_ptr, vtable_ptr, (vtable_idx as i64) * 8, 8);
                    self.cur_bb().call_indirect(fn_ptr, ret_slot, &ret_abi, &call_args);
                } else {
                    let sym = self.alloc_cx.sym_for_instance(module, inst);
                    self.cur_bb().call_direct(sym, ret_slot, &ret_abi, &call_args);
                }
                if dsz > 0 && target.is_some() {
                    self.cur_bb().store(dst_p.ptr_slot, 0, ret_slot, dsz);
                }
                match target {
                    Some(t) => { let b = self.bb_map[&t]; self.cur_bb().br(b); }
                    None => { self.cur_bb().trap(); }
                }
                return;
            }
        }
        let sig = fn_ty.fn_sig(self.tcx);
        let sig = self.tcx.normalize_erasing_late_bound_regions(self.typing_env, sig);
        let fn_abi = self
            .tcx
            .fn_abi_of_fn_ptr(self.typing_env.as_query_input((ty::Binder::dummy(sig), ty::List::empty())))
            .expect("fn_abi_of_fn_ptr");
        let fn_ptr_slot = self.eval_operand(module, func_op);
        let call_args = self.marshal_call_args(module, fn_abi, args, is_rust_call, false, call_span);
        let dst_p = self.lower_place(module, dest);
        let dsz = dst_p.layout.size.bytes() as u32;
        let ret_slot = self.func.add_local(dsz.max(1), (dst_p.layout.align.bytes() as u32).max(1).min(16));
        let ret_abi = arg_abi_to_omir(&fn_abi.ret);
        self.cur_bb().call_indirect(fn_ptr_slot, ret_slot, &ret_abi, &call_args);
        if dsz > 0 && target.is_some() {
            self.cur_bb().store(dst_p.ptr_slot, 0, ret_slot, dsz);
        }
        match target {
            Some(t) => { let b = self.bb_map[&t]; self.cur_bb().br(b); }
            None => { self.cur_bb().trap(); }
        }
    }

    fn marshal_call_args(
        &mut self,
        module: &mut OmirModule,
        fn_abi: &'tcx FnAbi<'tcx, Ty<'tcx>>,
        args: &[Spanned<mir::Operand<'tcx>>],
        is_rust_call: bool,
        needs_caller_loc: bool,
        call_span: rustc_span::Span,
    ) -> Vec<(u32, OmirAbi)> {
        let mut raw_slots: Vec<(u32, TyAndLayout<'tcx>)> = Vec::with_capacity(args.len() + 1);
        for a in args {
            let s = self.eval_operand(module, &a.node);
            let ty = self.monomorphize(a.node.ty(self.body, self.tcx));
            raw_slots.push((s, self.layout_of(ty)));
        }
        if is_rust_call && !raw_slots.is_empty() {
            if let Some((tup_slot, tup_ly)) = raw_slots.last().copied() {
                if matches!(tup_ly.ty.kind(), ty::Tuple(_)) {
                    raw_slots.pop();
                    let lcx = LayoutCx::new(self.tcx, self.typing_env);
                    for i in 0..tup_ly.fields.count() {
                        let fl = tup_ly.field(&lcx, i);
                        let fsz = fl.size.bytes() as u32;
                        let foff = tup_ly.fields.offset(i).bytes() as u32;
                        let fs = self.func.add_local(fsz.max(1), (fl.align.bytes() as u32).max(1).min(16));
                        if fsz > 0 {
                            self.cur_bb().copy_slot(fs, 0, tup_slot, foff, fsz);
                        }
                        raw_slots.push((fs, fl));
                    }
                }
            }
        }
        if needs_caller_loc {
            let loc_ly = self.layout_of(self.tcx.caller_location_ty());
            let loc_slot = if let Some(s) = self.caller_loc_slot {
                s
            } else {
                let cv = self.tcx.span_as_caller_location(call_span);
                self.emit_const_value(module, cv, loc_ly)
            };
            raw_slots.push((loc_slot, loc_ly));
        }
        let mut out = Vec::with_capacity(fn_abi.args.len());
        for (i, a_abi) in fn_abi.args.iter().enumerate() {
            let om_abi = arg_abi_to_omir(a_abi);
            if matches!(om_abi, OmirAbi::Ignore) {
                continue;
            }
            let (slot, _) = raw_slots[i];
            out.push((slot, om_abi));
        }
        out
    }

    fn eval_const_op(
        &self,
        op: &mir::Operand<'tcx>,
        consts: &HashMap<mir::Local, u128>,
    ) -> Option<u128> {
        match op {
            mir::Operand::RuntimeChecks(c) => Some(if c.value(self.tcx.sess) { 1 } else { 0 }),
            mir::Operand::Constant(c) => {
                let mc = self.monomorphize(c.const_);
                mc.try_eval_bits(self.tcx, self.typing_env)
            }
            mir::Operand::Copy(p) | mir::Operand::Move(p) if p.projection.is_empty() => {
                consts.get(&p.local).copied()
            }
            _ => None,
        }
    }

    fn compute_const_switches(&self) -> (std::collections::HashSet<mir::BasicBlock>, HashMap<mir::BasicBlock, u128>) {
        // Simple per-block + single-assignment constant propagation for pruning dead
        // const-eval branches (e.g. `if T::IS_ZST`, `ub_checks()`, `size_of::<T>() == 0`).
        let mut assign_count: HashMap<mir::Local, usize> = HashMap::new();
        for bb_data in self.body.basic_blocks.iter() {
            for stmt in &bb_data.statements {
                if let StatementKind::Assign(assign) = &stmt.kind {
                    *assign_count.entry(assign.0.local).or_insert(0) += 1;
                    match &assign.1 {
                        Rvalue::Ref(_, _, p)
                        | Rvalue::RawPtr(_, p)
                        | Rvalue::Reborrow(_, _, p)
                        | Rvalue::CopyForDeref(p) => {
                            *assign_count.entry(p.local).or_insert(0) += 2;
                        }
                        _ => {}
                    }
                }
            }
            if let TerminatorKind::Call { destination, .. } = &bb_data.terminator.kind {
                *assign_count.entry(destination.local).or_insert(0) += 1;
            }
        }

        let mut global_consts: HashMap<mir::Local, u128> = HashMap::new();
        for _pass in 0..4 {
            let mut changed = false;
            for bb_data in self.body.basic_blocks.iter() {
                for stmt in &bb_data.statements {
                    if let StatementKind::Assign(assign) = &stmt.kind {
                        let (ap, rv) = &**assign;
                        if ap.projection.is_empty() && assign_count.get(&ap.local).copied() == Some(1) {
                            let val = match rv {
                                Rvalue::Use(op, _) => self.eval_const_op(op, &global_consts),
                                Rvalue::UnaryOp(UnOp::Not, op) => {
                                    let ty = self.monomorphize(op.ty(self.body, self.tcx));
                                    if ty.is_bool() {
                                        self.eval_const_op(op, &global_consts).map(|v| if v == 0 { 1 } else { 0 })
                                    } else {
                                        None
                                    }
                                }
                                Rvalue::BinaryOp(bop, pair) => {
                                    let (l, r) = &**pair;
                                    match (self.eval_const_op(l, &global_consts), self.eval_const_op(r, &global_consts)) {
                                        (Some(a), Some(b)) => match bop {
                                            BinOp::Eq => Some(if a == b { 1 } else { 0 }),
                                            BinOp::Ne => Some(if a != b { 1 } else { 0 }),
                                            BinOp::BitAnd => Some(a & b),
                                            BinOp::BitOr => Some(a | b),
                                            BinOp::BitXor => Some(a ^ b),
                                            _ => None,
                                        },
                                        _ => None,
                                    }
                                }
                                _ => None,
                            };
                            if let Some(v) = val {
                                if global_consts.insert(ap.local, v) != Some(v) {
                                    changed = true;
                                }
                            }
                        }
                    }
                }
            }
            if !changed {
                break;
            }
        }

        let mut forced: HashMap<mir::BasicBlock, u128> = HashMap::new();
        let mut reachable = std::collections::HashSet::new();
        let mut work = vec![mir::START_BLOCK];
        reachable.insert(mir::START_BLOCK);
        while let Some(bb_id) = work.pop() {
            let bb_data = &self.body.basic_blocks[bb_id];
            let mut local_consts = global_consts.clone();
            for stmt in &bb_data.statements {
                if let StatementKind::Assign(assign) = &stmt.kind {
                    let (ap, rv) = &**assign;
                    if ap.projection.is_empty() {
                        if let Rvalue::Use(op, _) = rv {
                            if let Some(v) = self.eval_const_op(op, &local_consts) {
                                local_consts.insert(ap.local, v);
                            } else {
                                local_consts.remove(&ap.local);
                            }
                        } else {
                            local_consts.remove(&ap.local);
                        }
                    }
                }
            }
            let term = &bb_data.terminator;
            let mut push = |t: mir::BasicBlock| {
                if reachable.insert(t) {
                    work.push(t);
                }
            };
            match &term.kind {
                TerminatorKind::Goto { target, .. }
                | TerminatorKind::Assert { target, .. }
                | TerminatorKind::Drop { target, .. } => push(*target),
                TerminatorKind::Call { target, .. } => {
                    if let Some(t) = target {
                        push(*t);
                    }
                }
                TerminatorKind::SwitchInt { discr, targets } => {
                    if let Some(cv) = self.eval_const_op(discr, &local_consts) {
                        forced.insert(bb_id, cv);
                        push(targets.target_for_value(cv));
                    } else {
                        for (_, t) in targets.iter() {
                            push(t);
                        }
                        push(targets.otherwise());
                    }
                }
                TerminatorKind::FalseEdge { real_target, .. }
                | TerminatorKind::FalseUnwind { real_target, .. } => push(*real_target),
                TerminatorKind::InlineAsm { targets, .. } => {
                    for &t in targets.iter() {
                        push(t);
                    }
                }
                _ => {}
            }
        }
        (reachable, forced)
    }

    pub fn lower_body(&mut self, module: &mut OmirModule) {
        let (reachable, forced_switches) = self.compute_const_switches();

        for (bb_id, bb_data) in self.body.basic_blocks.iter_enumerated() {
            if !reachable.contains(&bb_id) {
                continue;
            }
            self.cur_bb_idx = self.bb_map[&bb_id];
            for stmt in &bb_data.statements {
                match &stmt.kind {
                    StatementKind::Assign(assign) => {
                        let (place, rvalue) = &**assign;
                        self.lower_rvalue(module, *place, rvalue);
                    }
                    StatementKind::SetDiscriminant { place, variant_index } => {
                        let pa = self.lower_place(module, **place);
                        self.emit_set_discriminant(&pa, *variant_index);
                    }
                    StatementKind::Intrinsic(intr) => {
                        if let NonDivergingIntrinsic::CopyNonOverlapping(cno) = &**intr {
                            let src = self.eval_operand(module, &cno.src);
                            let dst = self.eval_operand(module, &cno.dst);
                            let cnt = self.eval_operand(module, &cno.count);
                            let pty = self.monomorphize(cno.src.ty(self.body, self.tcx));
                            let elem = pty.builtin_deref(true).unwrap();
                            let stride = self.layout_of(elem).size.bytes();
                            let st = self.func.add_local(8, 8);
                            let nb = self.func.add_local(8, 8);
                            self.cur_bb().const_int(st, 8, stride);
                            self.cur_bb().int_bin(22, nb, cnt, st, 8, 0);
                            self.cur_bb().memcpy(dst, src, nb);
                        }
                    }
                    _ => {}
                }
            }
            let term = &bb_data.terminator;
            match &term.kind {
                TerminatorKind::Goto { target, .. } => {
                    let b = self.bb_map[target];
                    self.cur_bb().br(b);
                }
                TerminatorKind::Return => self.cur_bb().ret(),
                TerminatorKind::Unreachable => self.cur_bb().trap(),
                TerminatorKind::SwitchInt { discr, targets } => {
                    if let Some(&cv) = forced_switches.get(&bb_id) {
                        let t = targets.target_for_value(cv);
                        let b = self.bb_map[&t];
                        self.cur_bb().br(b);
                    } else {
                        let dslot = self.eval_operand(module, discr);
                        let dty = self.monomorphize(discr.ty(self.body, self.tcx));
                        let (w, _) = int_width_signed(self.layout_of(dty));
                        let oth = self.bb_map[&targets.otherwise()];
                        if w == 16 {
                            for (val, tgt) in targets.iter() {
                                let cslot = self.func.add_local(16, 16);
                                self.cur_bb().const_128(cslot, val);
                                let eq_s = self.func.add_local(1, 1);
                                self.cur_bb().cmp(eq_s, dslot, cslot, 0, 16, 0);
                                let next_bb = self.func.add_block();
                                let tbb = self.bb_map[&tgt];
                                self.cur_bb().br_cond(eq_s, tbb, next_bb);
                                self.cur_bb_idx = next_bb;
                            }
                            self.cur_bb().br(oth);
                        } else {
                            let cases: Vec<(u64, u32)> =
                                targets.iter().map(|(v, t)| (v as u64, self.bb_map[&t])).collect();
                            self.cur_bb().switch(dslot, w, &cases, oth);
                        }
                    }
                }
                TerminatorKind::Assert { cond, expected, target, .. } => {
                    let cslot = self.eval_operand(module, cond);
                    let tbb = self.bb_map[target];
                    let trap_bb = self.func.add_block();
                    if *expected {
                        self.cur_bb().br_cond(cslot, tbb, trap_bb);
                    } else {
                        self.cur_bb().br_cond(cslot, trap_bb, tbb);
                    }
                    self.cur_bb_idx = trap_bb;
                    self.cur_bb().trap();
                }
                TerminatorKind::Drop { place, target, .. } => {
                    let pa = self.lower_place(module, *place);
                    if matches!(pa.layout.ty.kind(), ty::Dynamic(..)) {
                        let b_done = self.bb_map[target];
                        if let Some(vt) = pa.meta_slot {
                            let drop_fn = self.func.add_local(8, 8);
                            let zero = self.func.add_local(8, 8);
                            let nz = self.func.add_local(1, 1);
                            self.cur_bb().load(drop_fn, vt, 0, 8);
                            self.cur_bb().const_int(zero, 8, 0);
                            self.cur_bb().cmp(nz, drop_fn, zero, 1, 8, 0);
                            let b_call = self.func.add_block();
                            self.cur_bb().br_cond(nz, b_call, b_done);
                            self.cur_bb_idx = b_call;
                            let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
                            self.cur_bb().call_indirect(drop_fn, 0, &OmirAbi::Ignore, &[(pa.ptr_slot, d8)]);
                            self.cur_bb().br(b_done);
                        } else {
                            self.cur_bb().br(b_done);
                        }
                        continue;
                    }
                    let drop_inst = Instance::resolve_drop_glue(self.tcx, pa.layout.ty);
                    if !matches!(drop_inst.def, InstanceKind::Shim(ShimKind::DropGlue(_, None))) {
                        let fn_abi = self
                            .tcx
                            .fn_abi_of_instance(self.typing_env.as_query_input((drop_inst, ty::List::empty())))
                            .expect("drop_in_place fn_abi");
                        let ptr_arg = if let Some(ms) = pa.meta_slot {
                            let fat = self.func.add_local(16, 8);
                            self.cur_bb().copy_slot(fat, 0, pa.ptr_slot, 0, 8);
                            self.cur_bb().copy_slot(fat, 8, ms, 0, 8);
                            fat
                        } else {
                            pa.ptr_slot
                        };
                        let arg_abi = arg_abi_to_omir(&fn_abi.args[0]);
                        let ret_abi = arg_abi_to_omir(&fn_abi.ret);
                        let sym = self.alloc_cx.sym_for_instance(module, drop_inst);
                        self.cur_bb().call_direct(sym, 0, &ret_abi, &[(ptr_arg, arg_abi)]);
                    }
                    let b = self.bb_map[target];
                    self.cur_bb().br(b);
                }
                TerminatorKind::Call { func, args, destination, target, .. } => {
                    self.lower_call(module, func, args, *destination, *target, term.source_info.span);
                }
                TerminatorKind::TailCall { func, args, .. } => {
                    self.lower_call(module, func, args, mir::Place::return_place(), None, term.source_info.span);
                }
                TerminatorKind::InlineAsm { template, operands, targets, .. } => {
                    let is_comment_or_empty = {
                        let mut flat = String::new();
                        for p in template.iter() {
                            match p {
                                rustc_ast::InlineAsmTemplatePiece::String(st) => flat.push_str(st),
                                rustc_ast::InlineAsmTemplatePiece::Placeholder { .. } => flat.push_str("_"),
                            }
                        }
                        let b = flat.as_bytes();
                        let mut ok = true;
                        let mut i = 0usize;
                        while i < b.len() {
                            if b[i].is_ascii_whitespace() {
                                i += 1;
                            } else if i + 1 < b.len() && b[i] == b'/' && b[i + 1] == b'*' {
                                i += 2;
                                let mut closed = false;
                                while i + 1 < b.len() {
                                    if b[i] == b'*' && b[i + 1] == b'/' {
                                        i += 2;
                                        closed = true;
                                        break;
                                    }
                                    i += 1;
                                }
                                if !closed { ok = false; break; }
                            } else {
                                ok = false;
                                break;
                            }
                        }
                        ok
                    };
                    let ops_safe = operands.iter().all(|op| {
                        matches!(
                            op,
                            mir::InlineAsmOperand::In { .. }
                                | mir::InlineAsmOperand::InOut { .. }
                                | mir::InlineAsmOperand::Const { .. }
                        )
                    });
                    if is_comment_or_empty && ops_safe {
                        for op in operands.iter() {
                            if let mir::InlineAsmOperand::InOut { in_value, out_place, .. } = op {
                                let src = self.eval_operand(module, in_value);
                                if let Some(out_p) = out_place {
                                    let dst_p = self.lower_place(module, *out_p);
                                    let sz = dst_p.layout.size.bytes() as u32;
                                    if sz > 0 {
                                        self.cur_bb().store(dst_p.ptr_slot, 0, src, sz);
                                    }
                                }
                            }
                        }
                        self.cur_bb().fence();
                        if let Some(&t) = targets.first() {
                            let b = self.bb_map[&t];
                            self.cur_bb().br(b);
                        } else {
                            self.cur_bb().trap();
                        }
                    } else {
                        // Support AArch64 Linux syscall inline asm (`svc 0` / `svc 0; brk #0x1`, e.g. rustix)
                        let flat_asm: String = template.iter().map(|p| match p {
                            rustc_ast::InlineAsmTemplatePiece::String(st) => &**st,
                            rustc_ast::InlineAsmTemplatePiece::Placeholder { .. } => "?",
                        }).collect();
                        let lines: Vec<&str> = flat_asm.lines().map(|l| l.trim()).filter(|l| !l.is_empty()).collect();
                        let is_svc0 = lines == ["svc 0"] || lines == ["svc #0"];
                        let is_svc0_brk = lines.len() == 2
                            && (lines[0] == "svc 0" || lines[0] == "svc #0")
                            && (lines[1] == "brk #0x1" || lines[1] == "brk #1");
                        if is_svc0 || is_svc0_brk {
                            let mut nr_slot: Option<u32> = None;
                            let mut mask: u8 = 0;
                            let mut ins = [0u32; 6];
                            let mut out_place_opt: Option<mir::Place<'tcx>> = None;
                            let mut ok_ops = true;
                            for op in operands.iter() {
                                match op {
                                    mir::InlineAsmOperand::In { reg, value } => {
                                        let rname = format!("{:?}", reg);
                                        let v = self.eval_operand(module, value);
                                        let vty = self.monomorphize(value.ty(self.body, self.tcx));
                                        let vw = (self.layout_of(vty).size.bytes() as u8).max(1);
                                        let v64 = if vw < 8 {
                                            let tmp = self.func.add_local(8, 8);
                                            self.cur_bb().cast_int(tmp, v, vw, 0, 8, 0);
                                            tmp
                                        } else { v };
                                        if rname.contains("x8") || rname.contains("w8") { nr_slot = Some(v64); }
                                        else if rname.contains("x0") || rname.contains("w0") { mask |= 1; ins[0] = v64; }
                                        else if rname.contains("x1") || rname.contains("w1") { mask |= 2; ins[1] = v64; }
                                        else if rname.contains("x2") || rname.contains("w2") { mask |= 4; ins[2] = v64; }
                                        else if rname.contains("x3") || rname.contains("w3") { mask |= 8; ins[3] = v64; }
                                        else if rname.contains("x4") || rname.contains("w4") { mask |= 16; ins[4] = v64; }
                                        else if rname.contains("x5") || rname.contains("w5") { mask |= 32; ins[5] = v64; }
                                        else { ok_ops = false; }
                                    }
                                    mir::InlineAsmOperand::Out { reg, place, .. } => {
                                        let rname = format!("{:?}", reg);
                                        if rname.contains("x0") || rname.contains("w0") {
                                            out_place_opt = *place;
                                        } else {
                                            ok_ops = false;
                                        }
                                    }
                                    mir::InlineAsmOperand::InOut { reg, in_value, out_place, .. } => {
                                        let rname = format!("{:?}", reg);
                                        if rname.contains("x0") || rname.contains("w0") {
                                            let v = self.eval_operand(module, in_value);
                                            let vty = self.monomorphize(in_value.ty(self.body, self.tcx));
                                            let vw = (self.layout_of(vty).size.bytes() as u8).max(1);
                                            let v64 = if vw < 8 {
                                                let tmp = self.func.add_local(8, 8);
                                                self.cur_bb().cast_int(tmp, v, vw, 0, 8, 0);
                                                tmp
                                            } else { v };
                                            mask |= 1;
                                            ins[0] = v64;
                                            out_place_opt = *out_place;
                                        } else {
                                            ok_ops = false;
                                        }
                                    }
                                    _ => { ok_ops = false; }
                                }
                            }
                            if ok_ops {
                                if let Some(nr) = nr_slot {
                                    let out_s = self.func.add_local(8, 8);
                                    let has_out = if out_place_opt.is_some() { 1 } else { 0 };
                                    self.cur_bb().svc0(nr, mask, ins, has_out, out_s, if is_svc0_brk { 1 } else { 0 });
                                    if let Some(op_p) = out_place_opt {
                                        let dst_p = self.lower_place(module, op_p);
                                        let dsz = dst_p.layout.size.bytes() as u32;
                                        if dsz > 0 {
                                            self.cur_bb().store(dst_p.ptr_slot, 0, out_s, dsz);
                                        }
                                    }
                                    if let Some(&t) = targets.first() {
                                        let b = self.bb_map[&t];
                                        self.cur_bb().br(b);
                                    } else {
                                        self.cur_bb().trap();
                                    }
                                    continue;
                                }
                            }
                        }
                        self.tcx.dcx().fatal("omega-cg: inline asm! is not yet supported in M2-P1 (fail-closed)");
                    }
                }
                TerminatorKind::UnwindResume | TerminatorKind::UnwindTerminate(_) => {
                    self.cur_bb().trap();
                }
                TerminatorKind::FalseEdge { real_target, .. }
                | TerminatorKind::FalseUnwind { real_target, .. } => {
                    let b = self.bb_map[real_target];
                    self.cur_bb().br(b);
                }
                TerminatorKind::Yield { .. } | TerminatorKind::CoroutineDrop => {
                    self.tcx.dcx().fatal("omega-cg: coroutine yield/drop not supported in M2-P0");
                }
            }
        }
    }
}

pub fn lower_instance_to_omir<'tcx>(
    tcx: TyCtxt<'tcx>,
    alloc_cx: &mut AllocCx<'tcx>,
    module: &mut OmirModule,
    instance: Instance<'tcx>,
    sym_id: u32,
) {
    let typing_env = TypingEnv::fully_monomorphized();
    let body = tcx.instance_mir(instance.def);
    let fn_abi = tcx
        .fn_abi_of_instance(typing_env.as_query_input((instance, ty::List::empty())))
        .unwrap_or_else(|e| panic!("fn_abi_of_instance({:?}) failed: {:?}", instance, e));

    let mut locals = Vec::with_capacity(body.local_decls.len());
    let mut local_slots = Vec::with_capacity(body.local_decls.len());
    for decl in body.local_decls.iter() {
        let ty = instance.instantiate_mir_and_normalize_erasing_regions(
            tcx,
            typing_env,
            ty::EarlyBinder::bind(tcx, decl.ty),
        );
        let ly = tcx.layout_of(typing_env.as_query_input(ty)).expect("local layout");
        let sz = ly.size.bytes() as u32;
        let al = (ly.align.bytes() as u32).max(1).min(16);
        local_slots.push(locals.len() as u32);
        locals.push((sz, al));
    }

    let ret_abi = arg_abi_to_omir(&fn_abi.ret);
    let mut args = Vec::new();
    let mut spread_fixups: Vec<(u32, u32, u32, u32)> = Vec::new();
    if let Some(spread_local) = body.spread_arg {
        let spread_idx = spread_local.as_usize();
        for i in 1..spread_idx {
            let a_abi = arg_abi_to_omir(&fn_abi.args[i - 1]);
            if !matches!(a_abi, OmirAbi::Ignore) {
                args.push((local_slots[i], a_abi));
            }
        }
        let spread_ty = instance.instantiate_mir_and_normalize_erasing_regions(
            tcx,
            typing_env,
            ty::EarlyBinder::bind(tcx, body.local_decls[spread_local].ty),
        );
        let spread_ly = tcx.layout_of(typing_env.as_query_input(spread_ty)).expect("spread layout");
        let lcx = LayoutCx::new(tcx, typing_env);
        for fi in 0..spread_ly.fields.count() {
            let fl = spread_ly.field(&lcx, fi);
            let a_abi = arg_abi_to_omir(&fn_abi.args[(spread_idx - 1) + fi]);
            if !matches!(a_abi, OmirAbi::Ignore) {
                let fsz = fl.size.bytes() as u32;
                let fal = (fl.align.bytes() as u32).max(1).min(16);
                let tmp = locals.len() as u32;
                locals.push((fsz.max(1), fal));
                args.push((tmp, a_abi));
                let foff = spread_ly.fields.offset(fi).bytes() as u32;
                spread_fixups.push((local_slots[spread_idx], foff, tmp, fsz));
            }
        }
    } else {
        for i in 0..body.arg_count.min(fn_abi.args.len()) {
            let a_abi = arg_abi_to_omir(&fn_abi.args[i]);
            if !matches!(a_abi, OmirAbi::Ignore) {
                args.push((local_slots[i + 1], a_abi));
            }
        }
    }
    let caller_loc_slot = if instance.def.requires_caller_location(tcx) {
        let loc_abi = arg_abi_to_omir(fn_abi.args.last().expect("track_caller last arg"));
        let loc_slot = locals.len() as u32;
        locals.push((8, 8));
        if !matches!(loc_abi, OmirAbi::Ignore) {
            args.push((loc_slot, loc_abi));
        }
        Some(loc_slot)
    } else {
        None
    };

    let mut blocks = Vec::with_capacity(body.basic_blocks.len());
    let mut bb_map = HashMap::new();
    for (bb_id, _) in body.basic_blocks.iter_enumerated() {
        bb_map.insert(bb_id, blocks.len() as u32);
        blocks.push(OmirBlock::new());
    }
    if !spread_fixups.is_empty() && !blocks.is_empty() {
        for &(dst_s, doff, src_s, fsz) in &spread_fixups {
            if fsz > 0 {
                blocks[0].copy_slot(dst_s, doff, src_s, 0, fsz);
            }
        }
    }

    let func = OmirFunc { sym_id, locals, ret_abi, args, blocks };
    let mut cx = FnLowerCx {
        tcx,
        typing_env,
        instance,
        body,
        alloc_cx,
        func,
        local_slots,
        bb_map,
        cur_bb_idx: 0,
        caller_loc_slot,
    };
    cx.lower_body(module);
    module.funcs.push(cx.func);
}
