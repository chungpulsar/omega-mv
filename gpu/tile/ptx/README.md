# PTX vector bootstrap on SM121

This is a standalone experiment under gpu/tile. The existing omc binary remains unchanged.
The input is one PTX 9.0 entry matching [add.ptx](add.ptx) with a variable entry name
and arithmetic body. Use [chain.ptx](chain.ptx) for a multi-instruction example.

## Verification

Verified on 2026-12-26 (UTC) on physical Spark GB10 in shared window
20261226T143300Z-dece24. Revision d75665e9af55f97df97da92ccaeeec7aefe22d81.
[Build and hardware log excerpts](gb10.log) include source hashes and controls.

- PASS (MICROKERNEL_SASS_PASS, XID_DELTA=0) for add, multiply and chained arithmetic. Each checked 4079 outputs,
  17 inactive words and both source arrays with zero new Xid errors.
- FAIL for the [earlier](prior-failure.log) signed-count CUDA probe route in window 20261226T142406Z-50a5c8.
  All 4096 output words differed. The direct PTX route uses a different schedule.
  The cause of the earlier failure remains unresolved.
- NOT_RUN for loading the resulting cubins via the CUDA driver API.
  Hardware runs loaded the raw SASS through the Omega Spark runtime.

## How the middle is generated

1. Build omc from seed. Compile [add.cu](add.cu) and [mul.cu](mul.cu) as probes only.
2. [select.om](select.om) searches BlackwellIR opcodes 0 through 63 with the probe
   register allocation. It requires one match per 12-byte instruction payload at
   byte offset 288, ignoring scheduling bits. It refuses reversed and duplicate probes.
   The probe positions, names, instruction identity bytes and operands are specific to
   this release. Matching is structural and does not prove semantic equivalence.
3. [lower.om](lower.om) reads PTX, checks the vector envelope, tracks initialized
   registers and emits IR with the generated selectors. It reuses the Spark vector
   schedule and the existing Blackwell encoder. The CUDA probe binaries are never launched.
4. The default output is raw SASS. With `--cubin`, the existing Spark packer adds
   an ELF container with the entry name, three pointer parameters and a 32-bit count.
5. [run_vector.om](run_vector.om) accepts only three reviewed SASS digests. The
   requested operation must independently match the digest before device open.
   The host calculates expected uint32 values and initializes each active output to
   that value with one bit flipped. It checks the inactive tail against its sentinel.

## Build on Spark from the repository root

Use a fresh worktree for the seed rebuild. These are host build and test commands.
The compiler, selector, encoder, packer and runner are seeded Omega.

```bash
set -euo pipefail
d=$(mktemp -d)
timeout 90 bash seed/omega-from-seed.sh
sha256sum seed/out/omc
p=gpu/tile/ptx
for op in add mul; do
seed/out/omc --mode cuda --target sm121 --out "$d/$op.probe" <"$p/$op.cu"
done
{ echo om2; cat om/encoder/bw_enc_sm121.om; sed '/^om2$/d' "$p"/ir.om; cat "$p"/select.om; } >"$d/select.om"
seed/out/omc --out "$d/select" <"$d/select.om"
chmod +x "$d/select"
cat "$d/add.probe" "$d/mul.probe" | "$d/select" >"$d/rules"
cat "$d/rules"
{ echo om2; cat om/encoder/bw_enc_sm121.om; sed '/^om2$/d' "$p/ir.om"; cat gpu/spark/cubin_pack.om "$d/rules" "$p/lower.om"; } >"$d/lower.om"
seed/out/omc --out "$d/lower" <"$d/lower.om"
chmod +x "$d/lower"

seed/out/omc --out "$d/run" <"$p/run_vector.om"
chmod +x "$d/run"
sha256sum "$d/run" "$d/lower" "$d/select" "$d/rules"
for op in add mul chain; do
"$d/lower" --cubin <"$p/$op.ptx" >"$d/$op.cubin"
seed/out/omc --inspect-cubin <"$d/$op.cubin" >"$d/$op.inspect"
"$d/lower" <"$p/$op.ptx" >"$d/$op.sass"
seed/out/omc --disasm sm121 <"$d/$op.sass" >"$d/$op.dis"
sed -n '18p' "$d/$op.dis"
sha256sum "$d/$op".*
"$d/run" --host-only <"$d/$op.sass"
done
for testname in badop badreg badguard trailing; do
 if "$d/lower" <"$p/$testname.ptx" >"$d/$testname.out"; then exit 71; else test $? = 61; fi
 test ! -s "$d/$testname.out"; echo "$testname rejected rc=61"
done
if cat "$d/mul.probe" "$d/add.probe" | "$d/select" >"$d/swap"; then exit 72; else test $? = 62; fi
test ! -s "$d/swap"; echo 'reversed probes rejected rc=62'
if "$d/run" --run 1 <"$d/add.sass"; then exit 73; else test $? = 42; fi
if "$d/run" --host-only <"$d/add.probe"; then exit 74; else test $? = 41; fi
for f in "$d/select.om" "$d/lower.om" "$p/run_vector.om"; do omega-inspector scan "$f" | cut -c1-186; done
```

The [host checks](negative-controls.log) deliberately print failures 42 and 41 for a wrong operation and
unapproved binary. A valid live test needs a shared Realizer lease, shared GB10 lock,
memory and quarantine preflight and before/after Xid checks. Within that window run

```bash
spark-window run "$d/run" --run 0 <"$d/add.sass"
spark-window run "$d/run" --run 1 <"$d/mul.sass"
spark-window run "$d/run" --run 2 <"$d/chain.sass"
```

## Scope

Use a one-dimensional grid with a nonwrapping 32-bit index and disjoint global
buffers of at least n uint32 elements. Keep the exact parameter names, register
declarations, index computation, bounds predicate, memory operations and return
sequence from the examples. The parser treats spaces and line comments as trivia.
It accepts one to 128 add.u32 or mul.lo.u32 instructions using %r5 through %r31.
Only %r5 and %r6 start initialized. The chain computes ((a * b) + a) * b modulo
2^32. The frontend is a profile recognizer, not a PTX syntax validator.
Only the three fixture schedules have a hardware oracle. Other emitted programs
are experimental. No arbitrary binary launch is exposed.

General PTX control flow, memory spaces, warp and tensor instructions, full CUDA C++,
PTX JIT module loading and CUDA library compatibility remain open. The live runner
uses Spark NVRM/UVM with the NVIDIA kernel driver. Cubins are inspected on host.
The separate omc CUDA frontend produced a failing signed-count vector kernel in
the initial hardware experiment. This path does not change that frontend.
