# Realtime playback kernel: independent review

Scope: `odin/rt` only, reviewed against `.raven/port-reference/crates/rt/{src,formal}` (commit `fd3d57a`), `odin/rt/design.md`, `odin/rt/implementation.md`, `odin/rt/tests.md`, `AGENTS.md`, `.codex/skills/{odin-coding,raven-quint,raven-lean,raven-ir}/SKILL.md`, and `.agents/skills/odin-package-design/SKILL.md`. All paths are relative to the repository root. No production, test, proof, or spec files were edited.

## Verdict: FAIL (Changes Requested)

The architecture, caller-owned storage model, zero-allocation discipline, and module parity with `crates/rt` are strong, and the `odin/rt/core` extraction surface is cleanly designed. However, `odin/rt` **cannot pass** in its current state due to five blocking issues:

1. **Unmodified `odin/rt` and `odin/rt/core` do not compile** (`odin/rt/core/decisions_test.odin:228` syntax error), which also blocks `odin check`, `bin/raven ir *`, and `deps.py`.
2. **Confirmed production bug in `odin/rt/transport.odin:510-538`**: when an event strictly before `loop_region.end_tick` quantizes to the loop-end frame inside a block, rendering to that frame advances `transport_current_seconds(t) >= end_seconds` without setting `t.pending_wrap = true`, causing `have_loop` to become `false` on the next iteration and **silently dropping the loop wrap** (confirmed by failing test `transport_end_ties_and_quantized_events`).
3. **Lean proof failure**: `odin/rt/proofs/TransportExtra.lean` fails `bin/raven lean prove` (exit 1) due to deprecated `if_neg`/`if_pos` in Lean 4.36 (warnings are errors).
4. **Quint spec failure**: `odin/rt/spec/ring.qnt` fails `quint typecheck` and `quint run` (exit 1) due to operator-precedence errors (`=` vs `or`), plus a semantic bug in `push_one` that marks `wrapped'` on rejected pushes.
5. **Required verification and model-correspondence deliverables are missing**: no Lean proofs over Raven-IR-extracted `RtCore` (outside coordinator's `tests/rt_schedule/Bounds.lean`), no Quint specs importing extracted `rt_core`, no Clock/Transport Quint models, no concrete directed ITF traces, no `quint-odin` typed replay driver or production ITF replay, no tamper-rejection runs, and no mutant runs.

---

## Verification Evidence

Toolchain versions observed in the foreground:
- Odin: `dev-2026-12-nightly:709b1cf`
- Quint: `0.35.0` (`--backend rust`)
- Lean: `4.36.0` (`arm64-apple-darwin24.6.0`)
- Raven CLI: `bin/raven`

### 1. Primary Checks on Unmodified `odin/rt`

| Check | Command | Exit | Result | Complete Log |
|---|---|---:|---|---|
| Core unit tests | `mise exec -- odin test odin/rt/core -out:.raven/rt/review/core-tests -custom-attribute:raven_checked,raven_wrap` | 1 | **FAIL** — syntax error at `odin/rt/core/decisions_test.odin(228:59)` | `.raven/rt/review/core-test.log` |
| Package check | `mise exec -- odin check odin/rt -no-entry-point -custom-attribute:raven_checked,raven_wrap` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/check.log` |
| Package unit tests | `mise exec -- odin test odin/rt -out:.raven/rt/review/rt-tests -custom-attribute:raven_checked,raven_wrap` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/rt-test.log` |
| Package deps check | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/rt --attribute raven_checked --attribute raven_wrap` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/deps.log` |
| Raven IR check | `bin/raven ir check odin/rt/core` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/ir-check.log` |
| Raven IR obligations | `bin/raven ir obligations odin/rt/core` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/ir-obligations.log` |
| Raven IR extract-quint | `bin/raven ir extract-quint odin/rt/core -o .raven/rt/review/core.qnt` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/ir-extract-quint.log` |
| Raven IR extract-lean | `bin/raven ir extract-lean odin/rt/core -o .raven/rt/review/Core.lean` | 1 | **FAIL** — blocked by `decisions_test.odin(228:59)` | `.raven/rt/review/ir-extract-lean.log` |
| Lean `RingBuffer` | `bin/raven lean prove odin/rt/proofs/RingBuffer.lean` | 0 | **PASS** — 46 decls, 24 theorems, axiom audit ok | `.raven/rt/review/lean-RingBuffer.log` |
| Lean `RingExtra` | `bin/raven lean prove odin/rt/proofs/RingExtra.lean` | 0 | **PASS** — 28 decls, 26 theorems, axiom audit ok | `.raven/rt/review/lean-RingExtra.log` |
| Lean `Scheduler` | `bin/raven lean prove odin/rt/proofs/Scheduler.lean` | 0 | **PASS** — 87 decls, 35 theorems, axiom audit ok | `.raven/rt/review/lean-Scheduler.log` |
| Lean `SchedulerExtra` | `bin/raven lean prove odin/rt/proofs/SchedulerExtra.lean` | 0 | **PASS** — 33 decls, 23 theorems, axiom audit ok | `.raven/rt/review/lean-SchedulerExtra.log` |
| Lean `Transport` | `bin/raven lean prove odin/rt/proofs/Transport.lean` | 0 | **PASS** — 42 decls, 21 theorems, axiom audit ok | `.raven/rt/review/lean-Transport.log` |
| Lean `TransportExtra` | `bin/raven lean prove odin/rt/proofs/TransportExtra.lean` | 1 | **FAIL** — deprecated `if_neg`/`if_pos` errors at lines 79, 85 | `.raven/rt/review/lean-TransportExtra.log` |
| Quint typecheck `ring.qnt` | `mise exec -- quint typecheck odin/rt/spec/ring.qnt` | 1 | **FAIL** — QNT000/QNT200 errors (`wrapped' = wrapped or ...`, etc.) | `.raven/rt/review/quint-tc-ring.log` |
| Quint run `ring.qnt` | `mise exec -- quint run odin/rt/spec/ring.qnt --main ring --invariant safe --backend rust --max-samples 200 --max-steps 32 --seed 42` | 1 | **FAIL** — typecheck failure | `.raven/rt/review/quint-run-ring.log` |
| Quint typecheck `scheduler.qnt` | `mise exec -- quint typecheck odin/rt/spec/scheduler.qnt` | 0 | **PASS** | `.raven/rt/review/quint-tc-scheduler.log` |
| Quint run `scheduler.qnt` (`safe`) | `mise exec -- quint run odin/rt/spec/scheduler.qnt --main scheduler --invariant safe --backend rust --max-samples 200 --max-steps 32 --seed 42` | 0 | **PASS** — 200 samples, avg 33.00 steps, no violation | `.raven/rt/review/quint-run-scheduler.log` |
| Quint witnesses `scheduler.qnt` | `quint run ... --invariant <w> --backend rust --max-samples 200 --max-steps 32 --seed 42` for all 4 witnesses | 1 (expected) | **PASS (expected negative)** — all 4 violated (`witness_no_ties`, `witness_never_zero_block`, `witness_never_finished`, `witness_never_seek_back`) | `.raven/rt/review/quint-witness-*.log` |
| ITF replay / tamper / mutants | Not implemented | N/A | **NOT IMPLEMENTED (FAIL)** | None |

### 2. Diagnostic Probes on Staged Copies under `.raven/rt/review/`

To surface all issues hidden behind the `decisions_test.odin:228` syntax error without modifying `odin/rt`, read-only copies were probed under `.raven/rt/review/probe-rt` and `.raven/rt/review/probe-ring.qnt`. **These do not count as passes for `odin/rt`**; they exist solely to make the findings below complete and actionable.

| Probe | Modification in Staged Copy Only | Exit | Observation | Complete Log |
|---|---|---:|---|---|
| Core tests | Parenthesize `[?]u8{...}` at `decisions_test.odin:228` | 0 | 9/9 tests pass (11.1 ms) | `.raven/rt/review/probe-core-test.log` |
| Package check | Same | 0 | Compiles with 1 compiler warning (`concurrency_test.odin:222`) | `.raven/rt/review/probe-check.log` |
| Package tests (default) | Same | 1 | 61/62 pass; **1 fail**: `rt.transport_end_ties_and_quantized_events` | `.raven/rt/review/probe-rt-test.log` |
| Package tests (bad memory) | Same (`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) | 1 | 61/62 pass, zero bad-memory reports; same 1 fail | `.raven/rt/review/probe-rt-mem.log` |
| Package tests (`-o:speed`) | Same (`-o:speed`) | 1 | 61/62 pass (106.0 ms); median 250 ns (64f), 459 ns (128f), 1875 ns (512f); same 1 fail | `.raven/rt/review/probe-rt-opt.log` |
| Raven IR full pipeline | Same (`check`, `obligations`, `extract-quint`, `check-quint`, `quint check`, `extract-lean`, `check-lean`, `lean olean`) | 0 | 0 enums, 0 structs, 5 consts, 28 procs, 23 obligations; Lean definition audit ok (57 decls) | `.raven/rt/review/probe-ir-check.log`, `.raven/rt/review/probe-ir-obligations.log`, `.raven/rt/review/probe-olean.log` |
| Coordinator `Bounds.lean` | Concatenated `ProbeCore.lean` + `tests/rt_schedule/Bounds.lean` | 0 | Axiom audit ok (68 decls, 11 theorems) | `.raven/rt/review/probe-bounds.log` |
| Transport fix hypothesis | Also set `t.pending_wrap = true` when `have_loop && distance == loop_distance` in `distance > 0` branch | 0 | **62/62 tests pass** in 61.9 ms | `.raven/rt/review/probe-rt-fixed.log` |
| `ring.qnt` paren + wrap fix | Parenthesize `or` RHS on lines 75/94/96 and keep `wrapped'` unchanged on rejected `push_one` | 0 / 1 (expected) | Typecheck ok, `safe` passes (200 samples, 33 steps), all 4 witnesses violated | `.raven/rt/review/probe-quint-ring.log` |

---

## Actionable Findings

### F1 [Blocker — Build & IR] Syntax error in `odin/rt/core/decisions_test.odin:228`
- **Location:** `odin/rt/core/decisions_test.odin:228`
- **Issue:** `for note in [?]u8{0, 1, 63, 64, 127, 128, 200, 255} {` is rejected by Odin (`Syntax Error: Expected 1 expression`) because a compound literal directly in a `for` header requires parentheses. Because `odin/rt` imports `core`, this single line blocks `odin test`, `odin check`, `bin/raven ir *`, `mise run verify:rt-core`, `mise run test:rt-native`, and `deps.py`.
- **Action:** Parenthesize the literal: `for note in ([?]u8{0, 1, 63, 64, 127, 128, 200, 255}) {` (or bind to a local variable).

### F2 [Blocker — Production Bug] Quantized pre-end event drops loop wrap in `odin/rt/transport.odin`
- **Location:** `odin/rt/transport.odin:510-538`
- **Issue:** In `transport_process_block`, when `have_loop` is true and an event strictly before `loop_region.end_tick` quantizes to the same frame as the loop end (`distance == loop_distance`, with `distance > 0` and `distance < remaining`), lines 530-535 render `distance` frames and advance `t.run_frames += distance`, then dispatch the event and `continue`. On the next iteration, `transport_current_seconds(t)` is now `>= end_seconds` (exact equality or slightly past when `loop_distance` rounded up), while `t.pending_wrap` is still `false`. Line 514 (`else if transport_current_seconds(t) < end_seconds`) therefore evaluates to `false`, setting `have_loop = false`. The loop wrap is silently skipped, playback escapes past `loop_region.end_tick`, and end-tick events (which must lose to the wrap) fire.
- **Observed failure:** `rt.transport_end_ties_and_quantized_events` fails with `tr.nev = 3` (expected 7), `loop_pass = 0` (expected 3), and end-tick event `id = 3` erroneously dispatched (`.raven/rt/review/probe-rt-test.log`).
- **Action:** In the `if distance > 0` block at `odin/rt/transport.odin:530-535`, record that the loop-end frame has been reached:
  ```odin
  if have_loop && distance == loop_distance {
      t.pending_wrap = true
  }
  ```
  Remaining events with `tick < loop_region.end_tick` then still dispatch at `offset` (`loop_distance = 0`, `distance = 0`), after which `else if have_loop` wraps via `transport_do_wrap` (which clears `t.pending_wrap` via `seek_internal`). Confirmed to resolve `transport_end_ties_and_quantized_events` with 62/62 tests passing in `.raven/rt/review/probe-rt-fixed.log`. Also add a regression test where `loop_end` rounds up (non-integer loop length, e.g. 2.6 frames -> 3 frames) with a pre-end event quantized to frame 3 so `transport_current_seconds(t) > end_seconds` is explicitly covered.

### F3 [Blocker — Lean Proof] Deprecated `if_neg`/`if_pos` in `odin/rt/proofs/TransportExtra.lean`
- **Location:** `odin/rt/proofs/TransportExtra.lean:79,85`
- **Issue:** `bin/raven lean prove` treats warnings as errors. Lean 4.36 rejects `if_neg` and `if_pos` as deprecated (`Use ite_eq_right instead` / `Use ite_eq_left instead`), causing exit 1 (`.raven/rt/review/lean-TransportExtra.log`).
- **Action:** Replace `rw [if_neg hn]` with `rw [ite_eq_right]; intro h'; exact False.elim (hn h')` (or `simp [hn]`) and `rw [if_pos ⟨h, Nat.le_refl e⟩]` with `simp [h]`. Re-run `bin/raven lean prove odin/rt/proofs/TransportExtra.lean` and verify axiom audit passes with exit 0.

### F4 [Blocker — Quint Spec] Typecheck and semantic bugs in `odin/rt/spec/ring.qnt`
- **Location:** `odin/rt/spec/ring.qnt:75,94,96` (cascading to `86,179,189`)
- **Issue:**
  1. In Quint, `=` has higher precedence than `or`, so `wrapped' = wrapped or (...)` and `rejected_push' = rejected_push or (...)` parse as `(var' = var) or (...)`, producing `QNT200` and `QNT000` errors (`.raven/rt/review/quint-tc-ring.log`).
  2. On line 75 (`push_one`), `wrapped' = wrapped or ((w + 1) % MOD < w)` executes even in the `else` (buffer full, rejected push) branch where `w' = w` does not advance. A rejected push at `w == 31` falsely sets `wrapped' = true`.
  3. Per `raven-quint` skill and `design.md`, `push_bulk(n)` and `pop_bulk(n)` do not record input `n` in the post-state, and `close`/`abandoned`/`drain` are not modeled.
- **Action:** Parenthesize all RHS `or` expressions, move `wrapped'` inside the `if`/`else` branches of `push_one` (keeping `wrapped' = wrapped` on rejection), and record action inputs (including `n`) and close/drain state in the post-state. Re-run `quint typecheck` and `quint run --backend rust` for `safe` and all 4 reachability witnesses.

### F5 [Blocker — Missing Required Verification & Model Correspondence]
Per the task specification, `odin/rt/design.md` (lines 65-86), and `.codex/skills/{raven-ir,raven-quint}/SKILL.md`, the following deliverables are missing and required:
1. **Lean proofs over extracted `RtCore`:** All six files in `odin/rt/proofs/` prove standalone mathematical contracts without importing the Raven-IR-extracted `Core.lean`. Only coordinator's `tests/rt_schedule/Bounds.lean` links 3 theorems (`sat_add_exact`, `block_end_total`, `right_boundary_pending`) to extracted `RtCore`. Extract `odin/rt/core` into `.raven/rt/` (never outside `.raven`), verify freshness with `bin/raven ir check-lean`, and prove both success and fault (`none`) conditions for the remaining extracted `RtCore` procedures (`sat_incr_u32`, `ring_capacity_for`, `ring_len`, `ring_advance`, `ring_slot`, `ring_free_space`, `ring_transfer_count`, `ring_first_chunk`, `event_offset`, `frames_until`, `loop_wrap_tick`, `trainer_steps`, `note_key_valid`, `note_word`, `note_bit`, `mask_release`, `mask_keep`) with `bin/raven lean prove` and axiom audit.
2. **Quint coverage for extracted `rt_core`, Clock/Trainer, and Transport:** Currently only `ring.qnt` (broken) and `scheduler.qnt` exist, both handwritten and disconnected from extracted `rt_core`. Add Quint specs that import the extracted `rt_core` module (checked with `bin/raven ir check-quint`) and cover Clock/Trainer and Transport (command ring, loop wrap, pending boundary, pause/resume/stop, `Carry_Held_Notes` vs `Release_All`, active notes, trainer clamp, and reachability witnesses for full, wrap, ties, pause, both seek policies, and trainer clamp).
3. **Concrete directed traces + `quint-odin` typed ITF replay + tamper rejection:** Generate concrete directed and seeded random ITF traces via standalone Quint 0.35 `--backend rust`, build a typed `quint-odin` replay driver (decoding only inputs, comparing all observables at init and every step against production `odin/rt`), and execute tamper-rejection tests (independently altering an initial field, a later expected event/order, and an action; requiring nonzero exit at the affected step). Keep generated adapters, extractions, traces, binaries, and logs under `.raven/rt/`.
4. **Mutant runs:** Stage a mutated copy of `odin/rt/core` under `.raven/rt/` (e.g. flipping a boundary comparison), re-extract, and verify (a) invariant violation in Quint, (b) replay divergence on clean traces, and (c) named Lean theorem failure on the unchanged proof file.

### F6 [High — Safety & Defensive Boundaries] Nil-pointer, bounds, and visibility gaps
1. **`odin/rt/ring.odin:287-303` (`consumer_drain`):** Does not check `apply == nil`. If `budget > 0`, `count > 0`, and `apply == nil`, line 299 crashes with a nil-proc call. Compare `consumer_discard` (`visit != nil` guard) and `sink_ready`. Add `if budget <= 0 || apply == nil { return 0 }` before loading/consuming.
2. **`odin/rt/scheduler.odin:131` (`scheduler_process_block`):** Checks `sink.on_event == nil || sink.render == nil` without checking `sink == nil`, unlike `transport.odin:371` (`sink_ready`). Passing `nil` for `sink` with `frames > 0` will dereference nil. Change to `if sink == nil || sink.on_event == nil || sink.render == nil`.
3. **`odin/rt/notes.odin:75-81` (`notes_next`):** Parameter `from` is signed `int`. Passing `from < 0` yields `ch := k >> 7` (`-1`), panicking with an out-of-bounds index on `n.words[ch][word]`. Clamp `if k < 0 { k = 0 }` at entry.
4. **`odin/rt/transport.odin:458` (`transport_do_wrap`):** Publicly exported, unlike internal peers `dispatch_event`, `seek_internal`, `release_all`, and does not check `sink_ready(sink)` or `t.loop_region.enabled`. Mark `@(private = "file")` (or guard inputs if intended to be public).

### F7 [Medium — Compiler Warning & Test Runner Hygiene]
1. **Atomic ordering warning (`odin/rt/concurrency_test.odin:222`, `68`, `422`):** Odin warns: `'s.cancel' is written with release ordering, but it is only loaded with relaxed ordering, so the release orders nothing`. Load `s.cancel` (and `s.fail`) with `.Acquire` in `stress_stopped`, or store `s.cancel` with `.Relaxed` since no payload accompanies the cancel flag.
2. **External timeout command in `odin/rt/tests.md:53` and `odin/rt/implementation.md:39`:** `odin test ... -out:.raven/rt/tests` deletes the compiled binary upon exit unless `-keep-executable` is passed, so running `timeout 300 .raven/rt/tests` afterward fails with exit 127 (`No such file or directory`; observed in `.raven/rt/review/probe-rt-timeout.log`). Pass `-keep-executable` to `odin test` (or run `timeout 300 mise exec -- odin test ...`). Note `/opt/homebrew/bin/timeout` is available in this environment.
3. **Concurrent second producer handle in negative control (`odin/rt/concurrency_test.odin:416`):** The main thread calls `producer_is_full(ring_producer(&r))` while `stress_producer` is active. Because `producer_is_full` only performs atomic loads this is not UB, but it bends the single-producer endpoint rule; consider polling `consumer_is_full` or documenting this as an observer-only test poll.

### F8 [Medium — Test & Measurement Coverage Gaps vs `design.md`]
1. **Independent inverse arithmetic (`odin/rt/clock_test.odin`):** `clock_matches_exact_rational_arithmetic` checks forward `tick -> sample` against exact `u128` rational sums (`ref_frames`), but does not implement the independent linear inverse search for `sample -> tick` specified in `design.md` (line 95); `sample_to_tick` is currently tested only via production roundtrip and spot values.
2. **`SetLoop` clearing `pending_wrap` (`odin/rt/transport_test.odin:483-488`):** The comment states "Seek and SetLoop invalidate a pending boundary", but only `cmd_seek_tick(12)` is exercised. Add an explicit assertion that `cmd_set_loop` clears `transport_has_pending_wrap`.
3. **Efficiency benchmark scope (`odin/rt/transport_test.odin:892-929`):** `transport_timing_report` measures only one scenario (dense ties + wrap) at 64/128/512 frames and does not report overrun counts. `design.md` (line 99) calls for separate optimized measurements (`-o:speed`) across empty, dense, wrap, seek, and full drain scenarios, reporting configuration, iterations, median, p99, max, operations, storage, budget comparison, and overruns.

### F9 [Low — Platform & Defensive Notes]
1. **Apple Silicon cache-line size (`odin/rt/ring.odin:33`):** `CACHE_LINE :: 64` matches the Rust reference (`#[repr(align(64))]`) and `ring_counters_on_separate_cache_lines`, but Apple Silicon (`arm64` macOS) has 128-byte cache lines, so `write_pos` and `read_pos` share a 128-byte line on M-series hardware. Consider `#align(128)` on `ODIN_OS == .Darwin && ODIN_ARCH == .arm64` (updating the layout test accordingly) if eliminating Apple Silicon false sharing is desired.
2. **`transport_init` tempo guard (`odin/rt/transport.odin:178`):** Checks `!(tempo.sample_rate > 0)` but not `!is_finite(tempo.sample_rate)` or `tempo.ppqn == 0` in case a caller passes a hand-populated `Tempo_Map`.

---

## Independent Audit Summary

### Functional Parity vs `.raven/port-reference/crates/rt`
- **`ring_buffer.rs` -> `odin/rt/ring.odin`:** Complete parity (`try_push`, `push_slice`, `try_pop`, `pop_slice`, `peek`, `clear`, `capacity`, `len`, `free_space`, `is_empty`, `is_full`, `is_abandoned`), cleanly adapted to caller-owned backing slices without `Arc`/heap allocation, plus explicit `producer_close`/`consumer_close`, `consumer_discard` visitation for resource tokens, budgeted `consumer_drain`, and `ring_init_at` for rollover testing. Power-of-two rounding (`0 -> 1`), two-chunk wrap copies, and wrapping-counter occupancy match the reference.
- **`clock.rs` -> `odin/rt/clock.odin`:** Complete parity (`Tempo_Change`, `Clock_Error`, `Tempo_Map`, `Speed_Trainer`, `sample_rate`, `ppqn`, `bpm_at_tick`, `tick_to_seconds`, `tick_to_sample_f64`, `tick_to_sample`, `sample_to_tick_f64`, `sample_to_tick`, `ratio_for_pass`), with stronger validation (`Invalid_Slope`, `Invalid_Segment_Base`, horizon check, saturation on overflow via `round_half_up_u64`).
- **`scheduler.rs` -> `odin/rt/scheduler.odin`:** Complete parity (`Timed_Event`, `Event_Sink`, `Sample_Scheduler`, `playhead`, `remaining_events`, `is_finished`, `seek`, `process_block`), plus deterministic stability by input index, in-block `offset` passed to `on_event`, and `Block_Status` validation. Matches coordinator's `tests/rt_schedule/main.odin` interface exactly.
- **`transport.rs` -> `odin/rt/notes.odin` & `odin/rt/transport.odin`:** Complete parity (`Active_Notes` in 256 bytes, `Note_Action`, `Loop_Region`, `Seek_Policy`, all 8 `Transport_Command` variants, `Transport_Snapshot`, `Tick_Event`, `Transport_Sink`, `Transport`, `apply_command`, `drain_commands`, `process_block`), improved with checkpointed O(log N + K) seeks and run-anchored drift-free timing — **except for F2**, which breaks quantized events at loop end.

### Ownership, Allocation, and Concurrency
- **Zero allocation:** No heap allocation, dynamic arrays, maps, `core:fmt`, `core:os`, locks, or `context.allocator` usage exist in any production file (`odin/rt/core/decisions.odin`, `odin/rt/{util,ring,clock,scheduler,notes,transport}.odin`). Only `base:intrinsics`, `core:math` (`math.floor`), and `core` (`rt_core`) are imported by production code.
- **Bad-memory & counting-allocator checks:** In the staged probe, `alloc_counter_positive_control` confirms the counting allocator catches both `context.allocator` and `context.temp_allocator`, all hot-path allocation tests report 0 calls and 0 bytes (including both worker threads in all 6 concurrency stress tests), and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` reports zero leaks or bad frees.
- **Atomic synchronization:** Ring producer/consumer memory orderings are sound: own counter loaded `.Relaxed`, peer counter loaded `.Acquire`, payload copied, own counter published `.Release`. Close flags use `.Release`/`.Acquire`. `Padded_U64` is 64-byte aligned (`#assert(size_of(uintptr) >= 8)`).
- **Preparation atomicity:** All four `*_init` procedures validate inputs and storage before writing to the target struct, preserving the previous instance on error.

### Proof and Model Correspondence
- **Proven mathematically (Lean 4.36, axiom audit clean):** `RingBuffer.lean`, `RingExtra.lean`, `Scheduler.lean`, `SchedulerExtra.lean`, `Transport.lean`.
- **Failing Lean:** `TransportExtra.lean` (F3).
- **Simulated in Quint 0.35 (`--backend rust`):** `scheduler.qnt` (`safe` holds over 200 samples x 32 steps; all 4 reachability witnesses violated).
- **Failing Quint:** `ring.qnt` (F4).
- **Missing bridge:** Extracted `RtCore` proofs, Clock/Transport Quint models, directed traces, `quint-odin` ITF replay, tamper rejection, and mutants (F5).
- **Trust boundary:** Lean theorems cover only their standalone mathematical statements (and, once F5 is completed, the extracted `RtCore` text). IEEE-754 floating-point conversions, weak-memory atomics, callback adherence, and host deadline budgets lie outside the formal proofs and rely on Odin compilation, atomic lowering, and native tests.
