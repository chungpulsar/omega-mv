// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Minimal thin rustc -Z codegen-backend FFI doorway streaming monomorphized MIR
// into the Pure-OM-2 omega-cg AArch64 codegen engine (zero LLVM, zero C).

#![feature(rustc_private)]

extern crate rustc_abi;
extern crate rustc_ast;
extern crate rustc_attr_ir;
extern crate rustc_codegen_ssa;
extern crate rustc_data_structures;
extern crate rustc_driver;
extern crate rustc_hir;
extern crate rustc_index;
extern crate rustc_metadata;
extern crate rustc_middle;
extern crate rustc_session;
extern crate rustc_span;
extern crate rustc_symbol_mangling;
extern crate rustc_target;

mod abi;
mod alloc;
mod intrinsics;
mod mir_lower;
mod mir_place;
mod omir;
mod simd;

use std::any::Any;

use rustc_attr_ir::{LangItem, Linkage};
use rustc_codegen_ssa::base::{allocator_kind_for_codegen, allocator_shim_contents};
use rustc_codegen_ssa::traits::CodegenBackend;
use rustc_codegen_ssa::{CompiledModule, CompiledModules, CrateInfo, ModuleKind, TargetConfig};
use rustc_data_structures::unord::UnordSet;
use rustc_hir::def_id::LOCAL_CRATE;
use rustc_middle::dep_graph::IncrCompSession;
use rustc_middle::mono::{MonoItem, MonoItemPartitions};
use rustc_middle::ty::{Instance, InstanceKind, TyCtxt, TypingEnv, Unnormalized};
use rustc_session::config::EntryFnType;
use rustc_session::output::OutputType;
use rustc_session::{CodegenBackendInit, EarlySession, Session};
use rustc_span::{DUMMY_SP, Symbol};
use rustc_target::spec::Arch;

use crate::alloc::{AllocCx, build_allocator_module};
use crate::mir_lower::lower_instance_to_omir;
use crate::omir::{
    FMT_ELF, FMT_MACHO, OmirAbi, OmirBlock, OmirFunc, OmirModule, SK_DATA, SK_TLS, SK_EXTERN, SK_FUNC,
    SL_GLOBAL, SL_LOCAL, SL_WEAK,
};

pub struct OmegaCodegenBackend;

struct OngoingOmegaCodegen {
    compiled_modules: CompiledModules,
}

fn target_fmt_for_sess(sess: &Session) -> u8 {
    if sess.target.is_like_darwin {
        FMT_MACHO
    } else if sess.target.arch == Arch::AArch64 {
        FMT_ELF
    } else {
        sess.dcx().fatal(format!(
            "omega-cg: unsupported target architecture `{:?}` (only aarch64 ELF/Mach-O supported)",
            sess.target.arch
        ));
    }
}

fn map_linkage(l: Linkage) -> u8 {
    match l {
        Linkage::Internal => SL_LOCAL,
        Linkage::WeakAny | Linkage::WeakODR | Linkage::LinkOnceAny | Linkage::LinkOnceODR => SL_WEAK,
        _ => SL_GLOBAL,
    }
}

fn maybe_emit_entry_wrapper<'tcx>(
    tcx: TyCtxt<'tcx>,
    cgu: &rustc_middle::mono::CodegenUnit<'tcx>,
    module: &mut OmirModule,
) {
    let Some((main_def_id, entry_type)) = tcx.entry_fn(()) else {
        return;
    };
    let main_inst = Instance::mono(tcx, main_def_id);
    if main_def_id.is_local() {
        if !cgu.contains_item(&MonoItem::Fn(main_inst)) {
            return;
        }
    } else if !cgu.is_primary() {
        return;
    }
    let EntryFnType::Main { sigpipe } = entry_type;
    let typing_env = TypingEnv::fully_monomorphized();
    let main_ret_ty = tcx
        .fn_sig(main_def_id)
        .no_bound_vars()
        .unwrap()
        .output();
    let main_ret_ty = tcx.normalize_erasing_regions(
        typing_env,
        Unnormalized::new_wip(main_ret_ty.no_bound_vars().unwrap()),
    );
    let start_def_id = tcx.require_lang_item(LangItem::Start, DUMMY_SP);
    let start_inst = Instance::expect_resolve(
        tcx,
        typing_env,
        start_def_id,
        tcx.mk_args(&[main_ret_ty.into()]),
        DUMMY_SP,
    );

    let main_sym_name = tcx.symbol_name(main_inst).name;
    let start_sym_name = tcx.symbol_name(start_inst).name;
    let rust_main_sym = module.intern_sym(main_sym_name, SK_EXTERN, SL_GLOBAL);
    let start_sym = module.intern_sym(start_sym_name, SK_EXTERN, SL_GLOBAL);
    let c_main_sym = module.intern_sym("main", SK_FUNC, SL_GLOBAL);

    let d4s = OmirAbi::Direct { sz: 4, is_fp: 0, ext: 2 };
    let d8 = OmirAbi::Direct { sz: 8, is_fp: 0, ext: 0 };
    let d1 = OmirAbi::Direct { sz: 1, is_fp: 0, ext: 0 };

    // locals: 0=ret(i32), 1=argc(i32), 2=argv(*u8), 3=argc_isize, 4=rust_main_ptr, 5=sigpipe(u8), 6=res(isize)
    let locals = vec![(4, 4), (4, 4), (8, 8), (8, 8), (8, 8), (1, 1), (8, 8)];
    let mut bb = OmirBlock::new();
    bb.cast_int(3, 1, 4, 1, 8, 1);
    bb.addr_sym(4, rust_main_sym, 0);
    bb.const_int(5, 1, sigpipe as u64);
    bb.call_direct(
        start_sym,
        6,
        &d8,
        &[(4, d8.clone()), (3, d8.clone()), (2, d8.clone()), (5, d1)],
    );
    bb.cast_int(0, 6, 8, 1, 4, 1);
    bb.ret();

    module.funcs.push(OmirFunc {
        sym_id: c_main_sym,
        locals,
        ret_abi: d4s.clone(),
        args: vec![(1, d4s), (2, d8)],
        blocks: vec![bb],
    });
}

impl CodegenBackend for OmegaCodegenBackend {
    fn name(&self) -> &'static str {
        "omega"
    }

    fn init(&mut self, sess: &EarlySession) -> (CodegenBackendInit, TargetConfig) {
        let mut features = UnordSet::default();
        if sess.target.arch == Arch::AArch64 {
            features.insert(Symbol::intern("neon"));
            features.insert(Symbol::intern("fp-armv8"));
        }
        (
            Default::default(),
            TargetConfig {
                rust_target_features: features,
                has_reliable_f16: false,
                has_reliable_f16_math: false,
                has_reliable_f16b: false,
                has_reliable_f128: false,
                has_reliable_f128_math: false,
            },
        )
    }

    fn target_cpu(&self, sess: &Session) -> String {
        sess.opts.cg.target_cpu.clone().unwrap_or_else(|| sess.target.cpu.to_string())
    }

    fn codegen_crate<'tcx>(&self, tcx: TyCtxt<'tcx>) -> Box<dyn Any> {
        let target_fmt = target_fmt_for_sess(tcx.sess);
        let outputs = tcx.output_filenames(());
        let MonoItemPartitions { codegen_units, .. } = tcx.collect_and_partition_mono_items(());

        let mut compiled = Vec::with_capacity(codegen_units.len());
        for cgu in codegen_units.iter() {
            let cgu_sym = cgu.name();
            let cgu_name = cgu_sym.as_str();
            let mut module = OmirModule::new(target_fmt);
            let mut alloc_cx = AllocCx::new(tcx, cgu_name);

            let mono_items = cgu.items_in_deterministic_order(tcx);
            // Pass 1: declare all defined symbols in this CGU with exact linkage
            for &(mono_item, item_data) in &mono_items {
                let link = map_linkage(item_data.linkage);
                match mono_item {
                    MonoItem::Fn(inst) => {
                        if matches!(inst.def, InstanceKind::Intrinsic(_)) {
                            continue;
                        }
                        let name = tcx.symbol_name(inst).name;
                        module.intern_sym(name, SK_FUNC, link);
                    }
                    MonoItem::Static(def_id) => {
                        let inst = rustc_middle::ty::Instance::mono(tcx, def_id);
                        let name = tcx.symbol_name(inst).name;
                        let is_tls = tcx
                            .codegen_fn_attrs(def_id)
                            .flags
                            .contains(rustc_middle::middle::codegen_fn_attrs::CodegenFnAttrFlags::THREAD_LOCAL);
                        module.intern_sym(name, if is_tls { SK_TLS } else { SK_DATA }, link);
                    }
                    MonoItem::GlobalAsm(_) => {
                        tcx.dcx().fatal("omega-cg: global_asm! is not supported in M2-P0 (fail-closed)");
                    }
                }
            }

            // Pass 2: emit statics and lower functions
            for &(mono_item, item_data) in &mono_items {
                let link = map_linkage(item_data.linkage);
                match mono_item {
                    MonoItem::Static(def_id) => {
                        alloc_cx.emit_static_def(&mut module, def_id, link);
                    }
                    MonoItem::Fn(inst) => {
                        if matches!(inst.def, InstanceKind::Intrinsic(_)) {
                            continue;
                        }
                        let name = tcx.symbol_name(inst).name;
                        let sym_id = module.intern_sym(name, SK_FUNC, link);
                        lower_instance_to_omir(tcx, &mut alloc_cx, &mut module, inst, sym_id);
                    }
                    MonoItem::GlobalAsm(_) => {}
                }
            }

            maybe_emit_entry_wrapper(tcx, cgu, &mut module);

            let obj_path = outputs.temp_path_for_cgu(OutputType::Object, cgu_name);
            if let Err(err) = module.compile_to_object(&obj_path) {
                tcx.dcx().fatal(err);
            }
            compiled.push(CompiledModule {
                name: cgu_name.to_string(),
                kind: ModuleKind::Regular,
                object: Some(obj_path),
                global_asm_object: None,
                dwarf_object: None,
                bytecode: None,
                assembly: None,
                llvm_ir: None,
            });
        }

        let allocator_module = if let Some(kind) = allocator_kind_for_codegen(tcx) {
            let alloc_name = tcx.build_cgu_name(LOCAL_CRATE, &["crate"], Some("allocator")).to_string();
            let methods = allocator_shim_contents(tcx, kind);
            let alloc_mod = build_allocator_module(tcx, target_fmt, &methods);
            let obj_path = outputs.temp_path_for_cgu(OutputType::Object, &alloc_name);
            if let Err(err) = alloc_mod.compile_to_object(&obj_path) {
                tcx.dcx().fatal(err);
            }
            Some(CompiledModule {
                name: alloc_name,
                kind: ModuleKind::Allocator,
                object: Some(obj_path),
                global_asm_object: None,
                dwarf_object: None,
                bytecode: None,
                assembly: None,
                llvm_ir: None,
            })
        } else {
            None
        };

        Box::new(OngoingOmegaCodegen {
            compiled_modules: CompiledModules {
                modules: compiled,
                allocator_module,
            },
        })
    }

    fn join_codegen(
        &self,
        ongoing_codegen: Box<dyn Any>,
        _sess: &Session,
        _incr_comp_session: Option<&mut IncrCompSession>,
    ) -> Box<dyn Any> {
        ongoing_codegen
    }

    fn perform_lto(
        &self,
        pending_lto: Box<dyn Any>,
        _sess: &Session,
        _incr_comp_session: Option<&mut IncrCompSession>,
        _crate_info: &CrateInfo,
    ) -> CompiledModules {
        let ongoing = *pending_lto
            .downcast::<OngoingOmegaCodegen>()
            .expect("Expected OngoingOmegaCodegen");
        ongoing.compiled_modules
    }
}

#[no_mangle]
pub fn __rustc_codegen_backend() -> Box<dyn CodegenBackend> {
    Box::new(OmegaCodegenBackend)
}
