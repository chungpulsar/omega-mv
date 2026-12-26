// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Serializes rustc GlobalAlloc (statics, consts, vtables, strings) and the Rust
// allocator shim CGU into ORCG01 data/function records.

use std::collections::HashMap;

use rustc_ast::expand::allocator::{
    AllocatorMethod, AllocatorTy, NO_ALLOC_SHIM_IS_UNSTABLE, default_fn_name, global_fn_name,
};
use rustc_middle::middle::codegen_fn_attrs::CodegenFnAttrFlags;
use rustc_hir::def_id::DefId;
use rustc_middle::mir::interpret::{AllocId, ConstAllocation, GlobalAlloc};
use rustc_middle::ty::{Instance, TyCtxt};
use rustc_symbol_mangling::mangle_internal_symbol;

use crate::omir::{
    OmirAbi, OmirBlock, OmirData, OmirDataReloc, OmirFunc, OmirModule, SEC_BSS, SEC_DATA,
    SEC_RELRO, SEC_RODATA, SEC_TBSS, SEC_TDATA, SK_DATA, SK_EXTERN, SK_FUNC, SK_TLS, SL_GLOBAL, SL_LOCAL,
};

pub struct AllocCx<'tcx> {
    pub tcx: TyCtxt<'tcx>,
    pub alloc_syms: HashMap<AllocId, u32>,
    pub anon_counter: u64,
    pub cgu_tag: String,
}

impl<'tcx> AllocCx<'tcx> {
    pub fn new(tcx: TyCtxt<'tcx>, cgu_tag: &str) -> Self {
        Self {
            tcx,
            alloc_syms: HashMap::new(),
            anon_counter: 0,
            cgu_tag: cgu_tag.to_string(),
        }
    }

    pub fn sym_for_instance(&mut self, module: &mut OmirModule, inst: Instance<'tcx>) -> u32 {
        let name = self.tcx.symbol_name(inst).name;
        module.intern_sym(name, SK_EXTERN, SL_GLOBAL)
    }

    pub fn sym_for_static(&mut self, module: &mut OmirModule, def_id: DefId) -> u32 {
        let inst = Instance::mono(self.tcx, def_id);
        let name = self.tcx.symbol_name(inst).name;
        module.intern_sym(name, SK_EXTERN, SL_GLOBAL)
    }

    pub fn emit_const_alloc(
        &mut self,
        module: &mut OmirModule,
        alloc: ConstAllocation<'tcx>,
        sym_name: Option<(&str, u8)>,
    ) -> u32 {
        let inner = alloc.inner();
        let size = inner.len() as u32;
        let align = (inner.align.bytes() as u32).max(1).min(16);
        let raw = inner.inspect_with_uninit_and_ptr_outside_interpreter(0..inner.len()).to_vec();
        let has_relocs = inner.provenance().ptrs().iter().any(|&(_, p)| !matches!(self.tcx.global_alloc(p.alloc_id()), GlobalAlloc::TypeId { .. }));
        let is_mut = inner.mutability.is_mut();
        let all_zero = !has_relocs && raw.iter().all(|&b| b == 0);

        let section = if is_mut {
            if all_zero { SEC_BSS } else { SEC_DATA }
        } else if has_relocs {
            SEC_RELRO
        } else {
            SEC_RODATA
        };

        let (name, link) = match sym_name {
            Some((n, l)) => (n.to_string(), l),
            None => {
                self.anon_counter += 1;
                (format!(".Lom_{}_{}", self.cgu_tag, self.anon_counter), SL_LOCAL)
            }
        };
        let sym_id = module.intern_sym(&name, SK_DATA, link);

        let mut relocs = Vec::new();
        for &(offset, prov) in inner.provenance().ptrs().iter() {
            if matches!(self.tcx.global_alloc(prov.alloc_id()), GlobalAlloc::TypeId { .. }) {
                continue;
            }
            let off = offset.bytes() as usize;
            let addend = if off + 8 <= raw.len() {
                i64::from_le_bytes(raw[off..off + 8].try_into().unwrap())
            } else {
                0
            };
            let target_sym = self.sym_for_alloc_id(module, prov.alloc_id());
            relocs.push(OmirDataReloc {
                offset: off as u32,
                sym_id: target_sym,
                addend,
            });
        }

        let bytes = if section == SEC_BSS { Vec::new() } else { raw };
        module.datas.push(OmirData { sym_id, section, align, size, bytes, relocs });
        sym_id
    }

    pub fn sym_for_alloc_id(&mut self, module: &mut OmirModule, alloc_id: AllocId) -> u32 {
        if let Some(&id) = self.alloc_syms.get(&alloc_id) {
            return id;
        }
        match self.tcx.global_alloc(alloc_id) {
            GlobalAlloc::Function { instance } => {
                let id = self.sym_for_instance(module, instance);
                self.alloc_syms.insert(alloc_id, id);
                id
            }
            GlobalAlloc::Static(def_id) => {
                let id = self.sym_for_static(module, def_id);
                self.alloc_syms.insert(alloc_id, id);
                id
            }
            GlobalAlloc::VTable(ty, dyn_ty) => {
                let principal = dyn_ty
                    .principal()
                    .map(|p| self.tcx.instantiate_bound_regions_with_erased(p));
                let vtable_alloc_id = self.tcx.vtable_allocation((ty, principal));
                let id = self.sym_for_alloc_id(module, vtable_alloc_id);
                self.alloc_syms.insert(alloc_id, id);
                id
            }
            GlobalAlloc::Memory(alloc) => {
                self.anon_counter += 1;
                let name = format!(".Lom_{}_a{}", self.cgu_tag, self.anon_counter);
                let sym_id = module.intern_sym(&name, SK_DATA, SL_LOCAL);
                self.alloc_syms.insert(alloc_id, sym_id);
                // Populate data now (after inserting sym_id to break self-referential cycles!)
                let inner = alloc.inner();
                let size = inner.len() as u32;
                let align = (inner.align.bytes() as u32).max(1).min(16);
                let raw = inner.inspect_with_uninit_and_ptr_outside_interpreter(0..inner.len()).to_vec();
                let has_relocs = inner.provenance().ptrs().iter().any(|&(_, p)| !matches!(self.tcx.global_alloc(p.alloc_id()), GlobalAlloc::TypeId { .. }));
                let is_mut = inner.mutability.is_mut();
                let all_zero = !has_relocs && raw.iter().all(|&b| b == 0);
                let section = if is_mut {
                    if all_zero { SEC_BSS } else { SEC_DATA }
                } else if has_relocs {
                    SEC_RELRO
                } else {
                    SEC_RODATA
                };
                let mut relocs = Vec::new();
                for &(offset, prov) in inner.provenance().ptrs().iter() {
                    if matches!(self.tcx.global_alloc(prov.alloc_id()), GlobalAlloc::TypeId { .. }) {
                        continue;
                    }
                    let off = offset.bytes() as usize;
                    let addend = if off + 8 <= raw.len() {
                        i64::from_le_bytes(raw[off..off + 8].try_into().unwrap())
                    } else {
                        0
                    };
                    let target_sym = self.sym_for_alloc_id(module, prov.alloc_id());
                    relocs.push(OmirDataReloc { offset: off as u32, sym_id: target_sym, addend });
                }
                let bytes = if section == SEC_BSS { Vec::new() } else { raw };
                module.datas.push(OmirData { sym_id, section, align, size, bytes, relocs });
                sym_id
            }
            GlobalAlloc::TypeId { ty } => {
                // TypeId hash as 128-bit constant (rarely used directly as pointer)
                let _ = ty;
                self.anon_counter += 1;
                let name = format!(".Lom_{}_tid{}", self.cgu_tag, self.anon_counter);
                let sym_id = module.intern_sym(&name, SK_DATA, SL_LOCAL);
                self.alloc_syms.insert(alloc_id, sym_id);
                module.datas.push(OmirData {
                    sym_id,
                    section: SEC_RODATA,
                    align: 8,
                    size: 16,
                    bytes: vec![0u8; 16],
                    relocs: Vec::new(),
                });
                sym_id
            }
        }
    }

    pub fn emit_raw_rodata(&mut self, module: &mut OmirModule, data: &[u8]) -> u32 {
        self.anon_counter += 1;
        let name = format!(".Lom_{}_r{}", self.cgu_tag, self.anon_counter);
        let sym_id = module.intern_sym(&name, SK_DATA, SL_LOCAL);
        module.datas.push(OmirData {
            sym_id,
            section: SEC_RODATA,
            align: 1,
            size: data.len() as u32,
            bytes: data.to_vec(),
            relocs: Vec::new(),
        });
        sym_id
    }

    pub fn emit_static_def(&mut self, module: &mut OmirModule, def_id: DefId, link: u8) {
        let inst = Instance::mono(self.tcx, def_id);
        let name = self.tcx.symbol_name(inst).name.to_string();
        let alloc = self.tcx.eval_static_initializer(def_id).expect("eval_static_initializer");
        let is_tls = self.tcx.codegen_fn_attrs(def_id).flags.contains(CodegenFnAttrFlags::THREAD_LOCAL);
        if is_tls {
            let inner = alloc.inner();
            let size = inner.len() as u32;
            let align = (inner.align.bytes() as u32).max(1).min(16);
            let raw = inner.inspect_with_uninit_and_ptr_outside_interpreter(0..inner.len()).to_vec();
            let has_relocs = inner.provenance().ptrs().iter().any(|&(_, p)| !matches!(self.tcx.global_alloc(p.alloc_id()), GlobalAlloc::TypeId { .. }));
            let all_zero = !has_relocs && raw.iter().all(|&b| b == 0);
            let section = if all_zero { SEC_TBSS } else { SEC_TDATA };
            let sym_id = module.intern_sym(&name, SK_TLS, link);
            let mut relocs = Vec::new();
            for &(offset, prov) in inner.provenance().ptrs().iter() {
                let off = offset.bytes() as usize;
                let addend = if off + 8 <= raw.len() {
                    i64::from_le_bytes(raw[off..off + 8].try_into().unwrap())
                } else {
                    0
                };
                let target_sym = self.sym_for_alloc_id(module, prov.alloc_id());
                relocs.push(OmirDataReloc { offset: off as u32, sym_id: target_sym, addend });
            }
            let bytes = if section == SEC_TBSS { Vec::new() } else { raw };
            module.datas.push(OmirData { sym_id, section, align, size, bytes, relocs });
        } else {
            let _ = self.emit_const_alloc(module, alloc, Some((&name, link)));
        }
    }
}

pub fn build_allocator_module(
    tcx: TyCtxt<'_>,
    target_fmt: u8,
    methods: &[AllocatorMethod],
) -> OmirModule {
    let mut module = OmirModule::new(target_fmt);
    let direct8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };

    for m in methods {
        let from_name = mangle_internal_symbol(tcx, &global_fn_name(m.name));
        let to_name = mangle_internal_symbol(tcx, &default_fn_name(m.name));
        let from_sym = module.intern_sym(&from_name, SK_FUNC, SL_GLOBAL);
        let to_sym = module.intern_sym(&to_name, SK_EXTERN, SL_GLOBAL);

        let mut arg_count = 0usize;
        for inp in m.inputs {
            match inp.ty {
                AllocatorTy::Layout => arg_count += 2,
                AllocatorTy::Ptr | AllocatorTy::Usize => arg_count += 1,
                _ => {}
            }
        }
        let has_ret = matches!(m.output, AllocatorTy::ResultPtr);
        let ret_abi = if has_ret { direct8.clone() } else { OmirAbi::Ignore };

        let mut locals = Vec::new();
        locals.push((if has_ret { 8 } else { 0 }, 8)); // slot 0 = return
        let mut args = Vec::new();
        for i in 0..arg_count {
            locals.push((8, 8));
            args.push(((i + 1) as u32, direct8.clone()));
        }
        let mut bb = OmirBlock::new();
        bb.call_direct(to_sym, 0, &ret_abi, &args);
        if matches!(m.output, AllocatorTy::Never) {
            bb.trap();
        } else {
            bb.ret();
        }
        module.funcs.push(OmirFunc {
            sym_id: from_sym,
            locals,
            ret_abi,
            args,
            blocks: vec![bb],
        });
    }

    // __rust_no_alloc_shim_is_unstable_v2
    let marker_name = mangle_internal_symbol(tcx, NO_ALLOC_SHIM_IS_UNSTABLE);
    let marker_sym = module.intern_sym(&marker_name, SK_FUNC, SL_GLOBAL);
    let mut bb = OmirBlock::new();
    bb.ret();
    module.funcs.push(OmirFunc {
        sym_id: marker_sym,
        locals: vec![(0, 1)],
        ret_abi: OmirAbi::Ignore,
        args: Vec::new(),
        blocks: vec![bb],
    });

    module
}
