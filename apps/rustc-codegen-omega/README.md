<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# rustc_codegen_omega (Kestrel Milestone 2, Phase M2-P1)

Pure Seeded Omega (`om2`) AArch64 codegen backend for `rustc` (`-Z codegen-backend=librustc_codegen_omega.so`), eliminating LLVM codegen and replacing it with a self-contained Pure-OM-2 compiler engine (`omega-cg`) emitting standard relocatable ELF64 `ET_REL` (Linux AArch64) and Mach-O 64-bit `MH_OBJECT` (Apple Silicon ARM64) object files.

## Architecture

1. **Pure-OM-2 Codegen Engine (`om/`)**:
   - `om_buf.om`: Dynamic growable buffers (zero fixed size caps), `ORCG01` binary reader, symbol/section/relocation tables including ELF64 TLS (`.tdata`, `.tbss`, `.rela.tdata`, `STT_TLS`, `TLSIE`).
   - `om_a64_enc.om`: Direct AArch64 instruction encoder (integer ALU, 64/128-bit arithmetic, FP/SIMD `S`/`D`/`Q` loads/stores, LL/SC atomics `LDAR`/`STLR`/`LDAXR`/`STLXR`/`DMB ISH`, PC-relative `ADRP`+`ADD`, GOT `ADRP`+`LDR`, Initial-Exec TLS `ADRP`/`LDR :gottprel:` + `MRS Xd, TPIDR_EL0`, `BL`, `BLR`).
   - `om_neon.om`: Real AArch64 AdvSIMD / NEON vector instruction encoder (`OP_NEON_BIN` / `OP_NEON_TERN`: `.2S/.4S/.2D` float `FADD/FSUB/FMUL/FDIV/FMLA/FMLS/FMAXNM/FMINNM/FCMEQ/FCMGT/FCMGE/FABS/FNEG/FSQRT/FRINT*/FADDP/FCVT*/SCVTF/UCVTF`; `.8B/.16B/.4H/.8H/.2S/.4S/.2D` integer & bitwise `ADD/SUB/MUL/AND/ORR/EOR/BIC/MVN/BSL/CMEQ/CMGT/CMGE/CMHI/CMHS/UMAXP/UMINP/SMAXP/SMINP/ADDP/UQADD/UQSUB/SQADD/SQSUB/UMAXV/UMINV/ADDV/TBL/ABS/NEG/SMAX/SMIN/UMAX/UMIN/UZP*/ZIP*/TRN*/REV64/CNT/SQDMULH/SQRDMULH/*HADD/*ADDLP`; ARMv8 Crypto `SHA256*`/`SHA512*`; `OP_CRC32` `CRC32{B,H,W,X,CB,CH,CW,CX}`; `OP_SVC0` `SVC #0`).
   - `om_lower_abi.om`: `x29`-anchored stack frame allocator and full AAPCS64 `FnAbi` marshaling (`Ignore`, `Direct`, `Pair`, `Indirect` with `x8` sret and temp stack copy, `Cast`, 128-bit `Q0..Q7` and 256-bit `2xQ` SIMD vector registers).
   - `om_lower_ops.om`: Complete `ORCG01` opcode lowering with 8-byte aligned/padded local slots, 8..128-bit integer ops, checked overflow, bitops, `f32`/`f64`, real NEON/Crypto/CRC32/SVC0/TLS dispatch, casts, atomics, switches, calls.
   - `om_obj.om`: Relocatable ELF64 `ET_REL` (16 sections: `.text`, `.rodata`, `.data.rel.ro`, `.data`, `.bss`, `.tdata`, `.tbss`, `.rela.*`, local-before-global `.symtab` with `STB_WEAK` and `STT_TLS`, `.note.GNU-stack`) and Mach-O 64-bit `MH_OBJECT` (`__TEXT,__text`, `__TEXT,__const`, `__DATA,__const`, `__DATA,__data`, `__DATA,__bss`, `LC_BUILD_VERSION`, `LC_SYMTAB`, `N_WEAK_DEF`, ARM64 relocs).
   - `om_main.om`: Fail-closed `omega-cg [--target elf|macho] <in.omir> <out.o>` CLI driver.
2. **Minimal Thin Rust `-Z codegen-backend` Doorway (`shim/`)**:
   - Zero external crate dependencies (only `rustc_private` sysroot crates).
   - Streams monomorphized `rustc` MIR, `GlobalAlloc` statics/vtables/`TypeId`/TLS, `FnAbi`, proc-macros, allocator shim, and C `main` entry wrapper into `ORCG01` bytes and invokes `omega-cg` per CGU.

## Building and Running the Gates

```sh
# Build Pure-OM-2 omega-cg (a64linux + a64macos) and librustc_codegen_omega.so
sh apps/rustc-codegen-omega/build.sh seed/out/omc build/rustc-codegen-omega

# Run full M2-P1 qualification gate (22/100 Tern crates + hardware NEON/CRC/SHA/TLS + 7 NC + 7 mutants)
sh apps/rustc-codegen-omega/gate_m2_p1.sh seed/out/omc ~/workspace/omega-kestrel

# Run M2-P0 regression gate (W0 5-crate cross-crate parity)
sh apps/rustc-codegen-omega/gate_m2_p0.sh seed/out/omc ~/workspace/omega-kestrel
```

## M2-P1 Verified Scope vs Remaining Wave Blockers

- **Verified in M2-P1 (22/100 real Tern crates full `cargo test --lib` PASS bit-exact vs LLVM with ZERO LLVM, plus 1/100 `panic=abort` parity)**:
  - **Wave 0 (8/8 COMPLETE)**: `stencil-fonts-symbols`, `stencil-cfg`, `stencil-checkout`, `stencil-hash`, `tern-docs`, `stencil-layout` (14.3k LOC), `stencil-math` (5.4k LOC, `std::simd` + `glam`), `tern-sdk` (`sha2` crypto, `thread_local!`, `Box<dyn>`, closures).
  - **Wave 1 (5/7)**: `stencil-cache`, `stencil-color` (`Simd<f64, 3>`), `stencil-diff` (`xutf` NEON, `tracing`), `stencil-path` (`TypeId`, `Box<dyn Any>`), `stencil-xml` (`thiserror-impl`, `foldhash`).
  - **Wave 2 (2/3 full PASS + 1/3 LLVM `-C panic=abort` parity)**: `stencil-filetype` (`serde_derive`, `serde_json`, `memchr`, `zmij`), `stencil-icons-build`; plus `stencil-i18n` (`rustix` `SVC #0`, `tempfile`, `stencil-i18n-macros`) matching LLVM `-C panic=abort` identically (`26 passed; 1 failed` on `state.rs:438` `catch_unwind`).
  - **Wave 3 (6/12)**: `stencil-board`, `stencil-input`, `stencil-time`, `stencil-encoding` (`base64-simd`, `faster-hex`), `stencil-textbuf` (7.9k LOC, `regex`/`aho-corasick`/`encoding_rs`), `stencil-css` (19.8k LOC).
  - **Wave 4 (1)**: `stencil-vim` (6.5k LOC).
  - Real hardware AArch64 NEON/AdvSIMD (`fadd v0.4s`, `fmla v0.4s`, `umaxp v0.16b`), `crc32w`/`crc32x`, `sha256h`, `svc #0`, and TLSIE (`mrs ..., tpidr_el0`) verified by `objdump` and bit-exact execution.
  - Cross-target Apple Silicon Mach-O 64-bit `MH_OBJECT` emission and native execution on MacBook M2 (`a64macos`).
  - `omega-inspector scan --strict` `CLEAN`, 7/7 fail-closed negative controls, and 7/7 mutation self-checks.
- **Deferred to M2-P2+ (fail-closed in M2-P1)**:
  - `panic=unwind` / DWARF `.eh_frame` / LSDA unwinding tables (e.g. `stencil-i18n` unwind test, direct proc-macro `cargo test`).
  - General inline `asm!` and `global_asm!` beyond comment barriers and Linux `svc #0` (blocks `zlib-rs` / `lzma-rust2` / `libm` crates such as `stencil-archive`, `stencil-svg`, `stencil-disasm`, `stencil-sshkey`).
  - `ring 0.17.14` build-script / C-asm path (blocks `stencil-thread`, `stencil-e2b`, `tern-ask`, `stencil-os`, `stencil-data`, `stencil-deps`, `stencil-trace`, `stencil-procs`, `stencil-login`).
  - `llvm.aarch64.crypto.sha1*`, `f16`/`f128` software floats, coroutines (`Yield`/`CoroutineDrop`), and GUI/WGPUs crates in W4..W5.
