# Pure-OM-2 Freenet 1.0 WASM CRDT Contract & Rung-6 OSC1IR v7 Linear Memory

This package unlocks sovereign, zero-Rust, zero-import WebAssembly smart contracts compiled directly from Pure Seeded Omega (`.om`) through Rung-6 OSC1IR v7 (`seed/wasm/v7_front_lib.om`) and `seed/wasm/irwasm_lib.om`. The same bounded LWW-Map CRDT contract (`kv_lww_contract.om`) satisfies Freenet 1.0's strict `guest_mem.rs` ABI and models Kestrel's 3-node fleet state synchronization (Spark, MacBook, NetPI 5) with minimal delta convergence.

## What Is Included

| File | Role |
|---|---|
| `seed/wasm/v7_front_lib.om` | Rung-6 Pure-OM-2 library (`w7_`/`W7_` prefix) lowering `global <name> <scalar_type> <count>`, `text`, `const`, and 1..63 byte export names directly to OSC1IR v7 (`regions`, `RLOAD` op 30, `RSTORE` op 31, `BITCAST` op 32) while keeping Rung-5 `seed/omc/omc.om` frozen and v1 scalar `.om -> --target wasm` 100% byte-for-byte unchanged. |
| `seed/wasm/v7_wasm_cli.om` | Standalone Rung-6 CLI driver composing `v7_front_lib.om` + `irwasm_lib.om` with fail-closed `--target wasm`, `--emit-ir`, and `--out <path>`. |
| `seed/wasm/gate-v7-front.sh` | Verification gate for `v7_front_lib.om`: `omega-inspector --strict`, v1 scalar preservation, 63-byte exports, all scalar region types, `v7/oracle.js` check+run parity, 11 fail-closed negative controls, `omc-uni.units` zero-collision composition, and 3 injected mutants. |
| `apps/freenet_contract/freenet_abi.om` | Reusable Pure-OM-2 Freenet 1.0 ABI library: 256 KiB linear memory (`global heap uchar 262144`, 4 WASM pages, offset 0), 8-byte-aligned bump allocator starting at offset 64, pairwise-disjoint 32B `BufferBuilder` + 4B counters + data, `__frnt__initiate_buffer(i32)->i64`, `__frnt__update_validates()->i32`, 16B `ContractInterfaceResult`, and little-endian bincode 1.3 fixint codecs. |
| `apps/freenet_contract/kv_lww_contract.om` | Bounded 64-entry LWW-Map CRDT (`KVL1` state/delta, `KVS1` compact summary with tie-break fingerprint) implementing `validate_state`, `update_state`, `summarize_state`, and `get_state_delta` with idempotent, commutative, and associative lexicographic-max merge semantics. |
| `apps/freenet_contract/gcounter_parity.om` | Compact 8-slot G-Counter CRDT over `global gcounter_slots ulong 8` for 3-language (`.om`, F#, C#) byte-identical WASM parity testing through unified Rung-6 `omc`. |
| `apps/freenet_contract/freenet_harness.js` | Read-only Node WebAssembly host oracle replicating `freenet-core` `guest_mem.rs` (`check_buffer_builder`, `contract_result_payload`), bincode 1.3 fixint codecs, BLAKE3-256 `CodeHash`, CRDT laws, and 3-node Kestrel fleet convergence. |
| `apps/freenet_contract/gate-freenet-wasm.sh` | End-to-end gate verifying 2x byte determinism, `CodeHash`, zero imports, `WebAssembly.validate`, full Freenet 1.0 ABI protocol, and 6 injected mutants across v7 lowering, ABI, and CRDT logic. |

## Unified Rung-6 Integration Contract (`omc-uni.units` / `uni_targets.om`)

Add `raw seed/wasm/v7_front_lib.om` immediately after `raw seed/wasm/irwasm_lib.om` in `seed/omc/uni/omc-uni.units`.

In `uni_targets.om` (`ut_run_src_target` when `u_tgt == UC_TGT_WASM` and not bare `ir`):
1. Copy the `.om` source slice into `w7_in` via `w7_ens_in` and set `w7_in_len[0]`.
2. Call `w7_needs_v7`. If `false`, fall through to the existing Rung-5 `ir` path unchanged (preserving v1 scalar `.om -> --target wasm` byte-for-byte).
3. If `true`, call `w7_run_in`. On nonzero return, return the error code immediately (fail closed, empty stdout, no `--out`).
4. Copy `w7_out[0..w7_out_len[0]]` into `wm_in`, set `wm_in_len[0]` and `wm_allow_rec[0] = 1`, and return `ut_exec_wasm`.

## Running Verification

```sh
sh seed/wasm/gate-v7-front.sh seed/out/omc
sh apps/freenet_contract/gate-freenet-wasm.sh seed/out/omc
```
