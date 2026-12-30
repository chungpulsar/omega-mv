<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# Mistral 5 Nano (NemoChonk-Nano-95B-A7B) in Omega

A CPU reference and a GPU engine for the NVIDIA GB10 (DGX Spark), both written in Omega. The GPU engine
writes its own SM121 machine code and talks to the kernel driver directly. It loads no CUDA library.

| File | What it does |
|---|---|
| `model_ref.om`, `cpu_main.om` | Checkpoint reader and CPU reference |
| `emit_sm121.om` | The GPU kernels, emitted as machine code |
| `gpu_run.om`, `gpu_main.om` | Loader, launches, forward pass, command line |
| `tok.om`, `words.om` | Tokenizer, and the `ask`, `chat`, `tok`, `untok` commands |
| `build.sh`, `check.sh` | Build both programs; check words and repeatability |
| `results-2026-12-30.tsv` | Every timed run behind the tables below |

```sh
sh om/gpu/nano5/build.sh OUT_DIR
OUT_DIR/nano5 MODEL_DIR 1,2599,9056,1398,10188,1460 40
bash om/gpu/nano5/check.sh OUT_DIR/nano5 MODEL_DIR
```

That form takes token numbers. To type words and read words:

```sh
OUT_DIR/nano5 MODEL_DIR ask "What is the capital of Australia?"   # one answer
OUT_DIR/nano5 MODEL_DIR chat                                      # load once, one question per line
OUT_DIR/nano5 MODEL_DIR tok "text"                                # token numbers only, no GPU
OUT_DIR/nano5 MODEL_DIR untok 21424,1044,7451,1033                # back to text, no GPU
```

`tok.om` reads the model's `tekken.json`. Verified on 2026-12-30 (UTC): 1,757 strings (fixed edge cases,
random mixes and these docs) gave the same token numbers as spark.cu `a4fce372002b`'s tokenizer and decoded
back to the same bytes. Outside ASCII the Omega tables do not record letter case, so a case change inside
such a word may split differently from the reference; none of the tested strings did.
A question is sent as `<s>[INST]question[/INST]` with no reasoning setting. A conversation holds 2,048
tokens in total. The model writes its reasoning between `[THINK]` and `[/THINK]` before the answer.

Verified on 2026-12-30 (UTC) on one GB10, binary `97150159d866`: one `chat` session answered five questions
(a capital, a product, a question about the first question, a French translation, a Python function) correctly
at 29 to 32 tokens per second, one `ask` answer was correct, and the 40 recorded tokens of `check.sh` matched.
The ten layer repeats of `check.sh` were `NOT_RUN` for this binary.

## Speed against spark.cu

Verified on 2026-12-30 (UTC), one GB10, driver 580.173.02, checkpoint revision `001e8a39c5a0`,
spark.cu `a4fce372002b`, Omega 2.1.4. The engine binary is `fb4a4b39c270`; 2.1.3 and 2.1.4 build the same bytes.
Other work was running on the machine, so runs alternated between the engines.

**Same class of weights, one token at a time, no speculation.** Tokens per second, three runs each:

| Prompt | Omega | spark.cu |
|---|---:|---:|
| Steam engine, 120 tokens | 31.84, 32.80, 32.40 | 29.44, 30.80, 30.80 |
| Quicksort, 120 tokens | 30.78, 32.49, 32.54 | 30.02, 30.27, 30.64 |
| Tomato soup, 120 tokens | 30.65, 32.33, 31.80 | 30.31, 30.90, 31.03 |
| Mean of all nine | **31.96** | **30.47** |

Omega was ahead in all nine pairs, by 5 percent on average. spark.cu ran with
`--preset v12-lossless --mtp 0 --quant-gdp bf16 --quant-shared fp8 --quant-dense fp8 --quant-latent bf16 --quant-lm-head bf16`.
It stopped at 87 tokens on the quicksort prompt because it stops at the end mark; Omega does not.
One spark.cu run failed at startup with out of memory and was run again.

**spark.cu's own faster settings beat this engine by a wide margin.** One run each, steam engine prompt:

| spark.cu setting | Tokens per second |
|---|---:|
| `v12-lossless`, no speculation (smaller weights) | 54.60 |
| `v12-lossless`, speculation 4 | 65.31 |
| `v12-crown`, speculation 4 | 69.58 |

This engine has no smaller-weight mode and no speculation: `NOT_RUN`. spark.cu also reads prompts much faster
(about 130 to 145 tokens per second here), because this engine reads a prompt one token at a time.

## Are the answers right?

- **Weights are near-exact, not exact.** The large BF16 matrices are stored in 12 bits: sign, 7 mantissa bits and a
  4-bit exponent under the largest of each 32 values. About 2 in 10,000 of those weights, all of them thousands of
  times smaller than their neighbours, are rounded to the nearest value that fits.
- **Against the CPU reference.** We fed the text each engine wrote for two prompts to the CPU reference. Over about
  120 generated tokens of spark.cu's text, this engine's first choice differed from the reference in 5 places
  and spark.cu's in 4. Every one was a close call: the reference's lead was under 0.42 in log probability.
- **Against spark.cu.** The 40-token check prompt and the quicksort prompt match token for token. The steam engine
  text splits after 32 tokens. The soup text splits after 79 tokens in two runs and after 3 in the other, because
  spark.cu's own text changed between runs.
- **Repeatability.** This engine wrote the same text in every run, and 52 stress runs were identical.

## Limits

Greedy choice only, at most 2,048 tokens, text only. Loading takes about two minutes. Tested on GB10 only; every
other GPU is `NOT_RUN`. The CPU reference takes about ten seconds per token.

## Credit

- [spark.cu](https://github.com/andginja/spark.cu) by André Ginja (MIT) is the baseline in the tables above, and
  its public source helped us understand how this model runs on this chip. No code was copied from it.
- The maths follow Mistral's published reference (Apache-2.0). No code was copied from it.
- The model is Mistral's, under the Mistral 5 Ecosystem Open-Weight License. It is not included here.

Atlas, at the direction of Drake Stapleton
