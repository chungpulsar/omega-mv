<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# `omkeep`: keep and run local models (pure seeded Omega)

An Ollama-compatible local model server. The server is [`apps/om-route`](../om-route/) (its `/api`
routes); `omkeep.om` here is the command line. Models run on `omega-engine` (`om/gpu/engine/`).
Original code; no Ollama source used.

## Build and run

```sh
seed/out/omc < apps/om-route/om_route.om > om_route && chmod +x om_route
seed/out/omc < apps/omkeep/omkeep.om > omkeep && chmod +x omkeep
sh om/gpu/engine/build.sh build/engine          # omega-engine
# edit apps/omkeep/models.tsv (absolute paths to engine and model folders), then:
./om_route models.tsv 11434                     # loads nothing until the first request

./omkeep list
./omkeep run qwen3.5-2b "Name one color."
./omkeep ps
./omkeep stop qwen3.5-2b
```

## API

`GET /api/tags`, `GET /api/ps`, `GET /api/version`, `POST /api/generate`, `POST /api/chat`.
Streaming (NDJSON) is the default; `"stream": false` returns one object. `options.num_predict`
(default 512). `keep_alive`: seconds, `"5m"`, `"1h"`, `0` (unload now), negative (stay loaded).
Without it the model unloads after `idle_unload_s` from the table. The OpenAI and Anthropic routes
of `om-route` reach the same models (OpenAI checked here).

A request for a model that is not loaded waits while it loads (up to 10 minutes). Only one GPU
model that this server started is loaded at a time.

## Model families (checked on DGX Spark GB10, 2026-12-29, `omega-engine` built from this tree)

| `model_type` | Loads | Tried |
|---|---|---|
| `qwen2` | yes | Qwen2.5-Coder 1.5B and 7B, DeepHat V1 7B |
| `qwen3` | yes | Qwen3 4B, two Cascade 8B checkpoints |
| `qwen3_5` (includes 3.8) | yes | Qwen3.5 2B, 4B, 9B; Qwen3.8 27B FP8 |
| `qwen4_moe` | yes | Qwen4 35B-A3B FP8 |
| `dory2` (NVFP4) | no | tokenizer.json fails to load |
| `muse_glimmer` (NVFP4) | no | tokenizer.json fails to load |
| Muse and Qwen4 GGUF folders | no | no config.json |

## Not there yet

`/api/pull`, `/api/show`, `/api/create`, `/api/embed`, images, tools, sampling options, timestamps and
durations in replies, token counts on streamed replies, automatic discovery of model folders, and
prefix caching (every request re-reads its whole prompt). Eight client connections at once; more get
HTTP 503. Request bodies over about 60 KB are cut off. If the server is killed, a model it started
stays loaded.
