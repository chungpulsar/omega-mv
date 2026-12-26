<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# omc-cc (Pure Seeded OM-2 C Compiler Driver & Relocatable Object Emitter)

`omc-cc` is a self-contained Pure Seeded OM-2 (`apps/omc-cc/*.om`) C99/C11 compiler driver and relocatable object emitter targeting both Linux AArch64 (`ELF64 ET_REL`) and macOS Apple Silicon (`Mach-O 64-bit MH_OBJECT`) with zero GCC, Clang, LLVM, or C/Python runtime dependencies.

## Capabilities (Wave 2)

- **Preprocessor (`cc_pp.om`)**: `#include` search (`-I`, `-isystem`, built-in stdlib/POSIX/Apple headers), `#pragma once`, `#define`/`#undef`, `#if`/`#ifdef`/`#ifndef`/`#elif`/`#else`/`#endif`, multi-line macro calls, `##` token pasting, `#` stringification, multi-level macro argument pre-expansion, and C99 self-referential macro hiding.
- **C Frontend (`cc_clex.om`, `cc_cexpr.om`, `cc_cstmt.om`)**:
  - Scalars (`bool`, `i8`..`u64`, `f32`, `f64`), pointers, arrays, `struct`, `union`, anonymous nested `struct`/`union`, `enum`, `typedef`, `sizeof`, `_Static_assert`, empty `__asm__("")` barriers, `__attribute__((weak))`.
  - Global and `static` variables across `.rodata`, `.data` (with 64-bit pointer/function relocations), and `.bss`, plus data-only translation units.
  - String literals (with concatenation and escapes), `switch` fallthrough, function pointers (globals, parameters, struct fields, indirect calls via `fp(...)`, `(*fp)(...)`, `obj->fp(...)`), `>6` parameters (up to 16 params with AAPCS64 Linux 8-byte and Darwin arm64 packed stack-argument ABI), and reachability-based lazy `static inline` lowering.
- **Object Emitter (`cc_obj.om`)**:
  - In-process OM-2 (`seed/omc/omc.om`, frozen) to `OMOBJ001` lowering plus native AArch64 AAPCS64 wrappers, synthetic veneers (`_cc_ro_*`, `_cc_ga_*`, `_cc_fn_*`, `_cc_ld*`/`_cc_st*`, `_cc_icall*`, `_cc_asm_nop`), and direct ELF64 `ET_REL` / Mach-O 64-bit `MH_OBJECT` emission.
  - Fail-closed rejection (non-zero exit, zero partial `.o`) for unsupported constructs: VLAs, variadic definitions (`...`), non-empty inline assembly, `goto`, `>8B` structs passed/returned by value, `>16` parameters, unknown flags, unsupported targets, missing includes, `#error`, and syntax errors.

## Verified Unmodified Tern C Compilation Units (7/7 ELF64 + Mach-O)

1. `vendor/tree-sitter/src/point.c` (`ts_point_edit`)
2. `zstd-sys-2.1.2+zstd.1.5.7/zstd/lib/common/debug.c` (data-only `.bss` TU: `g_debuglevel`)
3. `zstd-sys-2.1.2+zstd.1.5.7/zstd/lib/common/error_private.c` (`ERR_getErrorString`, `.rodata` strings, `switch` fallthrough, `##`)
4. `zstd-sys-2.1.2+zstd.1.5.7/zstd/lib/common/zstd_common.c` (`ZSTD_versionNumber`, `ZSTD_versionString`, multi-TU linked with `error_private.o` + `debug.o`)
5. `wasmtime-internal-jit-debug-36.0.24/gdbjit.c` (`VERSIONED_SYMBOL`, weak func/object, `.data` struct, `&global`, empty `__asm__("")`)
6. `tree-sitter-toml-ng-0.7.0/src/scanner.c` (`union`, anonymous nested `struct`, indirect function-pointer callbacks)
7. `ring-0.17.14/crypto/fipsmodule/bn/montgomery_inv.c` (`_Static_assert`, 64-bit Montgomery modular inverse)

## Build & Qualification

```sh
sh apps/omc-cc/build.sh
sh apps/omc-cc/gate_omc_cc.sh
```
