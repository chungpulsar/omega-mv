// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Place projections, constant values, discriminants, and unsizing coercions for MIR -> ORCG01.

use rustc_abi::{Primitive, TagEncoding, VariantIdx, Variants};
use rustc_middle::mir::interpret::Scalar;
use rustc_middle::mir::{self, ConstValue};
use rustc_middle::ty::layout::{LayoutCx, TyAndLayout};
use rustc_middle::ty::{self, Ty};

use crate::mir_lower::{FnLowerCx, PlaceAddr, int_width_signed};
use crate::omir::OmirModule;

impl<'a, 'tcx> FnLowerCx<'a, 'tcx> {
    pub fn lower_place(&mut self, module: &mut OmirModule, place: mir::Place<'tcx>) -> PlaceAddr<'tcx> {
        let local_ty = self.monomorphize(self.body.local_decls[place.local].ty);
        let mut layout = self.layout_of(local_ty);
        let mut ptr_slot = self.func.add_local(8, 8);
        let base_slot = self.local_slots[place.local.as_usize()];
        self.cur_bb().addr_local(ptr_slot, base_slot, 0);
        let mut meta_slot: Option<u32> = None;

        for proj in place.projection.iter() {
            match proj {
                mir::ProjectionElem::Deref => {
                    let pointee_ty = layout.ty.builtin_deref(true)
                        .unwrap_or_else(|| panic!("Deref on non-pointer {:?}", layout.ty));
                    let pointee_layout = self.layout_of(pointee_ty);
                    let new_ptr = self.func.add_local(8, 8);
                    self.cur_bb().load(new_ptr, ptr_slot, 0, 8);
                    if pointee_layout.is_unsized() {
                        let new_meta = self.func.add_local(8, 8);
                        self.cur_bb().load(new_meta, ptr_slot, 8, 8);
                        meta_slot = Some(new_meta);
                    } else {
                        meta_slot = None;
                    }
                    ptr_slot = new_ptr;
                    layout = pointee_layout;
                }
                mir::ProjectionElem::Downcast(_, variant_idx) => {
                    let lcx = LayoutCx::new(self.tcx, self.typing_env);
                    layout = layout.for_variant(&lcx, variant_idx);
                }
                mir::ProjectionElem::Field(field, _) => {
                    let fidx = field.as_usize();
                    let lcx = LayoutCx::new(self.tcx, self.typing_env);
                    let fl = layout.field(&lcx, fidx);
                    let off = layout.fields.offset(fidx).bytes();
                    if off > 0 {
                        let new_ptr = self.func.add_local(8, 8);
                        if fl.is_unsized() && matches!(self.tcx.struct_tail_for_codegen(fl.ty, self.typing_env).kind(), ty::Dynamic(..)) {
                            let off_s = self.func.add_local(8, 8);
                            self.cur_bb().const_int(off_s, 8, off);
                            let tail_al = self.func.add_local(8, 8);
                            let ms = meta_slot.expect("dyn tail needs metadata");
                            self.cur_bb().load(tail_al, ms, 16, 8);
                            let aligned_off = self.func.add_local(8, 8);
                            self.emit_align_up_u64(aligned_off, off_s, tail_al);
                            self.cur_bb().ptr_add(new_ptr, ptr_slot, aligned_off, 1, 0);
                        } else {
                            let off_s = self.func.add_local(8, 8);
                            self.cur_bb().const_int(off_s, 8, off);
                            self.cur_bb().ptr_add(new_ptr, ptr_slot, off_s, 1, 0);
                        }
                        ptr_slot = new_ptr;
                    }
                    if !fl.is_unsized() {
                        meta_slot = None;
                    }
                    layout = fl;
                }
                mir::ProjectionElem::Index(idx_local) => {
                    let elem_ty = layout.ty.builtin_index().expect("Index on non-array/slice");
                    let elem_ly = self.layout_of(elem_ty);
                    let idx_slot = self.local_slots[idx_local.as_usize()];
                    let new_ptr = self.func.add_local(8, 8);
                    self.cur_bb().ptr_add(new_ptr, ptr_slot, idx_slot, elem_ly.size.bytes(), 0);
                    ptr_slot = new_ptr;
                    meta_slot = None;
                    layout = elem_ly;
                }
                mir::ProjectionElem::ConstantIndex { offset, min_length: _, from_end } => {
                    let elem_ty = layout.ty.builtin_index().expect("ConstantIndex on non-array/slice");
                    let elem_ly = self.layout_of(elem_ty);
                    let stride = elem_ly.size.bytes();
                    let new_ptr = self.func.add_local(8, 8);
                    if !from_end {
                        let off_s = self.func.add_local(8, 8);
                        self.cur_bb().const_int(off_s, 8, offset * stride);
                        self.cur_bb().ptr_add(new_ptr, ptr_slot, off_s, 1, 0);
                    } else if let Some(ms) = meta_slot {
                        let off_s = self.func.add_local(8, 8);
                        self.cur_bb().const_int(off_s, 8, offset);
                        let idx_s = self.func.add_local(8, 8);
                        self.cur_bb().int_bin(21, idx_s, ms, off_s, 8, 0);
                        self.cur_bb().ptr_add(new_ptr, ptr_slot, idx_s, stride, 0);
                    } else if let ty::Array(_, c) = layout.ty.kind() {
                        let n = c.try_to_target_usize(self.tcx).unwrap();
                        let off_s = self.func.add_local(8, 8);
                        self.cur_bb().const_int(off_s, 8, (n - offset) * stride);
                        self.cur_bb().ptr_add(new_ptr, ptr_slot, off_s, 1, 0);
                    }
                    ptr_slot = new_ptr;
                    meta_slot = None;
                    layout = elem_ly;
                }
                mir::ProjectionElem::Subslice { from, to, from_end } => {
                    let elem_ty = layout.ty.builtin_index().expect("Subslice on non-array/slice");
                    let elem_ly = self.layout_of(elem_ty);
                    let stride = elem_ly.size.bytes();
                    if from > 0 {
                        let new_ptr = self.func.add_local(8, 8);
                        let off_s = self.func.add_local(8, 8);
                        self.cur_bb().const_int(off_s, 8, from * stride);
                        self.cur_bb().ptr_add(new_ptr, ptr_slot, off_s, 1, 0);
                        ptr_slot = new_ptr;
                    }
                    if from_end {
                        let new_meta = self.func.add_local(8, 8);
                        if let Some(ms) = meta_slot {
                            let sub_s = self.func.add_local(8, 8);
                            self.cur_bb().const_int(sub_s, 8, from + to);
                            self.cur_bb().int_bin(21, new_meta, ms, sub_s, 8, 0);
                        } else if let ty::Array(_, c) = layout.ty.kind() {
                            let n = c.try_to_target_usize(self.tcx).unwrap();
                            self.cur_bb().const_int(new_meta, 8, n - from - to);
                        }
                        meta_slot = Some(new_meta);
                        layout = self.layout_of(Ty::new_slice(self.tcx, elem_ty));
                    } else {
                        meta_slot = None;
                        layout = self.layout_of(Ty::new_array(self.tcx, elem_ty, to - from));
                    }
                }
                mir::ProjectionElem::OpaqueCast(ty)
                | mir::ProjectionElem::UnwrapUnsafeBinder(ty) => {
                    layout = self.layout_of(ty);
                }
                mir::ProjectionElem::Wrap(_) => {}
                mir::ProjectionElem::PhantomDeref => {
                    let pointee_ty = layout.ty.builtin_deref(true).unwrap();
                    layout = self.layout_of(pointee_ty);
                }
            }
        }
        let _ = module;
        PlaceAddr { ptr_slot, meta_slot, layout }
    }

    pub fn emit_const_value(
        &mut self,
        module: &mut OmirModule,
        cv: ConstValue,
        layout: TyAndLayout<'tcx>,
    ) -> u32 {
        let sz = layout.size.bytes() as u32;
        let al = (layout.align.bytes() as u32).max(1).min(16);
        let slot = self.func.add_local(sz.max(1), al);
        match cv {
            ConstValue::ZeroSized => {}
            ConstValue::Scalar(Scalar::Int(si)) => {
                let bits = si.to_bits(si.size());
                let w = si.size().bytes() as u8;
                if w == 16 {
                    self.cur_bb().const_128(slot, bits);
                } else {
                    self.cur_bb().const_int(slot, w.max(1), bits as u64);
                }
            }
            ConstValue::Scalar(Scalar::Ptr(ptr, _)) => {
                let (prov, off) = ptr.prov_and_relative_offset();
                if matches!(
                    self.tcx.global_alloc(prov.alloc_id()),
                    rustc_middle::mir::interpret::GlobalAlloc::TypeId { .. }
                ) {
                    self.cur_bb().const_int(slot, 8, off.bytes());
                    return slot;
                }
                if let rustc_middle::mir::interpret::GlobalAlloc::Static(def_id) =
                    self.tcx.global_alloc(prov.alloc_id())
                {
                    let is_tls = self
                        .tcx
                        .codegen_fn_attrs(def_id)
                        .flags
                        .contains(rustc_middle::middle::codegen_fn_attrs::CodegenFnAttrFlags::THREAD_LOCAL);
                    if is_tls {
                        let base = self.func.add_local(8, 8);
                        if !def_id.is_local() && self.tcx.needs_thread_local_shim(def_id) {
                            let shim_inst = rustc_middle::ty::Instance {
                                def: rustc_middle::ty::InstanceKind::Shim(
                                    rustc_middle::ty::ShimKind::ThreadLocal(def_id),
                                ),
                                args: rustc_middle::ty::GenericArgs::empty(),
                            };
                            let sym = self.alloc_cx.sym_for_instance(module, shim_inst);
                            let ret_abi = crate::omir::OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
                            self.cur_bb().call_direct(sym, base, &ret_abi, &[]);
                        } else {
                            let sym = self.alloc_cx.sym_for_static(module, def_id);
                            self.cur_bb().tls_addr(base, sym);
                        }
                        if off.bytes() != 0 {
                            let idx = self.func.add_local(8, 8);
                            self.cur_bb().const_int(idx, 8, off.bytes());
                            self.cur_bb().ptr_add(slot, base, idx, 1, 0);
                        } else {
                            self.cur_bb().copy_slot(slot, 0, base, 0, 8);
                        }
                        return slot;
                    }
                }
                let sym = self.alloc_cx.sym_for_alloc_id(module, prov.alloc_id());
                self.cur_bb().addr_sym(slot, sym, off.bytes() as i64);
            }
            ConstValue::Slice { alloc_id, meta } => {
                let sym = self.alloc_cx.sym_for_alloc_id(module, alloc_id);
                let p_s = self.func.add_local(8, 8);
                let m_s = self.func.add_local(8, 8);
                self.cur_bb().addr_sym(p_s, sym, 0);
                self.cur_bb().const_int(m_s, 8, meta);
                self.cur_bb().copy_slot(slot, 0, p_s, 0, 8);
                self.cur_bb().copy_slot(slot, 8, m_s, 0, 8);
            }
            ConstValue::Indirect { alloc_id, offset } => {
                if sz > 0 {
                    let sym = self.alloc_cx.sym_for_alloc_id(module, alloc_id);
                    let p_s = self.func.add_local(8, 8);
                    self.cur_bb().addr_sym(p_s, sym, offset.bytes() as i64);
                    self.cur_bb().load(slot, p_s, 0, sz);
                }
            }
        }
        slot
    }

    pub fn eval_operand(&mut self, module: &mut OmirModule, op: &mir::Operand<'tcx>) -> u32 {
        match op {
            mir::Operand::Copy(p) | mir::Operand::Move(p) => {
                if p.projection.is_empty() {
                    return self.local_slots[p.local.as_usize()];
                }
                let pa = self.lower_place(module, *p);
                let sz = pa.layout.size.bytes() as u32;
                let al = (pa.layout.align.bytes() as u32).max(1).min(16);
                let slot = self.func.add_local(sz.max(1), al);
                if sz > 0 {
                    self.cur_bb().load(slot, pa.ptr_slot, 0, sz);
                }
                slot
            }
            mir::Operand::Constant(c) => {
                let c = &**c;
                let mc = self.monomorphize(c.const_);
                let ty = mc.ty();
                let ly = self.layout_of(ty);
                let cv = mc
                    .eval(self.tcx, self.typing_env, c.span)
                    .unwrap_or_else(|e| panic!("const eval failed: {:?}", e));
                self.emit_const_value(module, cv, ly)
            }
            mir::Operand::RuntimeChecks(checks) => {
                let slot = self.func.add_local(1, 1);
                let v = if checks.value(self.tcx.sess) { 1 } else { 0 };
                self.cur_bb().const_int(slot, 1, v);
                slot
            }
        }
    }

    pub fn emit_set_discriminant(&mut self, pa: &PlaceAddr<'tcx>, variant_index: VariantIdx) {
        match &pa.layout.variants {
            Variants::Single { .. } | Variants::Empty => {}
            Variants::Multiple { tag, tag_encoding, tag_field, .. } => {
                let tag_off = pa.layout.fields.offset(tag_field.as_usize()).bytes() as i64;
                let tag_sz = tag.size(&self.tcx).bytes() as u8;
                match tag_encoding {
                    TagEncoding::Direct => {
                        let discr = pa
                            .layout
                            .ty
                            .discriminant_for_variant(self.tcx, variant_index)
                            .map_or(variant_index.as_u32() as u128, |d| d.val);
                        let t = self.func.add_local(tag_sz as u32, (tag_sz as u32).min(16));
                        if tag_sz == 16 {
                            self.cur_bb().const_128(t, discr);
                        } else {
                            self.cur_bb().const_int(t, tag_sz, discr as u64);
                        }
                        self.cur_bb().store(pa.ptr_slot, tag_off, t, tag_sz as u32);
                    }
                    TagEncoding::Niche { untagged_variant, niche_variants, niche_start } => {
                        if variant_index != *untagged_variant {
                            let rel = (variant_index.as_u32() - niche_variants.start.as_u32()) as u128;
                            let val = niche_start.wrapping_add(rel);
                            let t = self.func.add_local(tag_sz as u32, (tag_sz as u32).min(16));
                            if tag_sz == 16 {
                                self.cur_bb().const_128(t, val);
                            } else {
                                self.cur_bb().const_int(t, tag_sz, val as u64);
                            }
                            self.cur_bb().store(pa.ptr_slot, tag_off, t, tag_sz as u32);
                        }
                    }
                }
            }
        }
    }

    pub fn emit_read_discriminant(
        &mut self,
        dst_slot: u32,
        dst_ly: TyAndLayout<'tcx>,
        pa: &PlaceAddr<'tcx>,
    ) {
        let (dw, dsgn) = int_width_signed(dst_ly);
        match &pa.layout.variants {
            Variants::Empty => {
                self.cur_bb().trap();
            }
            Variants::Single { index } => {
                let v = pa
                    .layout
                    .ty
                    .discriminant_for_variant(self.tcx, *index)
                    .map_or(index.as_u32() as u128, |d| d.val);
                if dw == 16 {
                    self.cur_bb().const_128(dst_slot, v);
                } else {
                    self.cur_bb().const_int(dst_slot, dw, v as u64);
                }
            }
            Variants::Multiple { tag, tag_encoding, tag_field, .. } => {
                let tag_off = pa.layout.fields.offset(tag_field.as_usize()).bytes() as i64;
                let tag_sz = tag.size(&self.tcx).bytes() as u8;
                let tag_sgn = match tag.primitive() {
                    Primitive::Int(_, s) if s.is_signed() => 1,
                    _ => 0,
                };
                let raw = self.func.add_local(tag_sz as u32, (tag_sz as u32).min(16));
                self.cur_bb().load(raw, pa.ptr_slot, tag_off, tag_sz as u32);
                match tag_encoding {
                    TagEncoding::Direct => {
                        self.cur_bb().cast_int(dst_slot, raw, tag_sz, tag_sgn, dw, dsgn);
                    }
                    TagEncoding::Niche { untagged_variant, niche_variants, niche_start } => {
                        let start_idx = niche_variants.start.as_u32() as u64;
                        let end_idx = niche_variants.last.as_u32() as u64;
                        let span = end_idx - start_idx;
                        let ns = self.func.add_local(tag_sz as u32, (tag_sz as u32).min(16));
                        if tag_sz == 16 {
                            self.cur_bb().const_128(ns, *niche_start);
                        } else {
                            self.cur_bb().const_int(ns, tag_sz, *niche_start as u64);
                        }
                        let rel = self.func.add_local(tag_sz as u32, (tag_sz as u32).min(16));
                        self.cur_bb().int_bin(21, rel, raw, ns, tag_sz, 0);
                        let sp_s = self.func.add_local(tag_sz as u32, (tag_sz as u32).min(16));
                        if tag_sz == 16 {
                            self.cur_bb().const_128(sp_s, span as u128);
                        } else {
                            self.cur_bb().const_int(sp_s, tag_sz, span);
                        }
                        let in_niche = self.func.add_local(1, 1);
                        self.cur_bb().cmp(in_niche, rel, sp_s, 3, tag_sz, 0);
                        let b_niche = self.func.add_block();
                        let b_untag = self.func.add_block();
                        let b_done = self.func.add_block();
                        self.cur_bb().br_cond(in_niche, b_niche, b_untag);

                        self.cur_bb_idx = b_niche;
                        let rel_d = self.func.add_local(dw as u32, (dw as u32).min(16));
                        self.cur_bb().cast_int(rel_d, rel, tag_sz, 0, dw, dsgn);
                        let st_d = self.func.add_local(dw as u32, (dw as u32).min(16));
                        if dw == 16 {
                            self.cur_bb().const_128(st_d, start_idx as u128);
                        } else {
                            self.cur_bb().const_int(st_d, dw, start_idx);
                        }
                        self.cur_bb().int_bin(20, dst_slot, rel_d, st_d, dw, 0);
                        self.cur_bb().br(b_done);

                        self.cur_bb_idx = b_untag;
                        let uv = untagged_variant.as_u32() as u128;
                        if dw == 16 {
                            self.cur_bb().const_128(dst_slot, uv);
                        } else {
                            self.cur_bb().const_int(dst_slot, dw, uv as u64);
                        }
                        self.cur_bb().br(b_done);
                        self.cur_bb_idx = b_done;
                    }
                }
            }
        }
    }

    pub fn emit_unsize_coerce(
        &mut self,
        module: &mut OmirModule,
        dst_slot: u32,
        dst_off: u32,
        src_slot: u32,
        src_off: u32,
        src_ty: Ty<'tcx>,
        dst_ty: Ty<'tcx>,
    ) {
        let sly = self.layout_of(src_ty);
        let dly = self.layout_of(dst_ty);
        if src_ty == dst_ty {
            let sz = dly.size.bytes() as u32;
            if sz > 0 {
                self.cur_bb().copy_slot(dst_slot, dst_off, src_slot, src_off, sz);
            }
            return;
        }
        if let (ty::Pat(a, _), ty::Pat(b, _)) = (src_ty.kind(), dst_ty.kind()) {
            self.emit_unsize_coerce(module, dst_slot, dst_off, src_slot, src_off, a, b);
            return;
        }
        if let (Some(sp), Some(dp)) = (src_ty.builtin_deref(true), dst_ty.builtin_deref(true)) {
            self.cur_bb().copy_slot(dst_slot, dst_off, src_slot, src_off, 8);
            let (stail, dtail) = self.tcx.struct_lockstep_tails_for_codegen(sp, dp, self.typing_env);
            if stail == dtail {
                if sly.size.bytes() == 16 && dly.size.bytes() == 16 {
                    self.cur_bb().copy_slot(dst_slot, dst_off + 8, src_slot, src_off + 8, 8);
                }
                return;
            }
            match (stail.kind(), dtail.kind()) {
                (ty::Array(_, len), ty::Slice(_)) => {
                    let n = len.try_to_target_usize(self.tcx).unwrap();
                    let m = self.func.add_local(8, 8);
                    self.cur_bb().const_int(m, 8, n);
                    self.cur_bb().copy_slot(dst_slot, dst_off + 8, m, 0, 8);
                }
                (ty::Dynamic(src_data, _), ty::Dynamic(dst_data, _)) => {
                    let b_principal = dst_data.principal_def_id();
                    if src_data.principal_def_id() == b_principal || b_principal.is_none() {
                        self.cur_bb().copy_slot(dst_slot, dst_off + 8, src_slot, src_off + 8, 8);
                    } else if let Some(entry_idx) = self.tcx.supertrait_vtable_slot((stail, dtail)) {
                        let old_v = self.func.add_local(8, 8);
                        let new_v = self.func.add_local(8, 8);
                        self.cur_bb().copy_slot(old_v, 0, src_slot, src_off + 8, 8);
                        self.cur_bb().load(new_v, old_v, (entry_idx * 8) as i64, 8);
                        self.cur_bb().copy_slot(dst_slot, dst_off + 8, new_v, 0, 8);
                    } else {
                        self.cur_bb().copy_slot(dst_slot, dst_off + 8, src_slot, src_off + 8, 8);
                    }
                }
                (_, ty::Dynamic(data, _)) => {
                    let principal = data
                        .principal()
                        .map(|p| self.tcx.instantiate_bound_regions_with_erased(p));
                    let vtable_id = self.tcx.vtable_allocation((stail, principal));
                    let sym = self.alloc_cx.sym_for_alloc_id(module, vtable_id);
                    let m = self.func.add_local(8, 8);
                    self.cur_bb().addr_sym(m, sym, 0);
                    self.cur_bb().copy_slot(dst_slot, dst_off + 8, m, 0, 8);
                }
                _ => {
                    if sly.size.bytes() == 16 && dly.size.bytes() == 16 {
                        self.cur_bb().copy_slot(dst_slot, dst_off + 8, src_slot, src_off + 8, 8);
                    }
                }
            }
            return;
        }
        if let (ty::Adt(sdef, _), ty::Adt(ddef, _)) = (src_ty.kind(), dst_ty.kind()) {
            if sdef.did() == ddef.did() {
                let lcx = LayoutCx::new(self.tcx, self.typing_env);
                for i in 0..sly.fields.count() {
                    let sf = sly.field(&lcx, i);
                    let df = dly.field(&lcx, i);
                    let so = sly.fields.offset(i).bytes() as u32;
                    let doff = dly.fields.offset(i).bytes() as u32;
                    self.emit_unsize_coerce(
                        module,
                        dst_slot,
                        dst_off + doff,
                        src_slot,
                        src_off + so,
                        sf.ty,
                        df.ty,
                    );
                }
                return;
            }
        }
        let sz = sly.size.bytes().min(dly.size.bytes()) as u32;
        if sz > 0 {
            self.cur_bb().copy_slot(dst_slot, dst_off, src_slot, src_off, sz);
        }
    }
}
