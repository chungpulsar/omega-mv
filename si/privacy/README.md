<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->

# `ip-shield`: Pure Seeded OM-2 Individual Privacy & Anti-AI-IP-Harvesting CLI

**What this unlocks for you:** Anyone with only the standalone `omc` binary can build `ip-shield` from an empty directory (`omc --build-app ip-shield --out ip-shield`) and protect their personal data and intellectual property offline without uploading plaintext to any third party. Think of it as a pocket notary, encrypted vault, crawler fence, and leak scanner rolled into one small static native binary.

## What `ip-shield` Does

| Command | Purpose | Fail-Closed Exit Codes |
|---|---|---|
| `ip-shield policy` (or `we-the-users`) | Prints the embedded offline personal-data sovereignty, consent, export, deletion, and anti-AI-harvesting checklist (adapted from We the Users, CC BY 4.0). | `0` |
| `ip-shield keygen <seed-hex-64\|random> <out.key>` | Generates an Ed25519 authorship key file (`OMIP-KEY-V1`, mode `0600`) from a 64-hex seed or OS CSPRNG (`random`). | `0` OK, `2` bad input/IO |
| `ip-shield seal <file> <key-file> <out.omip> [--license <id>] [--owner <label>]` | Streams FIPS 180-4 SHA-256 of `<file>` and signs a 320-byte `OMIP01` Prior-Art & Authorship Capsule with Ed25519 (default license `NO-UNCOMPENSATED-AI-TRAINING`). Never embeds plaintext. | `0` OK, `2` bad input/IO |
| `ip-shield verify <capsule.omip> <file>` | Independently verifies `OMIP01` header, strict Ed25519 signature, file length, and SHA-256 digest. | `0` PASS, `61` bad format, `62` hash/len mismatch, `63` bad signature |
| `ip-shield encrypt <infile> <key-hex-64> <outfile>` | Local authenticated encryption (`OMIP-ENC1`): 16-byte OS CSPRNG nonce, domain-separated SHA-256-CTR keystream, and streaming Encrypt-then-MAC HMAC-SHA256 tag. | `0` OK, `2` bad input/IO |
| `ip-shield decrypt <infile> <key-hex-64> <outfile>` | Verifies `OMIP-ENC1` header and constant-time HMAC-SHA256 tag over the full ciphertext BEFORE creating or writing `<outfile>`. | `0` OK, `64` bad header/MAC/wrong key (no output written) |
| `ip-shield init-tdm <dir> [--force]` | Atomically writes `robots.txt` (blocking 14 AI training crawlers), `.well-known/tdmrep.json` (W3C/EU TDM reservation), and `AI-LICENSE-NOTICE.txt`. | `0` OK, `65` `..` path traversal refused, `66` exists without `--force` |
| `ip-shield audit <file>` | Scans `<file>` for leaked PEM private key headers, API/bearer tokens (`sk-`, `ghp_`, `github_pat_`, `AKIA`, `Bearer `), personal home paths, and third-party tracker URLs without echoing secret values. | `0` `IP_SHIELD_AUDIT CLEAN`, `10` `IP_SHIELD_AUDIT FINDINGS` |

## Wire Formats

### `OMIP01` Prior-Art & Authorship Capsule (320 bytes, little-endian)

| Offset | Size | Field |
|---|---|---|
| `0..6` | 6 B | ASCII magic `OMIP01` |
| `6..8` | 2 B | Version `u16 LE = 1` |
| `8..40` | 32 B | Raw FIPS 180-4 SHA-256 digest of `<file>` |
| `40..48` | 8 B | Exact byte length of `<file>` (`u64 LE`) |
| `48..56` | 8 B | UTC Unix epoch timestamp in seconds (`u64 LE`) |
| `56..88` | 32 B | Ed25519 public key |
| `88..90` | 2 B | License string length (`u16 LE`, `1..80`) |
| `90..92` | 2 B | Owner label length (`u16 LE`, `0..80`) |
| `92..172` | 80 B | Zero-padded ASCII license assertion (default `NO-UNCOMPENSATED-AI-TRAINING`) |
| `172..252` | 80 B | Zero-padded ASCII owner label (default `SOVEREIGN-INDIVIDUAL`) |
| `252..256` | 4 B | Reserved zero bytes (`0, 0, 0, 0`) |
| `256..320` | 64 B | RFC 8032 Ed25519 signature over bytes `[0..256)` |

### `OMIP-ENC1` Authenticated Encrypted File (`40 + pt_len + 32` bytes)

- **Subkey derivation:** `K_enc = SHA-256("OMIP-ENC1-ENC" || K_master)`, `K_mac = SHA-256("OMIP-ENC1-MAC" || K_master)`.
- **Header (`40` B):** `[0..9)` `"OMIP-ENC1"`, `[9]` version `1`, `[10..16)` zero reserved, `[16..32)` 16-byte OS CSPRNG nonce (`random`), `[32..40)` `pt_len` (`u64 LE`).
- **Ciphertext (`pt_len` B):** XOR with SHA-256-CTR blocks `SHA-256(K_enc || nonce || le64(ctr))` for `ctr = 0, 1, ...`.
- **Tag (`32` B):** `HMAC-SHA256(K_mac, hdr[0..40) || ciphertext[0..pt_len))`, verified in constant time in pass 1 before opening `<outfile>`.

## Standalone Composition & Build

`ip-shield` reuses the already-embedded crypto units in `seed/omc/uni/omc-uni.units` with zero duplicate cryptographic code:

```sh
{
  printf 'om2\n'
  cat om/tls/sha2.om \
      protocol/omnet/om/sha512/sha512.om \
      protocol/omnet/om/ed25519/ed25519.om \
      protocol/droid-net/src/crypto/ed_sign.om \
      si/privacy/ip_shield.om
} | ./seed/out/omc --out ip-shield
chmod +x ip-shield
```

Targets supported from the same single source file: `a64linux` (default), `x86linux` (`--target x86linux`), and `a64macos` (`--target a64macos`).

## Verification

Run the full self-contained test, negative-control, cross-target, inspector, and mutation suite:

```sh
bash si/privacy/test_ip_shield.sh
```

## License & Attribution

- First-party Pure Seeded OM-2 code (`si/privacy/ip_shield.om`, `si/privacy/test_ip_shield.sh`, `si/privacy/README.md`): **MIT** (`SPDX-License-Identifier: MIT`).
- Embedded personal-data sovereignty checklist in `policy` / `we-the-users`: adapted from [We the Users](https://wetheusers.ai/skill/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
