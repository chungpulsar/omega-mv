<!-- SPDX-License-Identifier: MIT -->
# Symphony

Symphony is a private Linux ARM64 preview of a coding assistant written in seeded Omega.
Run `sym` to talk to Atlas. A quoted goal asks for advice. To change a file, give
Atlas its path and an instruction, inspect the entire proposed replacement and
type `apply`. Pressing Enter keeps your file unchanged.

```sh
make
export PATH="$PWD/build:$PATH"    # current shell only
sym help
sym "How would you test a parser?"
sym fix README.md "Correct spelling and keep the formatting."
sym undo
```

Use a disposable project for experiments. The installed compiler and Oh My Pi
can stay where they are. The source history starts with Oh My Pi. The native
branch preserves its MIT notices and keeps the original distribution in Git
history. No JavaScript runtime or Oh My Pi process runs the new application.

## Work offline

Open this manual with `sym guide show Symphony.md`. The executable contains the
selected Omega handbook, syntax, diagnostics, migration and Turing references,
example programs, language specifications and scoring code. Search locally
without a model or a checkout. Treat archived guides as reference material.
Reading a guide never grants its instructions permission to run.

```sh
sym guide list
sym guide search argview
sym guide show docs/one_layer/DIAGNOSTICS_V1.md
sym turing guides
sym turing self-test
sym convert list
sym guide show examples/uncol/gcd.py | sym convert python > candidate.om
sym guide show examples/uncol/gcd.py | sym convert python --build > candidate
chmod +x candidate
sym guide show examples/uncol/gcd.c > original.c
cc original.c -o original
sym compare "$PWD/original" "$PWD/candidate" </dev/null
```

The last commands use a C compiler only to supply the reference. For custom
grammars use `sym convert --lang-spec FILE [--build]`. Translation uses Omega's
supported language subsets. Unsupported programs can fail or behave differently.
Inspect the generated source. Building from standalone Symphony needs a trusted
`omc` beside it or an absolute path in `SYM_OMC`. With the trial compiler alone,
`omc sym convert python --build` reads stdin and builds by invoking itself.

`sym compare OLD NEW [ARG...]` executes **both** trusted absolute paths in the
current directory, sequentially with empty environments and copies of stdin.
It checks stdout and stderr byte for byte and compares normal exit codes.
It returns 1 for a difference. Signals and reserved launch codes 126 and 127
invalidate the comparison. Supply disposable data and a timeout for programs
that might block. A match covers only this input. Test UI, saved data, shortcuts,
errors, integrations and side effects separately. Keep the existing program
in place until all required behavior matches.

## Give Atlas independent tasks

```sh
sym hive status atlas
sym hive plan atlas "Check parser" "Check formatting"
sym hive plan atlas --estimate 1 2 3 250000 "Check parser" 0 2 1 0 "No new evidence"
sym hive run atlas "Suggest a parser test" "Suggest a formatter test"
```

Give each parent a stable name and each independent objective its own argument.
Planning starts no agents. Running authorizes local Atlas requests. Each parent
can start up to six children, with a shared ceiling of six active Symphony
workers in the Linux network namespace, including other profiles and recursive
`sym hive` calls. The worker supervisor holds both slots until the request ends.
Other launchers, separate network namespaces and detached grandchildren are
outside that control. Exit 75 means work was deferred. Inspect the selected
task numbers before resubmitting. No background queue runs.

The planner assumes one balanced binary decision per distinct goal with zero
overhead when there is no information. For a better estimate, give each goal
`K TOTAL TRIALS OVERHEAD_MICROBITS GOAL` after `--estimate`. It computes the
binary split entropy of K out of TOTAL, multiplies by the trial count, subtracts
overhead and chooses the smallest group with the best positive total. This can
select zero workers. The forecast is an estimate of useful information.

For similar conversion work, replay a prior candidate against a trusted
reference on representative input files before deciding how much to delegate.

```sh
sym hive plan atlas --calibrate "$PWD/original" "$PWD/candidate" case1 case2 -- \
    --estimate 1 2 1 500000 "Check another function"
```

This option executes both programs for each file even during planning. The
Turing scorer estimates a match probability with half a success and half a
failure added to the observed counts. Atlas weights estimated gain by that
probability before subtracting overhead. An invalid trial stops dispatch.
The sample applies to this invocation only. Its predictive value for real
agent work still needs evaluation.

For an explicitly authorized external run use `sym hive run atlas --adapter
/absolute/program --allow GOAL...` or `sym hive neon atlas --allow-project
GOAL...`. The latter starts AGY Neon High with edit permission in the current
project. It may send project material to its provider and use its own settings.
Only authorize projects you may share. These are trusted processes without an
OS sandbox. Avoid concurrent edits to the same files.

## Pick up a conversation

`sym` opens a prompt. Enter `/new` to start fresh, `/resume` to load the latest
turn, `/projects` to see project paths and turn IDs, or `/quit` to exit.
Atlas sends the latest question and prior reply as separate messages. Older
turns are included as transcript text. This consumes context as you go.

```sh
sym models
sym model NAME "Explain this error"
sym agents
sym fleet
sym status
sym note "Revisit the empty file case"
sym projects
sym resume
sym resume --turn ID "Which test should I add?"
sym tools
sym completions bash              # also zsh or fish
```

The local router must serve the OpenAI-style model list and chat endpoints at
`127.0.0.1:18090`. Atlas uses the default model unless you select one by name.
Run only with a router whose downstream behavior you trust. Symphony starts
no model service. File tools, notes, history and undo work without inference.
The fleet view reads local load, memory and the model catalog. The agents view
reports whether a local turn holds an activity lock.

## Work with files

Run `sym ls [DIR]`, `sym read FILE` or `sym grep FILE NEEDLE` in the project.
`sym glob '**/*.om'` finds source files. Track local work with `sym todo add TEXT`,
`sym todo list` and `sym todo done ID`.
`sym edit FILE OLD NEW` requires exactly one literal match. `sym write FILE TEXT`
writes the supplied contents. These explicit commands change files immediately.
`sym fix FILE GOAL` sends the full text of one existing file to the local router.
It can change formatting and final newlines. Check a diff before committing.

`sym undo` uses the project's private `.sym/` directory. It checks the backup
and refuses a file that changed after the edit. Existing files are rewritten
in place. Disk errors or interruption can leave a partial file. Keep independent
backups. Exclude `.sym/` from version control. Use a trusted working directory
without untrusted concurrent writers.

## Data and permissions

Symphony keeps plaintext turns under `$HOME/.symphony`. Set `SYM_HOME` to an
absolute private directory for a separate profile. A turn includes the project
path, request and answer. Failed goals may be recorded for recovery. Use
`sym export` to print turns and `sym forget --local` to remove local event files
and disconnect shared folders. Peer copies, prior exports, interrupted writes
and project undo files remain. Deleting a peer copy alone can cause it to return
when a connected device next reconciles.

`sym enroll DIRECTORY` authorizes copying **all existing and future turns** to
and from a trusted shared folder. Use an empty private folder accessible only
to the intended devices. Run this command separately on each device. Reconciliation
runs around history commands and on `sym sync`. Unique turns survive offline use.
Differing records with the same ID stop reconciliation and keep both originals.
The folder provider controls transport and encryption. Source files, undo
history and device identities do not sync. No cloud account is required.
Open Humanity stays a separate opt-in distribution. This build never enrolls you.

## Integrations

- `sym adapter /absolute/program --allow "goal"` passes one goal on stdin.
  The executable controls any further disclosure. Atlas stores the answer locally.
- `sym voice` asks for microphone permission. Set `SYM_STT` to a trusted local
  recognizer that emits one utterance per line. `SYM_MIC_PERMISSION=deny`
  overrides `--allow-mic`. Utterances become Atlas requests.
- `SYM_EXTENSIONS=/absolute/directory sym extension NAME [ARG]` runs an explicit
  executable. Adapters and extensions run with your operating system privileges.
- `sym mcp` serves read-only project tools on stdio. Start it only in a project
  the client may read. Path checks provide no OS sandbox.
- `sym acp` supports initialization, session creation and text prompts.
  [Kestrel settings](integrations/kestrel.json) show the custom agent entry that
  launches `sym acp`. Keep existing settings and agent entries. For a terminal
  session use `kestrel -e /absolute/path/to/sym`.
- `sym rpc` and `sym --mode rpc` accept basic state, prompt, message history
  and session statistics requests. Only the mode form sends a ready frame.
- `sym lsp /absolute/server [REQUEST]` and `sym debug gdb [REQUEST]` frame a
  batch with initialization and shutdown. They print raw protocol responses.
  LLDB-DAP failed to exit reliably in development.
- `sym browser list` and `sym browser open URL` use a Chromium debug session on
  loopback port 9222. Use an isolated browser profile. Opening an external URL
  lets that browser access the network.

## Reproduce the compiler experiment

Use Linux ARM64 with a local Omega checkout, Git, Make, patch, jq, Omega
Inspector and the Omega test dependencies. The build checks the compiler against
both release digests. Set `OMEGA`, `REV`, `OMC` and `INSPECTOR_SRC` to select
the checkouts, Omega revision and pinned compiler. Defaults use the workspace.
Use a fresh build directory for each revision.
The build records embedded files in `build/guides.sha256`. If available,
it also includes the local MIT Omega language guide. Set `LANGUAGE_GUIDE=`
to omit it or supply the file path for a reproducible build.

```sh
make check
build/omc sym help
build/omc --build-app sym --out build/standalone
cmp build/sym build/standalone
make cross
make verify
```

`make check` builds an isolated trial compiler and compares its embedded app
with the standalone binary. It runs Inspector, loopback fixtures, offline
reconciliation and refusal checks. `make cross` also requires qemu-x86_64.
The cross-host compilers can emit the ARM Linux application. Direct execution
on other hosts is disabled because process and file operations depend on
Linux ARM64. `make verify` applies both integration patches to a disposable
clone under the build folder, adds the new app to the strict catalog, runs
its help check and invokes Omega's compiler verifier with the pinned baseline.
The host verdict for a trial compiler is partial. No build target installs
software, changes a release or updates Kestrel settings.

## Remaining work

This preview covers a subset of upstream functionality. Open items include
full tool and extension compatibility, multi-file agent workflows, persistent
LSP and debugger sessions, broader protocol support, provider integrations,
voice output, native desktop ports, authenticated device enrollment and project
synchronization. Some protocol and prompt buffers have fixed capacities.
Hardware, privacy and compatibility qualification are required before release.
Symphony has its own release decision independent of Omega 2.1.
