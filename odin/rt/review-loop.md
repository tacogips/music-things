# Realtime playback kernel: review-loop report

Scope: `odin/rt` only, reviewed against `odin/rt/design.md`, `.raven/port-reference/crates/rt/{src,formal}` (commit `fd3d57a`), previous `odin/rt/review.md` and `odin/rt/review-loop.md`, `odin/rt/implementation.md`, `odin/rt/tests.md`, `odin/rt/check.py`, `.raven/port-check.log`, `.raven/rt/*.log`, `AGENTS.md`, and `.codex/skills/{odin-coding,raven-quint,raven-lean,raven-ir}/SKILL.md`. All paths are relative to the repository root. Only `odin/rt/review-loop.md` was written.

## Verdict: APPROVED (`approved: true`)

All acceptance criteria in `odin/rt/design.md`, `AGENTS.md`, and the port specification are met, and both blockers from the previous review-loop pass (**D1** and **D2**) plus the minor documentation note (**M2**) have been cleanly resolved and re-verified in `.raven/port-check.log` (exit 0; `check.py`: **1,134 passed, 0 failed**):

1. **D1 resolved (`odin/rt/check.py:349-364`):** `codegen_stage()` now runs only the four read-only `.raven/raven quint check-codegen` commands (`clock`, `transport`, `ring`, `scheduler`). Log timestamps confirm all four `quint-check-codegen-*.log` runs passed (`codegen: 2 files up to date`, `00:41:27`–`00:41:54`) without touching any committed `*.gen.odin` file under `odin/rt/replay/` (latest mtimes `00:03:33`–`00:24:19`), preserving both freshness detection and `.raven`-only generation hygiene.
2. **D2 resolved (`odin/rt/spec/transport.qnt:153, 638, 657, 702, 711-713`):**
   - `run_block` now guards `after_pending` with `frames > 0`, matching production `odin/rt/transport.odin:484-486` and `odin/rt/design.md` L47 ("Zero frames do nothing").
   - `val witness_never_pending = not(pending)` is added and violated under standalone Quint `0.35.0 --backend rust` (`.raven/rt/quint-witness-transport-witness_never_pending.log`, exit 1).
   - `run directed_ties_pending` sets `set_loop(0, 3, true)`, reaches `pending == true` at step 3 (`process(150)`), preserves `pending == true` across `cmd_pause` (step 4), paused `process(50)` (step 5), `cmd_play` (step 6), and `process(0)` (step 7), resolves the pending wrap at offset 0 on `process(50)` (step 8, `pass=1`, `dispatched=[1]`, `offsets=[0]`), and exercises ties at tick 3 (steps 9–10, `dispatched=[2, 3]`, `offsets=[0, 0]`).
   - Across the 49 clean transport ITF traces in `.raven/rt/itf.wvxdy2e1/`, **5 traces** reach `pending == true` (`directed_ties_pending`, `witness_never_pending`, `witness_never_wraps`, `transport-1-2`, and `transport-42-2`), and all 185 clean traces across all four models replay cleanly against production Odin (`leaks=0 bad_frees=0`).
3. **M2 resolved (`odin/rt/implementation.md:23`, `odin/rt/replay/main.odin:3`):** Both now accurately list all four models (`ring`, `scheduler`, `clock`, `transport`).

---

## Verification Evidence Reviewed

Toolchain versions confirmed in `.raven/rt/odin-version.log`, `.raven/rt/quint-version.log`, and `.raven/port-check.log`:
- Odin: `dev-2026-12-nightly:709b1cf`
- Quint: `0.35.0` (standalone CLI, `--backend rust`)
- Lean: `4.36.0` (via `.raven/raven`)

### Summary of Checks in `.raven/port-check.log` and `.raven/rt/*.log`

| Check | Exit | Observed Result | Complete Log |
|---|---:|---|---|
| `.riela/workflows/rt-engine-loop/replay_probe.py` | 0 | `ring` & `scheduler` traces replayed (25 steps each, `leaks=0 bad_frees=0`); tamper rejected at steps 0, 24, and 1 (`op`) | `.raven/port-check.log` (L1–15) |
| `mise run test:rt-native` | 0 | 69/69 tests pass in 80.613 ms with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees | `.raven/port-check.log` (L16–42) |
| `mise run test:rt-reference` | 0 | Compiled Rust reference `SampleScheduler` and native `odin/rt` matched across 61,440/61,440 schedules | `.raven/port-check.log` (L43–50) |
| `mise run test` | 0 | 69/69 native tests; `.raven/raven` IR check (28 procs, 23 obligations), `Core.lean` definition audit ok (57 decls), `Bounds.lean` axiom audit ok (68 decls, 11 theorems); Raven suite ok | `.raven/port-check.log` (L51–199) |
| `mise exec -- python -B odin/rt/check.py` | 0 | **1,134 passed, 0 failed**: `odin-test-core` (9/9), `odin-test-rt` (69/69), `odin-bench-speed` (`-o:speed`, 15 scenario/size lines, `overruns=0`), `odin-check` (0 warnings), 6/6 standalone Lean proofs (clean axiom audits), `ir-check`/`ir-obligations`, `core-extract-{lean,quint}`, `core-check-{lean,quint}`, `core-olean` (57 decls), `core-quint-check`, `core-bridge-prove` (233 decls, 171 theorems, clean axiom audit), 4/4 read-only `quint-check-codegen-*` (`2 files up to date`), 3-leg `event_due` mutant (`mutant-lean-prove`, `mutant-quint-run`, `mutant-replay`), 4x `quint-tc` & 3-seed `quint-run` (`500 x 32`, `--backend rust`, min=max=avg=33.00 steps), 26/26 reachability witnesses violated, 15/15 directed runs passed, `itf-replay` (185 traces, `leaks=0 bad_frees=0`), all scalar/list/`op`/action-input tamper rejections passed at exact step/field | `.raven/port-check.log` (L200–1379), `.raven/rt/*.log` |
| Read-only package boundary & hygiene audit | 0 | `deps.py odin/rt` reports only `odin/rt` and `odin/rt/core`; production files import only `base:intrinsics`, `core:math`, and `core`; 0 forbidden calls (`make`/`append`/`delete`/`new`/`free`/`fmt`/`os`/`sync`/`mutex`/`sleep`/`context.allocator`/`foreign`); 0 leaked generated artifacts under `odin/rt` | Independent review scan |
| Read-only Lean coverage & reference parity audit | 0 | Reference theorem parity: `RingBuffer.lean` 7/7, `Scheduler.lean` 4/4, `Transport.lean` 8/8. Extracted `RtCore`: 28/28 procedures and 12/12 `*_no_fault` obligations proved across `CoreBridge.lean` + `Bounds.lean`; zero `sorry`/`admit`/`axiom` in all 7 files under `odin/rt/proofs/` | Independent review scan |
| Read-only ITF trace coverage audit (`.raven/rt/itf.wvxdy2e1/`) | — | 185 clean traces: `ring` 49 (32/49 seeded at `>= 28` crossing `2^64`, 29 wrapped), `scheduler` 43, `clock` 44, `transport` 49 (5/49 reach `pending == true`; `directed_ties_pending` exercises `pending` across pause/tails/`process(0)`/resolution plus ties) | Independent review scan |

### Resolution Status of All Prior Findings (`odin/rt/review.md` & `odin/rt/review-loop.md`)

| ID | Finding | Status |
|---|---|---|
| F1 | Syntax error in `odin/rt/core/decisions_test.odin:228` | **Resolved** (`odin-test-core` 9/9, `odin-check` 0 warnings) |
| F2 | Quantized pre-end event drops loop wrap in `odin/rt/transport.odin` | **Resolved** (`odin/rt/transport.odin:538-540`, verified by `transport_end_ties_and_quantized_events`, `transport_wrap_survives_rounded_loop_end`, `transport_wrap_survives_equal_rounded_distance`) |
| F3 | Deprecated `if_neg`/`if_pos` in `odin/rt/proofs/TransportExtra.lean` | **Resolved** (`lean-TransportExtra.log` exit 0, 41 decls, 18 theorems, clean axiom audit) |
| F4 | Typecheck & semantic bugs in `odin/rt/spec/ring.qnt` | **Resolved** (typecheck clean, 3-seed `safe` passes, 8/8 witnesses violated, 5/5 directed runs pass, close/drain/discard modeled) |
| F5 / R1–R3 | Extracted `RtCore` Lean bridge, Quint linkage across all 4 modules, typed ITF replay, tamper rejection, 3-leg mutant | **Resolved** (`CoreBridge.lean` covers all 28 procs & 12 `*_no_fault`; all 4 specs import `.raven/rt/core.qnt` and replay via generated typed adapters; 185 traces replayed; scalar/list/`op`/input tamper rejected; `event_due` mutant fails Lean by theorem name, Quint `safe`, and native replay `STATE_MISMATCH`) |
| F6 | Nil-pointer, bounds, and visibility guards (`consumer_drain`, `scheduler_process_block`, `notes_next`, `transport_do_wrap`) | **Resolved** (`ring.odin:288`, `scheduler.odin:131`, `notes.odin:76`, `transport.odin:458`) |
| F7 | Atomic ordering warning (`concurrency_test.odin`), observer poll | **Resolved** (`concurrency_test.odin:68, 416`, `odin-check.log` empty / 0 warnings) |
| F8 / R4 | Independent inverse arithmetic, `SetLoop` clearing `pending_wrap`, 5-scenario `-o:speed` timing report | **Resolved** (`clock_test.odin:320-350`, `transport_test.odin:510+` & `958-1080`, `.raven/rt/odin-bench-speed.log` confirms all 15 scenario/size lines with `overruns=0`, `Dense` `dispatched=16384`, `Wrap` `loop_pass >= 256`, `storage=472B backing=15136B`) |
| D1 | `check.py` ran `quint codegen` before `check-codegen` and wrote outside `.raven` | **Resolved** (`odin/rt/check.py:349-364` runs read-only `check-codegen` only; file mtimes confirm zero writes outside `.raven`) |
| D2 | `transport.qnt` fired pending wrap on `process(0)` and had 0/48 `pending == true` traces | **Resolved** (`odin/rt/spec/transport.qnt:153, 702, 711-713`; `witness_never_pending` violated; 5/49 transport traces reach `pending == true` and replay cleanly) |
| M2 / R5 | Minor doc/comment staleness (`implementation.md:23`, `replay/main.odin:3`, `tests.md`) | **Resolved** |

---

## Parity, Safety, Concurrency, Proof Correspondence, and Leak Audit

- **Functional parity vs `.raven/port-reference/crates/rt`:** Complete behavioral parity across all four modules (`ring_buffer.rs` -> `ring.odin`, `clock.rs` -> `clock.odin`, `scheduler.rs` -> `scheduler.odin`, `transport.rs` -> `notes.odin` + `transport.odin`), with caller-owned storage, preparation validation and atomicity on failure, checkpointed `O(log N + K)` seeks, run-anchored drift-free timing, and preserved pending wraps across exact block boundaries, pause, and quantized pre-end events. Differential tests match the compiled Rust `SampleScheduler` on 61,440/61,440 schedules, and `clock_test.odin` independently verifies both forward (`u128` rational sums) and inverse (`u128` linear search, >400 checks) conversions.
- **Zero-allocation & leak discipline:** Production files contain zero heap allocations, dynamic containers, locks, formatting, foreign calls, or OS calls. Calibrated counting wrappers for both `context.allocator` and `context.temp_allocator` (`alloc_counter_positive_control`) record 0 calls and 0 bytes across all hot paths and worker threads. Both `odin test` runs pass with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, and the replay driver tracks allocations and reports `leaks=0 bad_frees=0`.
- **Concurrency:** SPSC ring synchronization (`Relaxed` own / `Acquire` peer / payload copy / `Release` own; `Release`/`Acquire` close flags) and `Padded_U64` separation are sound. Two-thread deterministic stress tests cover `C=64` (100,000 scalar + mixed), `C=1` and `C=4` near `u64` rollover, concurrent refill during clear/drain, paired checksums, finite spin budgets, 30 s monotonic watchdog, and cancel negative control.
- **Proof & model correspondence (trust boundary):** Lean 4.36 proves all 6 standalone mathematical contracts plus all 28 extracted `RtCore` procedures (including all 12 `*_no_fault` obligations and exact `some`/`none` fault conditions) with clean axiom audits. All four Quint specs import extracted `.raven/rt/core.qnt`, pass 3-seed Rust-backend simulation (`500 x 32`), violate all 26 reachability witnesses, pass all 15 directed runs, and replay all 185 traces cleanly through generated `quint-odin` typed adapters (decoding inputs only, never sourcing actuals from expected) with tamper rejection and a 3-leg `event_due` mutant. IEEE-754 rounding beyond exact fixtures, weak-memory atomics, callback compliance, and real-time deadlines remain outside formal proofs and rely on Odin compilation, atomic lowering, host contracts, and native tests.

## Non-Blocking Notes

- **M1 (`odin/rt/replay/ring_adapter/raven.model.json` & `ring_driver.odin`):** `w` is in `action.vars` only so `init` reads the starting seed, which keeps `w` out of generated `Expected` (indirectly constrained by `r`, `model`, `slots`, `accepted`, and `wrapped`). Optional future cleanup: add a dedicated `seed_in` variable in `ring.qnt` so `w` can also be compared directly.
- **M3 (`odin/rt/ring.odin:33`):** `CACHE_LINE :: 64` matches `.raven/port-reference/crates/rt/src/ring_buffer.rs` (`#[repr(align(64))]`), whereas Apple Silicon (`Darwin && arm64`) uses 128-byte cache lines (documented as an optional platform refinement in `odin/rt/tests.md:41`).
