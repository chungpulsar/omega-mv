# Dory 2.0 4B NVFP4 M6b-Final Serving Integration Receipt

## What This Unlocks
Dory 2.0 4B NVFP4 (`dory2-serve`) now serves OpenAI-compatible HTTP/1.1 and SSE completions over M6a's batched BF16 `HMMA.16816` prefill engine (`d2GpuForwardChunk`, `BT=128`) at a full `65,536`-token context window and `512 KiB` HTTP request limit on DGX Spark GB10 SM121. A `12,030`-token cold prompt finishes in `52.47 s` (`229.3 tok/s` end-to-end), a repeated system prefix hits `slot 1` cache (`12,016` tokens reused) in `0.87 s` (`60.4x` faster than cold), and a mid-prefill client disconnect cancels cleanly within the chunk cadence without killing or restarting the server.

- Verdict: `FULL_WORKLOAD_GPU_PASS` `workload_kind=transformer` `model=dory2.0-4b-nvfp4` `layers=52` `tokens=12038` `payload_bytes=3499661832` `XID_DELTA=0`
- Branch: `codex/submit-dory2-m6-serve` (base M6a `a0ae1b7eff7a8f652f1d2d5e6ff83b9ab981fe17`, cherry-picked M6b-prep `42d489f2d3e6711f3adfb7aa22f62f09869ea979`)
- Compiler: `omc_version=2.0.0`, `omc_sha256=b6ae8265fecd11d68bdd55e318cb2cb8e11ed3c5ecb971c8f0698a6a4e93b163` (`/tmp/omega20-verify-r13/seed/out/omc`, `7,285,292` B)
- Staged `dory2-serve`: `/tmp/dory2-m6-final-build/dory2-serve` (`501,780` B, SHA-256 `5e51188163a48e3bcd015f85e3159fb11b93f07a9868d38e2da99cd4954a1da7`)
- Staged `q36-serve` (Omega 2.0.0 rebuild): `/tmp/dory2-m6b-q36-out/q36-serve` (`1,523,420` B, SHA-256 `160726bb596b2b58ab1719a3639aff5d2fe59a96283ba3d362c19aa4a4ce45e8`, bit-identical to v1.7.2)
- Driver disclosure: NVIDIA open kernel modules (`nvidia`, `nvidia-uvm` `580.173.02`) and signed GSP firmware on DGX Spark GB10 (`10de:2e12`, SM121, 48 SMs, 24 MiB L2, `236.9 GB/s` measured DRAM read ceiling). Userspace compiler, server, tokenizer, HTTP/SSE codec, template renderer, prefix cache, disconnect checks, and GPU kernels are Pure Seeded Omega (`om2`).
- Exclusive window: `20261226T040946Z-6ab364` (`--lease 15 --gb10 exclusive --quiet exclusive`, closed cleanly)
- Xid telemetry: `XID_PRE=138`, `XID_POST=138`, `XID_DELTA=0`; `PRE_LAST` and `POST_LAST` are byte-identical (`[376421.126758] NVRM: Xid (PCI:000f:01:00): 31, pid=3385939, name=m2_gdp_dbg`, prior M2 bringup fault). Harmless `NVA06F_CTRL_CMD_STOP_CHANNEL` (`NV_ERR_OBJECT_NOT_FOUND`) channel-teardown lines matched M6a behavior and added zero Xid faults.

## Live Integration Fixes Found During Bringup
- Caught a real zero-initialization bug in `net_srv.om` during live run r1: `d2nActiveFd` defaulted to `0` (`stdin`) before `d2nListen`, causing `d2EngCheckAbort` during `--parity-check` to poll `stdin` and return `D2SS_FIN_ABORT` at `toks=1`. Added `global d2nHasActive uchar 1` + `d2nActiveClientGone` guard in `net_srv.om`, switched `gpu_adapter.om` to call `d2nActiveClientGone`, and added a fail-closed check in `d2mRunOneParity` rejecting `D2SS_FIN_ERR` or `D2SS_FIN_ABORT` (exit `5`). All metrics below come from clean r2 (`20261226T040946Z-6ab364`).
- Updated `engine_iface.om` (`D2_PREFILL_CHUNK=128`), `prefix_cache.om` (fallback aligned to `D2_PREFILL_CHUNK`), `gpu_adapter.om` (`d2EngPrefillChunk` calls `d2GpuForwardChunk` with `1..128` tok/chunk; `d2EngMaxCtx` returns `d2GpuGetMaxSeq`; `d2gaSetMaxCtx` calls `d2GpuSetMaxSeq`), and `tests/test_disconnect_sock.om` (added `d2nActiveClientGone==false` pre-listen check and `SO_LINGER=0` TCP RST test).

## Phase A: `--parity-check` (`k=4` direct vs `--self-spec`, `kv_max_seq=65536`)
- `The capital of France is`: `PARITY_CHECK PASS toks=12 steps=6 acc=5 rb=6 k4_us=728092 spec_us=2593552 k4_tps_x100=1648 spec_tps_x100=462`
- `2 + 2 = `: `PARITY_CHECK PASS toks=12 steps=3 acc=9 rb=1 k4_us=730665 spec_us=1240850 k4_tps_x100=1642 spec_tps_x100=967`

## Phase B: Live HTTP/1.1 + SSE Results (`127.0.0.1:18995`, ready in `7 s`)
| Case | Model | HTTP | Wall (`ms`) | Details |
|---|---|---:|---:|---|
| `GET /health` (initial) | default | 200 | <10 | `context_window=65536`, `aborts=0`, `prefix_cache` active |
| `GET /v1/models` | default | 200 | <10 | `dory2-4b{,-k1,-k2,-k4}` all `context_window=65536` |
| `paris_auto` | `dory2-4b` | 200 | 427 | `21p/2c`, `k=2`, `"Paris."` |
| `paris_k1` | `dory2-4b-k1` | 200 | 297 | `21p/2c`, `k=1`, `"Paris."` |
| `paris_k2` | `dory2-4b-k2` | 200 | 407 | `21p/2c`, `k=2`, `"Paris."` |
| `paris_k4` | `dory2-4b-k4` | 200 | 735 | `21p/2c`, `k=4`, `"Paris."`, `acc=2 rb=0` |
| `arith_sse` | `dory2-4b-k4` | 200 | 358 | `22p/1c`, SSE `"4"` + `data: [DONE]` |
| `tools11` (`757` B, nested schema) | `dory2-4b` | 200 | 3142 | `490p/16c`, `k=4`, `max_tokens=4096` parsed |
| `bad_mt0` (`max_tokens: 0`) | `dory2-4b-k4` | 400 | 7 | `invalid_generation` |
| `bad_mtn` (`max_tokens: -1`) | `dory2-4b-k4` | 400 | 7 | `invalid_generation` |
| `bad_mod` (`nope-9b`) | `nope-9b` | 400 | 5 | `invalid_model` |
| `over64k` (`336,554` B) | `dory2-4b-k4` | 400 | 13 | `context_length_exceeded` |
| `p4k` (`24,174` B, cold) | `dory2-4b-k4` | 200 | 15792 | `4,458p/2c`, `"OK."` (`282.3 tok/s` end-to-end) |
| `p11k_cold` (`65,050` B, cold) | `dory2-4b-k4` | 200 | 52471 | `12,030p/2c`, `"OK."` (`229.3 tok/s` end-to-end; `cached_len=12016`) |
| `p11k_warm` (`65,072` B, warm hit) | `dory2-4b-k4` | 200 | 869 | `12,038p/1c`, `"4"`, `hits=2`, `reused_tokens=12021` (`+12016`), `60.4x` faster than cold |
| `p11k_abort` (`65,266` B, `1.5 s` cut) | `dory2-4b-k4` | curl 28 | 1505 | server alive, `aborts=1`, `cached_len=0`, `invalidations=7` |
| `recover` (post-abort) | `dory2-4b-k4` | 200 | 1107 | `18p/8c`, `"Hi! How can I help you today"` (no restart) |

## Static Audit and Host Verification
- `sh om/gpu/dory2/serve/build_host_test.sh /tmp/dory2-m6-final-test`: `PASS dory2-serve host test suite (all checks green)` + `DISCONNECT_SOCK_PASS` (pre-listen `d2nActiveClientGone==false`, TCP FIN, and `SO_LINGER=0` RST).
- `omega-inspector scan --json` on modified `.om` files (`engine_iface.om`, `prefix_cache.om`, `gpu_adapter.om`, `net_srv.om`, `dory2_serve_main.om`, `tests/test_dory2_serve.om`, `tests/test_disconnect_sock.om`): all `rc=0`, `verdict=CLEAN`, `reg_over=0`, `param_over6=0`, `err9_params=0`, `spill_regs=0`, `decl_after_fn=0`.

## Rule 24 Mutation Self-Check
Prior M6b-prep mutants `M1..M8` (`8/8` caught) remain covered in `42d489f2d`. New M6b-final mutants tested and reverted:
| Mutant | File | Result | Observed Output |
|---|---|---|---|
| `MF1_chunk_fallback_64` | `prefix_cache.om` | equivalent (still `0` via `div nTok-1 128`) | host suite passed |
| `MF2_chunk_const_64` | `engine_iface.om` | caught (`rc=1`) | `FAIL test=710` |
| `MF3_skip_rst_mask` | `net_srv.om` | equivalent on loopback (`POLLIN` + `recv<=0` also catches FIN/RST) | `DISCONNECT_SOCK_PASS` |
| `MR1_drop_has_active_guard` | `net_srv.om` | caught (`rc=1`) | `DISCONNECT_SOCK_FAIL code=20` |

## Not Run in M6b-Final
- `NOT_RUN`: live `omega-router` (`:18090`/`:18091`) swap, Mac/Spark Tern config updates, and full `omp --profile tern-local` end-to-end run (owned by `@router-tern` in M6c).
