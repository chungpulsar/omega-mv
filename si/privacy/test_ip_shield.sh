#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
#
# si/privacy/test_ip_shield.sh -- End-to-end qualification, negative-control,
# cross-target, omega-inspector, and mutation test suite for si/privacy/ip_shield.om.

set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)"
OMC="${1:-$REPO_ROOT/seed/out/omc}"
INSPECTOR="${OMEGA_INSPECTOR:-$(command -v omega-inspector || echo "$HOME/.local/bin/omega-inspector")}"

[ -x "$OMC" ] || { echo "FAIL missing executable omc: $OMC" >&2; exit 2; }

WORK="$(mktemp -d /tmp/ip_shield_test.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

pass() {
  PASS=$((PASS + 1))
  printf 'PASS [%02d] %s\n' "$PASS" "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

compose_source() {
  local src_file="$1"
  local out_om="$2"
  {
    printf 'om2\n'
    cat "$REPO_ROOT/om/tls/sha2.om" \
        "$REPO_ROOT/protocol/omnet/om/sha512/sha512.om" \
        "$REPO_ROOT/protocol/omnet/om/ed25519/ed25519.om" \
        "$REPO_ROOT/protocol/droid-net/src/crypto/ed_sign.om" \
        "$src_file"
  } > "$out_om"
}

echo "=== [1] Source Purity & omega-inspector --strict ==="
# Check zero control bytes < 32 except \n (0x0a), \t (0x09), \r (0x0d)
if LC_ALL=C grep -P -n '[\x00-\x08\x0b\x0c\x0e-\x1f]' "$SCRIPT_DIR/ip_shield.om" >/dev/null 2>&1; then
  fail "control bytes < 32 found in ip_shield.om"
fi
pass "zero disallowed control bytes in ip_shield.om"

# Check zero em-dash (E2 80 94) or en-dash (E2 80 93) in si/privacy/*
if LC_ALL=C grep -P -n '\xe2\x80[\x93\x94]' "$SCRIPT_DIR/ip_shield.om" "$SCRIPT_DIR/README.md" "$SCRIPT_DIR/test_ip_shield.sh" >/dev/null 2>&1; then
  fail "em-dash or en-dash found in si/privacy/"
fi
pass "zero em/en dashes in si/privacy/"

# Check zero hardcoded personal home path
HOME_USER="$(basename "$HOME")"
if grep -E -n "/home/${HOME_USER}|/Users/${HOME_USER}" "$SCRIPT_DIR/ip_shield.om" "$SCRIPT_DIR/README.md" "$SCRIPT_DIR/test_ip_shield.sh" >/dev/null 2>&1; then
  fail "hardcoded personal path found in si/privacy/"
fi
pass "zero personal home paths in si/privacy/"

# Check omega-inspector scan --strict --json
[ -x "$INSPECTOR" ] || fail "omega-inspector not found at $INSPECTOR"
INSP_OUT="$(timeout 60 "$INSPECTOR" scan --strict --json "$SCRIPT_DIR/ip_shield.om")"
printf '%s\n' "$INSP_OUT" | grep -Fq '"verdict":"CLEAN"' || fail "omega-inspector not CLEAN: $INSP_OUT"
printf '%s\n' "$INSP_OUT" | grep -Fq '"reg_over":0' || fail "omega-inspector reg_over != 0: $INSP_OUT"
printf '%s\n' "$INSP_OUT" | grep -Fq '"param_over6":0' || fail "omega-inspector param_over6 != 0: $INSP_OUT"
pass "omega-inspector scan --strict CLEAN ($INSP_OUT)"

echo "=== [2] 3-Target Compilation (a64linux, x86linux, a64macos) ==="
compose_source "$SCRIPT_DIR/ip_shield.om" "$WORK/composed.om"
BIN="$WORK/ip-shield"
BIN_X86="$WORK/ip-shield-x86"
BIN_MAC="$WORK/ip-shield-mac"

timeout 60 "$OMC" --out "$BIN" < "$WORK/composed.om" || fail "a64linux compile failed"
chmod +x "$BIN"
pass "a64linux compile OK ($(wc -c < "$BIN" | tr -d ' ') B)"

timeout 60 "$OMC" --target x86linux --out "$BIN_X86" < "$WORK/composed.om" || fail "x86linux compile failed"
chmod +x "$BIN_X86"
pass "x86linux compile OK ($(wc -c < "$BIN_X86" | tr -d ' ') B)"

timeout 60 "$OMC" --target a64macos --out "$BIN_MAC" < "$WORK/composed.om" || fail "a64macos compile failed"
MAC_MAGIC="$(od -An -tx1 -N4 "$BIN_MAC" | tr -d ' \n')"
[ "$MAC_MAGIC" = "cffaedfe" ] || fail "a64macos Mach-O magic mismatch: $MAC_MAGIC"
pass "a64macos compile OK Mach-O arm64 ($(wc -c < "$BIN_MAC" | tr -d ' ') B)"

echo "=== [3] Command 1: policy & we-the-users alias ==="
POL_OUT="$("$BIN" policy)"
printf '%s\n' "$POL_OUT" | grep -Fq "WE THE USERS" || fail "policy missing header"
printf '%s\n' "$POL_OUT" | grep -Fq "wetheusers.ai/skill" || fail "policy missing CC-BY-4.0 attribution"
WTU_OUT="$("$BIN" we-the-users)"
[ "$POL_OUT" = "$WTU_OUT" ] || fail "we-the-users output differs from policy"
ln -s "$BIN" "$WORK/we-the-users"
WTU_ARGV0="$("$WORK/we-the-users")"
[ "$POL_OUT" = "$WTU_ARGV0" ] || fail "argv[0]=we-the-users did not print policy"
pass "policy, we-the-users subcommand, and argv[0]=we-the-users alias match"

echo "=== [4] Commands 2 & 3: keygen, seal (OMIP01), verify + negative controls ==="
SEED_HEX="9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
WANT_PUB="d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
KEY_FILE="$WORK/author.key"
KG_OUT="$("$BIN" keygen "$SEED_HEX" "$KEY_FILE")"
printf '%s\n' "$KG_OUT" | grep -Fq "pubkey=${WANT_PUB}" || fail "RFC 8032 test vector 1 pubkey mismatch: $KG_OUT"
KEY_PERM="$(stat -c '%a' "$KEY_FILE")"
[ "$KEY_PERM" = "600" ] || fail "key file permissions not 600: $KEY_PERM"
pass "keygen deterministic RFC 8032 vector 1 pubkey exact + mode 0600"

KEY_RND="$WORK/rnd.key"
"$BIN" keygen random "$KEY_RND" > "$WORK/kg_rnd.out" || fail "keygen random failed"
grep -Fq "IP_SHIELD_KEYGEN OK pubkey=" "$WORK/kg_rnd.out" || fail "keygen random output bad"
pass "keygen random (OS CSPRNG) OK"

DOC="$WORK/manuscript.txt"
printf 'Proprietary sovereign research work.\nZero uncompensated AI harvesting.\n' > "$DOC"
WANT_SHA="$(sha256sum "$DOC" | awk '{print $1}')"
CAP="$WORK/manuscript.omip"
SEAL_OUT="$("$BIN" seal "$DOC" "$KEY_FILE" "$CAP" --owner "Independent Author")"
printf '%s\n' "$SEAL_OUT" | grep -Fq "magic=OMIP01" || fail "seal missing magic"
printf '%s\n' "$SEAL_OUT" | grep -Fq "sha256=${WANT_SHA}" || fail "seal SHA-256 mismatch: $SEAL_OUT"
printf '%s\n' "$SEAL_OUT" | grep -Fq "license=NO-UNCOMPENSATED-AI-TRAINING" || fail "seal default license missing"
printf '%s\n' "$SEAL_OUT" | grep -Fq "owner=Independent Author" || fail "seal owner missing"
CAP_SZ="$(wc -c < "$CAP" | tr -d ' ')"
[ "$CAP_SZ" = "320" ] || fail "OMIP01 capsule size != 320: $CAP_SZ"
pass "seal produced 320-byte OMIP01 capsule with exact SHA-256"

VFY_OUT="$("$BIN" verify "$CAP" "$DOC")"
printf '%s\n' "$VFY_OUT" | grep -Fq "IP_SHIELD_VERIFY PASS" || fail "verify did not PASS: $VFY_OUT"
printf '%s\n' "$VFY_OUT" | grep -Fq "sha256=${WANT_SHA}" || fail "verify sha256 mismatch"
pass "verify PASS on untampered OMIP01 capsule + file"

# Negative control: bad magic -> rc=61
cp "$CAP" "$WORK/bad_magic.omip"
printf 'X' | dd of="$WORK/bad_magic.omip" bs=1 count=1 conv=notrunc 2>/dev/null
rc=0; "$BIN" verify "$WORK/bad_magic.omip" "$DOC" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 61 ] || fail "bad magic expected rc=61, got $rc"
pass "negative control: bad OMIP01 magic rejected with rc=61"

# Negative control: truncated capsule -> rc=61
head -c 200 "$CAP" > "$WORK/trunc.omip"
rc=0; "$BIN" verify "$WORK/trunc.omip" "$DOC" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 61 ] || fail "truncated capsule expected rc=61, got $rc"
pass "negative control: truncated OMIP01 capsule rejected with rc=61"

# Negative control: tampered signature (1-bit flip in byte 300) -> rc=63
cp "$CAP" "$WORK/bad_sig.omip"
orig_hex="$(od -An -tx1 -j300 -N1 "$WORK/bad_sig.omip" | tr -d ' \n')"
flip_dec="$(( 0x${orig_hex} ^ 1 ))"
printf "\\$(printf '%03o' "$flip_dec")" | dd of="$WORK/bad_sig.omip" bs=1 seek=300 count=1 conv=notrunc 2>/dev/null
rc=0; "$BIN" verify "$WORK/bad_sig.omip" "$DOC" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 63 ] || fail "tampered signature expected rc=63, got $rc"
pass "negative control: 1-bit tampered Ed25519 signature rejected with rc=63"

# Negative control: tampered signed epoch timestamp (byte 48) -> rc=63
cp "$CAP" "$WORK/bad_ts.omip"
orig_hex="$(od -An -tx1 -j48 -N1 "$WORK/bad_ts.omip" | tr -d ' \n')"
flip_dec="$(( 0x${orig_hex} ^ 1 ))"
printf "\\$(printf '%03o' "$flip_dec")" | dd of="$WORK/bad_ts.omip" bs=1 seek=48 count=1 conv=notrunc 2>/dev/null
rc=0; "$BIN" verify "$WORK/bad_ts.omip" "$DOC" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 63 ] || fail "tampered timestamp expected rc=63, got $rc"
pass "negative control: 1-bit tampered timestamp in OMIP01 rejected with rc=63"

# Negative control: modified content file -> rc=62
cp "$DOC" "$WORK/doc_mod.txt"
printf '!' >> "$WORK/doc_mod.txt"
rc=0; "$BIN" verify "$CAP" "$WORK/doc_mod.txt" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 62 ] || fail "modified file expected rc=62, got $rc"
pass "negative control: modified content file rejected with rc=62"

# Negative control: same-length 1-byte modified file -> rc=62
cp "$DOC" "$WORK/doc_flip.txt"
printf 'X' | dd of="$WORK/doc_flip.txt" bs=1 count=1 conv=notrunc 2>/dev/null
rc=0; "$BIN" verify "$CAP" "$WORK/doc_flip.txt" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 62 ] || fail "same-length modified file expected rc=62, got $rc"
pass "negative control: same-length modified file rejected with rc=62"

echo "=== [5] Command 4: encrypt & decrypt (OMIP-ENC1) + negative controls ==="
KEY1="00112233445566778899aabbccddeeff0123456789abcdef0011223344556677"
KEY2="00112233445566778899aabbccddeeff0123456789abcdef0011223344556678"

# Multi-chunk binary test (40 KiB > 16 KiB chunk)
dd if=/dev/urandom of="$WORK/secret.bin" bs=1024 count=40 2>/dev/null
"$BIN" encrypt "$WORK/secret.bin" "$KEY1" "$WORK/secret1.enc" > "$WORK/enc1.out" || fail "encrypt 1 failed"
"$BIN" encrypt "$WORK/secret.bin" "$KEY1" "$WORK/secret2.enc" > "$WORK/enc2.out" || fail "encrypt 2 failed"
grep -Fq "IP_SHIELD_ENCRYPT OK format=OMIP-ENC1 bytes=40960" "$WORK/enc1.out" || fail "encrypt stdout bad"
if cmp -s "$WORK/secret1.enc" "$WORK/secret2.enc"; then
  fail "two encryptions produced identical ciphertext (nonce reuse!)"
fi
pass "encrypt 40 KiB binary produced unique random-nonce OMIP-ENC1 ciphertexts"

"$BIN" decrypt "$WORK/secret1.enc" "$KEY1" "$WORK/secret1.dec" > "$WORK/dec1.out" || fail "decrypt failed"
cmp -s "$WORK/secret.bin" "$WORK/secret1.dec" || fail "decrypted plaintext != original"
pass "decrypt 40 KiB binary bit-exact roundtrip OK"

# Empty 0-byte file roundtrip
: > "$WORK/empty.bin"
"$BIN" encrypt "$WORK/empty.bin" "$KEY1" "$WORK/empty.enc" >/dev/null || fail "empty encrypt failed"
"$BIN" decrypt "$WORK/empty.enc" "$KEY1" "$WORK/empty.dec" >/dev/null || fail "empty decrypt failed"
cmp -s "$WORK/empty.bin" "$WORK/empty.dec" || fail "empty decrypt mismatch"
pass "encrypt/decrypt 0-byte empty file roundtrip OK"

# Negative control: wrong key -> rc=64 and NO outfile created
rm -f "$WORK/should_not_exist.dec"
rc=0; "$BIN" decrypt "$WORK/secret1.enc" "$KEY2" "$WORK/should_not_exist.dec" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] || fail "wrong key expected rc=64, got $rc"
[ ! -e "$WORK/should_not_exist.dec" ] || fail "wrong key created output file!"
pass "negative control: wrong key rejected with rc=64 and zero output written"

# Negative control: 1-bit tampered ciphertext byte -> rc=64 and NO outfile created
cp "$WORK/secret1.enc" "$WORK/tamper_ct.enc"
orig_hex="$(od -An -tx1 -j50 -N1 "$WORK/tamper_ct.enc" | tr -d ' \n')"
flip_dec="$(( 0x${orig_hex} ^ 1 ))"
printf "\\$(printf '%03o' "$flip_dec")" | dd of="$WORK/tamper_ct.enc" bs=1 seek=50 count=1 conv=notrunc 2>/dev/null
rc=0; "$BIN" decrypt "$WORK/tamper_ct.enc" "$KEY1" "$WORK/should_not_exist.dec" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] || fail "tampered ciphertext expected rc=64, got $rc"
[ ! -e "$WORK/should_not_exist.dec" ] || fail "tampered ciphertext created output file!"
pass "negative control: 1-bit tampered ciphertext rejected with rc=64 and zero output written"

# Negative control: 1-bit tampered HMAC tag -> rc=64 and NO outfile created
cp "$WORK/secret1.enc" "$WORK/tamper_tag.enc"
TAG_OFF=$((40 + 40960 + 5))
orig_hex="$(od -An -tx1 -j${TAG_OFF} -N1 "$WORK/tamper_tag.enc" | tr -d ' \n')"
flip_dec="$(( 0x${orig_hex} ^ 1 ))"
printf "\\$(printf '%03o' "$flip_dec")" | dd of="$WORK/tamper_tag.enc" bs=1 seek="${TAG_OFF}" count=1 conv=notrunc 2>/dev/null
rc=0; "$BIN" decrypt "$WORK/tamper_tag.enc" "$KEY1" "$WORK/should_not_exist.dec" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] || fail "tampered tag expected rc=64, got $rc"
[ ! -e "$WORK/should_not_exist.dec" ] || fail "tampered tag created output file!"
pass "negative control: 1-bit tampered HMAC-SHA256 tag rejected with rc=64 and zero output written"

# Negative control: trailing garbage byte -> rc=64
cp "$WORK/secret1.enc" "$WORK/trailing.enc"
printf 'Z' >> "$WORK/trailing.enc"
rc=0; "$BIN" decrypt "$WORK/trailing.enc" "$KEY1" "$WORK/should_not_exist.dec" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] || fail "trailing garbage expected rc=64, got $rc"
[ ! -e "$WORK/should_not_exist.dec" ] || fail "trailing garbage created output file!"
pass "negative control: trailing garbage rejected with rc=64"

echo "=== [6] Command 5: init-tdm + traversal & overwrite negative controls ==="
TDM_DIR="$WORK/site_tdm"
TDM_OUT="$("$BIN" init-tdm "$TDM_DIR")"
printf '%s\n' "$TDM_OUT" | grep -Fq "IP_SHIELD_TDM OK" || fail "init-tdm failed: $TDM_OUT"
for bot in GPTBot ChatGPT-User OAI-SearchBot ClaudeBot anthropic-ai CCBot Google-Extended Bytespider Applebot-Extended Meta-ExternalAgent Amazonbot PerplexityBot Diffbot cohere-ai; do
  grep -Fq "User-agent: ${bot}" "$TDM_DIR/robots.txt" || fail "robots.txt missing ${bot}"
done
grep -Fq '"tdm-reservation":1' "$TDM_DIR/.well-known/tdmrep.json" || fail "tdmrep.json missing reservation"
grep -Fq 'https://wetheusers.ai/' "$TDM_DIR/.well-known/tdmrep.json" || fail "tdmrep.json missing policy URL"
grep -Fq "AI TRAINING AND DATA MINING LICENSE NOTICE" "$TDM_DIR/AI-LICENSE-NOTICE.txt" || fail "AI-LICENSE-NOTICE missing"
pass "init-tdm wrote robots.txt (14 AI crawlers), .well-known/tdmrep.json, and AI-LICENSE-NOTICE.txt"

# Negative control: overwrite refused without --force (rc=66)
printf 'CUSTOM_KEEP\n' > "$TDM_DIR/robots.txt"
rc=0; "$BIN" init-tdm "$TDM_DIR" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 66 ] || fail "overwrite without --force expected rc=66, got $rc"
grep -Fxq 'CUSTOM_KEEP' "$TDM_DIR/robots.txt" || fail "refused init-tdm clobbered existing robots.txt"
pass "negative control: init-tdm refused overwrite without --force (rc=66) and preserved file"

# --force overwrites cleanly
"$BIN" init-tdm "$TDM_DIR" --force >/dev/null || fail "init-tdm --force failed"
grep -Fq "User-agent: GPTBot" "$TDM_DIR/robots.txt" || fail "init-tdm --force did not restore robots.txt"
pass "init-tdm --force overwrote cleanly"

# Negative control: .. traversal refused (rc=65)
for bad_dir in ".." "../escape" "$WORK/sub/../escape" "$WORK/escape/.."; do
  rc=0; "$BIN" init-tdm "$bad_dir" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 65 ] || fail "traversal '$bad_dir' expected rc=65, got $rc"
done
pass "negative control: init-tdm rejected all .. traversal patterns with rc=65"

echo "=== [7] Command 6: audit clean & finding detection ==="
CLEAN_F="$WORK/clean_doc.txt"
cat > "$CLEAN_F" << 'EOF'
This is a clean document describing a disk-image builder and task-runner.
No secrets, no trackers, no private keys, no personal directories.
EOF
AUD_CL="$("$BIN" audit "$CLEAN_F")"
printf '%s\n' "$AUD_CL" | grep -Fq "IP_SHIELD_AUDIT CLEAN" || fail "clean file flagged: $AUD_CL"
pass "audit PASS (rc=0, IP_SHIELD_AUDIT CLEAN) on clean document"

# Build synthetic dirty file dynamically (avoiding literal secret/key patterns on any source line)
DIRTY_F="$WORK/dirty_doc.txt"
PEM_DASH='-----'
PEM_B='BEG''IN '
PEM_PK='PRI''VATE ''KEY'
PEM_O='OPEN''SSH '
TOK_GH_P='gh''p_'
TOK_GHPAT_P='git''hub_''pat_'
TOK_AWS_P='AK''IA'
{
  printf 'line1 safe\n'
  printf '%s%s%s%s\n' "$PEM_DASH" "$PEM_B" "$PEM_PK" "$PEM_DASH"
  printf '%s%s%s%s%s\n' "$PEM_DASH" "$PEM_B" "$PEM_O" "$PEM_PK" "$PEM_DASH"
  printf 'API=%s%s\n' 'sk-' 'proj9876543210abcd'
  printf 'GH=%s%s\n' "$TOK_GH_P" '9999888877776666'
  printf 'AWS=%s%s\n' "$TOK_AWS_P" 'IOSFODNN7EXAMPLE'
  printf 'Authorization: %s%s\n' 'Bearer ' 'eyJhbGciOiJIUzI1NiJ9'
  printf 'path=%s%s\n' '/home/' 'exampleuser/secrets.txt'
  printf 'mac=%s%s\n' '/Users/' 'exampleuser/Desktop'
  printf 's1=https://www.%s.com/analytics.js\n' 'google-analytics'
  printf 's2=https://www.%s.com/gtm.js\n' 'googletagmanager'
  printf 's3=https://cdn.%s.com/lib.js\n' 'mixpanel'
  printf 's4=https://cdn.%s/analytics.js\n' 'segment.io'
  printf 's5=https://ad.%s.net/pixel\n' 'doubleclick'
  printf 's6=https://www.%s?id=1\n' 'facebook.net/tr'
  printf 'GHPAT=%s%s\n' "$TOK_GHPAT_P" '11AAAABBBBCCCCDDDD'
} > "$DIRTY_F"

rc=0; AUD_FD="$("$BIN" audit "$DIRTY_F")" || rc=$?
[ "$rc" -eq 10 ] || fail "dirty file expected rc=10, got $rc"
printf '%s\n' "$AUD_FD" | grep -Fq "IP_SHIELD_AUDIT FINDINGS" || fail "missing FINDINGS summary: $AUD_FD"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=2 category=PRIVATE_KEY" || fail "missed line 2 PRIVATE_KEY"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=3 category=PRIVATE_KEY" || fail "missed line 3 OPENSSH PRIVATE_KEY"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=4 category=SECRET_TOKEN rule=api_token_sk" || fail "missed line 4 sk- token"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=5 category=SECRET_TOKEN rule=github_token_ghp" || fail "missed line 5 github_token_ghp"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=6 category=SECRET_TOKEN rule=aws_access_key_akia" || fail "missed line 6 aws_access_key_akia"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=7 category=SECRET_TOKEN rule=bearer_auth_token" || fail "missed line 7 Bearer"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=8 category=PERSONAL_PATH" || fail "missed line 8 /home/"
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=9 category=PERSONAL_PATH" || fail "missed line 9 /Users/"
for ln in 10 11 12 13 14 15; do
  printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=${ln} category=TRACKER_URL" || fail "missed line ${ln} TRACKER_URL"
done
printf '%s\n' "$AUD_FD" | grep -Fq "FINDING line=16 category=SECRET_TOKEN rule=${TOK_GHPAT_P}token" || fail "missed line 16 fine-grained github pat token"
# Verify secret value itself is NOT echoed into stdout
if printf '%s\n' "$AUD_FD" | grep -Fq "proj9876543210abcd"; then
  fail "audit leaked raw secret value into stdout!"
fi
pass "audit detected all 15 findings across all 4 categories (rc=10) without echoing raw secrets"

echo "=== [8] Cross-ISA x86-64 Verification (qemu-x86_64) ==="
if command -v qemu-x86_64 >/dev/null 2>&1; then
  X86_VFY="$(timeout 60 qemu-x86_64 "$BIN_X86" verify "$CAP" "$DOC")"
  printf '%s\n' "$X86_VFY" | grep -Fq "IP_SHIELD_VERIFY PASS" || fail "x86_64 verify of a64 capsule failed: $X86_VFY"
  timeout 60 qemu-x86_64 "$BIN_X86" decrypt "$WORK/secret1.enc" "$KEY1" "$WORK/x86_dec.bin" >/dev/null || fail "x86_64 decrypt failed"
  cmp -s "$WORK/secret.bin" "$WORK/x86_dec.bin" || fail "x86_64 decrypt content mismatch"
  pass "x86-64 (qemu-x86_64) cross-ISA verify + decrypt PASS"
else
  echo "INFO qemu-x86_64 not installed; x86_64 compile-only checked"
fi

echo "=== [9] Mutation Self-Checks (3+ Mutants in /tmp) ==="
# Mutant 1: Bypass Ed25519 signature check in ips_verify_cap_sig
sed 's/ret eq edverify pk msg IPS_CAP_BODY sig ulong 0 ulong 1/ret true/' \
  "$SCRIPT_DIR/ip_shield.om" > "$WORK/mut1.om"
if cmp -s "$SCRIPT_DIR/ip_shield.om" "$WORK/mut1.om"; then fail "Mutant 1 substitution did not match"; fi
compose_source "$WORK/mut1.om" "$WORK/mut1_comp.om"
timeout 60 "$OMC" --out "$WORK/mut1_bin" < "$WORK/mut1_comp.om" || fail "Mutant 1 failed to compile"
chmod +x "$WORK/mut1_bin"
rc=0; "$WORK/mut1_bin" verify "$WORK/bad_sig.omip" "$DOC" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 63 ] || fail "Mutant 1 survived (expected broken verify to stop returning rc=63)"
pass "Mutant 1 CAUGHT (sig-bypass accepted tampered OMIP01 with rc=$rc instead of 63)"

# Mutant 2: Bypass constant-time HMAC equality check in ips_ct_eq32
sed 's/ret eq diff ulong 0/ret true/' \
  "$SCRIPT_DIR/ip_shield.om" > "$WORK/mut2.om"
if cmp -s "$SCRIPT_DIR/ip_shield.om" "$WORK/mut2.om"; then fail "Mutant 2 substitution did not match"; fi
compose_source "$WORK/mut2.om" "$WORK/mut2_comp.om"
timeout 60 "$OMC" --out "$WORK/mut2_bin" < "$WORK/mut2_comp.om" || fail "Mutant 2 failed to compile"
chmod +x "$WORK/mut2_bin"
rc=0; "$WORK/mut2_bin" decrypt "$WORK/tamper_ct.enc" "$KEY1" "$WORK/mut2_out.bin" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 64 ] || fail "Mutant 2 survived (expected broken MAC check to stop returning rc=64)"
pass "Mutant 2 CAUGHT (MAC-bypass accepted tampered ciphertext with rc=$rc instead of 64)"

# Mutant 3: Bypass .. path traversal check in ips_has_dotdot_g1
awk '/^fn ips_has_dotdot_g1 to bool/{print; print "  ret false"; skip=1; next} skip && /^end$/{print; skip=0; next} !skip{print}' \
  "$SCRIPT_DIR/ip_shield.om" > "$WORK/mut3.om"
if cmp -s "$SCRIPT_DIR/ip_shield.om" "$WORK/mut3.om"; then fail "Mutant 3 substitution did not match"; fi
compose_source "$WORK/mut3.om" "$WORK/mut3_comp.om"
timeout 60 "$OMC" --out "$WORK/mut3_bin" < "$WORK/mut3_comp.om" || fail "Mutant 3 failed to compile"
chmod +x "$WORK/mut3_bin"
mkdir -p "$WORK/m3_sub"
rc=0; "$WORK/mut3_bin" init-tdm "$WORK/m3_sub/../m3_esc" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 65 ] || fail "Mutant 3 survived (expected broken traversal guard to stop returning rc=65)"
pass "Mutant 3 CAUGHT (traversal-bypass allowed .. path with rc=$rc instead of 65)"

# Mutant 4: Disable tracker detection in ips_audit_line_hp_tr
sed 's/tr = true/tr = false/g' \
  "$SCRIPT_DIR/ip_shield.om" > "$WORK/mut4.om"
if cmp -s "$SCRIPT_DIR/ip_shield.om" "$WORK/mut4.om"; then fail "Mutant 4 substitution did not match"; fi
compose_source "$WORK/mut4.om" "$WORK/mut4_comp.om"
timeout 60 "$OMC" --out "$WORK/mut4_bin" < "$WORK/mut4_comp.om" || fail "Mutant 4 failed to compile"
chmod +x "$WORK/mut4_bin"
printf 'https://www.%s.com/a.js\n' 'google-analytics' > "$WORK/tr_only.txt"
rc=0; "$WORK/mut4_bin" audit "$WORK/tr_only.txt" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 10 ] || fail "Mutant 4 survived (expected broken tracker scan to miss tracker)"
pass "Mutant 4 CAUGHT (tracker-bypass returned rc=$rc instead of 10 on tracker URL)"

echo "=== SUMMARY ==="
echo "IP_SHIELD_SUITE PASS (${PASS}/${PASS} checks, 4/4 mutants caught, 0 failures)"
