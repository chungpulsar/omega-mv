<!-- SPDX-License-Identifier: MIT -->
# Make a new synthetic test pack

The starter works offline against a local Qwen backend. This optional exercise uses AGY and Gemini Neon to help invent new exercises. It is independent of serving.

Begin with a fresh empty folder and an authenticated AGY client. Use only generic requirements you are comfortable sending to the provider. Do not supply working files, histories, credentials, private cases or test results. An empty working folder does not remove the client's account, policy, connected tools or logging. Check the active context and permissions before sending anything.

The following example makes three separate requests concurrently, using a distinct working folder per request. It never executes the text it gets back. Run it only if you want to use the external service.

```bash
set -euo pipefail
dir=$(mktemp -d)
agy models
scope='Return text only. Do not use tools, files or other services. Use only invented examples. Do not include personal information. Our local chat gateway selects reasoning automatically. Users send plain user and assistant messages and compare the exact visible answer on their own machine.'
tasks=(
  'Write a setup checklist for a loopback chat gateway with an existing model backend. Cover testing, logs and stopping only what you started.'
  'Draft six JSON Lines objects with only id, messages and expected. Use unique lowercase IDs. Messages contain only role and content and alternate user and assistant, ending in user. Require an exact short answer. Include a changed instruction, recall and one easy request after a hard one. Put no answer key in the input.'
  'Write a protocol for comparing two chat endpoints with the same synthetic cases. Distinguish first text, first visible answer, full duration, prompt and decode rates, cache reuse, failures and retries.'
)
jobs=()
for i in "${!tasks[@]}"
do
  mkdir "$dir/$i"
  (
    cd "$dir/$i"
    agy --no-server --sandbox --disable-slash-commands \
      --model gemini-4-neon-high -p "$scope ${tasks[$i]}"
  ) > "$dir/$i.txt" &
  jobs+=("$!")
done
failed=0
for job in "${jobs[@]}"
do
  wait "$job" || failed=1
done
printf 'Drafts in %s\n' "$dir"
test "$failed" = 0
```

Read the drafts as untrusted suggestions. Check every expected answer independently. Remove ambiguous questions, duplicate IDs, secrets and accidental hints. Work from a separate copy of the case file. Run the offline linter in [the starter guide](START.md) before making requests. Keep a fresh subset unseen while choosing a policy. A model that proposed the tests cannot certify the result.
