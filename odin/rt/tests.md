# Realtime playback kernel: test status

Paths are relative to the repository root. Scope is `odin/rt` only. Complete logs of every `check.py` step go to `$(raven home)/rt/<step>.log`; the coordinator's run log is `$(raven home)/port-check.log`.

## Current verification state

Run `mise exec -- python -B odin/rt/check.py` (foreground, no recursion into `mise run test`, exits nonzero on any failure, missing tool, missing artifact or zero coverage). It covers, in order:

| Area | Checks |
|---|---|
| Native Odin | `odin test odin/rt/core` (9 tests) and `odin test odin/rt` (69 tests) with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; `-o:speed` timing report (15 scenario/size lines, dispatched-event and wrap-count assertions, backing bytes) |
| Lean (standalone) | Six files in `proofs/` via `bin/raven lean prove`, axiom audits clean |
| Raven IR | `ir check` / `ir obligations` over `odin/rt/core` (28 procedures, 23 obligations); extraction freshness (`core-check-{lean,quint}`); `Core.lean`/`core.qnt` extraction and `quint check` |
| Lean (over extraction) | `core-bounds-prove` and `core-bridge-prove` prove the checked-in contracts against the extracted `proofs/Core.lean`. The contracts cover all 28 extracted procedures, including the 12 checked procedures’ exact `some` and `none` cases. |
| Codegen | `quint-check-codegen-*` read-only freshness check over the committed typed adapters under `odin/rt/replay/` (regeneration via `quint codegen` happens only at authoring time, never inside `check.py`) |
| Quint | Typecheck and `safe` under standalone Quint 0.35 `--backend rust` (500 samples x 32 steps, seeds 1/42/20261215) for `ring`, `scheduler`, `clock`, `transport`; every `witness_*` invariant violated (reachability); every `directed_*` run replayed |
| ITF replay | Witness, directed and 36 seeded random traces per model replayed against production Odin (`leaks=0 bad_frees=0`) |
| Tamper rejection | Per trace: scalar at steps 0 and last, first non-empty list fields (`out`/`model`, `dispatched`/`offsets`, `releases`/`notes`/`queue`), `op` at step 1, and an action input argument (`n_in`/`frames_in`/`tick_in`) at a consuming step where flipping it changes the outcome (ring bulk counts are clamped, so a flip above free/available is indistinguishable and is skipped for that trace) — each must exit 1 at the exact step (and field where applicable); every listed field must be exercised at least once |
| Staged mutant | `event_due` `<` to `<=` under `$(raven home)/rt/mutant/`: Lean proves fail by theorem name (`event_due_iff`, `event_due_at_end_false`, `right_boundary_pending`), replay diverges on `directed_ties`, and the scheduler spec staged against the re-extracted mutant `core.qnt` violates `safe` in Quint |
| Reference parity | `test:rt-reference`: Rust reference `SampleScheduler` and native `odin/rt` matched across 61,440 schedules |

## Model coverage

| Model | Quint spec | Replay driver | Notes |
|---|---|---|---|
| Ring | `spec/ring.qnt` | `replay/ring_driver.odin` | Close/abandoned flags, budgeted drain, discard visitation; seeds >= 28 map to production counters near `2^64` so seeded traces cross the real u64 rollover (compared modulo 32); transfer counts/slot/first-chunk fault from extracted `rt_core` |
| Scheduler | `spec/scheduler.qnt` | `replay/scheduler_driver.odin` | `block_end`/`event_due`/`event_offset` from extracted `rt_core`; `remaining`/`finished`/`faulted` compared |
| Clock/Trainer | `spec/clock.qnt` | `replay/clock_driver.odin` | Rational scaled-integer tempo fixture (120@0, 60@960, 240@1920 at 48 kHz/480 PPQN) checked against an independent fold-over-changes reference; trainer steps and loop wrap from extracted `rt_core`; decoders generated (`replay/raven.model.json` + `check-codegen`) |
| Transport | `spec/transport.qnt` | `replay/transport_driver.odin` (adapters in `replay/transport_adapter/`) | Per-frame independent fold vs production run-anchor deadlines at exact fixture speeds; real `Transport_Command` ring for queue/drain; cursor, snapshot, notes, dispatched/offsets, releases/release offsets, loop/pass/policy compared; decoders generated |

## Test-step evidence (rt-resume session)

- Sandbox probe (`/tmp` copy of `check.py`, `OUT` redirected, `build-port-raven` skipped because `.raven` is a symlink outside the sandbox): 1,108 passed, 17 failed. All 17 failures are sandbox `PermissionError`/`Permission_Denied` on `.raven` writes (6 standalone Lean proves, `core-olean`, `core-bridge-prove`, `mutant-lean-prove`, 4 quint check-codegen steps using `dir=".raven"` temp dirs); the coordinator's unsandboxed run is authoritative for those steps.
- Defect found and fixed in the tamper driver: flipping a clamped ring `n_in` (bulk count above free/available, e.g. `drain(5)` on an empty ring) cannot change the recorded state, so replay correctly exits 0. `check.py` now selects a consuming step where the flip changes the clamped count or the rejected-push flag (`input_flip_changes`); traces with no such step are skipped for that one case, with per-spec coverage still required. Targeted re-verification over all clean ring traces: 54 tamper cases rejected at the exact step, 3 skipped, 0 failures.
- Independent probe (adapted only for a `/tmp` temp dir): ring and scheduler traces replay clean, and tampering `accepted`/`cursor` at steps 0 and last plus `op` at step 1 is rejected at the exact step.

## Known limitations

- Sequential Quint/ITF traces do not prove weak-memory safety of the atomics, IEEE-754 rounding of the f64 conversions beyond the exact fixtures, or callback real-time deadlines; those rely on the native tests, compiler and host contracts.
- The concurrency tests use a 30 s in-process watchdog; `check.py` adds a hard subprocess timeout per step.
- Optional: 128-byte `Padded_U64` on Apple Silicon (currently 64-byte cache line, matching the reference crate).

The direct-output migration run reported 1,130 passes and zero failures from
`odin/rt/check.py`. The separate native task passed 69 tests. The Rust and Odin
reference runners each matched 61,440 schedules in a fresh checkout with
spaces in the checkout and output paths.
