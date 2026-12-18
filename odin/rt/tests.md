# Realtime playback kernel: test status

Paths are relative to the repository root. Scope is `odin/rt` only. Complete logs of every `check.py` step go to `.raven/rt/<step>.log`; the coordinator's run log is `.raven/port-check.log`.

## Last verified run (before pass 3)

From `review-loop.md` and `.raven/port-check.log`, all with exit 0:

| Check | Result |
|---|---|
| `odin test odin/rt/core` | 9/9, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, no leaks or bad frees |
| `odin test odin/rt` | 68/68, same flags |
| `odin check odin/rt` | 0 warnings |
| Lean, six standalone files via `.raven/raven lean prove` | all pass, axiom audits clean |
| `ir check`, `ir obligations` (28 procedures, 23 obligations), `Bounds.lean` over the extraction | pass |
| Quint `ring` and `scheduler`: typecheck, `safe` with `--backend rust` for 3 seeds, 8/8 witnesses violated | pass |
| ITF replay of 80 traces, 160 scalar tamper rejections | pass, `leaks=0 bad_frees=0` |
| `test:rt-reference` | 61,440 schedules match the compiled Rust reference |

## Added in pass 3 (written, not yet run)

| Addition | Where | Expected evidence |
|---|---|---|
| Core extraction bridge | `check.py` steps `core-extract-lean`, `core-check-lean`, `core-olean`, `core-extract-quint`, `core-check-quint`, `core-quint-check`, `core-bridge-prove` | `proofs/CoreBridge.lean` theorems (7) accepted with a clean axiom audit |
| Directed ITF traces | `directed_*` runs in `spec/*.qnt`; steps `quint-directed-<spec>-<run>` | 6 traces, replayed with the others |
| Wider tamper checks | `itf-tamper-{first,last}-<field>`, `itf-tamper-list-<field>`, `itf-tamper-op` | nonzero exit with the exact step (and field) for every trace; each list field covered at least once |
| Staged mutant | steps `mutant-*` (`event_due` `<` to `<=` in `.raven/rt/mutant/`) | Lean fails by theorem name, replay diverges on `directed_ties` |
| Inverse arithmetic | `clock_sample_to_tick_matches_linear_inverse_search` | 480 samples match the `u128` linear search |
| Optimized timing | `transport_timing_report`, step `odin-bench-speed` (`-o:speed`) | 15 lines (5 scenarios x 64/128/512 frames) with median, p99, max, budget, operations, overruns |

None of these has been executed yet. The first run should expect compile or proof-shape fixes, most likely in `CoreBridge.lean` (written without seeing the extracted `Core.lean`), the `quint test --out-itf` output path, and `-test-name` matching.

## Running

`mise exec -- python -B odin/rt/check.py` (foreground, no recursion into `mise run test`, exits nonzero on any failure, missing tool, missing artifact or zero coverage).

## Known limitations and open work

- The Quint specs are hand-written and independent of `rt_core`; they are not yet connected to the extracted `core.qnt`, so the mutant stage has no Quint-invariant leg.
- Clock/Trainer and Transport have no Quint model or ITF replay; `ring.qnt` omits close/abandoned/drain; the scheduler replay does not compare `remaining`/`finished`; replay decoders are hand-written, not `raven-quint codegen` output.
- Lean proofs over the extraction cover the unchecked predicates and `sat_add`/`block_end`; the other `Option`-valued procedures are open.
- The concurrency tests use a 30 s in-process watchdog; `check.py` adds a hard subprocess timeout per step.
- Floating-point rounding, atomics and weak-memory behaviour are outside every proof and rely on native tests and the compiler.
- Optional: 128-byte `Padded_U64` on Apple Silicon.
