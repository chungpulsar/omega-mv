# Pure Seeded Omega ECMA-335 CIL Backend and Mini-CLR VM (`seed/cil/`)

Write code once in Omega, C, Rust, Go, Zig, Python, F#, or C#, and compile it directly into a real, standards-compliant .NET ECMA-335 PE32+/CLI `.dll` assembly with zero external SDK, zero C/C++ runtime, and zero third-party toolchain, then validate and execute that assembly inside a memory-safe Pure-Omega Mini-CLR virtual machine.

Like a universal adapter plug that outputs standard wall power from any source language, `seed/cil/` turns Omega's `OSC1IR` (v1 and v7) into standard PE32+/CLI assemblies (`MZ` + `PE32+` + `IMAGE_COR20_HEADER` + `BSJB` metadata + `#~` tables + Fat CIL method bodies) that both `clr_vm` and standard ECMA-335 runtimes (such as Mono) can verify and run.

## Honest Scope

This directory implements the clean-room **ECMA-335 scalar, control-flow, recursion, float, trap, and array-region subset** mapped from `OSC1IR` v1 and v7. It is NOT a full .NET CoreCLR/BCL implementation (no garbage collector, no generics, no reflection, no async/await, no NuGet, no P/Invoke marshaling inside `clr_vm`).

## Files

| File | Role | License |
|---|---|---|
| `seed/cil/ircil_lib.om` | Library unit (`cl_`/`CL_` prefix, `u_*` locals, dynamic `enlarge` pools, no `om2` header or `fn main`) lowering `OSC1IR` v1/v7 to ECMA-335 PE32+/CLI `.dll` bytes | MIT |
| `seed/cil/clr_vm.om` | Standalone Pure-OM-2 ECMA-335 PE32+/CLI structural validator and bounds-checked stack CIL interpreter (`--validate`, `--invoke <fn> [args...]`, or EntryPoint execution); embeddable via `source:uapp_u_clr_vm seed/cil/clr_vm.om` (`omc --build-app clr-vm`) | MIT |
| `seed/cil/ecma335_check.om` | Independent Pure-OM-2 ECMA-335 Partition II binary structure and `#~` metadata table auditor (referee checker, exits `0` with `ECMA335_OK` or `95` with zero stdout) | MIT |
| `seed/cil/ircil_cli.om` | Thin standalone CLI driver tail for `ircil_lib.om` (reads binary `OSC1IR` on stdin, emits `.dll` on stdout) | MIT |
| `seed/cil/test_cil_clr.sh` | Self-contained verification gate (supports both standalone and wired `--target cil` / `--build-app clr-vm` modes, plus optional live `--mono=<path>` referee) | MIT |

## Unified Rung-6 Integration Contract (`omc-uni`)

`seed/cil/ircil_lib.om` matches `seed/wasm/irwasm_lib.om` and `seed/rv64/rv64_lib.om` conventions with zero symbol collisions against `seed/omc/uni/omc-uni.units` and `gpu/spark/*`:

| Symbol | Type / Signature | Purpose |
|---|---|---|
| `cl_in` / `cl_in_len` | `global uchar *` / `global ulong 1` | Dynamic input buffer for binary `OSC1IR` v1/v7 bytes |
| `cl_out` / `cl_out_len` | `global uchar *` / `global ulong 1` | Dynamic output buffer holding emitted PE32+/CLI `.dll` bytes |
| `cl_allow_rec` | `global ulong 1` | Recursion flag (CIL supports forward and recursive calls natively via `call 0x06xxxxxx`) |
| `cl_ens_in` | `fn cl_ens_in u_need ulong to void` | Ensures `cl_in` capacity before copying IR bytes |
| `cl_run_in` | `fn cl_run_in to ulong` | Runs lowering; returns `0` on success (`cl_out[0..cl_out_len[0]]`), or refusal code `20..28` with stderr diagnostic and zero output |

Reserved unified slots: `UC_TGT_CIL = 18` (`--target cil`), `UAPP_CLR_VM = 72` (`--build-app clr-vm`, `source:uapp_u_clr_vm seed/cil/clr_vm.om`).

## Emitted ECMA-335 PE32+/CLI Layout

1. **PE32+ Container**: 128-byte DOS header + stub (`e_lfanew = 0x80`), `"PE\0\0"`, COFF header (`Machine = 0xAA64`, `SizeOfOptionalHeader = 240`, deterministic `TimeDateStamp = 0`, `Characteristics = 0x0022` when `EntryPointToken != 0` else `0x2022`), PE32+ Optional Header (`Magic = 0x020B`, Data Directory 14 `COM_DESCRIPTOR = (0x2000, 0x48)`), single `.text` section (`RVA = 0x2000`, `PointerToRawData = 0x200`, `FileAlignment = 0x200`, `SectionAlignment = 0x2000`).
2. **CLI Header (`IMAGE_COR20_HEADER`)**: 72 bytes at `RVA 0x2000`, runtime `v2.5`, `Flags = COMIMAGE_FLAGS_ILONLY (0x1)`, `EntryPointToken = 0x06xxxxxx` (for `main`/`Main`) or `0` (library assembly).
3. **CIL Method Bodies**: 4-byte-aligned Fat method headers (`0x3013` / `0x3003`), direct 32-bit branch backpatching (`br`, `brtrue`), native checked arithmetic (`add.ovf`, `sub.ovf`, `mul.ovf`, `conv.ovf.*`), native `div`/`rem`/`div.un`/`rem.un`, NaN-safe float comparisons (`cgt.un`/`clt.un`), `ldloca`/`ldarga` + `ldind.*` bitcasts, and v7 array regions (`newarr`, `ldsfld`/`stsfld`, `ldelem.*`/`stelem.*`, `.cctor`).
4. **Metadata Root (`BSJB`)**: `"v4.0.30319"`, 5 aligned streams (`#~`, `#Strings`, `#US`, `#GUID`, `#Blob`), tables `Module (0x00)`, `TypeRef (0x01: System.Object in mscorlib)`, `TypeDef (0x02: <Module>, Program)`, optional `Field (0x04)`, `MethodDef (0x06)`, `StandAloneSig (0x11: LocalVarSig)`, `Assembly (0x20)`, `AssemblyRef (0x23: mscorlib 4.0.0.0)`.

## Running the Gate

```sh
# Standalone verification (default)
sh seed/cil/test_cil_clr.sh seed/out/omc

# Wired unified omc mode (once integrated in uni_targets.om / uni_apps.om)
sh seed/cil/test_cil_clr.sh seed/out/omc --wired

# With an external bootstrapped mono referee
sh seed/cil/test_cil_clr.sh seed/out/omc --mono=/path/to/mono
```
