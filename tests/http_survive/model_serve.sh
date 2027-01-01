#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Drake Stapleton <drake@aienos.com>
# Runs the request tests against a GPU model server's real request code on the CPU. The server source is
# compiled whole; only the functions named in `drop` (model steps, tokenizer, main) are replaced by stubs.
# Usage: sh tests/http_survive/model_serve.sh NAME PORT    NAME: q36 q38 engine glm54 inkling2
# SRC=file tests another version of the server source. PROBE=hangup.om runs the early hang-up test.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OMC=${OMC:-$root/seed/out/omc}; name=$1; port=$2
cd "$root"
nv="gpu/nvidia/native/nvrm/context.om gpu/nvidia/native/blackwell/vector.om gpu/nvidia/native/blackwell/launch.om gpu/nvidia/native/blackwell/batch.om om/encoder/bw_enc_sm121.om"
init=
case $name in
q38) pre="$nv om/gpu/q36/emit_fast.om om/gpu/q36/emit_prefill.om om/gpu/q38/emit_q38.om om/gpu/q38/core.om om/gpu/q36/serve/tokenizer.om"
  src=om/gpu/q38/serve_cli.om; drop="main qsRunChat q36TokEncodeChatGlobal"; listen=qsListen; handle=qsHandleHttp
  stub='fn qsRunChat ntok ulong maxToks ulong to ulong\nret 0\nend\nfn q36TokEncodeChatGlobal tlen ulong to ulong\nret 4\nend' ;;
engine) e=om/gpu/engine
  pre="$nv om/gpu/q36/emit_fast.om om/gpu/q36/serve/tokenizer.om $e/config.om $e/safetensors.om $e/emit_generic.om $e/emit_qwen4.om $e/emit_q4_nvfp4.om $e/runtime.om $e/arboris_q4.om $e/runtime_qwen4.om $e/runtime_qwen4_b8.om $e/gguf.om $e/emit_ternary.om $e/emit_nvfp4.om $e/bonsai_nvfp4.om $e/bonsai.om $e/bonsai_mtp.om"
  src=$e/cli.om; drop="main ecRunChat ecEmitTurn"; listen=ecListen; handle=ecHandleHttp
  stub='fn ecRunChat ntok ulong maxToks ulong to ulong\nret 0\nend\nfn ecEmitTurn roleId ulong clen ulong cnt ulong to ulong\nret cnt\nend' ;;
glm54) pre=; src=om/gpu/glm54/glm54_serve_app.om; drop="main engStep tokBpeChunk"; listen=srvListen; handle=srvHandleConn
  stub='fn engStep tok_id ulong pos ulong need_logits bool temp f32 to ulong\nret TOK_EOS\nend\nfn tokBpeChunk buf view uchar * start ulong clen ulong to void\ntokPushId 1\nend' ;;
inkling2) i=om/gpu/inkling2
  pre="$nv $i/emit_fast.om $i/emit_batch.om om/arboris_online.om $i/arboris/prefetch.om $i/decoder/safetensors.om $i/decoder/tokenizer.om $i/decoder/decode.om $i/multistream/batcher.om $i/decoder/prefill_b8.om"
  src=$i/multistream/serve_live.om; drop="main slRunSelfTest slStepStream ikTokEncodeSmartLong ikDResetSlot"; listen=slListen; handle=slHandleHttp; init="msInit
"
  stub='fn ikTokEncodeSmartLong tlen ulong to ulong\nret 4\nend\nfn ikDResetSlot slot ulong to void\nend\nfn slStepStream slot ulong to bool\nn = get slOutLen slot\nput slOutTxt add mul slot 8192 n 111\nput slOutLen slot add n 1\nx = sleepns 2000000\nret gt n 40\nend' ;;
q36) q=core/sovereign-core/om
  pre="${nv% *} gpu/tile/sha256_dyn.om seed/ng/target/target_desc.om seed/ng/target/chips_tsv.om seed/ng/target/regalloc.om gpu/tile/ir.om om/encoder/bw_enc_sm121.om om/gpu/q36/emit_fast.om om/gpu/q36/emit_prefill.om om/gpu/q36/head/emit_head.om gpu/tile/q36_ir.om om/gpu/q36/arboris/prefetch.om om/gpu/q36/decode/decode_run.om om/gpu/q36/decode/prefill_host.om $q/vendor/json.om $q/vendor/sha256.om $q/qwen-native/tokenizer/tokio.om $q/qwen-native/tokenizer/model.om $q/qwen-native/tokenizer/unicode.om $q/qwen-native/tokenizer/unicode-data.om $q/qwen-native/tokenizer/tokenizer.om om/gpu/q36/serve/checkpoint_tokenizer.om"
  src=om/gpu/q36/serve/serve_run.om; drop="main qsGenerateFromTokens qsEncodeMultiTurn"; listen=qsListen; handle=qsHandleHttp
  stub='fn qsGenerateFromTokens nTok ulong maxGen ulong outCounts edit ulong 4 to bool\nret true\nend\nfn qsEncodeMultiTurn n ulong to ulong\nret 4\nend' ;;
*) echo "unknown server $name"; exit 2 ;;
esac
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
{
  [ -z "$pre" ] || echo om2
  awk -v drop=" $drop " '
    !f && $1 == "fn" && index(drop, " " $2 " ") { f = 1; n = 1; next }
    f { if ($1 == "if" || $1 == "while" || $1 == "for") n++; else if ($1 == "end" && --n == 0) f = 0; next }
    { print }' $pre "${SRC:-$src}"
  printf "$stub\n"
  printf 'fn main to int\n%slfd = %s %s\nif lt lfd 0\nret 40\nend\nwhile true bound 100000000\ncfd = accept int lfd 524288\nif ge cfd 0\n%s int cfd\nc = fclose int cfd\nend\nend\nret 0\nend\n' "$init" "$listen" "$port" "$handle"
} > "$d/s.om"
"$OMC" < "$d/s.om" > "$d/s" || { cat "$d/s"; cp "$d/s.om" "${KEEP:-/dev/null}"; exit 2; }
chmod +x "$d/s"; [ -z "${KEEPBIN:-}" ] || cp "$d/s" "$KEEPBIN"
sh "$root/tests/http_survive/run.sh" "$port" "$d/s"
