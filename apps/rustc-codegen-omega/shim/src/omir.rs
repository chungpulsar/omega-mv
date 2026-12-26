// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
// ORCG01 binary wire format writer and omega-cg process invoker.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;

pub const FMT_ELF: u8 = 0;
pub const FMT_MACHO: u8 = 1;

pub const SK_EXTERN: u8 = 0;
pub const SK_FUNC: u8 = 1;
pub const SK_DATA: u8 = 2;
pub const SK_TLS: u8 = 3;

pub const SL_LOCAL: u8 = 0;
pub const SL_GLOBAL: u8 = 1;
pub const SL_WEAK: u8 = 2;

pub const SEC_RODATA: u8 = 0;
pub const SEC_RELRO: u8 = 1;
pub const SEC_DATA: u8 = 2;
pub const SEC_BSS: u8 = 3;
pub const SEC_TDATA: u8 = 4;
pub const SEC_TBSS: u8 = 5;

#[derive(Clone, Debug)]
pub enum OmirAbi {
    Ignore,
    Direct { sz: u8, is_fp: u8, ext: u8 },
    Pair { sz1: u8, fp1: u8, off2: u8, sz2: u8, fp2: u8 },
    Indirect { sz: u32, on_stack: u8 },
    Cast { parts: Vec<(u8, u8, u8)> }, // (off, sz, is_fp), max 4
}

impl OmirAbi {
    pub fn encode(&self, out: &mut Vec<u8>) {
        match self {
            OmirAbi::Ignore => out.push(0),
            OmirAbi::Direct { sz, is_fp, ext } => {
                out.push(1);
                out.push(*sz);
                out.push(*is_fp);
                out.push(*ext);
            }
            OmirAbi::Pair { sz1, fp1, off2, sz2, fp2 } => {
                out.push(2);
                out.push(*sz1);
                out.push(*fp1);
                out.push(*off2);
                out.push(*sz2);
                out.push(*fp2);
            }
            OmirAbi::Indirect { sz, on_stack } => {
                out.push(3);
                out.extend_from_slice(&sz.to_le_bytes());
                out.push(*on_stack);
            }
            OmirAbi::Cast { parts } => {
                out.push(4);
                let n = parts.len().min(4) as u8;
                out.push(n);
                for &(off, sz, fp) in parts.iter().take(4) {
                    out.push(off);
                    out.push(sz);
                    out.push(fp);
                }
            }
        }
    }
}

pub struct OmirSym {
    pub kind: u8,
    pub link: u8,
    pub name: String,
}

pub struct OmirDataReloc {
    pub offset: u32,
    pub sym_id: u32,
    pub addend: i64,
}

pub struct OmirData {
    pub sym_id: u32,
    pub section: u8,
    pub align: u32,
    pub size: u32,
    pub bytes: Vec<u8>,
    pub relocs: Vec<OmirDataReloc>,
}

pub struct OmirBlock {
    pub n_ops: u32,
    pub bytes: Vec<u8>,
}

impl OmirBlock {
    pub fn new() -> Self {
        Self { n_ops: 0, bytes: Vec::new() }
    }
    fn u8(&mut self, v: u8) { self.bytes.push(v); }
    fn u32(&mut self, v: u32) { self.bytes.extend_from_slice(&v.to_le_bytes()); }
    fn u64(&mut self, v: u64) { self.bytes.extend_from_slice(&v.to_le_bytes()); }

    pub fn addr_local(&mut self, dst: u32, src: u32, off: i64) {
        self.n_ops += 1; self.u8(1); self.u32(dst); self.u32(src); self.u64(off as u64);
    }
    pub fn addr_sym(&mut self, dst: u32, sym: u32, addend: i64) {
        self.n_ops += 1; self.u8(2); self.u32(dst); self.u32(sym); self.u64(addend as u64);
    }
    pub fn ptr_add(&mut self, dst: u32, base: u32, idx: u32, stride: u64, idx_sgn: u8) {
        self.n_ops += 1; self.u8(3); self.u32(dst); self.u32(base); self.u32(idx); self.u64(stride); self.u8(idx_sgn);
    }
    pub fn load(&mut self, dst: u32, ptr: u32, off: i64, sz: u32) {
        self.n_ops += 1; self.u8(4); self.u32(dst); self.u32(ptr); self.u64(off as u64); self.u32(sz);
    }
    pub fn store(&mut self, ptr: u32, off: i64, src: u32, sz: u32) {
        self.n_ops += 1; self.u8(5); self.u32(ptr); self.u64(off as u64); self.u32(src); self.u32(sz);
    }
    pub fn memcpy(&mut self, dst_ptr: u32, src_ptr: u32, len_slot: u32) {
        self.n_ops += 1; self.u8(6); self.u32(dst_ptr); self.u32(src_ptr); self.u32(len_slot);
    }
    pub fn memset(&mut self, dst_ptr: u32, val_slot: u32, len_slot: u32) {
        self.n_ops += 1; self.u8(7); self.u32(dst_ptr); self.u32(val_slot); self.u32(len_slot);
    }
    pub fn copy_slot(&mut self, dst: u32, doff: u32, src: u32, soff: u32, sz: u32) {
        self.n_ops += 1; self.u8(8); self.u32(dst); self.u32(doff); self.u32(src); self.u32(soff); self.u32(sz);
    }
    pub fn const_int(&mut self, dst: u32, w: u8, val: u64) {
        self.n_ops += 1; self.u8(10); self.u32(dst); self.u8(w); self.u64(val);
    }
    pub fn const_128(&mut self, dst: u32, val: u128) {
        self.n_ops += 1; self.u8(11); self.u32(dst); self.u64(val as u64); self.u64((val >> 64) as u64);
    }
    #[allow(dead_code)]
    pub fn const_bytes(&mut self, dst: u32, doff: u32, data: &[u8]) {
        self.n_ops += 1; self.u8(12); self.u32(dst); self.u32(doff); self.u32(data.len() as u32);
        self.bytes.extend_from_slice(data);
    }
    pub fn int_bin(&mut self, op: u8, dst: u32, lhs: u32, rhs: u32, w: u8, sgn: u8) {
        self.n_ops += 1; self.u8(op); self.u32(dst); self.u32(lhs); self.u32(rhs); self.u8(w); self.u8(sgn);
    }
    pub fn neg(&mut self, dst: u32, src: u32, w: u8) {
        self.n_ops += 1; self.u8(30); self.u32(dst); self.u32(src); self.u8(w);
    }
    pub fn not(&mut self, dst: u32, src: u32, w: u8, is_bool: u8) {
        self.n_ops += 1; self.u8(31); self.u32(dst); self.u32(src); self.u8(w); self.u8(is_bool);
    }
    pub fn cmp(&mut self, dst: u32, lhs: u32, rhs: u32, pred: u8, w: u8, sgn: u8) {
        self.n_ops += 1; self.u8(32); self.u32(dst); self.u32(lhs); self.u32(rhs); self.u8(pred); self.u8(w); self.u8(sgn);
    }
    pub fn ovf(&mut self, op: u8, dst: u32, ovf_off: u32, lhs: u32, rhs: u32, w: u8, sgn: u8) {
        self.n_ops += 1; self.u8(op); self.u32(dst); self.u32(ovf_off); self.u32(lhs); self.u32(rhs); self.u8(w); self.u8(sgn);
    }
    pub fn bitop(&mut self, sub: u8, dst: u32, src: u32, amt: u32, w: u8) {
        self.n_ops += 1; self.u8(36); self.u32(dst); self.u32(src); self.u32(amt); self.u8(sub); self.u8(w);
    }
    pub fn fbin(&mut self, op: u8, dst: u32, lhs: u32, rhs: u32, w: u8) {
        self.n_ops += 1; self.u8(op); self.u32(dst); self.u32(lhs); self.u32(rhs); self.u8(w);
    }
    pub fn funary(&mut self, op: u8, dst: u32, src: u32, w: u8) {
        self.n_ops += 1; self.u8(op); self.u32(dst); self.u32(src); self.u8(w);
    }
    pub fn fcmp(&mut self, dst: u32, lhs: u32, rhs: u32, pred: u8, w: u8) {
        self.n_ops += 1; self.u8(45); self.u32(dst); self.u32(lhs); self.u32(rhs); self.u8(pred); self.u8(w);
    }
    pub fn cast_int(&mut self, dst: u32, src: u32, wf: u8, sf: u8, wt: u8, st: u8) {
        self.n_ops += 1; self.u8(50); self.u32(dst); self.u32(src); self.u8(wf); self.u8(sf); self.u8(wt); self.u8(st);
    }
    pub fn cast_i2f(&mut self, dst: u32, src: u32, wf: u8, sf: u8, wt: u8) {
        self.n_ops += 1; self.u8(51); self.u32(dst); self.u32(src); self.u8(wf); self.u8(sf); self.u8(wt);
    }
    pub fn cast_f2i(&mut self, dst: u32, src: u32, wf: u8, wt: u8, st: u8) {
        self.n_ops += 1; self.u8(52); self.u32(dst); self.u32(src); self.u8(wf); self.u8(wt); self.u8(st);
    }
    pub fn cast_f2f(&mut self, dst: u32, src: u32, wf: u8, wt: u8) {
        self.n_ops += 1; self.u8(53); self.u32(dst); self.u32(src); self.u8(wf); self.u8(wt);
    }
    pub fn atomic_load(&mut self, dst: u32, ptr: u32, w: u8) {
        self.n_ops += 1; self.u8(55); self.u32(dst); self.u32(ptr); self.u8(w);
    }
    pub fn atomic_store(&mut self, ptr: u32, val: u32, w: u8) {
        self.n_ops += 1; self.u8(56); self.u32(ptr); self.u32(val); self.u8(w);
    }
    pub fn atomic_rmw(&mut self, sub: u8, dst: u32, ptr: u32, val: u32, w: u8) {
        self.n_ops += 1; self.u8(57); self.u32(dst); self.u32(ptr); self.u32(val); self.u8(sub); self.u8(w);
    }
    pub fn atomic_cxchg(&mut self, dst: u32, ok_off: u32, ptr: u32, exp: u32, newv: u32, w: u8) {
        self.n_ops += 1; self.u8(58); self.u32(dst); self.u32(ok_off); self.u32(ptr); self.u32(exp); self.u32(newv); self.u8(w);
    }
    pub fn fence(&mut self) { self.n_ops += 1; self.u8(59); }
    pub fn br(&mut self, tgt: u32) { self.n_ops += 1; self.u8(60); self.u32(tgt); }
    pub fn br_cond(&mut self, cond: u32, bt: u32, bf: u32) {
        self.n_ops += 1; self.u8(61); self.u32(cond); self.u32(bt); self.u32(bf);
    }
    pub fn switch(&mut self, discr: u32, w: u8, cases: &[(u64, u32)], otherwise: u32) {
        self.n_ops += 1; self.u8(62); self.u32(discr); self.u8(w);
        self.u32(cases.len() as u32); self.u32(otherwise);
        for &(val, bb) in cases { self.u64(val); self.u32(bb); }
    }
    pub fn call_direct(&mut self, sym: u32, ret_slot: u32, ret_abi: &OmirAbi, args: &[(u32, OmirAbi)]) {
        self.n_ops += 1; self.u8(63); self.u32(sym); self.u32(ret_slot);
        ret_abi.encode(&mut self.bytes);
        self.u32(args.len() as u32);
        for (slot, abi) in args { self.u32(*slot); abi.encode(&mut self.bytes); }
    }
    pub fn call_indirect(&mut self, fn_ptr_slot: u32, ret_slot: u32, ret_abi: &OmirAbi, args: &[(u32, OmirAbi)]) {
        self.n_ops += 1; self.u8(64); self.u32(fn_ptr_slot); self.u32(ret_slot);
        ret_abi.encode(&mut self.bytes);
        self.u32(args.len() as u32);
        for (slot, abi) in args { self.u32(*slot); abi.encode(&mut self.bytes); }
    }
    pub fn ret(&mut self) { self.n_ops += 1; self.u8(65); }
    pub fn trap(&mut self) { self.n_ops += 1; self.u8(66); }
    pub fn neon_bin(&mut self, dst: u32, lhs: u32, rhs: u32, sub: u8, shape: u8) {
        self.n_ops += 1; self.u8(70); self.u32(dst); self.u32(lhs); self.u32(rhs); self.u8(sub); self.u8(shape);
    }
    pub fn neon_tern(&mut self, dst: u32, a: u32, b: u32, c: u32, sub: u8, shape: u8) {
        self.n_ops += 1; self.u8(71); self.u32(dst); self.u32(a); self.u32(b); self.u32(c); self.u8(sub); self.u8(shape);
    }
    pub fn tls_addr(&mut self, dst: u32, sym: u32) {
        self.n_ops += 1; self.u8(72); self.u32(dst); self.u32(sym);
    }
    pub fn svc0(&mut self, nr: u32, mask: u8, ins: [u32; 6], has_out: u8, out: u32, noreturn: u8) {
        self.n_ops += 1; self.u8(73); self.u32(nr); self.u8(mask);
        for s in ins { self.u32(s); }
        self.u8(has_out); self.u32(out); self.u8(noreturn);
    }
    pub fn crc32(&mut self, dst: u32, crc: u32, val: u32, sub: u8) {
        self.n_ops += 1; self.u8(74); self.u32(dst); self.u32(crc); self.u32(val); self.u8(sub);
    }
}

pub struct OmirFunc {
    pub sym_id: u32,
    pub locals: Vec<(u32, u32)>, // (size, align)
    pub ret_abi: OmirAbi,
    pub args: Vec<(u32, OmirAbi)>,
    pub blocks: Vec<OmirBlock>,
}

impl OmirFunc {
    pub fn add_local(&mut self, sz: u32, align: u32) -> u32 {
        let id = self.locals.len() as u32;
        self.locals.push((sz, align.max(1).min(16)));
        id
    }
    pub fn add_block(&mut self) -> u32 {
        let id = self.blocks.len() as u32;
        self.blocks.push(OmirBlock::new());
        id
    }
}

pub struct OmirModule {
    pub target_fmt: u8,
    pub syms: Vec<OmirSym>,
    pub sym_map: HashMap<String, u32>,
    pub datas: Vec<OmirData>,
    pub funcs: Vec<OmirFunc>,
}

impl OmirModule {
    pub fn new(target_fmt: u8) -> Self {
        Self {
            target_fmt,
            syms: Vec::new(),
            sym_map: HashMap::new(),
            datas: Vec::new(),
            funcs: Vec::new(),
        }
    }

    pub fn intern_sym(&mut self, name: &str, kind: u8, link: u8) -> u32 {
        if let Some(&id) = self.sym_map.get(name) {
            if self.syms[id as usize].kind == SK_EXTERN && kind != SK_EXTERN {
                self.syms[id as usize].kind = kind;
                self.syms[id as usize].link = link;
            }
            return id;
        }
        let id = self.syms.len() as u32;
        self.syms.push(OmirSym { kind, link, name: name.to_string() });
        self.sym_map.insert(name.to_string(), id);
        id
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(65536);
        out.extend_from_slice(b"ORCG01");
        out.push(self.target_fmt);
        out.push(0);
        out.extend_from_slice(&(self.syms.len() as u32).to_le_bytes());
        out.extend_from_slice(&(self.datas.len() as u32).to_le_bytes());
        out.extend_from_slice(&(self.funcs.len() as u32).to_le_bytes());
        for s in &self.syms {
            out.push(s.kind);
            out.push(s.link);
            let nb = s.name.as_bytes();
            out.extend_from_slice(&(nb.len() as u32).to_le_bytes());
            out.extend_from_slice(nb);
        }
        for d in &self.datas {
            out.extend_from_slice(&d.sym_id.to_le_bytes());
            out.push(d.section);
            out.extend_from_slice(&d.align.to_le_bytes());
            out.extend_from_slice(&d.size.to_le_bytes());
            out.extend_from_slice(&(d.bytes.len() as u32).to_le_bytes());
            out.extend_from_slice(&(d.relocs.len() as u32).to_le_bytes());
            out.extend_from_slice(&d.bytes);
            for r in &d.relocs {
                out.extend_from_slice(&r.offset.to_le_bytes());
                out.extend_from_slice(&r.sym_id.to_le_bytes());
                out.extend_from_slice(&(r.addend as u64).to_le_bytes());
            }
        }
        for f in &self.funcs {
            out.extend_from_slice(&f.sym_id.to_le_bytes());
            out.extend_from_slice(&(f.locals.len() as u32).to_le_bytes());
            for &(sz, al) in &f.locals {
                out.extend_from_slice(&sz.to_le_bytes());
                out.extend_from_slice(&al.to_le_bytes());
            }
            f.ret_abi.encode(&mut out);
            out.extend_from_slice(&(f.args.len() as u32).to_le_bytes());
            for (slot, abi) in &f.args {
                out.extend_from_slice(&slot.to_le_bytes());
                abi.encode(&mut out);
            }
            out.extend_from_slice(&(f.blocks.len() as u32).to_le_bytes());
            for b in &f.blocks {
                out.extend_from_slice(&b.n_ops.to_le_bytes());
                out.extend_from_slice(&b.bytes);
            }
        }
        out
    }

    pub fn compile_to_object(&self, obj_path: &Path) -> Result<(), String> {
        let cg_bin = resolve_omega_cg_bin()?;
        let omir_path = obj_path.with_extension("omir");
        let bytes = self.encode();
        std::fs::write(&omir_path, &bytes)
            .map_err(|e| format!("failed to write {}: {}", omir_path.display(), e))?;
        let target_arg = if self.target_fmt == FMT_MACHO { "macho" } else { "elf" };
        let output = Command::new(&cg_bin)
            .arg("--target")
            .arg(target_arg)
            .arg(&omir_path)
            .arg(obj_path)
            .output()
            .map_err(|e| format!("failed to execute {}: {}", cg_bin.display(), e))?;
        if std::env::var("OMEGA_CG_KEEP_OMIR").is_err() {
            let _ = std::fs::remove_file(&omir_path);
        }
        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr);
            return Err(format!(
                "omega-cg failed (exit {:?}) on {}: {}",
                output.status.code(),
                obj_path.display(),
                stderr.trim()
            ));
        }
        Ok(())
    }
}

pub fn resolve_omega_cg_bin() -> Result<PathBuf, String> {
    if let Ok(p) = std::env::var("OMEGA_CG_BIN") {
        let pb = PathBuf::from(p);
        if pb.is_file() {
            return Ok(pb);
        }
        return Err(format!("OMEGA_CG_BIN does not exist: {}", pb.display()));
    }
    let default_name = if cfg!(target_os = "macos") { "omega-cg-macos" } else { "omega-cg" };
    if let Ok(cur) = std::env::current_exe() {
        let _ = cur;
    }
    let candidates = [
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../bin").join(default_name),
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../bin/omega-cg"),
    ];
    for c in candidates {
        if c.is_file() {
            return Ok(c);
        }
    }
    Err("cannot locate Pure-OM-2 omega-cg binary (set OMEGA_CG_BIN)".to_string())
}
