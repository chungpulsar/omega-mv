# Dory 2.0 4B NVFP4 M2 GB10 SM121 GPU Verification Receipt

## What This Unlocks
Dory 2.0 4B NVFP4 now runs end to end on DGX Spark GB10 SM121 as a 309.3 KiB (316708-byte) standalone Pure Seeded Omega (OM-2) static AArch64 ELF using direct Linux NVRM/UVM ioctl launches. All 52 hybrid layers (23 GDP Householder m=3, 6 NoPE GQA, 23 relu2 MLP) and elastic loop depths k=1, 2, 4 match the M1 CPU golden reference to 0.000016 max logit error, hitting 49.38 tok/s at k=1, 34.56 tok/s at k=2, and 22.20 tok/s at k=4 with 0 new NVRM Xid errors.

## Scope and Telemetry
- Verdict: `FULL_WORKLOAD_GPU_PASS` `workload_kind=transformer` `model=dory2.0-4b-nvfp4` `layers=52` `tokens=16` `payload_bytes=2595363840` `XID_DELTA=0`
- Model revision: `f022d0a377748caa0442ee6b008d2b7f1113a7d2` (14 input, 24 recurrent x k=1..4, 14 output; effective depth 52/76/124 layers)
- Decode tokens: 1 warmup + 16 greedy decode tokens per k in `--bench`, plus 8-token greedy continuations on `paris_k4` and `arith_k4`
- Weight payload: `2595363840` bytes across 5 x 512 MiB NVRM cached slabs, 256-byte aligned; `embed_tokens` streamed per token via `pread` and 64 KiB GPU-uncached `d2MIn`
- KV cache capacity: `kv_max_seq=2048` (note for M3 `dory2-serve`: align `context_window` to `2048` unless `D2G_MAX_SEQ` is expanded)
- Xid telemetry: `DMESG_BASE=1396`, `DMESG_POST=1374`, `PRE_LAST_XID == POST_LAST_XID` timestamp `[376421.126758]` (`pid=3385939`, `name=m2_gdp_dbg` from earlier bringup); rolling ring rotated 47 older pre-existing entries from `XID0=552` to `XID1=505` with 0 new `NVRM: Xid` entries emitted during window `20261226T022236Z-f5c5ba`
- Lease note: `omega-realizer` CLI/API returned `LEASE_FAIL code=68` (mirror `BOARD.md` is read-only); exclusive GPU ownership was enforced via `spark-window` (`20261226T022236Z-f5c5ba`, closed with `close.json` and 0 lock holders)
- Window: `20261226T022236Z-f5c5ba` (`--gb10 exclusive --quiet exclusive`; idle resident `q36-serve` PID `3216673` held `28317 MiB` untouched, 0 active clients)
- Driver disclosure: NVIDIA open kernel modules `580.173.02` (`nvidia`, `nvidia-uvm`) and signed GSP firmware on PCI `000f:01:00.0` (SM 12.1)
- Compiler: canonical `seed/out/omc` v1.7.2 (`5bfaaa84c2be479d5d8df574e5311c8cd433ae6c5494066063121db30b607c37`)
- Base commit: `46239339d18feff40be5ae9b6c6219a773de194e` (`codex/submit-dory2-m1-spec`)
- Branch: `codex/submit-dory2-m2-gpu`

## Host Audit and Static Verification
1. `m2_host_audit` (`/tmp/dory2-m2-build/m2_host_audit`): `PASS kernels=15/15`, every kernel passes `gpu/tile/sm121_addresses.om` `taCheck=0`, and WAR negative control caught (`PASS nc.war_hazard_caught rc=1`).
2. `omega-inspector scan --json` on all 6 new/changed `.om` files: every file `rc=0`, `verdict=CLEAN`, `reg_over=0`, `spill_regs=0`, `param_over6=0`, `err9_params=0`, `nested_new=0`, `decl_after_fn=0`, `err16_syntax=0`, `err11_ambig=0`, `err25_target=0`.

| File | Functions | Max Regs | `reg_over` | `err9_params` | Verdict |
|---|---:|---:|---:|---:|---|
| `gpu/tile/dory2_ir.om` | 1 | 0 | 0 | 0 | CLEAN |
| `om/gpu/dory2/emit_sm121.om` | 58 | 8 | 0 | 0 | CLEAN |
| `om/gpu/dory2/gpu_weights.om` | 19 | 14 | 0 | 0 | CLEAN |
| `om/gpu/dory2/gpu_run.om` | 53 | 14 | 0 | 0 | CLEAN |
| `om/gpu/dory2/tests/m2_host_audit.om` | 4 | 8 | 0 | 0 | CLEAN |
| `om/gpu/dory2/tests/m2_gpu_gate.om` | 38 | 14 | 0 | 0 | CLEAN |

Note: `build_gpu.sh` renames private helper `rb` to `bwRb` in a temporary stream copy of `om/encoder/bw_enc_sm121.om` to avoid colliding with `rb` in M1 `safetensors.om`, keeping both M1 files and shared `bw_enc_sm121.om` untouched.

## Stage 1 Live GB10 Kernel Micro-Parity vs M1 CPU Reference
| Test | Kernel | `max_err` | `rel_err` | Verdict |
|---|---|---:|---:|---|
| `s1.nvfp4_gemv` | `d2_nvfp4_gemv` (`layers.0.mixer.v_proj`, 3072x9216) | `0.000002` | `0.000001` | PASS |
| `s1.mxfp8_gemv` | `d2_mxfp8_gemv` (`state_update.proj`, 3072x3072) | `0.000000` | `0.000000` | PASS |
| `s1.bf16_gemv` | `d2_bf16_gemv` (`layers.14.loop_conditioning.down_proj`, 3072x256) | `0.000000` | `0.000000` | PASS |
| `s1.rmsnorm` | `d2_rmsnorm` (D=3072, eps=1e-5) | `0.000000` | `0.000000` | PASS |
| `s1.film_mod` | `d2_film_mod` (N=3072) | `0.000000` | `0.000000` | PASS |
| `s1.elem_mul` | `d2_elem_mul` (N=256) | `0.000000` | `0.000000` | PASS |
| `s1.res_gate_add_nz` | `d2_res_gate_add` (b!=0, N=3072) | `0.000000` | `0.000000` | PASS |
| `s1.res_gate_add_z` | `d2_res_gate_add` (b==0, N=3072) | `0.000000` | `0.000000` | PASS |
| `s1.relu2` | `d2_relu2` (N=3072) | `0.000000` | `0.000000` | PASS |
| `s1.state_update_exit` | `d2_state_update_exit` (softplus `<=20` and `>20`) | `0.000000` | `0.000000` | PASS |
| `s1.copy_vec` | `d2_copy_vec` (N=3072) | `0.000000` | `0.000000` | PASS |
| `s1.gqa_attn_causal` | `d2_kv_store` + `d2_gqa_attn` (24Q/8KV, D=128, pos=0..3) | `0.000000` | `0.000000` | PASS |
| `s1.gdp_conv_step_norm` | `d2_gdp_conv1d` + `d2_gdp_step` + `d2_gdp_gated_norm` (96H, non-zero S) | `0.000003` | `0.000002` | PASS |

## Stage 2 Full 52-Layer Parity vs `m1_golden.tsv` (Tolerance `0.01` L2, `0.01` Logit)
| Case | M1 `inh_l2` | GB10 `inh_l2` | M1 `fin_l2` | GB10 `fin_l2` | Top-1 ID | M1 Logit | GB10 Logit | Logit Err | Prompt `us/tok` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `paris_k1` | `15.019509` | `15.019507` | `143.944983` | `143.944817` | `6993` (`" Paris"`) | `16.708429` | `16.708414` | `0.000015` | `17850` |
| `paris_k2` | `15.019509` | `15.019507` | `141.031518` | `141.031389` | `6993` (`" Paris"`) | `14.644744` | `14.644728` | `0.000016` | `25907` |
| `paris_k4` | `15.019509` | `15.019507` | `140.724283` | `140.724166` | `6993` (`" Paris"`) | `14.458249` | `14.458237` | `0.000012` | `42399` |
| `arith_k4` | `15.612125` | `15.612123` | `170.439934` | `170.439817` | `1052` (`"4"`) | `24.131073` | `24.131065` | `0.000008` | `43428` |

- `gpu.align_256`: PASS (all matrix weight, scale, and bias VAs aligned to 256 bytes)
- `gpu.determinism_k1`: PASS (bit-exact `fin_l2` and `top1` across repeated runs)
- `gpu.snapshot_restore`: PASS (GDP `S` + `conv` snapshot, advance 1 token, restore, rewind `pos`, replay match)
- Greedy 8-token continuations (repeatable across both clean runs post `D2O_MIX` fix):
  - `paris_k4`: `6993 2613 4906 1429 42572 1034 1319 3265` (`" Paris.\" -> \"Paris\" (the"`)
  - `arith_k4`: `1052 1010 1032 1462 1032 1050 1867 1032` (`"4\n  - 2 + "`)

## Decode Performance (`--quiet exclusive`, Window `20261226T022236Z-f5c5ba`)
Measured with `d2GWantDiag=0`, 1 warmup + 16 greedy decode tokens per k. Hardware floor uses the measured GB10 DRAM read ceiling (`236.9 GB/s`).

| Depth | `--bench` `us/tok` | `--bench` `tok/s` | Stage 2 5-tok `us/tok` | M1 CPU 5-tok `ms` (`ms/tok`) | Speedup (5-tok prompt) | Approx Read Floor (`236.9 GB/s`) |
|---|---:|---:|---:|---:|---:|---:|
| `k=1` | `20250` | `49.38` | `17850` | `5615` (`1123`) | `63x` | `~10.95 ms` (`91.3 tok/s`, `~54%` ceiling) |
| `k=2` | `28929` | `34.56` | `25907` | `8046` (`1609`) | `62x` | `~15.4 ms` (`~65 tok/s`, `~53%` ceiling) |
| `k=4` | `45043` | `22.20` | `42399` | `12867` (`2573`) | `61x` | `~24.3 ms` (`~41 tok/s`, `~54%` ceiling) |

## Rule 24 Mutation Self-Check (4/4 Caught Live on GB10)
All 4 mutants ran with `--no-stage1` against clean unmodified source flags, exited `1`, and clean full gate exited `0` (`failures=0`).

| Mutant | Flag | Fault Injected | Exit Code | Caught By |
|---|---|---|---:|---|
| 1 | `--mut 1` | NVFP4 nibble swap in `emit_sm121.om` (`d2fMutNibble=1`, SASS re-emitted) | `1` | 4/4 failed (`paris_k1` `inh_l2=318.205498`, `top1=1278`) |
| 2 | `--mut 2` | GDP query scale `1.0` instead of `0.125` (`d2fMutGdpScale=1`, SASS re-emitted) | `1` | 4/4 failed (`paris_k1` `inh_l2=24.738604`, `top1=2108`) |
| 3 | `--mut 3` | NVFP4 `weight_scale_2` forced to `0.0` (`d2GMutWs2=1`) | `1` | 4/4 failed (`paris_k1` `inh_l2=8.776506`, `top1=121340`) |
| 4 | `--mut 4` | Elastic loop conditioning locked to row `0` (`d2GMutLoop=1`) | `1` | 3/4 failed (`paris_k2/k4`, `arith_k4`; `paris_k1` legitimately uses row `0`) |

## Bugs Found and Fixed During M2 Bringup
1. `emit_sm121.om`: `d2fIc 18` (`AND_IMM`) replaced with `op 51` (`LOP3.LUT 0xc0`) at 4 reg-reg AND sites; `d2fIc4 8` literal `0xffffffff` replaced with `d2fIcImm 8`.
2. `emit_sm121.om`: `d2fMad` literal `c` operands (`1024`, `smOff`, `st*3072`, `st*256`, `768`) moved into scratch registers (`R54`, `R45`, `R56`); fixed `d2fNvfp4Mac8` `sEven`/`sOdd` scope, removed dead `R61` rewind hack, raised ALU stalls to SM121 6-cycle `d2fCwA4`, and switched `op 69` remap to native `op 59` (`MUFU.LG2`).
3. `emit_sm121.om`: added missing `EXIT` (`op 45`) to `d2fDone` (fixed `Xid 31` fall-through from slot 0 into slot 1).
4. `emit_sm121.om`: fixed `d2fRmsnorm` `LDG` dest overlapping `R30:31`, added cross-warp `d2fBar` in `d2fGqaAttn` loop, fixed `d2fGdpNormVec` `STS` WAR hazard + `R54` clobber, fixed `d2fGdpGatedNorm` `op 44` -> `op 49` (`LDS`), and moved `d2fGdpConv1d` loaded values to `R44..R47` (fixed `R27/R29` address pair clobber causing `Xid 31` write fault `@ 0x0_08849000`).
5. `gpu_run.om`: matched `launch.om` QMD completion check (`gbmem[2]+8192 == 6`), added 64 KiB GPU-uncached `d2MIn` staging + GPU-side `d2GCopy(0, ...)` cache reset for L2 coherence, and eliminated in-place `D2O_MIX` aliasing on `o_proj` (`CORE -> MIX`) and `out_proj` (`NORM -> MIX`).
6. `m2_gpu_gate.om`: transposed Stage 1 GDP `S` seed from CPU `[hv,vi,ki]` to GPU coalesced `[hv,ki,vi]`.

## Public API Signatures (`om/gpu/dory2/gpu_run.om`) for M3 `dory2-serve`
- `fn d2GpuInit dir view uchar * to bool`
- `fn d2GpuClose to void`
- `fn d2GpuReset to bool`
- `fn d2GpuGetPos to ulong`
- `fn d2GpuSetPos pos ulong to bool`
- `fn d2GpuSnapshotCaches slot ulong to bool` (`slot` in `0..1`, snapshots GDP `S` + `conv`)
- `fn d2GpuRestoreCaches slot ulong to bool` (`slot` in `0..1`; pair with `d2GpuSetPos` for KV rollback)
- `fn d2GpuForwardToken tokId uint kLoops ulong needLogits bool to bool`
- `fn d2GpuForwardPrompt ids view uint * count ulong kLoops ulong needLogits bool to bool`
- `fn d2GpuArgmax to uint`
- `fn d2GpuReadDiag idx ulong to f64` (`0=inh_l2, 1=st_l2, 2=fin_l2, 3=fin_sum, 4=l0_l2, 5=top1_logit`)
- `fn d2GpuReadTopId k ulong to uint` (`k` in `0..4`)
- `fn d2GpuReadTopLogit k ulong to f32` (`k` in `0..4`)
- `fn d2GpuLastErr to ulong` (`0` = OK)
- `fn d2GpuReemitKernels to bool`
- `fn d2GpuSetMutate mutId ulong val uchar to void` (`1..5`, `0` in production)

## Reproduction Commands
```sh
sh om/gpu/dory2/build_gpu.sh /tmp/dory2-m2-build
/tmp/dory2-m2-build/m2_host_audit
spark-window run timeout --kill-after=10s 120s /tmp/dory2-m2-build/m2_gpu_gate
spark-window run timeout --kill-after=10s 120s /tmp/dory2-m2-build/m2_gpu_gate --bench
```
