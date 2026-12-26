// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// Translates rustc AArch64 FnAbi/ArgAbi into OMIR01 AAPCS64 pass descriptors.

use rustc_abi::{BackendRepr, Primitive, RegKind};
use rustc_middle::ty::Ty;
use rustc_target::callconv::{ArgAbi, ArgExtension, CastTarget, IndirectMode, PassMode};

use crate::omir::OmirAbi;

fn is_fp_prim(p: Primitive) -> u8 {
    match p {
        Primitive::Float(_) => 1,
        _ => 0,
    }
}

fn scalar_sz(p: Primitive) -> u8 {
    match p {
        Primitive::Bool => 1,
        Primitive::Int(i, _) => i.size().bytes() as u8,
        Primitive::Float(f) => f.size().bytes() as u8,
        Primitive::Pointer(_) => 8,
    }
}

fn arg_ext_code(ext: Option<ArgExtension>) -> u8 {
    match ext {
        None => 0,
        Some(e) if e.signedness.is_signed() => 2,
        Some(_) => 1,
    }
}

fn cast_target_parts(cast: &CastTarget) -> Vec<(u8, u8, u8)> {
    let mut parts = Vec::new();
    let mut off: u64 = 0;
    for reg in &cast.prefix {
        let sz = reg.size.bytes();
        let is_fp = match reg.kind {
            RegKind::Float => 1,
            _ => 0,
        };
        parts.push((off as u8, sz as u8, is_fp));
        off += sz;
    }
    if let Some(ro) = cast.rest_offset {
        off = ro.bytes();
    }
    let total = cast.rest.total.bytes();
    let unit_sz = cast.rest.unit.size.bytes();
    if total > 0 && unit_sz > 0 {
        let is_fp = match cast.rest.unit.kind {
            RegKind::Float => 1,
            _ => 0,
        };
        let mut rem = total;
        while rem > 0 && parts.len() < 4 {
            let chunk = rem.min(unit_sz);
            parts.push((off as u8, chunk as u8, is_fp));
            off += chunk;
            rem -= chunk;
        }
    }
    parts
}

pub fn arg_abi_to_omir<'tcx>(arg: &ArgAbi<'tcx, Ty<'tcx>>) -> OmirAbi {
    match &arg.mode {
        PassMode::Ignore => OmirAbi::Ignore,
        PassMode::Direct(attrs) => {
            let sz = arg.layout.size.bytes() as u8;
            let is_fp = match arg.layout.backend_repr {
                BackendRepr::Scalar(s) => is_fp_prim(s.primitive()),
                BackendRepr::SimdVector { .. } => 1,
                _ => 0,
            };
            OmirAbi::Direct {
                sz: sz.max(1),
                is_fp,
                ext: arg_ext_code(attrs.arg_ext),
            }
        }
        PassMode::Pair(_, _) => match arg.layout.backend_repr {
            BackendRepr::ScalarPair { a, b, b_offset } => {
                let sz1 = scalar_sz(a.primitive());
                let fp1 = is_fp_prim(a.primitive());
                let sz2 = scalar_sz(b.primitive());
                let fp2 = is_fp_prim(b.primitive());
                let off2 = b_offset.bytes() as u8;
                OmirAbi::Pair { sz1, fp1, off2, sz2, fp2 }
            }
            _ => OmirAbi::Pair { sz1: 8, fp1: 0, off2: 8, sz2: 8, fp2: 0 },
        },
        PassMode::Indirect { mode, .. } => OmirAbi::Indirect {
            sz: arg.layout.size.bytes() as u32,
            on_stack: if matches!(mode, IndirectMode::OnStack) { 1 } else { 0 },
        },
        PassMode::IndirectUnsized { .. } => OmirAbi::Indirect {
            sz: 8,
            on_stack: 0,
        },
        PassMode::Cast { cast, .. } => {
            let parts = cast_target_parts(cast);
            if parts.is_empty() {
                OmirAbi::Ignore
            } else {
                OmirAbi::Cast { parts }
            }
        }
    }
}
