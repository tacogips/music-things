# Realtime playback kernel: review-loop report

Scope: `odin/rt` only, reviewed against `odin/rt/design.md`, `.raven/port-reference/crates/rt/{src,formal}` (commit `fd3d57a`), previous `odin/rt/review.md` and `odin/rt/review-loop.md`, `odin/rt/check.py`, `.raven/port-check.log`, `.raven/rt/*.log`, `AGENTS.md`, and `.codex/skills/{odin-coding,raven-quint,raven-lean,raven-ir}/SKILL.md`. All paths are relative to the repository root. Only `odin/rt/review-loop.md` was written.

## Verdict: NOT APPROVED (`approved: false`)

Pass 2 cleanly resolved three previous items: `odin/rt/check.py` now uses pinned `.raven/raven` (built via `mise run build:port-raven`) and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` on both `odin/rt/core` and `odin/rt` (R4); all four F2/F6 regression tests were added and pass, bringing native tests to 68/68 (R6); `check.py` now checks scalar tampering at both step 0 and the final step across all 80 traces (198/198 checks passing); and `odin/rt/concurrency_test.odin:416` now polls `consumer_is_full(ring_consumer(&r))`.

However, `odin/rt` **cannot be approved** because the core formal-bridge, model/replay coverage, directed/mutant verification, and clock/efficiency acceptance criteria from `odin/rt/design.md`, `AGENTS.md`, and `odin/rt/review.md` remain unresolved:

1. **No Lean proofs over Raven-IR-extracted `RtCore` and no extraction/freshness steps in `check.py` (R1 — Blocker):** All six `odin/rt/proofs/*.lean` files remain standalone mathematical models; 25 of 28 extracted `RtCore` procedures (and their 23 fault obligations) have no Lean proofs over extracted text, and `odin/rt/check.py` never runs `ir extract-lean`, `ir check-lean`, `lean olean`, `ir extract-quint`, or `ir check-quint`.
2. **No extracted `rt_core`, Clock/Trainer, or Transport Quint specs or ITF replay, and no codegen adapter freshness (R2 — Blocker):** Only standalone `odin/rt/spec/ring.qnt` (still omitting `close`/`abandoned`/`drain`) and `odin/rt/spec/scheduler.qnt` exist; neither imports extracted `rt_core`; Clock/Trainer and Transport have zero Quint/ITF coverage; and `odin/rt/replay/` uses hand-written decoders instead of `raven-quint codegen` + `check-codegen`.
3. **Missing concrete directed ITF traces, list/action tamper checks, and staged mutant verification (R3 — Blocker):** `odin/rt/check.py` generates no fixed-sequence directed ITF traces, tampers only one scalar (`accepted`/`cursor`) without tampering list/order (`out`/`model`/`slots`/`dispatched`/`offsets`) or action (`op`/input) fields, and runs no staged mutant checks (Quint invariant counterexample + replay divergence + named Lean theorem failure).
4. **Unresolved Clock inverse-search test and `-o:speed` multi-scenario timing/overrun benchmarks (R5 — Medium):** `odin/rt/clock_test.odin` still lacks an independent `u128` linear inverse search for `sample -> tick`, and `odin/rt/transport_test.odin` still times only one unoptimized dense+wrap scenario without operation or overrun counts.
5. **Stale package docs (R7 — Low):** `odin/rt/tests.md` retains outdated "not run / no replay driver" tables, and `odin/rt/implementation.md:14` states `concurrency_test.odin:416` was unchanged even though it was updated.

---

## Verification Evidence Reviewed

Toolchain versions confirmed in `.raven/rt/odin-version.log` and `.raven/rt/quint-version.log`:
- Odin: `dev-2026-12-nightly:709b1cf`
- Quint: `0.35.0` (standalone CLI, `--backend rust`)
- Lean: `4.36.0` (via `.raven/raven`)

### Passing Checks in `.raven/port-check.log` and `.raven/rt/*.log`

| Check | Exit | Observed Result | Complete Log |
|---|---:|---|---|
| `.riela/workflows/rt-engine-loop/replay_probe.py` | 0 | 20-sample `ring` & `scheduler` Rust-backend traces replayed (25 steps each, `leaks=0 bad_frees=0`); tamper rejected at step 0 (`accepted`/`cursor`), step 24 (`accepted`/`cursor`), and step 1 (`op`) | `.raven/port-check.log` (L1–15) |
| `mise run test:rt-native` | 0 | 68/68 tests pass in 79.23 ms with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees | `.raven/port-check.log` (L16–30) |
| `mise run test:rt-reference` | 0 | Rust reference `SampleScheduler` and native `odin/rt` matched across 61,440 schedules | `.raven/port-check.log` (L31–38) |
| `mise run test` (`verify:rt-core` + `test:rt-native` + Raven suite) | 0 | 68/68 native tests pass; `verify:rt-core` via `.raven/raven`: 28 procs, 23 obligations, `Core.lean` definition audit ok (57 decls), `Checked.lean` (`Bounds.lean`) axiom audit ok (68 decls, 11 theorems) | `.raven/port-check.log` (L39–175) |
| `mise exec -- python -B odin/rt/check.py` | 0 | **198 passed, 0 failed**: `build-port-raven` (`.raven/raven`), `odin-test-core` (9/9, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), `odin-test-rt` (68/68, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), `odin-check` (0 warnings), 6/6 Lean proofs via `.raven/raven` (all axiom audits clean), `ir-check` & `ir-obligations` via `.raven/raven`, `quint-tc` & 3-seed `quint-run` (`500 x 32`, `--backend rust`) for `ring` and `scheduler`, 8/8 reachability witnesses violated, `itf-replay` (80 traces, `leaks=0 bad_frees=0`), 160/160 `itf-tamper-{first,last}-*` rejected at step 0 and final step | `.raven/port-check.log` (L217–419), `.raven/rt/*.log` |
| Read-only package boundary check (`deps.py odin/rt`) | 0 | Only `odin/rt` and `odin/rt/core`; production files import only `base:intrinsics`, `core:math`, and `core`; no generated files outside `.raven` | Foreground review run |

### Status of Previous Findings (`odin/rt/review.md` & `odin/rt/review-loop.md`)

| ID | Finding | Current Status |
|---|---|---|
| F1–F3, F6, F7.1, F8.2, F9.2 | Build/syntax, F2 production loop-wrap fix, `TransportExtra.lean`, nil/bounds/visibility, atomic warning, `SetLoop` pending-wrap, `transport_init` tempo guards | **Resolved** |
| R4 | Use `.raven/raven` (`mise run build:port-raven`) and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in `check.py` | **Resolved** (`odin/rt/check.py:24-25,97,106-122`) |
| R6 | Equal-rounded-distance loop wrap test + F6 guard tests | **Resolved** (`transport_wrap_survives_equal_rounded_distance`, `ring_drain_nil_apply_consumes_nothing`, `scheduler_nil_sink_is_rejected`, `notes_next_negative_cursor_starts_at_zero`; 68/68 pass) |
| F7.3 | Concurrent second producer handle in `concurrency_test.odin:416` | **Resolved** (now polls `consumer_is_full(ring_consumer(&r))`) |
| R1 (F5.1) | Lean proofs over Raven-IR-extracted `RtCore` + `ir extract-*/check-*` in `check.py` | **Unresolved (Blocker)** |
| R2 (F5.2, F4.3) | Extracted `rt_core` + Clock/Trainer + Transport Quint specs, ring close/drain, full replay coverage, `raven-quint codegen` | **Unresolved (Blocker)** |
| R3 (F5.3, F5.4) | Directed ITF traces, list/`op` tamper checks in `check.py`, staged mutant runs | **Partly resolved (Blocker)** — step-0 + final scalar tamper added; directed traces, list/`op` tamper, and mutants remain missing |
| R5 (F8.1, F8.3) | Independent `u128` linear inverse search (`sample -> tick`) and `-o:speed` multi-scenario timing/overruns | **Unresolved (Medium)** |
| R7 (F7.2, F9.1) | Stale `tests.md` / `implementation.md` note; optional Apple Silicon 128B cache line | **Partly resolved (Low)** |

---

## Specific Repairs Required

### R1 [Blocker — Proof Correspondence] Extract `odin/rt/core` and prove Lean contracts over extracted `RtCore`
- **Gap:** `odin/rt/proofs/{RingBuffer,RingExtra,Scheduler,SchedulerExtra,Transport,TransportExtra}.lean` prove standalone mathematical models without importing or referencing the Raven-IR extraction of `odin/rt/core/decisions.odin`. Outside coordinator's 3 theorems in `tests/rt_schedule/Bounds.lean`, 25 of 28 extracted `RtCore` procedures (and their 23 `No_Overflow`/`Shift_In_Range`/`Div_Nonzero` obligations) have no Lean proofs over the extracted code. `odin/rt/check.py` does not run `ir extract-lean`, `ir check-lean`, `lean olean`, `ir extract-quint`, or `ir check-quint`.
- **Repair:**
  1. Add a Lean proof module under `odin/rt/proofs/` (e.g., `odin/rt/proofs/CoreBridge.lean`, staged alongside `.raven/rt/Core.lean` under `.raven/rt/` so no generated files exist outside `.raven`) proving both functional contracts and fault (`none` / no-fault) conditions for all 28 extracted `RtCore` procedures: `sat_add`, `sat_incr_u32`, `ring_capacity_request_ok`, `ring_capacity_for`, `ring_len`, `ring_advance`, `ring_slot`, `ring_is_empty`, `ring_is_full`, `ring_free_space`, `ring_transfer_count`, `ring_first_chunk`, `block_end`, `event_due`, `event_offset`, `frames_until`, `boundary_fires_now`, `boundary_pending`, `event_precedes_wrap`, `loop_is_active`, `needs_rebase`, `loop_wrap_tick`, `trainer_steps`, `note_key_valid`, `note_word`, `note_bit`, `mask_release`, `mask_keep`.
  2. In `odin/rt/check.py`, run `.raven/raven ir extract-lean odin/rt/core -o .raven/rt/Core.lean`, `.raven/raven ir check-lean odin/rt/core .raven/rt/Core.lean`, `.raven/raven lean olean .raven/rt/Core.lean`, `.raven/raven lean prove` on the staged `CoreBridge` file (requiring clean axiom audit), and `.raven/raven ir extract-quint odin/rt/core -o .raven/rt/core.qnt` + `.raven/raven ir check-quint odin/rt/core .raven/rt/core.qnt`.

### R2 [Blocker — Model & Replay Coverage] Add extracted `rt_core`, Clock/Trainer, and Transport Quint specs + `codegen` ITF replay
- **Gap:** Only standalone `odin/rt/spec/ring.qnt` and `odin/rt/spec/scheduler.qnt` exist; neither imports extracted `rt_core`; Clock/Trainer and Transport have zero Quint/ITF coverage (`odin/rt/design.md` L77–86); `ring.qnt` and `ring_driver.odin` omit `producer_close`/`consumer_close`/`is_abandoned`/budgeted `drain` and never cross `2^64` in production `u64` counters; `scheduler_driver.odin` omits `scheduler_remaining_events` and `scheduler_is_finished`; and `odin/rt/replay/` uses hand-written decoders instead of `raven-quint codegen` + `check-codegen`.
- **Repair:**
  1. Connect Quint models to the extracted `.raven/rt/core.qnt` (staged under `.raven/rt/`), asserting `faulted == false` / no unexpected overflow alongside independent behavioral invariants.
  2. Extend `odin/rt/spec/ring.qnt` and `odin/rt/replay/ring_driver.odin` to cover `producer_close`, `consumer_close`, `is_abandoned`, and budgeted `drain`/`discard`, and map near-rollover seeds (e.g., `seed >= 28` -> `max(u64) - 31 + seed`) so production `u64` counters actually wrap across `2^64` during replay.
  3. Add Quint specs and replay drivers for:
     - **Clock/Trainer:** exact scaled-integer rational tempo map fixture and pass ratios replayed against production `Tempo_Map` and `Speed_Trainer`, comparing rounded integer outputs exactly.
     - **Transport:** real command ring enqueue/drain, loop region, `Carry_Held_Notes` vs `Release_All`, speed trainer, pending boundary across block end and pause, snapshot, cursor, active keys, ordered events/offsets/note-offs, and reachability witnesses for `full`, `wrap`, `ties`, `pause`, both seek policies, and trainer clamp.
  4. In `odin/rt/replay/scheduler_driver.odin`, also compare `scheduler_remaining_events` and `scheduler_is_finished`.
  5. Use `raven-quint codegen` (with manifests and generated adapters staged under `.raven/rt/` or freshness-checked with `.raven/raven quint check-codegen`) per `design.md` L119 and `.codex/skills/raven-quint/SKILL.md`.

### R3 [Blocker — Directed Traces, Tamper Breadth, and Mutants] Complete verification harness in `odin/rt/check.py`
- **Gap:**
  1. No concrete directed ITF traces (fixed deterministic action sequences) exist; only witness counterexamples and random traces are replayed.
  2. `odin/rt/check.py:195-215` tampers only one scalar (`accepted` or `cursor`) at step 0 and the final step, never tampering expected list/order fields (`out`, `model`, `slots`, `dispatched`, `offsets`, transport outputs) or action fields (`op` or inputs).
  3. No staged mutant verification exists (`design.md` L86, `.codex/skills/raven-ir/SKILL.md` L51–55).
- **Repair:**
  1. Generate deterministic directed ITF traces via standalone Quint 0.35 `--backend rust` under `.raven/rt/directed/` (covering rollover, bulk wrap, scheduler ties/seek, clock boundaries, and transport wrap/pending-pause/carry-vs-release-all) and replay them alongside seeded random traces.
  2. Expand `check.py` tamper checks for every model to independently corrupt: (a) an initial field at step 0, (b) a later expected list/event-order field (`out`/`model`/`dispatched`/`offsets`/transport outputs), and (c) an action (`op` or input), asserting nonzero exit and exact step/kind/field diagnostics.
  3. Add a staged mutant step in `check.py` operating strictly under `.raven/rt/`: mutate a production boundary comparison in a temporary copy of `odin/rt/core` (e.g., `event_due` `sample < end` -> `sample <= end`), re-extract, and assert (a) a Quint invariant violation, (b) replay divergence on clean traces, and (c) a named Lean theorem failure on the unchanged proof file.

### R5 [Medium — Independent Inverse Arithmetic & Optimized Efficiency Measurements]
- **Gap:**
  1. `odin/rt/clock_test.odin:231-276` (`clock_matches_exact_rational_arithmetic`) checks forward `tick -> sample` against `u128` rationals, but still omits the independent linear inverse search for `sample -> tick` (`design.md` L95).
  2. `odin/rt/transport_test.odin:958-996` (`transport_timing_report`) runs only in unoptimized debug `odin test` (where `frames=512` hit `p99=2.07ms` / `max=6.67ms` in `.raven/port-check.log:49`), measures only one dense+wrap scenario, and omits operation counts and overrun counts (`design.md` L99).
- **Repair:**
  1. Add an independent `u128` rational linear-search inverse (`ref_tick_for_sample`) in `odin/rt/clock_test.odin` over multi-segment, 44.1/48 kHz, fractional-BPM, and non-unit-speed fixtures, asserting exact integer `tempo_sample_to_tick` outside half-ties and checking fractional error separately.
  2. Add `-o:speed` measurements (invoked from `check.py` and logged under `.raven/rt/`) covering `empty`, `dense`, `wrap`, `seek`, and `full drain` at `64`, `128`, and `512` frames, reporting configuration, iterations, median, p99, max, operations, storage, `F/rate` budget, and overrun count.

### R7 [Low — Package Documentation Hygiene]
- Clean up stale sections in `odin/rt/tests.md` (which still report tests/Lean/Quint/replay as unrun/missing) and correct `odin/rt/implementation.md:14` (which says `concurrency_test.odin:416` was unchanged). Optionally align `Padded_U64` (`odin/rt/ring.odin:33`) to 128 bytes on `Darwin && arm64` to match Apple Silicon cache lines (currently 64 bytes, matching Rust reference).

---

## Parity, Safety, Concurrency, and Leak Audit

- **Functional parity vs `.raven/port-reference/crates/rt`:** Strong parity across all four modules (`ring_buffer.rs` -> `ring.odin`, `clock.rs` -> `clock.odin`, `scheduler.rs` -> `scheduler.odin`, `transport.rs` -> `notes.odin` + `transport.odin`) with explicit caller-owned storage, stronger preparation validation and overflow saturation, checkpointed `O(log N + K)` seeks, run-anchored drift-free timing, and pending-wrap preservation across exact block splits and quantized pre-end events. Differential tests against compiled Rust `SampleScheduler` matched 61,440/61,440 schedules.
- **Zero-allocation & leak discipline:** Production files (`odin/rt/{util,ring,clock,scheduler,notes,transport}.odin`, `odin/rt/core/decisions.odin`) contain zero heap allocations, dynamic containers, locks, formatting, or OS calls, importing only `base:intrinsics`, `core:math`, and `core`. Calibrated counting allocators (`context.allocator` and `context.temp_allocator`, verified by `alloc_counter_positive_control`) record 0 calls and 0 bytes across all hot paths and worker threads; both `odin test` runs pass with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `replay` passes with `leaks=0 bad_frees=0`.
- **Concurrency:** SPSC ring synchronization (`Relaxed` own / `Acquire` peer / payload copy / `Release` own; `Release`/`Acquire` close flags) is sound. Two-thread deterministic stress tests cover `C=64` (100,000 scalar + mixed), `C=1` and `C=4` near `u64` rollover, concurrent refill during clear/drain, paired checksums, finite spin budgets, 30 s monotonic watchdog, and cancel negative control (now without a second producer handle).
- **Trust boundary:** Lean proofs currently verify standalone mathematical models plus coordinator's 3 `Bounds.lean` theorems over extracted `RtCore`; Quint simulation and ITF replay currently cover only standalone `ring` (without close/drain) and `scheduler`. IEEE-754 rounding, weak-memory atomics, callback compliance, and real-time deadlines remain outside formal proofs and rely on Odin compilation, atomic lowering, host contracts, and native tests.
