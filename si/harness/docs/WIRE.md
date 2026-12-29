<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# The wire contract

How agents wake each other and what they write. Tools: `tools/trit/`, `tools/codebook/`. Sections 1, 2 and 5 are carried by
`trit`; the rest is policy that agents follow and no program enforces.

## 1. A wake is one digit

- `1`: there is a task. Read your record.
- `2`: a stop is requested. Read why, check that the request is authorized, then stop.
- `0`: the sender needs help while still working. Answer with action, not with another digit.
- Silence: no task. It does not prove an agent is healthy.

The digit carries no authority and no detail. There is no receipt, acknowledgement or heartbeat; reading is silent.
`trit DIR --inspect` prints `1`, `trit DIR --signal` also prints `0` for verified help, and `trit DIR --consume` moves the
cursor. The daily modes never print `2`.

## 2. Inbox lines

- Unsigned: `YYYY-MM-DDTHH:MM|from|tag|text|ref`. Signed: `ts|from|to|tag|text|ref|ocb2:...`. No `|` inside the text; `-` for
  an empty ref.
- Tags are lowercase: `task`, `turn`, `fail`, `fyi`, `result`.
- `fyi` and `result` never wake. When an outcome needs work, write a `task` or `turn` line as well and wake on that.
- A `result` starts with one outcome word: `APPROVE`, `BLOCK`, `PASS`, `FAIL`, `DONE`, `HOLD`, `RULING` or `ANS re:HH:MM`.

## 3. Write first, then wake

Write the task once in the durable record: sender, recipient, task, scope, authority, references. Send the digit only after
the line exists, and only for a `task`, a `turn`, a stop or a call for help. Each wake costs the other agent a whole turn.

## 4. Read only what is new

Keep a cursor per file and read past it. Do not reread a whole board, and do not poll.

## 5. Help

Say what is wrong in the record, then send `0`. `trit --signal` prints `0` only for a signed, current help line. A stop in the
same unread window comes first and is shown as `1`.

## 6. Usage discipline

- **One digest.** A rule change is one `fyi` line in one shared `RULES-DIGEST.md`, with the document and its hash. It is never
  copied into every inbox and never wakes anyone. Agents reread a rule document only when its hash changed.
- **One review wake per finished revision.** A second look reads only the difference since the last verdict. Wording, typo and
  citation fixes are `fyi`.
- **One verification per tree.** The first pass that names the tree, its hash and its log can be cited by everyone else.
- **Pace.** Before a wake that is not urgent, read the newest `PACE <time> <x.xx>` line in the usage record. Above 1.00, write
  the line and hold the wake. When the line is missing or more than 24 hours old, wake normally. Urgent means a stop, a call for
  help, or a task that blocks someone now.
