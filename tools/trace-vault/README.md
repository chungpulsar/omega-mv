<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Omega Encrypted Cortex Trace Vault (`tools/trace-vault/`)

Think of your agent sessions like lab notebooks: every solved compiler bug, verified `.om` example, and multi-step debug trace has lasting training value, while raw scratch folders left across disk leak disk space and secrets. The Encrypted Cortex Trace Vault gives you automatic local archival with zero cloud exposure by default: every session queues its artifacts in under a second, compiles clean redacted training examples alongside a lossless raw archive, seals the result into an authenticated `0600` Pure Seeded OM-2 ChaCha20-Poly1305 `.omtv` slab locked to your host's key backend (Spark TPM `atlas-vault`, macOS Keychain, Linux `secret-tool`/`keyctl` keyring, Pure-OM-2 `OMKV01` passphrase envelope, strict `0600` keyfile, or environment secret manager), indexes searchable recall metadata in Cortex (`trace-vault`) or a local `0600` `catalog.jsonl` index on standalone laptops, and deletes plaintext only after cryptographic verification and index read-back succeed.

## What This Unlocks

- **Local encrypted storage by default on any machine (TPM or non-TPM):** All traces and compiled training corpora stay on your machine inside `0600` authenticated `.omtv` slabs (`OMTV01` v1 streaming chunked RFC 8439 ChaCha20-Poly1305). Works day-one on DGX Spark (TPM `atlas-vault`), macOS laptops (Apple Keychain), Linux desktops and servers (`secret-tool`/`keyctl` keyring), and headless VMs or containers without a TPM (Pure-OM-2 `OMKV01` PBKDF2-HMAC-SHA256 passphrase envelope, strict `0600` keyfile, or `env`). Nothing is uploaded to Hugging Face or any third-party cloud unless you explicitly opt in.
- **Dual-track output from every session:** One run produces both redacted, training-ready JSONL (`Track A`) for future Omega model training and a lossless raw archive (`Track B`) for exact forensic replay, with credential files blocked fail-closed.
- **Searchable recall without keeping plaintext on disk:** Cortex (`trace-vault`) on Spark, or a `0600` local append-only `catalog.jsonl` index (`--cortex-mode local`) on standalone non-Spark hosts, stores the manifest summary, entry counts, redaction receipt, SHA-256 digests, and slab path so agents can search past sessions immediately while raw `.tar.zst` archives and closed cold traces (>14 days) are safely reclaimed.
- **Mechanical scratch and leakage control:** `omega-trace-guard check` catches stray `.jsonl` dumps, unindexed corpora, and secret files or tokens before they enter a commit or pile up outside `$TMPDIR`.

## Components

| File | Role |
| --- | --- |
| `omega_vault_seal.om` | Pure Seeded OM-2 streaming chunked RFC 8439 ChaCha20-Poly1305 AEAD sealer (`seal`, `open`, `verify`) and PBKDF2-HMAC-SHA256 (`200000` iterations) `OMKV01` passphrase key wrapper (`wrap-key`, `unwrap-key`) composed from `om/tls/chacha.om` and `om/sha256/sha256-om2.om`. |
| `build-sealer.sh` | Reproducible native build script compiling `omega_vault_seal.om` via `omc` into `omega-vault-seal` across Linux ARM64 (`a64linux`), Apple Silicon macOS (`a64macos`), and Linux x86-64 (`x86linux`). |
| `test-sealer.sh` | Round-trip, RFC 8018 known-answer PBKDF2-HMAC-SHA256 check, and 1-bit tamper/truncation/swap/wrong-key/wrong-passphrase negative control suite for `omega-vault-seal` (40/40 checks). |
| `omega-trace-vault` | Cross-platform `init-key`, session-end `queue`, incremental dual-track `flush`, `inspect`, and `restore` CLI with pluggable key backends and `--cortex-mode <auto|require|local>`. |
| `omega-trace-guard` | Mechanical pre-commit and session-end leakage and stray-scratch scanner (`check`). |
| `omega-trace-vault-test` | Sandboxed positive, non-TPM backend, standalone `--cortex-mode local`, and mutation test suite (13/13 checks). |
| `OMC-2.1-AGENT-SKILL-ADDENDUM.md` | Portable, zero-host-path addendum ready to fold into Omega 2.1 `seed/omc/uni/agent/SKILL.md` (`omc --agent skill`). |

## Architecture & Guarantees

### 1. Local Encrypted Storage & Portable Key Custody (`OMTV01` + `OMKV01`)

`omega-vault-seal` encrypts archives in streaming 1 MiB chunks using constant memory (~4 MiB RAM) and the `OMTV01\x00\x01` framing format:

- **24-byte header:** 8-byte magic `OMTV01\x00\x01`, 8-byte random nonce prefix from the kernel `getrandom` syscall, 4-byte chunk size, and 4-byte flags.
- **Per-chunk authenticated encryption:** 12-byte nonce `prefix_8B || u32_le(chunk_idx)` and AAD `magic(8) || u64_le(chunk_idx) || u32_le(plain_len) || u8(is_final)`. Each frame carries `u32_le(plain_len) || u8(is_final) || ciphertext || tag(16)`.
- **Fail-closed verification:** The final frame requires `is_final=1` followed immediately by EOF, so truncation, chunk reordering, ciphertext bit flips, tag bit flips, and wrong keys all exit non-zero and emit no plaintext.

For machines without a hardware TPM, `omega-vault-seal` also provides a zero-dependency Pure-OM-2 passphrase key envelope (`OMKV01\x00\x01`, 88 bytes, mode `0600` + `fsync`):

- **Layout:** `magic(8) || u32_le(iterations=200000) || salt(16) || nonce(12) || ciphertext(32) || tag(16)`.
- **Derivation & AEAD:** RFC 8018 PBKDF2-HMAC-SHA256 (`200000` iterations) derives a 32-byte key-encryption key from the passphrase and random 16-byte salt; RFC 8439 ChaCha20-Poly1305 wraps the 32-byte vault key with AAD binding `magic || iterations || salt`. All passphrase and key buffers are zeroed before exit.

`omega-trace-vault` supports `--key-backend <auto|atlas-vault|keychain|keyring|passphrase|keyfile|env>` (env `OMEGA_VAULT_KEY_BACKEND`, default `auto`) and `--key-file <path>` (env `OMEGA_VAULT_KEY_FILE`, default `$STATE_DIR/trace.key`). In `auto` mode it checks backends in strict priority order:

| Priority | Backend | Platform / Mechanism | Security Controls |
| --- | --- | --- | --- |
| 1 | `atlas-vault` | Spark TPM (`atlas-vault run CORTEX_TRACE_KEY --`) | Hardware TPM custody; raw key injected only in child process memory. |
| 2 | `keychain` | macOS (`security find-generic-password -s omega-trace-vault -a CORTEX_TRACE_KEY -w`) | OS Keychain custody (Apple Silicon / macOS laptops). |
| 3 | `keyring` | Linux (`secret-tool` or `keyctl`) | OS desktop secret service or kernel user keyring. |
| 4 | `passphrase` | Any Linux/macOS/VM (`$STATE_DIR/key.omkv`, `OMKV01`) | Pure-OM-2 PBKDF2-HMAC-SHA256 (200k iters) + ChaCha20-Poly1305; reads `OMEGA_VAULT_PASSPHRASE` or `stty -echo` TTY prompt; fails closed on wrong passphrase or 1-bit tamper. |
| 5 | `keyfile` | Any host (`$KEY_FILE`, default `$STATE_DIR/trace.key`) | Strictly enforces `0600` or `0400` permissions; fails closed on loose modes such as `0644`. |
| 6 | `env` | Any host (`CORTEX_TRACE_KEY` from 1Password, `age`, `pass`, CI secret) | 64-hex key injected in memory (`OMEGA_VAULT_NO_ATLAS_VAULT=1` kept as backward-compatible alias). |

Initialize a fresh 32-byte CSPRNG key on any machine with zero stdout key echo:

```sh
# Auto-selects best available backend (atlas-vault -> keychain -> keyring -> passphrase)
omega-trace-vault init-key

# Or pick a specific backend explicitly
omega-trace-vault init-key --key-backend passphrase
omega-trace-vault init-key --key-backend keyfile --key-file ~/.local/state/omega-trace-vault/trace.key
```

- **Slab storage and metadata index (`--cortex-mode <auto|require|local>`):** Sealed slabs are written with mode `0600` under `~/.local/share/omega-realizer/trace-vault/<pkg>.omtv`. In `require` mode (default when `atlas-vault` or `OMEGA_VAULT_CORTEX_URL` is configured), metadata, dataset lists, redaction receipts, and SHA-256 digests are written to Cortex (`/api/cortex/write`, space `trace-vault`) and verified via `/api/cortex/get` before any plaintext is deleted, failing closed if Cortex is unreachable. In `local` mode (default in `auto` on standalone non-Spark hosts without `atlas-vault` or `OMEGA_VAULT_CORTEX_URL`), metadata is appended to a `0600` `$STATE_DIR/catalog.jsonl` index and verified by read-back before plaintext cleanup.

### 2. Dual-Track Compilation Format

Every `omega-trace-vault flush` builds two clearly separated tracks inside the compressed archive before sealing:

- **Track A (`compiled/training-examples.jsonl`, `compiled/REDACTION_RECEIPT.tsv`, `COMPILED_TRACE_INDEX.tsv`):** Clean, redacted, training-ready JSONL records (`id`, `source`, `harness`, `path`, `redacted`, `sha256`, `created_utc`, and `content`/`turns`). Redaction runs `omct scrub` where available plus built-in pattern scrubbing for API keys, bearer tokens, Hugging Face / OpenAI / GitHub / AWS token prefixes, email addresses, and PEM private key blocks.
- **Track B (`raw/`):** Lossless raw session traces and verified `.om` examples for exact offline replay. Credential and lock files (`auth.json`, `.env`, `*.pem`, `*.key`, `*credentials*`, `id_rsa`, `id_ed25519`, `*.lock`) are excluded and rejected by a fail-closed secret-filename gate before compression.

### 3. Session-End Queue, `aien-supervise` Background Flush, and `omega-trace-guard`

Keep active task scratch inside one temporary directory under `$TMPDIR` and delete it on exit. Do not scatter scratch folders, raw `.jsonl` dumps, or unindexed corpora across `~/handoffs/`, `~/work/`, `~/data/`, or repository working trees.

At session end (or after producing verified `.om` training examples):

```sh
# 1. Queue verified session artifacts (<1s, runs redaction + secret check)
omega-trace-vault queue --session-end --topic <name> [--src DIR]

# 2. Check working tree and scratch hygiene before committing
omega-trace-guard check [DIR...]
```

The `aien-supervise` service (`~/.config/aien-supervise/services/omega-trace-vault.svc`) watches the queue directory via `aien-onchange 300 86400` (5-minute debounce on session-end changes plus a 24-hour safety sweep, with `nice 15`, `ionice -c 3`, and `umask 0077`). It uses no cron jobs and no systemd units.

On each flush:
1. Acquires an exclusive `flock -n` lock (`~/.local/state/omega-trace-vault/run.lock`).
2. Collects incremental harness traces, verified `.om` examples, and queued `auto-offload/` items.
3. Builds Track A (redacted training JSONL) and Track B (lossless raw archive) and enforces the fail-closed secret-filename gate.
4. Compresses with `tar --sort=name | zstd -T4 -3 --long=27` and verifies decompression, entry count, and plaintext SHA-256.
5. Seals to a `0600` `.omtv` slab via `omega-vault-seal seal` and verifies the decrypted stream SHA-256 via `omega-vault-seal verify` without writing plaintext back to disk.
6. Writes and reads back the searchable index entry in Cortex (`trace-vault`).
7. Only after steps 3 through 6 pass does it remove temporary plaintext archives, clear ingested queue items, prune closed cold traces older than 14 days (skipping open files via `fuser`, never touching live configs, credentials, checkpoints, or git repos), and advance watermarks.

To inspect or restore an existing slab locally:

```sh
omega-trace-vault inspect ~/.local/share/omega-realizer/trace-vault/<pkg>.omtv
omega-trace-vault restore ~/.local/share/omega-realizer/trace-vault/<pkg>.omtv /tmp/restore-dir
```

### 4. Strictly Optional, Explicit-Consent External Offload

External upload is **disabled by default**. Neither `omega-trace-vault queue`, `omega-trace-vault flush`, nor the `aien-supervise` background service ever contacts Hugging Face or any external cloud.

Public users or operators who want a secondary cold backup on a private Hugging Face repository or custom remote must opt in explicitly per run with both confirmation flags and an explicit destination:

```sh
# Opt-in only: requires explicit flags, confirmed consent, and user-chosen destination.
# Never run automatically and never upload plaintext or unredacted credentials.
omega-trace-vault flush --remote-offload --consent-confirmed --remote-target <private-repo-or-remote>
```

Before enabling any external offload:
- Verify the destination is private and owned by you.
- Prefer uploading sealed `.omtv` encrypted slabs or audited Track A redacted JSONL rather than raw traces.
- Keep local consent, export, and deletion control: you can revoke remote offload immediately by omitting the explicit opt-in flags and deleting any remote copy from your chosen host.

## Verification

Build the Pure Seeded OM-2 sealer and run its 40-check round-trip, RFC 8018 PBKDF2-HMAC-SHA256, and tamper suite:

```sh
sh tools/trace-vault/build-sealer.sh
sh tools/trace-vault/test-sealer.sh
```

Run the sandboxed 13-check positive, non-TPM backend, standalone `--cortex-mode local`, and mutation suite (uses isolated temp directories and a mock Cortex endpoint; never touches live host state):

```sh
tools/trace-vault/omega-trace-vault-test tools/trace-vault/omega-trace-vault tools/trace-vault/omega-trace-guard
```

Run the mechanical leakage and scratch guard on a repository checkout:

```sh
tools/trace-vault/omega-trace-guard check .
```
