# Dory 2.0 4B NVFP4 M6a Batched Prefill and 64K Context Receipt

## What This Unlocks
Long prompts (1K to 4K tokens, with KV capacity raised to 65,536 tokens) now prefill 15x to 19x faster than single-token decoding on DGX Spark GB10 SM121 using Pure Seeded Omega (`om2`) 2-slice BF16 `HMMA.16816.F32.BF16` tensor-core kernels, 1-warp `LDG.E.128` GQA attention, and a 4x-unrolled GDP state scan. Output logits match single-token decode within `0.000169` at 1,024 tokens and `0.000099` at 4,096 tokens, with `d2GpuForwardChunk` exposed for resumable chunked serving up to 128 tokens per chunk.

- Verdict: FULL_WORKLOAD_GPU_PASS workload_kind=transformer model=dory2.0-4b-nvfp4 layers=52 tokens=4096 payload_bytes=3499661832 XID_DELTA=0
- Base commit: `288571f661d671739409d170e55d830cf2974d7f` (M3-final)
- Compiler: `omc_version=2.0.0`, `omc_sha256=b6ae8265fecd11d68bdd55e318cb2cb8e11ed3c5ecb971c8f0698a6a4e93b163` (`/tmp/omega20-verify-r13/seed/out/omc`)
- Driver disclosure: NVIDIA open kernel modules (`nvidia`, `nvidia-uvm` `580.173.02`) and signed GSP firmware on DGX Spark GB10 (`10de:2e12`, SM121, 48 SMs, 24 MiB L2, 236.9 GB/s measured DRAM read ceiling). Userspace compiler, kernels, launch packets, weights loader, and test gates are Pure Seeded Omega (`om2`).
- Exclusive timing window (full gate + mutants): `20261226T035538Z-f0cdb1` (`--lease 15 --gb10 exclusive --quiet exclusive`)
- Exclusive benchmark window (`BT=128` `--bench`): `20261226T035426Z-393d89` (`--lease 10 --gb10 exclusive --quiet exclusive`)
- Xid telemetry: `PRE_DMESG=1236`, `POST_DMESG=1208`, `PRE_XID=205`, `POST_XID=145` (kernel ring rolled older entries); `PRE_LAST` and `POST_LAST` are byte-identical (`[376421.126758] NVRM: Xid (PCI:000f:01:00): 31, pid=3385939, name=m2_gdp_dbg`, prior M2 bringup fault). New Xid faults during M6a: `0` (`XID_DELTA=0`).

## Prefill Optimization Progression (Full Chronological Ladder, `k=4`)

| Step | Change | 1024 us/tok | 1024 tok/s | 4096 us/tok | 4096 tok/s | Window |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| v1 | Batched FP32 GEMM (`BT=64`, slots 15-27) | 10289 | 97.18 | 11223 | 89.09 | `20261226T032334Z-745e2c` |
| opt0 | 2-slice BF16 `HMMA.16816` (`BT=64`, 29 slots, fixed 5x `op 31` -> `op 32` FMUL) | 5299 | 188.68 | 6284 | 159.11 | `20261226T034530Z-aa9f63` |
| opt1 | 1-warp `LDG.E.128` GQA (0 SMEM, 0 `BAR.SYNC`) + shared `X_hi/X_lo` pack (GDP 6->1, Attn 3->1) | 5109 | 195.72 | 5533 | 180.73 | `20261226T034837Z-ddb70b` |
| opt2 | 4x-unrolled GDP state scan (`gdp_step_b_64`: 1159->594 us) | 4630 | 215.97 | 5074 | 197.04 | `20261226T035049Z-07e23b` |
| opt3 | 2-tc HMMA `LDS` burst + 1-`W0` MXFP8 + 2x KV MLP GQA (`pos4096` attn: 11035->4578 us) | 4497 | 222.35 | 4926 | 202.97 | `20261226T035232Z-af741e` |
| opt4 | `D2G_PREFILL_BT=128` (halves weight reads, doubles `mxfp8_12288x3072` occupancy) | 2977 | 335.86 | 3305 | 302.51 | `20261226T035426Z-393d89` |

Decode throughput (`opt4`, window `20261226T035426Z-393d89`):
- `k=1`: `18754 us/tok` (`53.32 tok/s`)
- `k=2`: `27681 us/tok` (`36.12 tok/s`)
- `k=4`: `44574 us/tok` (`22.43 tok/s`)

## Full Live GB10 Verification (`m6_prefill_gate`, window `20261226T035538Z-f0cdb1`)

| Check | Result | Key Metrics |
| --- | --- | --- |
| `gpu.init` | PASS | 64K KV (`1006632960` FP32 floats, `D2G_MAX_SEQ=65536`), `D2G_WORK_BYTES=65011712`, `D2G_IN_BYTES=2097152` |
| `batch.paris_k1` | PASS | `fin_l2=143.944893`, `top1=6993`, `logit=16.708488`, `us_per_tok=18444` (golden `143.944983`, `16.708429`) |
| `batch.paris_k2` | PASS | `fin_l2=141.031564`, `top1=6993`, `logit=14.644798`, `us_per_tok=27401` (golden `141.031518`, `14.644744`) |
| `batch.paris_k4` | PASS | `fin_l2=140.724213`, `top1=6993`, `logit=14.458315`, `us_per_tok=45067` (golden `140.724283`, `14.458249`) |
| `batch.arith_k4` | PASS | `fin_l2=170.438207`, `top1=1052`, `logit=24.131040`, `us_per_tok=37441` (golden `170.439934`, `24.131073`) |
| `parity.b1_vs_batch_paris_k4` | PASS | `top1=6993`, `logit_err=0.000079` |
| `parity.chunk_resume_130_k4` | PASS | `top1=6993`, `logit_err=0.000000` |
| `parity.1024_k4` | PASS | `top1=6993`, `logit=21.523294`, `logit_err=0.000169`, `us_per_tok=3011`, `tok_s=332.02`, `speedup=15.52x` |
| `parity.4096_k4` | PASS | `top1=6993`, `logit=21.556869`, `logit_err=0.000099`, `us_per_tok=3342`, `tok_s=299.16`, `speedup=18.80x` |
| `gpu.max_seq_clamp_65536` | PASS | Runtime `d2GpuSetMaxSeq` rejects `> 65536` and clamps cleanly |
| `gpu.kv_pos_65535_boundary` | PASS | Forward and cache write at final KV slot `pos=65535` succeeded |
| `gpu.determinism_k1` | PASS | Repeated `k=1` forward runs matched |
| `gpu.snapshot_restore` | PASS | Cache snapshot/restore matched post-restore forward |

## Host SM121 Audit (`m2_host_audit`, 29/29 kernels)
All 29 emitted kernels (`slots 0..28`) passed `taCheck=0` (`PASS`), including:
- Slot 15 (`d2_nvfp4_gemm`, 2-slice HMMA.16816): `728` insns, `11648` B code, `5184` B SMEM, `128` thr
- Slot 16 (`d2_mxfp8_gemm`, 2-slice HMMA.16816): `696` insns, `11136` B code, `5120` B SMEM, `128` thr
- Slot 17 (`d2_bf16_gemm`, 2-slice HMMA.16816): `488` insns, `7808` B code, `4096` B SMEM, `128` thr
- Slot 24 (`d2_gqa_attn_batched`, 1-warp `LDG.E.128` 2x KV): `184` insns, `2944` B code, `0` B SMEM, `32` thr
- Slot 26 (`d2_gdp_step_batched`, 4x unrolled): `616` insns, `9856` B code, `9216` B SMEM, `32` thr
- Slot 28 (`d2_pack_bf16_2s`): `40` insns, `640` B code, `0` B SMEM, `256` thr
- Negative control `nc.war_hazard_caught`: `PASS` (`rc=1`)

## Static Inspector (`omega-inspector scan --json`)

| File | Verdict | rc | Functions | Max Regs | `reg_over` | `spill_regs` | `param_over6` | `decl_after_fn` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `gpu/tile/dory2_ir.om` | CLEAN | 0 | 2 | 4 | 0 | 0 | 0 | 0 |
| `om/gpu/dory2/emit_sm121.om` | CLEAN | 0 | 92 | 13 | 0 | 0 | 0 | 0 |
| `om/gpu/dory2/gpu_weights.om` | CLEAN | 0 | 19 | 14 | 0 | 0 | 0 | 0 |
| `om/gpu/dory2/gpu_run.om` | CLEAN | 0 | 78 | 14 | 0 | 0 | 0 | 0 |
| `om/gpu/dory2/tests/m2_host_audit.om` | CLEAN | 0 | 4 | 8 | 0 | 0 | 0 | 0 |
| `om/gpu/dory2/tests/m6_prefill_gate.om` | CLEAN | 0 | 22 | 14 | 0 | 0 | 0 | 0 |

## Rule 24 Mutation Self-Check

| Mutant | Fault Injected | Exit rc | Failures | Caught |
| --- | --- | ---: | --- | --- |
| `--mut 1` | `d2fMutNibble`: swap even/odd NVFP4 nibbles | 1 | 4 (`paris_k1/k2/k4`, `arith_k4` top-1 wrong) | YES |
| `--mut 2` | `d2fMutGdpScale`: GDP Q scale `0.125 -> 1.0` | 1 | 4 (`paris_k1/k2/k4`, `arith_k4` top-1 wrong) | YES |
| `--mut 3` | `d2GMutWs2`: zero NVFP4 `weight_scale_2` | 1 | 4 (`paris_k1/k2/k4`, `arith_k4` top-1 wrong) | YES |
| `--mut 4` | `d2GMutLoop`: corrupt loop state | 1 | 3 (`paris_k2/k4`, `arith_k4` wrong) | YES |
| host NC | `d2fMutWarHaz`: inject LDG address-register WAR hazard | 1 | `nc.war_hazard_caught` | YES |
| `--mut 6` | `d2fMutPrefillPos`: drop `ctaid.y` token offset in batched KV/GQA | 1 | 5 (all checks + `chunk_resume_130_k4 err=0.311618`) | YES |
| `--mut 7` | `d2fMutPrefillYStride`: increment `yStride` by 1 in HMMA epilogue | 1 | 5 (all checks + `chunk_resume_130_k4 err=0.843261`) | YES |
| clean | Unmutated re-run (`--fast`) | 0 | 0 | PASS |

## Public API Signatures for M6b Serving (`om/gpu/dory2/gpu_run.om`)
- `d2GpuForwardChunk(ids view uint *, off ulong, count ulong, kLoops ulong, needLogits bool) -> bool` (accepts `count` in `1..128`; `count == 1` delegates to `d2GpuForwardToken`; `64`-token calls work unchanged)
- `d2GpuForwardPrompt(ids view uint *, count ulong, kLoops ulong, needLogits bool) -> bool`
- `d2GpuSetMaxSeq(maxSeq ulong) -> bool` (`<= 65536`)
- `d2GpuGetMaxSeq() -> ulong`
- `d2GpuForwardToken(tokId uint, kLoops ulong, needLogits bool) -> bool`
- `d2GpuSnapshotCaches(slot ulong) -> bool`, `d2GpuRestoreCaches(slot ulong) -> bool`
- `d2GpuReset() -> bool`, `d2GpuGetPos() -> ulong`, `d2GpuSetPos(pos ulong) -> bool`

## Exact Reproduction
```sh
OMC=/tmp/omega20-verify-r13/seed/out/omc sh om/gpu/dory2/build_gpu.sh /tmp/dory2-m6-build
/tmp/dory2-m6-build/m2_host_audit
/tmp/dory2-m6-build/m6_prefill_gate
/tmp/dory2-m6-build/m6_prefill_gate --bench
```
