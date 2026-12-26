# Dory 2.0 4B NVFP4 M3 Serving Integration Receipt (Pure Seeded OM-2)

## What This Unlocks
Dory 2.0 4B NVFP4 now serves live OpenAI-compatible HTTP/1.1 and SSE streaming completions on DGX Spark GB10 SM121 as a standalone 373,012-byte Pure Seeded Omega (OM-2) binary (`dory2-serve`), exposing `dory2-4b` (auto elastic loop depth `k=1..4`) plus explicit `dory2-4b-k1`, `dory2-4b-k2`, and `dory2-4b-k4` at `kv_max_seq=16384`. It parses nested `"tools"` schemas (including `omp`'s 11-tool `web_search` payload with top-level `max_tokens: 4096`), splits `<think>` reasoning into `reasoning_content`, converts `<tool_call>` XML into OpenAI `tool_calls`, and verifies exact 12/12 token parity for `--self-spec` (`k=1` draft -> `k=4` verify). The companion `q36-serve` nested-`max_tokens` fix is staged and CPU-verified for M4.

## Scope and Telemetry
- Verdict: `FULL_WORKLOAD_GPU_PASS` `workload_kind=transformer` `model=dory2.0-4b-nvfp4` `layers=52` `tokens=16384` `payload_bytes=3499661832` `XID_DELTA=0`
- Date: 2026-12-26T02:35:21Z
- Host: DGX Spark (NVIDIA GB10 SM121, 48 SMs, driver 580.173.02, Linux unified memory)
- Worktree: /tmp/omega-mv-dory2-m3-prep
- Branch: codex/submit-dory2-m3-serve (stacked on M2 9dff54e82d6eb070bd8bef5e7bd800790c7b1316 and M3-prep eb066b5e2cf96dddae33d40df3e8aa434c07454d)
- Compiler: seed/out/omc v1.7.2 (sha256=5bfaaa84c2be479d5d8df574e5311c8cd433ae6c5494066063121db30b607c37)
- Model: dory2.0-4b-nvfp4 (52 layers, vocab=131072, hidden=3072, kv_max_seq=16384, context_window=16384)
- Memory snapshot (idle q36-serve co-resident): 54 GiB used, 66 GiB available, 0 B swap
- Spark windows: 20261226T023039Z-a4b58a (Phase A parity check, closed), 20261226T023356Z-0c6d92 (Phase B live HTTP/SSE on 127.0.0.1:18995, closed, 0 locks held)
- Xid check (fail-closed sudo -n dmesg): PRE_XID_CNT=483, POST_XID_CNT=483, last entry unchanged at [376421.126758] (historical M2 bringup m2_gdp_dbg), XID_DELTA=0.
- Staged binaries:
  - dory2-serve: /tmp/dory2-m3-build/dory2-serve (373012 bytes, sha256=85a717bc72c8260015225ed605411fe95fc492260e450c16920f9434263ab6b9)
  - q36-serve (M3 nested max_tokens fix, --mtp4 accepted at serve_run.om:1824-1827): /tmp/dory2-m3-q36-out/q36-serve (1523420 bytes, sha256=160726bb596b2b58ab1719a3639aff5d2fe59a96283ba3d362c19aa4a4ce45e8)

## CLI Flags (dory2-serve)
- --model-dir PATH (default /home/drakestapleton/models/dory2.0-4b-nvfp4)
- --port PORT (default 18092)
- --default-k 0|1|2|4 (default 0 = auto elastic dory2-4b; 1/2/4 lock default when request omits model)
- --kv-max-seq N (default 16384, clamped to 1..D2G_MAX_SEQ)
- --self-spec (enables k=1 draft -> k=4 verify; default off for single-token B=1 engine)
- --diag (enables d2GWantDiag=1 diagnostics; default 0 for serving throughput)
- --parity-check (runs k=4 vs self-speculative k=1->k=4 exact token parity on Paris and arithmetic prompts)
- --max-reqs N (optional request cap; 0 = unlimited)

## KV Cache Expansion (kv_max_seq: 2048 -> 16384)
- om/gpu/dory2/gpu_weights.om: D2G_MAX_SEQ updated from 2048 to 16384.
- om/gpu/dory2/gpu_run.om: D2G_KV_FLOATS updated from 31457280 to 251658240 (15 full-attention caches * 16384 * 1024 FP32 = 1.0066 GB K + 1.0066 GB V = 2.013 GB total), d2GMemHeadroomOk raised to 8388608 KiB (8 GiB), d2GpuForwardPrompt loop bound raised to 16384, added d2GpuSetDiagWant helper.
- om/gpu/dory2/serve/http_sse.om: d2hModels context_window aligned to 16384; /health reports live d2EngMaxCtx=16384.
- om/gpu/dory2/serve/gpu_adapter.om: implements engine_iface.om over gpu_run.om and M1 tokenizer.om (chunks prompts >3500 bytes on whitespace boundaries to respect M1 tokenizer.om bound 8192 without editing M1 files; d2EngRollbackTo returns false to force exact GDP S/conv snapshot + prefix replay in self_spec.om).

## Phase A: Self-Speculative Parity Check (Window 20261226T023039Z-a4b58a)
- Prompt 1 ("The capital of France is", 12 tokens, k=4 vs k=1 draft -> k=4 verify):
  PARITY_CHECK PASS toks=12 steps=6 acc=5 rb=6 k4_us=726538 spec_us=2549935 k4_tps_x100=1651 spec_tps_x100=470
- Prompt 2 ("2 + 2 = ", 12 tokens, k=4 vs k=1 draft -> k=4 verify):
  PARITY_CHECK PASS toks=12 steps=3 acc=9 rb=1 k4_us=756285 spec_us=1244330 k4_tps_x100=1586 spec_tps_x100=964
- Performance note: gpu_run.om executes single-token B=1 forward calls, so sequential self-speculative verify (4.70 to 9.64 tok/s end-to-end) is slower than direct k=4 (15.86 to 16.51 tok/s end-to-end including prefill). --self-spec defaults off until a batched multi-token verify GEMM kernel is added.

## Phase B: Live HTTP/SSE Verification (Window 20261226T023356Z-0c6d92, 127.0.0.1:18995)
Port note: 18095 was occupied by spark-cockpit-r (PID 2905) and 18195 was occupied; Phase B ran on confirmed-free 127.0.0.1:18995 and stopped cleanly. d2nServeOne (1.3 MB local request/response buffers) handled all 17 live TCP requests cleanly.

| Check | Model / Payload | HTTP | Result | Wall (s) |
|---|---|---:|---|---:|
| GET /health | default | 200 | status=ok, context_window=16384, all 4 models | <0.01 |
| GET /v1/models | default | 200 | dory2-4b, k1, k2, k4, context_window=16384 | <0.01 |
| GET /nope | unknown route | 404 | type=not_found | <0.01 |
| Non-stream Paris | dory2-4b (auto k=2) | 200 | "The capital of France is Paris." (stop, 7 tok) | 0.797 |
| Non-stream Paris | dory2-4b-k1 | 200 | "The capital of France is Paris." (stop, 7 tok) | 0.543 |
| Non-stream Paris | dory2-4b-k2 | 200 | "The capital of France is Paris." (stop, 7 tok) | 0.803 |
| Non-stream Paris | dory2-4b-k4 | 200 | "The capital of France is Paris." (stop, 7 tok) | 1.289 |
| SSE stream 2+2= | dory2-4b, k1, k2, k4 | 200 | delta.content="4", finish_reason=stop, [DONE] | 0.571 to 0.962 |
| 11-tool nested max_tokens | dory2-4b (web_search schema + top max_tokens=4096) | 200 | "OK", prompt_tokens=890, k_initial=4, k_final=4 | 41.719 |
| Tool-call prompt | dory2-4b-k4 (get_weather Tokyo) | 200 | finish_reason=tool_calls, name=get_weather, arguments={"city":"Tokyo"} | 13.481 |
| Reasoning <think> | dory2-4b-k4 (enable_thinking=true, 2+2) | 200 | reasoning_content split + content="2 + 2 = 4" (53 tok) | 3.467 |
| Timed 32-tok (28p+32g=60t) | dory2-4b-k1 | 200 | "1 2 ... 14" (length) | 1.122 (53.5 total tok/s) |
| Timed 32-tok (28p+32g=60t) | dory2-4b-k2 | 200 | "1 2 ... 14" (length) | 1.585 (37.9 total tok/s) |
| Timed 32-tok (28p+32g=60t) | dory2-4b-k4 | 200 | "1 2 ... 14" (length) | 2.609 (23.0 total tok/s) |
| Negative controls | max_tokens=0, max_tokens=-1, model=bad-model | 400 | invalid_generation, invalid_generation, invalid_model | <0.01 |

Prefill note: the 890-token 11-tool prompt prefilled in 41.719 s (~21.3 tok/s at k=4) because gpu_run.om prefills sequentially at B=1. A batched prefill GEMM kernel is the next latency win.

## Static Analysis (omega-inspector scan --json)
All modified and new M3-final .om files report rc=0, verdict=CLEAN, reg_over=0, spill_regs=0, param_over6=0, err9_params=0, decl_after_fn=0:
- om/gpu/dory2/gpu_weights.om: max_regs=14
- om/gpu/dory2/gpu_run.om: max_regs=14
- om/gpu/dory2/serve/http_sse.om: max_regs=14
- om/gpu/dory2/serve/gpu_adapter.om: max_regs=12
- om/gpu/dory2/serve/dory2_serve_main.om: max_regs=11

## Rule 24 Mutation Self-Check (M3-Final, 4/4 Caught and Reverted)
| Mutant | File | Fault | Exit | Caught By |
|---|---|---|---:|---|
| M3_1_ctx_window_mismatch | http_sse.om | Revert context_window 16384 to 65536 | 1 | FAIL test=602 got=442 exp=200 |
| M3_2_unsafe_rollback_true | gpu_adapter.om | d2EngRollbackTo returns true | 1 | FAIL M3 int case=5 |
| M3_3_disable_tok_chunk_split | gpu_adapter.om | d2gaFindSplit returns nBytes unconditionally | 1 | FAIL M3 int case=6 |
| M3_4_allow_ctx_over_max | gpu_adapter.om | d2gaSetMaxCtx drops D2G_MAX_SEQ clamp | 1 | FAIL M3 int case=2 |

Prior M3-prep mutants (11/11 caught and reverted): 5/5 in q36/serve/serve_run.om (Q1..Q5) and 6/6 in dory2/serve/ (D1..D6).

## Reproduction Commands
```sh
sh om/gpu/dory2/serve/build_host_test.sh /tmp/dory2-m3-serve-test
sh om/gpu/dory2/serve/build_serve.sh /tmp/dory2-m3-build
sh om/gpu/q36/build.sh /tmp/dory2-m3-q36-out
spark-window run timeout 180s /tmp/dory2-m3-build/dory2-serve --parity-check
spark-window run /tmp/dory2-m3-build/dory2-serve --port 18995
```
