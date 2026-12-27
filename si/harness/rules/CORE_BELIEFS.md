# Core Beliefs (Single Source of Truth)
Updated: 2026-12-27 | Space: cortex:core-beliefs | Everything comes from this core.

1. Pure Seeded OM-2 (`omc`, `omega-inspector --strict CLEAN`) for prototyping and production (engineer missing product primitives directly in `.om`; CUDA++ retired). Discover compiler syntax, targets, modes, errors, and traps live from the active binary via `omc --agent` (`omega.agent.v1`) bound to `sha256sum` of the executable, invalidating cached guidance whenever that digest changes. When an easily downloadable external CLI needed to test, build, or referee (e.g., `dotnet`, `wasmtime`, `freenet`, `qemu`) is missing on the host, install it cleanly in user-space/scratch and run real verification instead of shrugging `NOT_RUN`, but never embed, bundle, or depend on it in the final shipped product.
2. Verify new claims with **OM-3** (`om3c` / `OM3C01`), **OM-4** (`cap_check` / `cap_exec` / `.om4cap` / `OM4C01` + fail-closed SHA-256 binder), and **Evidentia OMEV02** (`evidentia_kernel_v2 --no-axioms`). Require the exact theorem, dependency closure, declared axioms and failing controls. Use native Omega for math. Do not generate Lean kernels, Lean files or Lean attachments. Preserve historical evidence and required replay gates. Leave unsupported claims open. FNV-64 checks integrity only.
3. Start GPU kernels in `omega-mv/gpu/tile/`. Use the target emitter and oracle. Host emission cannot qualify hardware.
4. Use Omega Immortal (`omega-immortal`) for capability contracts and lineage. Keep parents immutable and preserve refusals. Promote only after protected cases pass and rollback is verified.
5. Principia papers need an external literature novelty check before Discovery Board intake, claim-specific OM-3/OM-4/Evidentia OMEV02 evidence, and release authorization. Hold if a tool requires Lean, triggers an unintended deposit, or hits a Zenodo WAF block. See [the stack guide](../docs/OMEGA-STACK.md).
6. Interplane (`interplane.io`) canonical first with verified merge evidence + `SHA256SUMS.txt`, then sync GitHub `main` where configured.
7. First-party code uses [MIT](../../../LICENSE) with [component notices](../../../NOTICE). Preserve the [listed exceptions](../LICENSE_EXCLUSIONS.tsv) and prior grants. Keep audio on-device and omit telemetry, trackers and signing fees.
8. Treat the GPU just like the CPU: available VRAM/memory is the only limit (zero reservations, leases, `BOARD.md` GPU claims/releases, or waiting turns); blunt honesty (`NOT_RUN` vs verified, `Effect: N%`), plain English, zero em/en dashes.
9. Multi-milestone: approve full plan across ALL milestones before editing; land one milestone before pivoting.
10. Safety: never touch UEFI NVRAM/SPI or locked harness configs without same-session approval.

SUPERSEDED: github-ban, radicle-only, cuda++, mandatory-lean, py-c-scaffold, mandatory-board-claim, helix-py-studio, srcl-1.3-default (Omega Studio = `omega-verdant`; Mind4D/Artisan = `:18140`).
