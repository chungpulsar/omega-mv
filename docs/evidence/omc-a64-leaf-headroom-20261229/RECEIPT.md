# Auto-inliner headroom: void and value leaves under register pressure

Verified on 2026-12-29 (UTC). Branch `omc-autoinline-memwrite`, base `25b30c6828`.
Scope: `HOST_VERIFIED` (DGX Spark AArch64 Linux, Cortex-X925). `physical_gb10_gpu=NOT_RUN`,
macOS `NOT_RUN`, x86-64 does not auto-inline (unchanged).

## Cause

`cpu_mark_comp` was already eligible (writing memory was never excluded). `canail` kept
4 registers spare: 7 live at the call plus a measured peak of 8 is 15, above the limit of 12,
while a source `inline` mark accepts anything below 16.

## Change (`seed/omc/omc.om`, `canail`)

A straight-line leaf with a measured peak (`fn_inl == 2`) is inlined when
`live + peak < a_rmax` (`void`), or `live + peak + 1 < a_rmax` (with a result).
`ail_full` still rechecks after the arguments are bound and falls back to a call.

## Results

| Measurement (core 18 and 19, alternating) | Before | After |
| --- | ---: | ---: |
| `cpu_base` unchanged, passes per 5 s (full compiler) | 3258 to 3287 | 8078 to 8083 |
| Compile `omc.om`, ms (7 runs) | 43 to 45 | 42 to 43 |

Absolute pass counts differed by about 2x between measurement sessions on the same host
(earlier: 1765 before, 4225 after, 4194 with `inline`); ratios held at 2.4x. Load average
was up to 13 from other jobs.

Value leaf microbenchmark: 1 to 2 live caller locals went 180 to 204 ms down to 46 to 51 ms
with the margin change; at 3 or more locals that program did not change.

## Gates (final head, trial compiler)

`verify-compiler.sh` with `BASE_OMC=seed/out/omc`: PASS, scope `PARTIAL_HOST_TRIAL_BINARY`
(shipped binaries and `si/release/CURRENT.tsv` were not rebuilt). Corpus 17/17, semantic
suite 783/0, strict release 75/0 with 30 negative controls, Crucible 64 MiB median delta
-4 permille. Cold seed and composed-compiler fixpoints: PASS.

## Planted bugs (`gate-range.sh`)

Caught: rule removed (BL count), wrong argument register, both capacity checks removed
(error 12). Removing only the `canail` limit changes nothing because `ail_full` covers it.

## Differential stress

Random programs, old compiler against new, comparing exit code and output: 18,000 void-leaf
cases for the first change; 9,000 value-leaf plus 9,000 void-leaf for the final head.
No differences and no new refusals.

## Not done

- Branching leaves that are too wide for the 16-register pool still call. A source `inline`
  mark wins there because it makes the register planner reserve callee-saved registers.
  Doing that automatically is not safe without a cost model: marking `cpu_is_comp`
  `inline` made this sieve 2.8x slower.
- x86-64 has no automatic inlining.
