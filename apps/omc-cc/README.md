# `omc-cc`: Pure Seeded Omega (`om2`) C Compiler Driver & Relocatable Object Emitter

**What this unlocks:** `omc-cc` lets C leaf compilation units (such as Tern's vendored `tree-sitter/src/point.c` and C compute kernels) compile directly into standard relocatable AArch64 `.o` files (Linux ELF64 `ET_REL` and macOS Mach-O 64-bit `MH_OBJECT`) linkable by system `ar` and `ld`, written in 100% Pure Seeded Omega (`.om`), with zero `gcc`, zero `.c` implementation code, and zero runtime external dependencies.

## Architecture

`omc-cc` composes `seed/omc/omc.om` in-process (via `seed/omc/uni/omc_compose.om`) with seven Pure-OM-2 modules (`SPDX-License-Identifier: MIT`):

| Module | Role |
|---|---|
| `cc_buf.om` | Growable dynamic buffers, CLI state tables, portable file I/O |
| `cc_pp.om` | Pure-OM-2 C preprocessor (`-I`/`-isystem`, `-D`/`-U`, `#include`, `#define` object & function macros, `#undef`, `#ifdef`/`#ifndef`/`#if`/`#elif`/`#else`/`#endif`, `#pragma once`, `#error`, built-in std headers) |
| `cc_clex.om` | C lexer, typedef/enum/struct/function tables, AAPCS64 struct layout calculator |
| `cc_cexpr.om` | C type system, zero-trap two's-complement casts, LE memory/struct field ops |
| `cc_cstmt.om` | C expression/statement parser (short-circuit `&&`/`||`, ternary `?:`, loops, `switch`, nested calls) & 2-pass OM-2 emitter |
| `cc_obj.om` | `OMOBJ001` parser, AAPCS64 wrapper/veneer generator (mixed int+float regs, narrow extensions, fail-closed `BRK #1` trap stub), ELF64 `ET_REL` (`R_AARCH64_CALL26`) & Mach-O `MH_OBJECT` (`ARM64_RELOC_BRANCH26`, `_` symbol prefix) emitters |
| `cc_main.om` | `cc`/`cc-rs`-compatible CLI driver (`-c`, `-o`, `-I`, `-D`, `-U`, `-E`, `-O*`, `-g`, `-fPIC`, `-std=*`, `-W*`, `-target`, `-arch`, `--emit-om2`, `--emit-omobj`, `--version`) + `a_rdin`/`a_out` in-process bridge |

## Build & Verify

```sh
# Build both a64linux and a64macos self-contained binaries
sh apps/omc-cc/build.sh seed/out/omc build/omc-cc

# Run full differential, negative-control, real Tern point.c, and 5-mutant self-check gate
sh apps/omc-cc/gate_omc_cc.sh seed/out/omc
```

## Supported C Subset vs Remaining M2/M4 Gaps

### Supported in M1 (`omc-cc` 1.0.0)
- **CLI & Build Integration:** `-c`, `-o`, `-I`, `-isystem`, `-D`, `-U`, `-E`, `-target`, `-arch arm64`, `-O*`, `-g*`, `-fPIC`/`-f*`, `-W*`, `-std=*`, `-m*`, `-pthread`, `-pipe`, `-M*`, `--version`, `--help`, `--emit-om2`, `--emit-omobj`.
- **Preprocessor:** line splicing, `/* */` & `//` comments, `#include "..."` / `<...>`, built-in `<stdint.h>`, `<stdbool.h>`, `<stddef.h>`, `<stdlib.h>`, `<limits.h>`, `<string.h>`, `<stdio.h>`, `<math.h>`, `<assert.h>`, object-like & function-like `#define`, `#undef`, `#ifdef`/`#ifndef`/`#if`/`#elif`/`#else`/`#endif`, `#pragma once`, `#error`.
- **Types & ABI:** `void`, `bool`/`_Bool`, `char`/`signed char`/`unsigned char`, `short`/`unsigned short`, `int`/`unsigned int`, `long`/`unsigned long`, `float`, `double`, `stdint.h` aliases, `typedef`, `enum`, `struct` (with exact AAPCS64 alignment/padding, nested structs, array fields), small structs (`<= 8` bytes, e.g., `TSPoint`) by value in `x0..x5`, pointers to scalars & structs (`T *`, `const T *`), local fixed arrays, `sizeof(...)`, mixed int + `f32`/`f64` AAPCS64 marshaling.
- **Statements & Expressions:** `static`/`inline`/`extern` functions (on-demand `extern` import emission skipping unused header prototypes), `extern "C" { ... }`, `if`/`else`/`else if`, `while`, `do ... while`, `for`, `switch`/`case`/`default`, `break`/`continue`, `return`, full operator precedence, short-circuit `&&`/`||`, ternary `?:`, compound assignments, `++`/`--`, brace struct initializers & compound literals `(Type){...}`, safe two's-complement casts.
- **Object Formats:** Relocatable AArch64 Linux ELF64 `ET_REL` (`.text`, `.rela.text` `R_AARCH64_CALL26`, `.symtab`, `.strtab`, `.note.GNU-stack`) and AArch64 macOS Mach-O 64-bit `MH_OBJECT` (`LC_SEGMENT_64` `__TEXT,__text`, `LC_BUILD_VERSION`, `LC_SYMTAB`, `ARM64_RELOC_BRANCH26`, `_` symbol prefix), linkable with `ar` and `ld`/`cc`. Also supports direct standalone executable output (without `-c`).

### Honest Remaining Gaps (Fail-Closed Refusals -> M2/M4 Roadmap)
All unsupported constructs fail closed with a clear diagnostic and non-zero exit (zero `.o` written):
- Mutable global variables / `.data` / `.bss` / `.rodata` string literal relocations (e.g., `zstd/lib/common/debug.c` `int g_debuglevel = 0`, `zstd_common.c` string returns, `tree-sitter` parser tables).
- Indirect function-pointer calls & callbacks, and C99 VLAs (e.g., `alloca-0.4.0/alloca.c`, `tree-sitter/src/alloc.c`).
- Functions with `> 6` parameters or variadic `...` (`va_list`).
- Structs `> 8` bytes passed or returned by value (HFA / `x8` sret).
- `union`, bitfields, `goto`, inline `asm`, pointer-to-pointer `T **`, and C++ (`.cpp`/`.cc` crates such as `luau0-src`, `android-activity`).
- Multi-file compilation in one invocation and linking (`-l*` / `-L*`).
