<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->

# Pure-Omega Multi-GPU DDP and BF16 MFMA Trainer for AMD Instinct MI300X (`ollm-amd`)

## What This Unlocks

Previously, Omega training on AMD Instinct MI300X (`ollm-mi300x`) was locked to a single GPU in FP32, leaving multi-GPU boxes (like an 8x MI300X node) unused and spending 56.5 seconds per checkpoint save. `ollm-amd` replaces that bottleneck with a single ~280 KB zero-dependency Pure Seeded Omega (`.om`) binary that talks straight to Linux `/dev/kfd` (zero ROCm, zero HIP, zero RCCL), unlocks CDNA3 BF16 MFMA matrix cores, adds deterministic 1 to 8 GPU Data-Parallel (DDP) training over XGMI P2P with a shared GTT host-ring fallback, and stages checkpoint saves through GPU DMA.

On the physical 1x MI300X benchmark (`base.ck`, 116.7M looped-core `LV=24`, `B=16, T=384`, 6,144 tokens/step, deterministic `synth4096.tok`), this lifts training speed from `9,470 tok/s` (`648.8 ms/step`) to `20,567 tok/s` (`298.1 ms/step`, 2.17x) on 1 queue and `24,692 tok/s` (`248.3 ms/step`, 2.61x) across 4 concurrent queues with `1.0 ms` gradient AllReduce for 116.7M parameters (`467 MB`), while cutting 2.8 GB `OLLMCK03` checkpoint saves from `56.5 s` to `7.1 s` (7.9x faster).

## Architecture

| Component | Path | Role |
|---|---|---|
| gfx942 ISA kernels | `gpu/amd/gfx942/ollm_train/kernels.s` | 22 CDNA3 kernels: `v_mfma_f32_16x16x16_bf16`, `v_mfma_f32_16x16x4_f32`, causal multi-head attention fwd/bwd, RMSNorm fwd/bwd, 2D parallel `colsum`, fused CE, fused Adam, and vectorized `dwordx4` `sc0` Reduce-Scatter + All-Gather |
| Multi-GPU KFD runtime | `train/omega-llm/amd/kfd_multi.om` | Discovers 1 to 8 `gfx942` GPUs via KFD sysfs topology, acquires VMs and independent per-rank AQL queues, peer-maps gradient buffers across all GPUs (`XGMI_P2P`), and falls back cleanly to `GTT_HOST_RING` if peer mapping is unavailable |
| Buffered checkpoint I/O | `train/omega-llm/amd/ckpt_io.om` | 4 MiB buffered `OLLMCK01/02/03` reader/writer with FNV-1a 64 verification, SplitMix64 batch sampler, and `.tok` validator |
| CPU f64 reference oracle | `train/omega-llm/amd/ref_oracle.om` | Double-precision forward and backward Transformer reference checked against central finite differences |
| DDP + BF16/FP32 trainer | `train/omega-llm/amd/ollm_amd.om` | CLI (`discover`, `info`, `init`, `check`, `eval`, `train`), GPU-DMA checkpoint staging, and multi-rank DDP parity self-test |

## Build and Usage

Build both the static x86-64 Linux ELF (`ollm-amd`) and the native host test binary (`ollm-amd-host`) using canonical `seed/out/omc`:

```sh
sh train/omega-llm/amd/build.sh /tmp/ollm-amd /tmp/ollm-amd-host
HOST_BIN=/tmp/ollm-amd-host X86_BIN=/tmp/ollm-amd sh train/omega-llm/amd/test.sh
```

Re-assemble `kernels.om` only when editing `gpu/amd/gfx942/ollm_train/kernels.s`:

```sh
sh train/omega-llm/amd/kernels.sh
```

Run on an AMD MI300X host:

```sh
# Inspect physical gfx942 GPUs, VRAM, and XGMI links
./ollm-amd discover

# Run full hardware verification (GEMM, CPU f64 oracle, 10-step descent, W=1/2/4 + GTT_HOST_RING DDP parity)
./ollm-amd check

# Train on 1 GPU in BF16 MFMA (default) or FP32 MFMA
./ollm-amd train base.ck data.tok out.ck 60000 500 --bf16 --gpus 1
./ollm-amd train base.ck data.tok out.ck 60000 500 --fp32 --gpus 1

# Train on all physical GPUs (e.g. 8x MI300X over XGMI P2P; falls back to GTT_HOST_RING if needed)
./ollm-amd train base.ck data.tok out.ck 60000 500 --bf16 --gpus 8

# Single-GPU multi-rank loopback (runs W independent AQL queues + full AllReduce on GPU 0)
./ollm-amd train base.ck data.tok out.ck 60000 500 --bf16 --ranks 4
```

## Verification and Benchmark Evidence

Verified on 2026-12-31 (UTC) with canonical `seed/out/omc` (`v2.1.5`, SHA-256 `c1f4fa69d01fe842e166056d50d8f4935c71de604852ede6fdd806204bbb87c2`).

### Verification Scope

| Check | Scope Label | Result | Notes |
|---|---|---|---|
| Static x86-64 ELF purity (zero ROCm/HIP/RCCL/glibc) | `HOST_ONLY` | PASS | `file` + `readelf -d` confirm zero dynamic libs |
| CPU `f64` oracle vs central finite differences | `HOST_ONLY` | PASS | 24 spread parameters across all tensor blocks (`max_err < 1e-5`) |
| 8-GPU MI300X KFD sysfs discovery (`gfx942` filter, VRAM, XGMI links) | `HOST_ONLY` | PASS | Synthetic 8-GPU topology tree (filters CPU and non-`gfx942` nodes) |
| `OLLMCK03` & `.tok` negative controls (magic, CRC, trunc, trailing, OOB) | `HOST_ONLY` | PASS | All 6 invalid inputs rejected cleanly |
| GEMM `NN/NT/TN` `beta=0/1` non-64 + NaN guard (`BF16` & `FP32`) | `PHYSICAL` | PASS | 1x MI300X (`gpu_id=54554`, 304 CUs, 196,288 MiB) |
| Tiny-model full fwd+bwd vs CPU `f64` oracle (`FP32` & `BF16`) | `PHYSICAL` | PASS | `loss_gpu_e6=3585196 == loss_ref_e6=3585196` |
| Multi-rank DDP parity (`W=1` vs `W=2` vs `W=4` loopback + `W=2 GTT_HOST_RING`) | `PHYSICAL` | PASS | Bit-identical inter-rank weights, matches `W=1` across 3 Adam steps |
| Invalid GPU/rank refusal (`--gpus 2` on 1-GPU host, `--ranks 3` on `B=16`) | `PHYSICAL` | PASS | Clean non-zero exits |
| Multi-GPU physical scaling on an 8x MI300X box | `NOT_RUN` | BLOCKED_HARDWARE | Only a 1x MI300X VM is currently rented; code path ready for physical 8x validation |

### Physical 1x MI300X 117M Training Benchmark (Verified on 2026-12-31 UTC)

Workload: `base.ck` (`V=4096, T=384, D=768, H=12, F=3072, L=16, LV=24, B=16`, `P=116,712,192`, `6,144 tok/step`) on deterministic `synth4096.tok`. GPU power measured via `/sys/class/hwmon/hwmon1/power1_input` (`amdgpu` GPU PPT in microwatts at `0.2 s` cadence; GPU-only telemetry, not whole-system wall energy, not MLPerf).

| Configuration | Timed Steps | Step Time (ms) | AllReduce (ms) | Throughput (tok/s) | Active GPU PPT (W) | GPU Energy (J/step) | GPU Efficiency (tok/J) | 2.8 GB Save (ms) | Step-1 `loss_e6` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Prior `ollm-mi300x` (FP32 baseline) | 40 | 648.78 | 0.0 | 9,470 | 628.74 | 407.91 | 15.06 | 56,460 | 12078666 |
| `ollm-amd --fp32 --gpus 1` | 10 | 370.30 +/- 0.48 | 0.0 | 16,563 | 620.14 | 229.64 | 26.76 | 7,170 | 12144181 |
| `ollm-amd --bf16 --gpus 1` | 20 | 298.05 +/- 0.22 | 0.0 | 20,567 | 608.10 | 181.24 | 33.90 | 7,243 | 12144281 |
| `ollm-amd --bf16 --ranks 4` (4 queues on 1 GPU) | 10 | 248.30 +/- 1.34 | 1.0 | 24,692 | 579.65 | 143.93 | 42.69 | 7,129 | 12144281 |

Note: Step-1 `loss_e6` (`12144181` vs `12078666` prior baseline) differs slightly only because `synth4096.tok` in this verification run used a different SplitMix64 seed stream (`afe048b3...`); within the matched run, `FP32` (`12144181`), `BF16 W=1` (`12144281`), `BF16 W=2` (`12144281`), and `BF16 W=4` (`12144281`) match across precision and rank count.

### Mutation Self-Check (4 of 4 Killed, 100%)

1. `k_allreduce_rs` loop capped to rank 0 only (`s_cmp_lt_u32 s14, 1`): KILLED by `check_ddp_parity: FAIL` on physical MI300X.
2. `F32X2_TO_BF16X2` corrupted RTNE constant (`0x7fff` -> `0x7fff00`): KILLED by `check_gemm: FAIL` (`max_err_e6=1826073`) on physical MI300X.
3. `k_attn_fwd` dropped causal diagonal (`s_cmp_le_u32 s28, s2` -> `s_cmp_lt_u32 s28, s2`): KILLED by `check_model_oracle: FAIL` (`loss_gpu_e6=3575525` vs `3585196`) on physical MI300X.
4. `ckpt_io.om` disabled FNV-1a CRC mismatch check: KILLED by `test.sh` (`FAIL: accepted bad CRC`) on host.
