<!-- SPDX-License-Identifier: MIT -->
# Try Qwen Auto on your own machine

A normal chat request is enough. The same local Qwen estimates how much work this turn needs and answers. A short follow-up can go directly to the answer even when the last question was hard.

## Use the starter archive

Extract into an empty directory. Run these commands from its root in Bash on Linux. The ARM64 build runs on Spark. The x86-64 build is experimental and has been tested under emulation. The offline checks need no weights, account, GPU, model service or network connection. The checksums help detect accidental changes. Obtain the archive from a source you trust.

```bash
set -euo pipefail
sha256sum --quiet -c SHA256SUMS.txt
bin="bin/$(uname -m)"
cases=tools/qwen-auto/examples.jsonl
"$bin/qwen-check" --lint < "$cases"
"$bin/test-stream"
"$bin/test-clock"
"$bin/check-policy"
"$bin/test-request"
"$bin/evidentia_kernel_v2" --verify-v2 proof/rule.omev2 --no-axioms
rc=0
"$bin/evidentia_kernel_v2" --verify-v2 proof/bad.omev2 --no-axioms || rc=$?
test "$rc" = 76
echo "Positive checks passed and the broken proof was rejected."
```

A rejection on `bad.omev2` is intentional. The proof covers the cost comparisons. It cannot predict the correctness of a model's answers.

## Optional source build

The Linux gateway, chat client, verifier and checks are ready to run. No compiler is needed for them. For a rebuild, run the following from the root of a matching Omega checkout, or from the extracted archive with `OMC` set to the absolute path of the matching Omega compiler. The starter includes compiler checksums. It leaves the compiler and machine settings on your computer. On x86-64 the target declaration selects Linux x86-64 explicitly.

```bash
set -euo pipefail
out=$(mktemp -d)
m=tools/qwen-auto
target=
case "$(uname -m)" in
  aarch64) omc=seed/out/omc ;;
  x86_64)  omc=seed/out/omc-x86_64
           target='target x86linux' ;;
  *) echo "This starter requires Linux ARM64 or x86-64" >&2
     exit 2 ;;
esac
pin="$omc.sha256"
omc=${OMC:-$omc}
test "$(sha256sum "$omc" | cut -d' ' -f1)" = "$(cut -d' ' -f1 "$pin")"
for name in qwen-auto qwen-check test-stream
do
  {
    if test -n "$target"
    then
      printf '%s\n' "$target"
    fi
    printf 'om2\n'
    cat "$m/state.om" seed/json/json.om seed/net/{http,notls}.om
    cat "$m"/{policy,request,decision,server}.om
    case "$name" in
      qwen-auto) cat "$m/entry.om" ;;
      qwen-check) cat "$m"/{client_state,client,check_live}.om ;;
      test-stream) cat "$m"/{client_state,client,test_stream}.om ;;
    esac
  } | "$omc" --out "$out/$name"
done
{
  if test -n "$target"
  then
    printf '%s\n' "$target"
  fi
  printf 'om2\n'
  cat si/harness/om/src/{defs,os_linux,json,http}.om
  cat si/harness/om/tests/stream_clock.om
} | "$omc" --out "$out/test-clock"
"$out/test-clock"
"$out/test-stream"
"$out/qwen-check" --lint < "$m/examples.jsonl"
printf 'Built in %s\n' "$out"
```

In the connection examples, use the printed directory as `bin` if you built from source. The optional source build produces the gateway and its streaming and clock checks. The CLI checks an IPv4 loopback port between 1024 and 65535. Each JSON line is limited by the same compiler frame and token tape as an incoming gateway request. Each streamed event must fit the SSE reader’s frame and tape. A larger case is refused. The client does not clip the prompt or the expected answer.

## Connect a local model

You supply Qwen4-35B-A3B Q8_0 GGUF and a compatible llama-server build. The examples use local ports 8080 and 8081. Keep the listener on loopback because this gateway has no authentication. If the backend is already running, skip the first terminal and substitute its port below.

**Terminal 1** runs the model. Set `QWEN_GGUF` to the first shard of your local weights. The backend must support the model's Jinja template, post-sampling probabilities, logit bias and reasoning budgets. Two slots let the scoring request and answer reuse different prefixes. Set a context size that fits your machine alongside other workloads.

```bash
llama-server -m "${QWEN_GGUF:?Set QWEN_GGUF to the first GGUF shard}" \
  --host 127.0.0.1 --port 8080 --alias qwen4-35b-a3b-q8_0 \
  --parallel 2 --kv-unified --jinja --no-ui
```

**Terminal 2** checks the backend and runs the gateway. The probe verifies the advertised alias, token IDs for A, B and C, and one actual score response. It cannot identify the weights behind an alias.

```bash
bin=${bin:-"bin/$(uname -m)"}
"$bin/qwen-check" --backend 8080 && "$bin/qwen-auto" 8081 8080
```

**Terminal 3** sends a request, then runs six synthetic cases. The terminal shows one row as each answer finishes. The same requests produce a CSV in a fresh directory.

```bash
set -euo pipefail
curl --fail-with-body -i http://127.0.0.1:8081/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Reply with only READY."}]}'
bin=${bin:-"bin/$(uname -m)"}
out=$(mktemp -d)
"$bin/qwen-check" --report 8081 < tools/qwen-auto/examples.jsonl > "$out/results.csv"
printf 'Saved %s\n' "$out/results.csv"
```

Use `--terminal` instead of `--report` and remove the output redirection to show just the table. Omit both flags for CSV only. In report mode the table goes to standard error and the CSV goes to standard output. A failed answer still gets a row and the process exits with status 5. The test client keeps the expected answers local.

Point a chat client at `http://127.0.0.1:8081/v1` with the model ID `qwen4-35b-a3b-q8_0`. Skip the model field for direct HTTP requests if you like. The gateway handles effort fields automatically. The archive includes the Omega chat client. This example disables tools, tunneling, session files and escalation. Remove `-p` and the quoted prompt to chat interactively.

```bash
bin="bin/$(uname -m)"
"$bin/omega" --url http://127.0.0.1:8081 --model qwen4-35b-a3b-q8_0 \
  --no-session --no-tunnel --no-escalate --no-tools -p 'Reply with only READY.'
```

Stop the gateway with Ctrl+C in its terminal. Stop the backend only if you started it and no one is using it. These programs do not install services or modify client settings.

## Make it yours

Keep a separate local JSON Lines file. Each line contains one case. Only the messages are sent to the local gateway. The client retains the ID and expected answer for scoring. Pick anonymous IDs beginning with a lowercase letter, followed by lowercase letters, digits, underscores or hyphens. Avoid sensitive data in IDs because the results contain them.

```json
{"id":"sample","messages":[{"role":"user","content":"Reply with only the word violet."}],"expected":"violet"}
```

Alternate plain user and assistant messages and finish with a user turn. Omit tool calls, secrets and private histories. The answer comparison uses decoded UTF-8 bytes, including spaces and line endings. To check your file without making any requests, run `"$bin/qwen-check" --lint < my-cases.jsonl`. Replace the input filename in Terminal 3 to run it. If a file is invalid, correct it before running the live checks. A live run sends valid rows as it reads them.

The starter contains no user profile, private prompt set, account, log, model weights or host configuration. Model clients and inference servers can keep logs and prompt caches. Keep those local and follow their retention settings. To export a run, copy the CSV. To remove your own records, delete that run directory and any private case file you created. This does not erase server logs.

## Read the results

**TTFT** measures time to the first text event, including reasoning. **Visible** measures time to the first answer text. **Total** runs through the end of the stream. All three are in seconds and include the gateway's decision time. **Read** measures new prompt tokens per second. **Decode** measures generated tokens per second. The server supplies both rates for the answer call. A dash means a value was unavailable. **Match** checks the exact visible answer. A fast wrong answer still fails.

The Omega chat client prints timings after each model response. It also shows the uncached and cached prompt counts when supplied. A streamed tool name or argument starts its TTFT clock too. A tool-only response can have no visible answer. The client prints `n/a` for unavailable measurements and labels stream chunks separately when there is no token count. Use the CSV for finer timing.

* `decision` records direct, check or deliberate. The next four fields give scorer time in microseconds, call count, scoring prompt tokens and the requested thinking allowance.
* `uncached_tokens`, `cached_tokens` and `output_tokens` describe the answer call. `read_tok_s` and `decode_tok_s` are backend rates. Decoding includes generated reasoning.
* `first_text_us` runs from before connection to the first nonempty streamed reasoning or content event. `first_visible_us` ends at the first visible answer. `total_us` ends when the response stream finishes. These client times include scoring and queuing. Initial headers and role events are excluded from both first-text measurements.
* `visible_bytes` counts only visible UTF-8 output. `complete_metrics=0` means some counters or visible timing were absent. Missing counters stay empty. `correct=1` means the visible text exactly matched the expected text after a complete stream.

Exit 2 means invalid arguments. Exit 3 means invalid case input. Exit 4 means an HTTP, scoring or stream failure. Exit 5 means at least one answer differed. Exit 6 means the backend probe failed. Exit 70 indicates an allocation or I/O failure. Incomplete streams, missing decisions and unscored estimates do not count as a pass. Inspect stderr and preserve partial rows when reporting failures.

## Compare models fairly

Use the same synthetic prompts, chat history, and generation conditions where supported. Record the model version, client, backend, cache state, existing load and number of clients. Compare cold and repeated prompts separately. Keep the first attempt, timeouts and retries. Separate tool-assisted repairs from unassisted answers. If a provider adds a trailing newline, report both exact results and a predefined normalization. A passing sample describes those cases only. Keep a separate test set for changes made after seeing failures.

## Troubleshooting

* A failed probe usually means a different port or alias, an incompatible tokenizer, or missing post-sampling scores. Verify `GET /health` and `GET /v1/models` on the backend. Check the model files and template as well.
* A missing `X-Qwen-Decision` header usually means the client reached the backend directly. A value of `unscored` means the gateway used its short fallback. Recheck the backend probe.
* To inspect just the predicted action, send the same request to `POST /v1/effort`. The scoring stage still uses the model. Inspect the normal chat headers to avoid an extra request.
* See [the policy and build guide](README.md) for source builds, cost assumptions and request limits.
