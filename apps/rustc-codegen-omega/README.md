<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# rustc_codegen_omega (Kestrel Milestone 2, Phase M2-P0)

Pure Seeded Omega (`om2`) AArch64 codegen backend for `rustc` (`-Z codegen-backend=librustc_codegen_omega.so`), eliminating LLVM codegen and replacing it with a self-contained Pure-OM-2 compiler engine (`omega-cg`) emitting standard relocatable ELF64 `ET_REL` (Linux AArch64) and Mach-O 64-bit `MH_OBJECT` (Apple Silicon ARM64) object files.

## Architecture

1. **Pure-OM-2 Codegen Engine (`om/`)**:
   - `om_buf.om`: Dynamic growable buffers (zero fixed size caps), `OMIR01` binary reader, symbol/section/relocation tables.
   - `om_a64_enc.om`: Direct AArch64 instruction encoder (integer ALU, 64/128-bit arithmetic, FP/SIMD `S`/`D`/`Q` loads/stores, LL/SC atomics `LDAR`/`STLR`/`LDAXR`/`STLXR`/`DMB ISH`, PC-relative `ADRP`+`ADD`, GOT `ADRP`+`LDR`, `BL`, `BLR`).
   - `om_lower_abi.om`: `x29`-anchored stack frame allocator and full AAPCS64 `FnAbi` marshaling (`Ignore`, `Direct`, `Pair`, `Indirect` with `x8` sret and temp stack copy, `Cast`, 128-bit `Q0..Q7` SIMD registers).
   - `om_lower_ops.om`: Complete `OMIR01` opcode lowering (8..128-bit integer ops including 128-bit `mul`/`shl`/`shr`/`cmp`, checked overflow `add`/`sub`/`mul`, bitops `ctpop`/`ctlz`/`cttz`/`bswap`/`bitreverse`/`rotl`/`rotr`, `f32`/`f64`, casts, atomics, switches, calls).
   - `om_obj.om`: Relocatable ELF64 `ET_REL` (`.text`, `.rodata`, `.data.rel.ro`, `.data`, `.bss`, `.rela.*`, local-before-global `.symtab` with `STB_WEAK`, `.note.GNU-stack`) and Mach-O 64-bit `MH_OBJECT` (`__TEXT,__text`, `__TEXT,__const`, `__DATA,__const`, `__DATA,__data`, `__DATA,__bss`, `LC_BUILD_VERSION`, `LC_SYMTAB`, `N_WEAK_DEF`, ARM64 relocs).
   - `om_main.om`: Fail-closed `omega-cg [--target elf|macho] <in.omir> <out.o>` CLI driver.
2. **Minimal Thin Rust `-Z codegen-backend` Doorway (`shim/`)**:
   - Zero external crate dependencies (only `rustc_private` sysroot crates).
   - Streams monomorphized `rustc` MIR, `GlobalAlloc` statics/vtables, `FnAbi`, allocator shim, and C `main` entry wrapper into `OMIR01` bytes and invokes `omega-cg` per CGU.

## Building and Running the Gate

```sh
# Build Pure-OM-2 omega-cg (a64linux + a64macos) and librustc_codegen_omega.so
sh apps/rustc-codegen-omega/build.sh seed/out/omc build/rustc-codegen-omega

# Run full M2-P0 qualification gate (Spark aarch64-unknown-linux-gnu)
sh apps/rustc-codegen-omega/gate_m2_p0.sh seed/out/omc ~/workspace/omega-kestrel
```

## M2-P0 Verified Scope vs M2-P1 Remaining Work

- **Verified in M2-P0**:
  - Real `std`/`alloc`/`core` Rust binaries and `.rlib` crates with `-C panic=abort` (`-Z panic_abort_tests` for `cargo test`).
  - All 5 W0 leaf Tern crates in `omega-kestrel` (`stencil-fonts-symbols`, `stencil-cfg`, `stencil-hash` including `foldhash` and `xxhash-rust` XXH3 NEON/SIMD, `stencil-checkout`, and `tern-docs` including its `build.rs` and 6/6 tests) with bit-exact parity vs LLVM `rustc`.
  - Cross-target Apple Silicon Mach-O 64-bit `MH_OBJECT` emission and native execution on MacBook M2 (`a64macos`).
  - `omega-inspector scan --strict` `CLEAN` (`decl_after_fn=0`, `reg_over=0`, `call_cycles=0`), 6/6 fail-closed negative controls, and 5/5 mutation self-checks.
- **Deferred to M2-P1 / M2-P2 (fail-closed in M2-P0)**:
  - `panic=unwind` / DWARF `.eh_frame` / LSDA unwinding tables (requires `-C panic=abort`).
  - Non-empty inline `asm!` and `global_asm!` (fail-closed diagnostic in M2-P0).
  - `f16` / `f128` software float types, coroutines (`Yield`/`CoroutineDrop`), and C++ / ProcMacro / W1..W5 Tern crates.
  - Native AArch64 NEON vector instruction emission (currently lowered to bit-exact scalar lane sequences in M2-P0).
