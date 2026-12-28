<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Pure Seeded OM-2 Testing Contracts (4-Node Fleet Prototype)

This directory holds a **local-only** Pure Seeded OM-2 prototype (`omega-tc`) for exchanging signed pre-PR Testing Contracts (`OMTC01`) and Result Receipts (`OMTCR1`, renamed from `OMTR01` to avoid colliding with `omega-inspector`'s binary `FMT_OMTR01` trace format; `.omtr` file extension retained for script compatibility) across Drake's four machines (**Spark**, **Pi 5**, **MacBook**, and **Cloud x86-64**) without requiring GitHub pull requests or manual copy-paste relays.

> **Status:** Local-only prototype verified strictly against offline fixtures and disposable `$TMPDIR` repositories. Nothing is deployed, no network or security settings were modified, no persistent credentials were created, and nothing was pushed. Live Cloud transport remains **`NOT_RUN` / unproven** (legacy Codex Cloud no longer accepts new tasks or follow-ups; the contract engine keeps the transport boundary replaceable for whatever 0.188/Cloud or HTTPS carrier is selected).

## What This Unlocks

Instead of direct machine-to-machine shells or forcing half-baked work through GitHub PRs, every machine exchanges signed **Testing Contracts** (work orders) and **Result Receipts** over a **replaceable transport boundary**:

- **Cloud -> Spark (pre-PR):** A remote agent packs uncommitted tracked and untracked changes via a temporary `GIT_INDEX_FILE` (leaving its working tree untouched), signs an `OMTC01` contract for an allowlisted Spark gate, and receives a signed `OMTCR1` receipt plus the full verbatim log blob in `inbox/cloud-x86/`.
- **Spark / MacBook / Pi 5 -> Cloud (pre-PR x86-64):** A local agent stages uncommitted changes for `cloud-x86`, runs native Linux x86-64 tests in a disposable `git worktree`, and receives back both the full verbatim log and an optional result-only return fix patch ready to apply locally without a PR.
- **Reuses Bazinga (`zinga`):** Across the home LAN fleet (**Spark <-> Pi 5 <-> MacBook**), Bazinga (`:8850/udp`, Dual-Root Ed25519 `HOT_ROOT` + `COLD_GUARDIAN`, SHA-256 content-addressed blobs) is already the live cryptographic ledger. `omega-tc` layers Testing Contract policy, patch-path firewalling, and disposable-worktree receipts onto Bazinga instead of building a parallel LAN mesh, while isolating remote Cloud transport behind a single replaceable HTTPS TCP 443 adapter boundary.

## Components

| File | Purpose |
|---|---|
| `tc_policy.om` | 4-node fleet allowlist (`spark`, `pi5`, `macbook`, `cloud-x86`), 17 per-target allowlisted gates, 6 allowlisted verdict statuses (`PASS`, `FAIL`, `NOT_RUN`, `BLOCKED_HARDWARE`, `BLOCKED_OPERATOR`, `UNCERTAIN`), strict hunk-aware unified patch path and mode firewall (blocks `.aien/`, `tests/gates/`, `.github/workflows/`, `evidence/`, `..`, `.`/`./` segments, `//`, leading `/`, C-quoted `"`/`\`/whitespace paths, all `120xxx` symlink and `160000` gitlink modes, and headerless `+++ ` lines; return patches additionally restrict file modes to regular `100644` across `new`/`old`/`deleted`/`index` headers and forbid duplicate `diff --git` entries for the same target file via `tc_check_return_patch_paths`; **note:** `git diff --binary` / `GIT binary patch` payloads are intentionally accepted when their path and mode headers pass the firewall so pre-PR binary fixtures transfer cleanly), lowercase hex/int validators, and timestamp skew (`+/-60s`). |
| `tc_cli.om` | Standalone Pure Seeded OM-2 `omega-tc` CLI composing `protocol/edge/om/revtun/{sha256,sha512,ed25519,ed_sign}.om` + `tc_policy.om`. Enforces single-authority store serialization (`<store>/.broker.lock` via portable `O_CREAT|O_EXCL`), atomic temp+`fsync`+`renames` writes (zero `O_TRUNC` reader races), strict commit ordering (artifact/ACL/queue before `O_EXCL` `contracts/<id>.omtc` before nonce; `inbox/` before `results/`), `O_EXCL` `keygen`, unlimited streaming `nonces.log` + O(1) `nonces/<nonce>.seen` replay checks, 4 MiB overflow-probed file reads (zero silent truncation), path/argument overflow guards, strict `OMTC01`/`OMTCR1` line-0 magic + unique key parsing, full contract-to-result binding (including `PASS => exit_code=0`, origin/target signer match, stored contract signature + delivery verification, inbox byte-equality verification, and `return_patch_sha256` non-executable return-patch verification), SHA-256 re-verification on `fetch-artifact`, and auth-first `UNCERTAIN -> PASS/FAIL` reconciliation with append-only `.uncertain.omtr` archiving. Compiles natively to `a64linux` (zero unconditional `dit` ops, Pi 5 ARMv8.2-A safe), `x86linux`, and `a64macos` Mach-O. |
| `tc_cloud_adapter.om` | Pure Seeded OM-2 replaceable outbound transport adapter (`omega-tc-cloud`) targeting the current `codex exec --cloud` route (`>= 0.175.0`: stdin prompt `-`, `--json` JSONL events, `-o` final-message output, optional `--env <env_id>`). Enforces single-authority dispatch (`<store>/.broker.lock` + `O_EXCL` `<store>/dispatches/<id>.omtd`), allowlisted child env (`PATH`/`HOME`/`TMPDIR`/`CODEX_HOME` + `DO_NOT_TRACK=1`/`DISABLE_TELEMETRY=1`, zero shell interpolation via `execenv`), strict iterative RFC-8259 JSONL validation (hard 128-level nesting safety cap, accepts valid JSON whitespace, rejects malformed JSON, requires exactly one `thread.started` with non-empty consistent `thread_id` preceding exactly one `turn.completed`, rejects `turn.failed`/`error`) + `OMTCR_RESULT_V1` + strict return-patch firewall verification, durable `UNCERTAIN` fallback (`rc=75`) preserving raw JSONL/stderr, and explicit `reconcile` recovery (`UNCERTAIN`/`DISPATCHED` -> terminal). Compiles natively to `a64linux` and `x86linux`. |
| `test_contracts.sh` | Offline fixture, security, concurrency, and crash-recovery suite (`99` checks) using disposable `$TMPDIR` git repositories, temporary `GIT_INDEX_FILE` patch packing, disposable `git worktree` application, ephemeral Ed25519 keys, ephemeral Bazinga Dual-Root `zinga init`/`verify`, and full negative/concurrency controls (`NC1..NC10`, `F01..F11`, `M02`, `C2..C4`, `C6..C9`, `D11b`). |
| `test_cloud_adapter.sh` | Offline replaceable transport adapter test suite (`T1..T20`, `51` checks) verifying Spark's installed `codex-cli 0.180.0` flags read-only, exact `exec --cloud [--env ID] --json -o FILE -` argv + stdin prompt framing, 8x concurrent coordinator single-authority race, durable `UNCERTAIN` handling on non-zero exit / malformed JSON / >128 nesting / truncated JSONL / missing, out-of-order, or duplicate `thread.started` & `turn.completed` / `turn.failed` / ID mismatch / `PASS`+`exit_code=1` / malicious `.aien/always`, `100755` (new/old/deleted), or duplicate-entry return patches, valid spaced & 64-level nested JSON acceptance, crashed-`DISPATCHED` recovery via `reconcile`, and alternate transport swap (live Cloud service explicitly `NOT_RUN`). |
| `test_e2e_handoff.sh` | Synthetic offline end-to-end integration test exercising `si/harness/om/build.sh testing-contracts` (2x deterministic + 5-target cross build), canonical base (`398929940`), `si/STACK.tsv` + `si/units.tsv` wiring, ephemeral Bazinga Dual-Root (`b826fc7bf69a`) store coexistence, bidirectional Spark <-> Cloud mock handoffs, `UNCERTAIN -> PASS` reconciliation, and structured E2E receipt JSON generation (`LIVE_CLOUD_TRANSPORT=NOT_RUN`). |

## Conservative Reconciliation, Single-Authority Submission & Result Delivery

- **Single-authority submission & atomic receipt admission:** All mutating broker operations (`submit`, `submit-result`, `stage-artifact`) serialize through a single-authority store lock (`<store>/.broker.lock` via atomic `O_CREAT|O_EXCL`) and publish files via temp-file + `fsync` + atomic `renames` (eliminating `O_TRUNC` reader races and `results/` vs `inbox/` divergence). In multi-machine deployments, only one coordinator authority per store should dispatch outbound remote jobs so independent coordinators cannot duplicate work.
- **No blind retries; durable `UNCERTAIN` reconciliation:** Because no verified upstream submission idempotency key exists for remote Cloud dispatches, `omega-tc` refuses duplicate `contract_id` submissions (`O_EXCL`, `rc=67`). A timed-out dispatch records a signed `UNCERTAIN` receipt (`exit_code=-1`). Once reconciled, `submit-result` authenticates the contract and target signer FIRST (zero pre-auth side effects), permits a one-way transition from `UNCERTAIN` to a terminal verdict (`PASS`, `FAIL`, `NOT_RUN`, `BLOCKED_HARDWARE`, `BLOCKED_OPERATOR`), and preserves the prior `UNCERTAIN` receipt append-only at `results/<id>.uncertain.omtr`. Terminal receipts remain immutable (`rc=67` on overwrite).
- **Binary Git patches:** `git diff --binary` / `GIT binary patch` blocks are intentionally accepted so uncommitted binary test fixtures can travel pre-PR; every file header (`diff --git`, `---`, `+++`, `rename`, `copy`, mode lines) is still strictly validated by the path/mode firewall and capped at 4 MiB with zero silent truncation.
- **Full log delivery independent of CLI polling:** `codex-cli 0.180.0` has no `codex cloud` subcommand (`error: unrecognized subcommand 'cloud'`), legacy Codex Cloud no longer accepts new tasks, and large-log streaming has not been verified live. `OMTCR1` therefore pins `log_sha256` to a content-addressed `.log` artifact delivered alongside the signed receipt to `inbox/<origin>/`.

## Fleet Node Constraints (Read-Only Assessment)

| Node | Existing Transport | Key Prerequisite / Constraint |
|---|---|---|
| `spark` | Bazinga `:8850/udp`, `omega-revtun-home` (`6/8` `--fwd` slots used) | Host of the single-tester `forge` lane and loopback HTTPS bridge port (e.g., `4452`). |
| `pi5` | LAN `omega-tunnel` (`OMTN01`) + Bazinga `:8850/udp` | Cortex-A76 is ARMv8.2-A **without `FEAT_DIT`** (verified: zero unconditional `dit` ops in `omega-tc`). Stage disposable worktrees/artifacts only on `/mnt/omega-sd` (117 GiB MicroSD) or `/tmp`, never USB root `/dev/sda2` (28 GiB). |
| `macbook` | Bazinga `:8850/udp` + `OML301` LAN + `OMWH01` blind-relay wormhole | Native `omc-macos` (`a64macos`), Apple Silicon Mach-O fixpoint, and `codesign --verify`. |
| `cloud-x86` | Replaceable outbound HTTPS TCP 443 boundary via `codex exec --cloud` (`omega-tc-cloud`; Spark installed CLI verified read-only at `codex-cli 0.180.0`, `>= 0.175.0`) | Saved environment ID and live Cloud service behavior remain **`UNVERIFIED` / `NOT_RUN`**; offline mocks only. |

## Building & Running Offline Tests

```sh
sh si/harness/om/build.sh testing-contracts
sh si/harness/om/build.sh testing-contracts-cross
sh si/harness/om/contracts/test_contracts.sh
sh si/harness/om/contracts/test_cloud_adapter.sh
sh si/harness/om/contracts/test_e2e_handoff.sh
```

## Approval-Dependent Activation Steps (NOT Activated)

None of the steps below have been executed. They require explicit owner approval before activation:

1. **Resolve live Cloud transport route:** Select the active Cloud execution route (e.g., 0.188/Cloud or alternative x86-64 HTTPS worker) behind the replaceable transport boundary.
2. **Dedicated HTTPS bridge subdomain & loopback port:** Allocate one unused `omega-revtun-home` forward slot (`6/8` currently used) to a dedicated subdomain terminating TLS 1.3 on Spark loopback (e.g., `127.0.0.1:4452`) via VPS L4 SNI passthrough, keeping all 6 public sites untouched.
3. **Cloud domain allowlist:** Add that dedicated bridge domain to the active Cloud environment's allowed domains list.
4. **Persistent node Ed25519 identities:** Provision per-node Ed25519 keys via Bazinga Dual-Root (`HOT_ROOT` + `COLD_GUARDIAN` revocation) and `atlas-vault` (never plaintext in repo or `.env`).
5. **Loopback HTTPS adapter & fleet workers:** Add a Pure-OM-2 HTTPS/1.1 adapter in front of `omega-tc` (enforcing Ed25519 `KeyId` + `+/-60s` timestamp + nonce replay ring fail-closed before dispatch) and register local dispatchers on Spark (`forge` lane), Pi 5 (`/mnt/omega-sd`), and MacBook (`droid-patrol-macos`).
