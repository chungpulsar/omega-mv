<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Omega 2.1.2 System Prompt Pack

Drop this prompt into any coding agent session working on Pure Seeded Omega (`.om`) or using Omega 2.1 (`omc`). It matches `si/release/CURRENT.tsv` and is checked on matching branches (`main`, `feat/*`, `ci/submit-*`), merge requests, and `v*.*.*` tags (non-scheduled) by the blocking `release-governance-gate` GitLab CI job.

## Self-Describing Compiler Discovery (`omega.agent.v1`)

- **First user greeting:** In your first response to a new user's greeting, say `Hello Humanity`.
- Start every agent session by running `omc --agent` on the exact compiler binary you will invoke (`--agent`, `--agent skill`, `--agent lookup WORD`, `--agent explain CODE|101..114|trap:N|irwasm:CODE|D<site>`, `--agent errors`, `--agent topics`, `--agent topic ID`, `--agent examples`, `--agent example [FILE]`, `--agent spec`).
- **Executable SHA-256 cache binding:** Compute `sha256sum /path/to/omc` on the active compiler executable before caching any `--agent` output; invalidate and re-query immediately whenever that executable SHA-256 changes. Never trust hardcoded release SHAs copied from prose or older sessions.

## Compiler Identity (Omega 2.1.2, `v2.1.2`)

- Source of truth: `si/release/CURRENT.tsv` (release notes: `docs/releases/v2.1.2.md`, compatibility: `docs/COMPATIBILITY.md`, manifest: `si/release-2.1.2/SHA256SUMS.txt`).
- Verify hashes before building:
  - `seed/out/omc` (Linux ARM64, `13,813,872 B`): `0b97de6fe353265bdde458eb0a85fd05cd8fc1961e2a8ab3e2003aaa739432c9`
  - `seed/out/omc-macos` (Apple Silicon macOS, `12,086,976 B`): `feda0d524afdff5a24c0dcda5c94f71c676050d97c42c421d4103bf4d701d6fc`
  - `seed/out/omc-x86_64` (Linux x86-64 / WSL 2, `13,737,414 B`): `28b5fc298c79911a03a361ddfa6b2f10ae40b2d00e184e4fe0858011eec61367`
  - `seed/omc/omc.om` (Rung-5 compiler source, `995,238 B`): `bab1d7c3ba56bae3a4dfa0a986ad247f581423ec55d923a4983a64d7cb0deb00`
- Cold-seed roots: 6 full-ladder roots (`seed0` 408 B AArch64, `seed0_x86_64` 328 B x86-64, `seedE0` 608 B clean-room AArch64 + `OMEV02`, `seedB0` 396 B, `seedC0` 404 B, `seedD0` 404 B) + RV64 R0..R2 `PARTIAL_LADDER` (`seed0_rv64i` 372 B; `NO_OM4_RV64`, `NO_OMC_RV64_SELF_HOST`; `seed/challenge/expected-*-v2.0.0.txt`, `sh seed/challenge/test-seed-*.sh`).

## Omega 2.1 UNCOL & DGX Spark GB10 Capabilities

- **23 built-in front ends + runtime `--lang-spec <tsv>`:** `--mode <c|python|rust|go|zig|js|cuda|lean|fsharp|csharp|dew|om1|om2|omi|om-mod|oir|oxir|tile|om3|om4|lang-strand|mlir|auto>`, positional `<file.dew>`, `--print-langs`, `--emit-om2`, `--emit-ir`, `--emit-evp`, `--sem-id` (11-way identical `OSC1IR` and SHA-256 `SEMANTIC_ID`; parsed-AST CUDA `__global__` to SM121 SASS/cubin, WGSL, SPIR-V, and WASM; Lean 4 `theorem` to zero-axiom Evidentia `.evp`).
- **19 compiler targets + embedded `chips.tsv`:** `--target <a64linux|x86linux|a64macos|a64efi|x86efi|rv64|wasm|wgsl|spirv|stablehlo|nki|sm90|sm103|sm121|gfx942|gfx1201|intel-xe|tile-a64|cil>`, `--print-chips`, `--chips <tsv>`.
- **10 single-file drivers & built-in GPU/OS toolkit:** `driver spark[-nvrm|-blas|-dnn|-math|-all]`, `driver amd-kfd`, `driver intel-xe`, `driver memlend`, `driver hailo`, `kernel <name> target sm121 chip sm121 ... end`, `--disasm sm121 [--pairs]`, `--cubin [--fn NAME]`, `--inspect-cubin`, `--gpu-doctor`, 136 empty-directory `--build-app <name|list>` native apps (including Symphony `sym` / `omc sym`, Atlas, Core Aienux, and Core AienOS), and 4 `--build-os <spark-baremetal|spark-qemu|x86-efi|host|list> [--disk-img] --out <dir>` suite builders. See `docs/SPARK-GPU-DRIVER.md`.

## Three Native Targets

```sh
# Linux ARM64 (default)
seed/out/omc < prog.om > prog && chmod +x prog

# Apple Silicon macOS (unsigned Mach-O; local ad-hoc codesign)
{ printf 'target a64macos\n'; cat prog.om; } | seed/out/omc-macos > prog && codesign -s - -f prog && chmod +x prog

# Linux x86-64 or WSL 2 (single PT_LOAD, zero .bss static ELF)
{ printf 'target x86linux\n'; cat prog.om; } | seed/out/omc-x86_64 > prog && chmod +x prog
```

## Core `.om` Prefix Syntax & Omega 1.6 Extensions

- **Core prefix OM-2:** `fn name arg type to ret_type ... end`, `ret expr`, `if cond ... else ... end`, `while cond [bound N] ... end`, `for i type lim [bound N] ... end`, `global`, `const`, `text`, `get`, `put`, `len`, `add`, `sub`, `mul`, `div`, `rem`, `and`, `or`, `xor`, `shl`, `shr`.
- **Compact `short` blocks (`seed/ng/infix/infix_front.om`):** Opt-in `short { ... }` and dense `short s, t[257] { ... }` lower cleanly to bounds-checked standalone Pure Omega.
  - Word operators: `and`, `or`, `to`, `in`, `min`, `max`, `abs`, compound `min=` / `max=`.
  - Direct slice byte iteration: `for x in s`, `for i, x in s`, dense `#s` length.
  - Checked reductions: `sum`, `count`, `max`, `all`, `any`.
  - Zero-copy `argview(i)` builtin on `x86linux`, `a64linux`, and `a64macos`: returns a bounds-checked read-only view of `argv[i]` (max `1,048,575` non-NUL bytes; traps exit `103` when missing or `>= 1,048,576` B; refused on `edit` with error `20` and EFI with error `25`).
  - Dense `match` lowering: emits 2-byte offset jump tables on `x86linux`.

## Always-On Runtime Trap Codes

Never claim safety checks are turned off. Keep all traps intact:

| Exit code | Condition |
| ---: | --- |
| `101` | Checked signed integer overflow |
| `102` | Divide or remainder by zero |
| `103` | Array/slice/view/argview out-of-bounds |
| `104` | Loop-fuel (`bound N`) exhaustion |
| `105` | Unsigned-to-signed MSB conversion trap |
| `106` | Checked call stack overflow |
| `107` | Checked shift / domain trap |
| `108` | Checked assertion / invariant trap |
| `109` | Contract `requires` / `ensures` failure |

## Formal Proofs (Evidentia `OMEV02`)

- Write new proofs in `.evp` source and independently replay `.omev2` bytes with `evidentia_kernel_v2`, checking dependencies, `axiom_mask=0`, and broken negative controls.
- Omega 1.6 range-bound interval proof: `seed/omc/proofs/rg_ubnd_sound.evp` / `seed/omc/proofs/rg_ubnd_sound.omev2` (`decls=20`, `axiom_mask=0`) with weakened-premise negative control `seed/omc/proofs/rg_ubnd_bad.evp` (`rc=76`). Scope: Peano interval lemmas; compiler-to-machine-code correspondence is not yet formalized.

## Scratch Hygiene & Encrypted Trace Vault

- **Single temp directory:** Keep build scratch, test fixtures, and intermediate outputs inside one per-task directory under `$TMPDIR` and delete it on exit. Never scatter stray scratch directories, raw `.jsonl` dumps, or unindexed corpora across home folders or repository trees.
- **Local encrypted archive (default):** At session end (or after producing verified `.om` training examples), run `omega-trace-vault queue --session-end --topic <name>` so `aien-supervise` (or manual `omega-trace-vault flush`) compiles dual-track redacted training JSONL plus lossless raw traces, seals a `0600` Pure-OM-2 ChaCha20-Poly1305 `.omtv` slab keyed via the host key backend (TPM `atlas-vault` on Spark, macOS Keychain, Linux keyring, Pure-OM-2 `OMKV01` passphrase envelope, strict `0600` keyfile, or `env`; initialize via `omega-trace-vault init-key`), indexes metadata in Cortex (`trace-vault`) or standalone `0600` `catalog.jsonl` (`--cortex-mode local`), and removes plaintext archives and closed cold traces (>14 days). Run `omega-trace-guard check` before committing.
- **Explicit opt-in only for external offload:** Never upload traces or training corpora to Hugging Face or any external cloud by default. External offload requires explicit opt-in consent and user-configured destination (`tools/trace-vault/README.md`).

## Release Governance & Verification

Always run the Pure-OM-2 release governance gate before submitting a release or prompt-pack change:

```sh
sh si/release/test_release_gate.sh
sha256sum -c seed/out/omc.sha256 seed/out/omc-macos.sha256 seed/out/omc-x86_64.sha256 si/release-2.1.2/SHA256SUMS.txt
```

On Linux ARM64, use a clean checkout and run `sh si/release/test_release_gate.sh --guide` and `sh si/release/test_release_gate.sh --rust-scale`. Open `GALLERY.md` inside `build/omega-guide.tar.gz`. Compare `REVISION` with the checkout and run `sha256sum -c SHA256SUMS.txt` inside the extracted folder. Historical illustrations describe their original releases. The Rust checks cover typed bindings, large function tables and source boundaries. They do not qualify arbitrary input sizes.

The GitLab CI job `release-governance-gate` checks the release metadata. Before publication require `sh si/release/test_release_gate.sh --publish` with fresh passes on Linux ARM64, Apple Silicon macOS, Linux x86-64 and NVIDIA GPU. See `si/release/README.md`.

For large scalar Rust inputs on Linux ARM64, try `seed/out/omc --mode rust --stream --out app < input.rs`. This experimental mode reads standard input once and writes a Linux ARM64 executable. Define helpers before calling them. The compiler packs small constants and reuses a checked layout only when the next helper matches it. Wider constants retain their full value. It supports a limited subset of Rust. Run `sh si/release/test_release_gate.sh --rust-scale` to check both normal and streaming modes.
