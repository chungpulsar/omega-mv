<!-- SPDX-License-Identifier: MIT -->
# Qwen Auto on a shared Spark

**Verified on 2026-12-27 (UTC)** · [Terminal output](terminal.txt) · [Raw measurements](results.csv) · [Run record](capture.834f2ccb66e88b44a775ef27b8c1809ec4a6b7c6563dcfb6605175257eb08c8c.json)

Both runs of the six [synthetic cases](../../../tools/qwen-auto/examples.jsonl) passed exact visible-answer comparison. This measures a local chat service on shared hardware. The sample is too small to establish general model parity or expected speed on another machine.

## What a person waited for

| Metric | Run 1 median | Run 2 median |
|---|---:|---:|
| Time to first text | 16.797 s | 2.866 s |
| Time to first visible answer text | 18.069 s | 10.195 s |
| Total through end of stream | 18.870 s | 10.326 s |
| Decision time including its queue | 14.297 s | 1.609 s |
| Prompt read rate on new tokens | 79.21 tok/s | 310.46 tok/s |
| Decode rate on generated tokens | 10.04 tok/s | 33.42 tok/s |

Each median uses its own column in a six-request run. Times start before connecting and end at the specified event. TTFT includes time spent choosing effort. Role-only events do not count. The two server rates cover the answer call. They exclude the separate scoring calls. Decode includes reasoning. Some answers took only a few tokens, so a rate from a single row is particularly noisy. The terminal truncates seconds to milliseconds and rates to two decimal places. The medians are rounded from the CSV.

The service had two slots sharing a context pool. Other chat requests and an audio/video worker were active. The cache was in use. These are client timings on a running server. Startup is excluded. Workload changes across runs prevent a controlled speedup comparison.

* **Run 1** · [Terminal](first/terminal.txt) · [CSV](first/results.csv) · [Run record](first/capture.4b4a150efd529f863cf9f820cb5e3d2a225d8578f32eb2c4415fb7f16f2ceaf6.json). Exact answers **PASS**. The driver allocation check **FAIL** coincided with an additional model loading. The [two warnings](first/driver.txt) do not identify the requesting process. The OS memory kill counter stayed unchanged. `XID_DELTA=0`.
* **Run 2** · [Terminal](terminal.txt) · [CSV](results.csv) · [Run record](capture.834f2ccb66e88b44a775ef27b8c1809ec4a6b7c6563dcfb6605175257eb08c8c.json). Exact answers **PASS**. A second model was resident. The server reported a model size of 59982224896 bytes for `qwen4-35b-a3b-q8_0`. It generated 260 tokens across six answer calls. `FULL_WORKLOAD_GPU_PASS, workload_kind=transformer, tensor_bytes=59982224896, XID_DELTA=0` for these six requests only. No new driver allocation warnings or OS memory kills. The first request still waited over a minute before any generated text. The queue is included in its decision time.

Both runs used Omega 2.1.0 to build the gateway and test client. The weights ran in llama.cpp. These rates describe the service with those weights and that backend. They do not measure native Omega GPU kernels.

## Reproduce the measurement

Use a Linux AArch64 checkout at `fcd0767e870359467c5930677bead4c96e59c007`, based on the private 2.1.0 build `aed435899594e8b9fef88aec5f2363919e5927f1`. The [input digests](inputs.sha256) and [artifact digests](artifacts.sha256) identify the code, binaries, proof and weights. The loaded model is labeled `unsloth/Qwen4-35B-A3B-GGUF` at `3260a77d6f04ad2a5b227b1915b6a1d148140fad`, Q8_0 and the F16 projection. The tokenizer and quantization must match the model. The measured target was NVIDIA GB10 with driver 580.173.02 on Linux aarch64. The server reports build `b0-unknown`, so use the executable digest for its identity.

From the repository root, check the input files and follow the [source build](../../../tools/qwen-auto/START.md#optional-source-build). Use the printed binary directory in each terminal. Set `QWEN_GGUF` to the first shard and `QWEN_MMPROJ` to the projection file. Choose ports free on your own loopback interface.

```bash
sha256sum -c docs/evidence/qwen-auto-210-20261227/inputs.sha256
llama-server -m "$QWEN_GGUF" --mmproj "$QWEN_MMPROJ" \
  --host 127.0.0.1 --port 8080 --alias qwen4-35b-a3b-q8_0 \
  --parallel 2 --kv-unified --no-cache-idle-slots --slot-prompt-similarity 0.05 \
  --ctx-size 65536 --flash-attn on --jinja --reasoning-effort low \
  --no-ui --no-slots --no-context-shift --fit off --no-warmup --no-repack \
  --batch-size 1024 --ubatch-size 256 --cache-ram 0 --load-mode mmap --lazy-mode on
```

In a second terminal, check the tokenizer, scoring support and alias before starting the gateway.

```bash
"$bin/qwen-check" --backend 8080 && "$bin/qwen-auto" 8081 8080
```

In a third terminal, run the questions once. Standard error shows the table, standard output saves the underlying measurements. The gateway receives only the chat messages. Test IDs and expected answers stay with the client.

```bash
run=$(mktemp -d)
"$bin/qwen-check" --report 8081 < tools/qwen-auto/examples.jsonl > "$run/results.csv"
```

Each run record gives UTC times and return codes. Repeating the commands generates new observations. Cache hits, work in progress and generated token counts can change.

## What the proof covers

[Policy and replay instructions](../../../tools/qwen-auto/README.md#reproduce-the-checks) · [Native check output](checks.txt)

Qwen supplies relative scores for answering directly, checking and reasoning longer. The selector assigns a cost of three for each step of underthinking and one for each step of excess reasoning. The [Evidentia source](../../../tools/qwen-auto/optimal.evp) proves the cost differences in natural numbers for that choice of losses. The proof does not establish that these weights are ideal, that Qwen's estimates are calibrated or that its answers are correct.

Native OMEV02 replay with `--no-axioms` accepted the artifact. A second local verifier accepted the same bytes. Both rejected the altered gap with exit 76. Independent executable checks exercised the policy grid, decision boundaries, request construction and split stream events. A mutation that counted an empty role event as the first token failed the [clock test](../../../si/harness/om/tests/stream_clock.om) with exit 61. The ordinary client suite passed all 22 groups.

The Linux x86-64 checks ran under QEMU. Native x86-64 performance, macOS and other GPUs were **NOT_RUN** for this workload.
