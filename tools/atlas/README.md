<!-- SPDX-License-Identifier: MIT -->
# Atlas in Kestrel

Build from a compiler that lists `atlas` under `--build-app list`. Run on the Linux host you want to manage. A Kestrel remote pane works from macOS.

```sh
omc --build-app atlas --out atlas
./atlas
```

| View | What to select |
| --- | --- |
| Fleet · F | Choose a Fleet Watch device or mesh peer. Presence alone supplies no utilization data. |
| Droids · D | Open a supervisor record for its state, process, run count and last result. |
| Services | Browse the complete local supervisor list, including stopped services. |
| Spark · S | View local Linux utilization and NVIDIA compute jobs. A taller pane shows live rates and meters. |

**Evict immediately sends SIGTERM. Unsaved work may be lost.** Only local processes owned by the current non-root user qualify. Atlas checks the process start tick and executable again on click. A PID can still be recycled between that check and the signal. A successful signal does not guarantee exit. There is no automatic escalation.

Use R to refresh a snapshot, Backspace to clear a selected PID, and Q to restore the terminal. Fleet uses the local Fleet Watch overview on loopback. The local droid filter includes droid services, Mind4D triage and Discovery Monitor. Other services remain visible under Services. Atlas reads the supervisor below the user's home and uses Linux procfs, stty, df, curl and nvidia-smi. It opens no listening port.

### Offline media preview

Compile `showcase.om` and pass the verified Omega kingfisher PNG, crown splash MP4 and surf WAV in that order. The page keeps the original files intact and makes no external requests.

```sh
omc --out showcase < tools/atlas/showcase.om
./showcase kingfisher.png clip.mp4 sound.wav > field-notes.html
```
