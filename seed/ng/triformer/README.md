<!-- SPDX-License-Identifier: LicenseRef-SRCL-1.3 -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# `seed/ng/triformer/`: Satisfactory Hive-Not-Swarm 6->3->1 Triformer Compiler Jig

## What This Unlocks

Think of a normal compiler as a machinist who forgets every new part the moment it leaves the shop. `seed/ng/triformer/` pairs Omega's frozen, reproducible compiler core with a **Satisfactory-style 6->3->1 load-balanced Triformer jig** governed by the exact rational mathematics of *Hive, Not Swarm* (`core/hive-not-swarm/lib.om`).

Six parallel specialist micro-transformers feed three pairwise 2-to-1 merger transformers (`M0` Transform, `M1` Silicon, `M2` Governance), which feed one final 3-to-1 **Triformer** with ternary `{-1, 0, +1}` integer weights that emits a single canonical Trinary Doctrine **trit** (`1` apply with proof, `2` hold baseline, `0` explore offline). Every time Omega compiles an unseen code shape, the jig verifies ground truth through the independent `EGP3` proof checker, learns through a zero-regression Immortal ratchet, and gets faster and sharper between releases while keeping deterministic builds and zero-axiom proof safety intact.

## Architecture & Exact Mathematics

1. **Hive-Not-Swarm Load Balancer (`hive_balancer.om`):**
   - Solves exact rational `T(n) = S + A/n + b*(n-1) + c*n*(n-1)/2 + r0 + r*n` subject to `review(n) = r0 + r*n <= H` and `risk(n) = 1 - (1 - p)^n <= eps` via `core/hive-not-swarm/lib.om`.
   - Under canonical Table 4 parameters (`A=120, S=10, b=4/5, c=3/20, r0=3, r=1/2, H=6, p=1/100, eps=2/25`), the exact constrained optimum is `n* = 6` belts balanced evenly across three pairs `(2, 2, 2)` (`imbalance = 0`).
   - Replacing all-to-all pairwise swarm edges `E_swarm(6) = 15` with the Satisfactory 6->3->1 merger tree `E_tree(6) = 3 + 3 = 6` cuts pairwise contention by `9` edges (`Delta_T = 27/20`), lowering exact completion time from `T_swarm(6) = 169/4` (`42.25`) to `T_tree(6) = 409/10` (`40.90`).
   - Smaller or higher-risk workloads throttle cleanly (`A=30 -> n*=4`, balanced pairs `(2, 1, 1)`), and infeasible review or risk budgets trigger an immediate Jidoka stop (`trit = 2` baseline, zero belts activated).

2. **6->3->1 Ternary Micro-Transformer & Final Triformer (`triformer_net.om`):**
   - Pure seeded OM-2 deterministic Q12 integer fixed-point attention with `2,360` balanced ternary weights (`{-1, 0, +1}`) and `LTP0`-style unit-RMS normalization between hops.
   - Stage 1: 6 parallel specialist leaf micro-transformers gated by `hb_belt[0..5]`.
   - Stage 2: 3 parallel pairwise 2-to-1 cross-attention mergers weighted by balanced belt shares.
   - Stage 3: 1 final 3-to-1 triad Triformer combining pairwise triad attention with triple-product consensus to emit one canonical trit (`0=EXPLORE`, `1=APPLY`, `2=BASELINE`) plus a novelty humility margin gate (`TF_CONF_THRESH = 512`).
   - Every parameter update computes a fresh FIPS 180-4 SHA-256 `triformer_root` and supports bit-exact snapshot and rollback.

3. **Proof-Carrying Atlas, Zero-Regression Ratchet & `OMTF01` Persistence (`triformer_atlas.om`):**
   - Extracts SSA-register-invariant and constant-class-abstracted canonical ΩIR shapes (`shape_id`) so learning on `add(mul(r0, r1), add(r2, 0))` generalizes directly to unseen SSA variants like `add(mul(r5, r6), add(r7, 0))`.
   - Supports three modes: `TA_MODE_OFF` (pure release baseline for bootstrap and DDC), `TA_MODE_PINNED` (bit-exact reproducible builds refusing any 1-bit `triformer_root` mismatch), and `TA_MODE_LIVE` (between-release learning).
   - Every `APPLY` and offline discovery runs `seed/ng/egraph/ir_egraph.om` plus the independent zero-shared-code proof checker `seed/ng/verify/egp3_checker.om` (`vc3_verify == 0`); tampered certificates are refused and logged in the refusal ledger.
   - Online updates pass through an Immortal zero-regression protected-corpus ratchet that rolls back bit-exact if any previously verified shape regresses.
   - Saves and reloads `2,520`-byte `OMTF01` checkpoints with dual SHA-256 verification (outer `file_sha256` plus inner `triformer_root`), refusing any 1-bit payload or header tamper.

## Files

| Path | Role |
|---|---|
| `seed/ng/triformer/hive_balancer.om` | Satisfactory 6->3->1 load balancer over exact rational `core/hive-not-swarm/lib.om` |
| `seed/ng/triformer/triformer_net.om` | 6->3->1 ternary Q12 micro-transformer and triad Triformer engine |
| `seed/ng/triformer/triformer_atlas.om` | Shape hashing, `ir_egraph` + `egp3_checker` bridge, zero-regression ratchet, `OMTF01` persistence |
| `seed/ng/triformer/gate_triformer.om` | End-to-end 4-phase verification gate (`24` checks, `8` negative controls) |
| `seed/ng/triformer/proofs/triformer_hive_law.evp` | Zero-axiom Evidentia `OMEV02` formal proof source (`7` theorems) |
| `seed/ng/triformer/proofs/triformer_hive_law.omev2` | Independently replayed `OMEV02` certificate (`axiom_mask=0`) |
| `seed/ng/triformer/proofs/triformer_hive_bad.evp` | Unsound negative-control proof rejected by `evidentia_kernel_v2` (`rc=76`) |

## Build & Verify (Linux AArch64, Canonical `omc` v2.0.3)

Verified on 2026-12-26 on DGX Spark Grace ARMv9 CPU (`CPU_ONLY`; GPU scope `NOT_RUN`, `hw_writes=0`) with canonical `omega-mv` `v2.0.3` `seed/out/omc` (`43fde93ff059a5f2d8b1b66e090316f0a74f9e46ff8b123f5cf81ab1263c4cab`):

```sh
{ cat si/directives/om2.om core/hive-not-swarm/lib.om; \
  sed '1{/^om2$/d;}' seed/ng/src/ir.om; \
  cat seed/ng/sha256.om seed/ng/egraph/ir_egraph.om seed/ng/verify/egp3_checker.om \
      seed/ng/triformer/hive_balancer.om seed/ng/triformer/triformer_net.om \
      seed/ng/triformer/triformer_atlas.om seed/ng/triformer/gate_triformer.om; \
} > /tmp/gate_triformer_joined.om \
  && seed/out/omc < /tmp/gate_triformer_joined.om > /tmp/gate_triformer \
  && chmod +x /tmp/gate_triformer \
  && /tmp/gate_triformer
```

Independent zero-axiom Evidentia `OMEV02` replay:

```sh
evidentia_kernel_v2 --verify-v2 seed/ng/triformer/proofs/triformer_hive_law.omev2 --no-axioms
```

| Verification Gate | Status | Result |
|---|---|---|
| `gate_triformer` (Phases 1-4) | PASS | `24/24` checks, `8/8` negative controls, `6/6` unseen SSA/constant variant direct trit generalization (`gen=19`, `10` EGP3 proofs verified) |
| Evidentia `OMEV02` (`--no-axioms`) | PASS | `decls=33`, `axiom_mask=0`, `slab_merkle_root=3174c143fb02198bbfd2630d4e95ab6bd56d27f7747e8340b4a3b70210841ad8`; broken proof rejected (`rc=76`), tampered `.omev2` rejected (`rc=74`) |
| `omega-inspector scan --strict` | PASS | `0` `spill_regs`, `0` `reg_over`, `0` `eager_bounds`, `0` `unbounded_while`, `0` `call_cycles` across all `4` `.om` units |
| Mutation self-check (`Effect: 100% (6 of 6)`) | PASS | All `6` injected implementation mutants (`M1..M6`) killed by `gate_triformer` |
