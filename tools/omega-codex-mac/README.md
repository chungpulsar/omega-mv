<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton -->
# Omega Desk

A Mac client for the existing Codex app server on Spark. The Apple Silicon
executable uses AppKit, Foundation and the system SSH client. The connection
uses the SSH host named `spark`, requires an already trusted host key and
runs `~/.local/bin/codex app-server proxy` there. That command connects to
the existing daemon. No additional network listener or separate login is needed.

## Use

Open **Recent conversations** to resume a Spark thread. **More** extends the list.
**Earlier** replaces the current page with older messages. **Latest** returns
to the current page. **Refresh** leaves the current chat and reloads the list.
To start a conversation, type an absolute Spark directory in the folder field
and choose **New chat**. Changing that field only affects the next new chat.
Type a prompt and press Return or **Send**. **Stop** targets only a turn started
here. A running turn from another client can be watched or left.

New chats request workspace-write with on-request approvals. Resuming uses
the existing server settings. The client declines unsupported interactive
requests, including approval requests. Use the full client for those tasks.
The transcript displays user and assistant text. Command and edit activity
appears in the status line. Attachments, interactive tools, rich diffs and
model selection are outside this version.

The client keeps a page of history, chat previews and new output in memory.
It writes no transcript files. Closing the window ends the connection and
does not cancel a remote turn. The Spark server controls history and retention.
On disconnect, reconnect and check the original thread before sending again.
There is no automatic retry of a prompt.

## Build and check

From this directory on Apple Silicon with the current qualified Omega
compiler, use a fresh output directory. Verify the compiler digest against
the canonical release before building. These commands create a test bundle.

```sh
app="$PWD/out/Omega Desk.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
exe="$app/Contents/MacOS/OmegaDesk"
omega-inspector scan client.om --strict --json
omc < client.om > "$exe" && chmod 755 "$exe"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
OMEGA_DESK_CHECK=local "$exe"
OMEGA_DESK_CHECK=list "$exe"
OMEGA_DESK_CHECK=read "$exe"
```

The local test runs without SSH and rejects a malformed server frame. The
list test connects to the daemon. The read test selects the first result
and expects a nonempty page of text. It uses a read-only metadata request
in place of resuming an existing conversation. It prints no thread content.

`OMEGA_DESK_CHECK=exchange "$exe"` exercises New chat and Send. It uses one
live model turn in a separate ephemeral read-only conversation, requests
a fixed reply, and checks the streamed event and final response. This consumes
model usage. Never run it as a background health check.
