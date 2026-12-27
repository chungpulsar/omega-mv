<!-- SPDX-License-Identifier: MIT -->
# Automatic reasoning for Qwen

Start with [the portable starter](START.md) for a Linux build, a backend check, editable synthetic cases and timing measurements. [Generate fresh synthetic exercises](NEON.md) describes an optional AGY Neon workflow.

Send a normal chat request. Qwen estimates its own need for extra work, then the same local Qwen answers. This program runs on loopback and has no remote model, prompt database, filesystem tool or model weights. It scores effort using one generated token and can spend one more token choosing a method. The backend and your client can have their own logging and session policies.

## Serve a model

[See a terminal run on Spark](../../README.md#4-serve-a-model) and the [two timing captures, proof replay and controls](../../docs/evidence/qwen-auto-210-20261227/README.md). The examples include queue time under concurrent load.

Use the [three-terminal setup](START.md#connect-a-local-model). Once the gateway is up, run the following from the extracted starter directory. In a source checkout, set `bin` to the directory printed by the [source build](START.md#optional-source-build).

```bash
bin=${bin:-"bin/$(uname -m)"}
"$bin/qwen-check" --terminal 8081 < tools/qwen-auto/examples.jsonl
```

Each row shows Qwen's decision, time to first text, time to the first visible answer, prompt and decode rates, total time and exact answer match. [Save the same measurements as CSV](START.md#read-the-results) with `--report`. No effort selection is required.

## Build just the gateway

Use a native Linux AArch64 build of the compiler pinned by `si/release/CURRENT.tsv` and `seed/out/omc.sha256`. Run the following commands from the repository root in Bash. Use a fresh output directory for each run. The example assumes a Qwen4-35B-A3B Q8_0 llama-server listening on loopback on port 8080 with alias `qwen4-35b-a3b-q8_0`, a Jinja chat template, support for reasoning budgets, and post-sampling probabilities. The A, B and C token IDs must be 32, 33 and 34 in that order. Check them with the backend tokenizer after changing weights.

```bash
set -eo pipefail
out=$(mktemp -d)
sha256sum -c seed/out/omc.sha256
omc=$PWD/seed/out/omc
{
  printf 'om2\n'
  cat tools/qwen-auto/state.om seed/json/json.om seed/net/{http,notls}.om
  cat tools/qwen-auto/{policy,request,decision,server,entry}.om
} | "$omc" --out "$out/auto"
"$out/auto" 8081 8080
```

The first port is the gateway, the second is the answer server. Both are IPv4 loopback only. Use trusted local clients. Leave remote access and authentication to a separate deployment. Start a fresh shell to send a request.

```bash
curl --fail-with-body -i http://127.0.0.1:8081/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Give a simple example of a loop invariant."}]}'
```

The gateway supports streaming, tools and images supported by the answer server. It forwards GET `/health` and `/v1/models`. POST the same body to `/v1/effort` to see just the estimate. Reading the response headers on a chat call costs no extra request.

* `X-Qwen-Decision` identifies the action. `unscored` means the estimator failed or provided unusable scores. The answer uses the short reasoning policy in that case.
* `X-Qwen-{Direct,Check,Deliberate}-PPM` report the three score weights in millionths. Rounding can change their sum slightly. These are relative scores for the three labels, never measured chances of being correct.
* `X-Qwen-Decision-Us` measures the whole scoring stage including queue time. `X-Qwen-Decision-Tokens` counts scoring prompt tokens across successful estimates. `X-Qwen-Decision-Calls` counts attempts. Each successful estimate generates one token. Chat usage counts only the answer call.
* `X-Qwen-Method-Hint` is 0 for natural behavior, 1 for systematic computation or 2 for a concise coding check. When the second estimate succeeds, `X-Qwen-{Natural,Compute,Program}-PPM` reports its scores.
* `X-Qwen-Reasoning-Budget` reports the requested thinking allowance. The backend can finish early. Template delimiters, tool calls, visible text and other generation overhead also occupy the completion window.

A client that sends legacy effort fields still gets automatic reasoning. This endpoint takes ownership of those settings. Other request options and the complete message history go to the solver. Use the backend's own port for manual control. The gateway closes the connection after one response.

## Decision rule

The scoring prompt asks Qwen to classify this turn as a direct answer, a short check or substantial reasoning. On a follow-up it marks the previous user request as context and asks Qwen to judge the current one. The solver still sees the whole conversation. On a tool turn the estimate uses the initiating user request and the latest tool or assistant response. If there is no user turn it sees an excerpt of the message array. For long inputs it reads the beginning and end of each excerpt, with a window that grows logarithmically. URLs in multimodal input are replaced by a marker in the estimate. This can miss difficulty hidden in an image, system instructions, or the middle of a document. The solver gets the originals.

The estimator uses temperature one, equal positive logit biases and the three post-sampling scores. It checks the labels and total mass, and ignores which token was sampled. Write the nonnegative weights as `a, b, c` in order of increasing effort. A step too little work costs three units and a step too much costs one. This is an explicit preference for avoiding underthinking. For possible actions 0, 1 and 2, the weighted losses are

```text
L0 = 3b + 6c
L1 = a + 3c
L2 = 2a + b
```

Adjacent differences are `a − 3(b+c)` and `a+b − 3c`. The second is at least as large as the first. Choose the first nonnegative difference, or the last action when both are negative. Ties favor less work. For nonnegative weights with positive total S, the following table gives the equivalent comparisons.

| Condition in order | Behavior |
|---|---|
| 4a ≥ 3S | Answer directly, with thinking off. |
| Otherwise 4c ≤ S | Allow up to 512 reasoning tokens. |
| Otherwise | Allow up to 2048 reasoning tokens. |

A second estimate can suggest a method. It applies to a single user message or a conversation of alternating user and assistant text ending with a user request. A client policy, declared tools, a function list or a tool history precludes this added message.

Qwen asks which method to use when it has time to think and either reasoning class has the unique largest weight. A tie for first place skips this step. With a unit cost for guessing the wrong class, the losses are `b+c`, `a+c` and `a+b`. A larger weight lowers the corresponding loss by exactly the same amount. The `Eff.directCheck` gap identity below applies with the common term and the two weights being compared. The grid test recomputes all three losses separately.

The most likely class and the cheapest allowance can differ. A routine check may be most likely while the cost of underestimating a difficult task justifies extra time. In that case Qwen still gets to choose its method. The second estimate leaves the allowance unchanged.

For this estimate let `p, x, y` denote Qwen's scores for natural behavior, systematic calculation and code. Omitting a useful hint costs one unit. Adding an inappropriate one costs another three units. The possible losses are

```text
natural     x + y
calculation 3(p+y) + y
programming 3(p+x) + x
```

A hint wins if its own weight exceeds three times the sum of the other two. Both cannot win at once. On a tie or an unusable method estimate the gateway adds nothing. For calculation compare `x` and `3(p+y)` with the common addend `y`. For code compare `y` and `3(p+x)` with common addend `x`. These are substitutions into the same natural-number gap identity used for the effort comparison.

Both thinking actions use the model's low setting and an explicit budget. With an explicit positive completion limit the requested allowance is at most half of it, rounded down. If that half leaves at most two tokens, the gateway answers directly to avoid spending the reply on a closing marker and separator. These defaults are deployment choices. The cost proof gives no guarantee that a particular token allowance suffices, the scores are calibrated or the resulting answer is correct.

## Reproduce the checks

```bash
{ printf 'om2\n'; cat tools/qwen-auto/{state,check,policy}.om; } | "$omc" --out "$out/check"
"$out/check"
rc=0
"$out/check" --negative || rc=$?
test "$rc" = 16
{
  printf 'om2\n'
  cat tools/qwen-auto/{state,fixture}.om seed/json/json.om
  cat tools/qwen-auto/{policy,request,decision,test_request}.om
} | "$omc" --out "$out/test_request"
"$out/test_request"
rc=0
"$out/test_request" --negative || rc=$?
test "$rc" = 28
```

The grid check compares the selected losses with all three possible losses for each policy on a one-per-thousand grid, including ties. It also checks each decision threshold at every millionth for every accepted total. The first negative run forces a direct answer. The second forces thinking into a one-token completion. The request test uses local JSON fixtures and makes no network calls.

With native Evidentia tools on PATH, replay the gap identities with induction and arithmetic from this tree.

```bash
spec=proofs/evidentia/specs/native
evidentia_store author "$spec/induction.evp" "$out/induction"
evidentia_store author "$spec/arithmetic.evp" "$out/arithmetic" "$out/induction"
evidentia_store author tools/qwen-auto/optimal.evp "$out/rule.omev2" "$out/arithmetic"
evidentia_kernel_v2 --verify-v2 "$out/rule.omev2" --no-axioms
```

As a failing control, change the gap `k` on the right of `Eff.directCheck` to `(Nat.succ k)` in a temporary copy, author it with the same dependencies and require the kernel to reject it.

`optimal.evp` gives explicit natural-number gaps between costs for each branch. Substitute `v=3c, x=3b, y=b, u=v+x, w=a+y`. Each branch comparison supplies a natural gap `k`. The proof covers those algebraic identities. The correspondence between the inequalities, program and score parser is separately checked by executable tests.

## Operational limits

The HTTP reader uses the pinned host compiler's 4 MiB frame less 64 bytes for spills. A separate frame holds the JSON token tape. Very large requests can hit either bound before filling the model's context. The backend owns the context window. Requests occupy child processes until their connections finish. The estimator asks the backend to reuse matching prompt prefixes. One inference slot may lose the previous answer prefix to the estimate. Two slots can keep separate prefixes for the estimate and the answer, but parallel requests can still evict them. A shared context is a single token pool. Concurrent workloads can substantially increase latency. The gateway itself does no compiling or validation of generated code. Use a sandbox and a compiler-aware client for code changes.
