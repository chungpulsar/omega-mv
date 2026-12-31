# Agent Client Protocol

`acp.om` lets a seeded Omega program work as an agent inside an editor. It speaks version 1 of the [Agent Client Protocol](https://agentclientprotocol.com): one JSON message per line on standard input and output.

It handles `initialize`, `session/new`, `session/prompt` and `session/cancel`, streams the reply, and can ask the person for permission before something leaves the computer. The program supplies three functions, described at the top of the file. `echo.om` is the smallest example.

Text reaches the program exactly as the person wrote it. A message with damaged JSON or UTF-8, an unpaired surrogate or a repeated key is refused before any of it is used. A message can be up to 1 MiB, with 64 levels and 4,096 keys open at once. Beyond that the reply is a parse error.

| Program | What it does in an editor |
| --- | --- |
| `oh-cli acp` in [open-humanity](../open-humanity/) | Asks peers about an error message |
| `open-intelligence acp` in [open-intelligence](https://github.com/drakestapleton/open-intelligence) | Continues a story with the local model |

## Ask peers for help from an editor

```sh
oh-cli acp RELAY_IP PORT KEY_FILE TOPIC [WAIT_SECONDS]
```

Add that command as a custom agent in your editor, then paste an error message. The agent asks before it sends anything. If you allow it, the relay receives a SHA-256 of the error and a SHA-256 of the topic, signed with the key in `KEY_FILE`. The error text stays on your computer. The key file is created on first use.

A peer can answer only if they have saved a fix for the same text under the same topic. If nobody answers in time (60 seconds unless you choose another value), send the same error again to keep waiting for the same request. An answer is another person's suggestion and nothing has checked it.

**Answers are not private.** The key that hides an answer is derived from the asker's public key, which the relay can see. Treat an answer as readable by the relay and by anyone who can watch the connection.

## Check it

From the repository root:

```sh
sh protocol/acp/gate.sh
sh protocol/open-humanity/acp-gate.sh
```

The first builds the echo agent and compares every byte of its replies. The second runs a real relay and helper on this computer. Both run on Arm Linux. macOS and x86 Linux are `NOT_RUN`.
