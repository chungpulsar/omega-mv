---
name: x86-cloud-qualification
description: >-
  Qualify x86-64 Linux binaries, compilers, and native tests using Antigravity
  cloud agents via the `agy --remote-agent` CLI instead of relying only on
  local `qemu-x86_64` emulation on AArch64 Spark. Use whenever qualifying,
  benchmarking, or verifying x86-64 targets.
---

# x86-64 Qualification via Antigravity Cloud Agents (`agy` CLI)

DGX Spark is AArch64 (`arm64`), so local `qemu-x86_64` checks prove emulation
only. Whenever qualifying an x86-64 Linux build, compiler (`seed/out/omc-x86_64`),
or native x86-64 artifact, use an Antigravity cloud agent through the `agy` CLI
so execution happens natively on an x86-64 Linux host.

## CLI Workflow

1. **Launch x86-64 qualification via `agy --remote-agent`:**
   ```sh
   agy --remote-agent \
     --mode accept-edits \
     -i "Verify uname -m is x86_64, run <exact qualification command> and <negative control>, and return raw command exit codes, SHA-256 digests, and uname/CPU model output."
   ```
   - Pass `--project <id-or-name>` to target a specific remote project; omit it
     to use this machine's default remote project.
   - Note on `--print` (`-p`): as of 2026-12-26, `agy --remote-agent -p ...`
     returns `error: --remote-agent does not support --print yet`. Use
     interactive `agy --remote-agent` (or `-i` / `--prompt-interactive`) until
     non-interactive print mode is supported for remote agents.
   - Never pass `--model claude-*` (stay on the default Gemini model).

2. **Required Evidence in Every x86 Qualification Receipt:**
   - Exact `uname -sm`, CPU model, and `systemd-detect-virt` (or hypervisor flag)
     from the cloud agent host.
   - Exact binary SHA-256 digests matching the candidate under test.
   - Both positive qualification commands and at least one failing negative
     control.
   - Label the result honestly: native x86-64 cloud-agent runs are
     `CLOUD_X86_VM` / `VIRTUAL` (not `EMULATED`, and not bare-metal `PHYSICAL`
     unless `virtualization=none` and the hypervisor flag is clear).

3. **Failure Handling:**
   - If `agy --remote-agent` is unavailable, unauthenticated, unsupported in the
     current non-interactive context, or times out, report `NOT_RUN` for cloud
     x86 qualification with the exact error instead of substituting
     `qemu-x86_64` as native x86 proof.
