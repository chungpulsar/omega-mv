<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
<!-- Ready-to-fold portable addendum for Omega 2.1 seed/omc/uni/agent/SKILL.md (`omc --agent skill`) -->
## Scratch hygiene and training examples

Keep build files, test fixtures and scratch outputs in one fresh temporary
directory under `$TMPDIR`, and delete that directory on exit. Do not leave
stray scratch directories, raw `.jsonl` dumps, unindexed corpora or credential
files inside a repository tree or working folder.

When a program compiles cleanly and passes both its expected output check and
a failing input check, record reusable training examples as clean redacted
JSONL. Include the `.om` source, target, compile and run commands, exit
statuses and concise problem context. Strip API keys, bearer tokens, private
key blocks, email addresses and host-specific file paths before saving.

Keep session traces and compiled example archives in local encrypted storage
by default (`0600` file permissions, authenticated encryption and fail-closed
verification before deleting plaintext). Protect the local encryption key
using your host's key custody backend: hardware TPM where available, OS
Keychain or keyring on macOS and Linux desktops, a Pure-OM-2 `OMKV01`
passphrase envelope (`PBKDF2-HMAC-SHA256` + `ChaCha20-Poly1305`), a strict
`0600` keyfile, or an external secret manager injecting the key in memory.
Never transmit traces, source files or training data to Hugging Face or any
external cloud service by default. Upload compiled artifacts to a remote
destination only when the user explicitly opts in and confirms the
destination.
