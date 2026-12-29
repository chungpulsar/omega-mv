<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Release hardware minimum

**Before publishing, require at least one successful native run on each of Linux ARM64,
Apple Silicon macOS, Linux x86-64 and an NVIDIA GPU.** Any missing result,
`NOT_RUN` or `BLOCKED_HARDWARE` on these targets holds the release.
Extra runs on one platform cannot replace another.
Report additional devices separately and identify anything left untested.

## How a release qualifies (Sovereign 4-Target Gate, Zero GitLab CI)

Release qualification runs directly on sovereign native hosts and cloud VMs
using `sh si/release/test_release_gate.sh` (and `si/release/agents/dispatch.om`
+ `si/release/agents/capture_check.om`), followed by AEGIS 5 admission
(`aegis arch-check` and `aegis land`). GitLab CI is retired.

Each native host starts from a clean checkout of the exact release commit and
an empty `build/release/<target>/` directory, sharing one sovereign release run
identity:

- `OMEGA_RELEASE_REPO` (defaults to `drakestapleton/omega-mv`)
- `OMEGA_RELEASE_RUN` (fresh run token, e.g. `v2.1.1-20261228T1630Z` or a positive decimal attempt ID)
- `OMEGA_RELEASE_COMMIT` (exact 40-lowercase-hex commit SHA matching `git rev-parse HEAD`)
- `OMEGA_RELEASE_JOB` (unique per-target job token for `--capture`, e.g. `spark-arm64-1`, `macbook-arm64-1`, `cloud-x86-1`, `spark-gb10-1`)

| Required machine | Existing host / transport | Invocation of `sh si/release/test_release_gate.sh` | Required execution |
| --- | --- | --- | --- |
| Linux ARM64 | DGX Spark (`PHYSICAL`, local) | `--capture linux-arm64` | Native compiler, hello output and diagnostic control |
| Apple Silicon macOS | MacBook (`PHYSICAL`, `ssh macbook`) | `--capture macos-arm64` | Signed compiler, live libraries, negative control and self-rebuild |
| Linux x86-64 | Cloud x86-64 VM (`CLOUD_X86_VM`) or reachable `imac` Linux | `--capture linux-x86_64` | Native compiler, hello output and diagnostic control |
| NVIDIA GB10 on Spark | DGX Spark GB10 (`PHYSICAL`, local) | `--capture nvidia-gb10` | Strict suite with `--gb10`, full workloads and `XID_DELTA=0` |

Open concurrent VRAM-only GPU access applies on Spark (no `/tmp/aien-gb10.lock`
or `BOARD.md` lease): Gate 6A verifies `nvidia-smi` and available unified memory
headroom before device execution while leaving live jobs intact, and Gate 6E
requires `XID_DELTA=0`.
These runs establish correctness only. An unavailable host leaves publication
pending. A failed workload fails the gate. Emulated runs (`qemu-x86_64`) and
optional cross-build diagnostics cannot satisfy native target requirements.

## Inspect the run

The release gate runs the compiler composer with `--check-mit`. Each
`.om` in `seed/omc/uni/omc-uni.units` must start with the MIT notice
or place it after `om2`. The check reads each file before embedding and
preserves separate notices inside it. Custom builds can still use the
composer without the release flag.

The capture launcher binds `OMEGA_RELEASE_REPO`, `OMEGA_RELEASE_RUN`, and
`OMEGA_RELEASE_COMMIT` (`run_id = SHA-256`) to the input hashes, unique
`OMEGA_RELEASE_JOB`, platform, device, UTC start and end, command, exit status,
and checked output under `build/release/<target>/`.
Keep each capture trace with its `launcher.sha256`. Use a fresh
`OMEGA_RELEASE_RUN` for every new attempt. Never reuse old captures across
commits or runs.

Assemble all four `build/release/<target>/` directories in a clean checkout of
`OMEGA_RELEASE_COMMIT` and run:

```sh
OMEGA_RELEASE_RUN=<run_token> OMEGA_RELEASE_COMMIT=<40-hex-sha> \
  sh si/release/test_release_gate.sh --publish
```

`--publish` checks all four native capture bundles against the shared run
identity and shipped compiler hashes, runs the 35 metadata/license/doc mutants,
runs the 20 hardware-gate mutants and launcher refusal checks, and only then
prints `RELEASE_HARDWARE PASS`. Running `sh si/release/test_release_gate.sh`
without arguments checks release metadata only.

After `--publish` passes, complete sovereign admission via AEGIS 5:

```sh
~/.local/bin/aegis arch-check <clean-repo-dir> <40-hex-sha>
~/.local/bin/aegis land <clean-repo-dir> <40-hex-sha>
```

Land on the forge first, then publish the GitHub release mirror and sync
`omega-compiler` / `omegese.com`.

## Offline guide

The Linux ARM64 host builds the guide from the same clean checkout that runs
the examples. Run `sh si/release/test_release_gate.sh --guide` on that host.
Extract `build/omega-guide.tar.gz` into an empty directory, compare `REVISION`
with the source commit, and run `sha256sum -c SHA256SUMS.txt` there.
Open `GALLERY.md` for the artwork, generation requests, prompts and handbook.
Earlier artwork keeps its original release labels. The compiler itself comes
from the verified release. The archive contains reference material only.

The same host runs `sh si/release/test_release_gate.sh --rust-scale` to
test large source files, function lookup, long newline sequences and
rejection of an invalid tail. These checks complement the native release jobs.
