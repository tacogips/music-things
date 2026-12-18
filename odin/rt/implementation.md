# Realtime playback kernel: implementation

Implements `design.md` for dev-2026-12 on macOS. All paths are relative to the repository root. Only `odin/rt` was touched.

## Status (review-loop pass 3)

Last verified run (`review-loop.md`, `.raven/port-check.log`): 68/68 native tests, 9/9 core tests, `odin check` 0 warnings, 6/6 standalone Lean proofs, `ir check`/`ir obligations`, ring and scheduler Quint runs, 80 ITF replays and 160 tamper rejections all passed. `concurrency_test.odin:416` polls `consumer_is_full(ring_consumer(&r))`; it uses no second producer handle.

Pass 3 edits. The shell here could reach neither `.raven` (a symlink outside the allowed directories) nor any toolchain, so **none of these edits has been compiled or executed**. The verify node must run `mise exec -- python -B odin/rt/check.py` and feed back the first failure.

| Item | Change | Status |
|---|---|---|
| R1 (partial) | `proofs/CoreBridge.lean` states 7 theorems over the **extracted** `RtCore` (`event_due`, `boundary_fires_now`, `boundary_pending`, `event_precedes_wrap`, `loop_is_active`). `check.py` `core_bridge()` runs `ir extract-lean`, `ir check-lean`, `lean olean`, `ir extract-quint`, `ir check-quint`, `quint check`, then proves `Core.lean` + `Bounds.lean` + `CoreBridge.lean` under `.raven/rt/`. | Edited, unverified. Simp proofs were written without seeing `Core.lean`; adjust them to the extracted shape if `lean prove` rejects one. |
| R2 (partial) | none beyond directed traces below | Open |
| R3 | Specs gained `init_at(seed)` and `run directed_*` sequences (`ring`: rollover, full, wrap; `scheduler`: ties, seek, finish). `check.py` runs each with `quint test --match ^name$ --backend rust --out-itf=...` and replays the result with the random traces. Tamper checks now corrupt (a) the scalar at step 0 and the last step, (b) the first non-empty list field per model (`out`, `model` / `dispatched`, `offsets`) with exact step and field, (c) the action `op` at step 1; each list field must be exercised by at least one trace. A staged mutant (`event_due`: `<` to `<=`, in a copy under `.raven/rt/mutant/`) must fail the unchanged Lean proofs by theorem name and must diverge in replay on `directed_ties`. | Edited, unverified. `quint test --out-itf` with a single plain file name is assumed to write that exact path. |
| R5 | `clock_sample_to_tick_matches_linear_inverse_search` counts half-tick boundaries with a `u128` linear search (`ref_tick_bounds`, 4 maps, 4 speeds, 480 samples; samples within 1e-9 of a boundary accept either neighbour). `transport_timing_report` now runs 5 scenarios (empty, dense, wrap, seek, full command-ring drain) at 64/128/512 frames and logs median, p99, max, budget, operations, overruns and storage. `check.py` step `odin-bench-speed` runs it with `-o:speed` and requires 15 reports. | Edited, unverified |
| R7 | This file and `tests.md` rewritten. The optional 128-byte `Padded_U64` on Apple Silicon is not done. | Done |

Pass 4 (also unexecuted: the shell denied every command and the `.raven` symlink target): `spec/scheduler.qnt` gained `remaining`/`finished` vars plus a `remaining_ok` conjunct in `safe`, and `replay/scheduler_driver.odin` decodes them and compares them with `scheduler_remaining_events`/`scheduler_is_finished` (R2 item 4). `quint typecheck` and a replay run are needed to confirm.

Pass 5: the shell again refused every toolchain command (`mise exec`, `odin`, `.raven/raven`) and `.raven/port-check.log` could not be read (symlink to a volume outside the allowed directories), so the cause of the last failed verify is unknown and nothing could be compiled or run. Only one edit was made: `CoreBridge.lean` gained `ring_is_empty_iff` (same `simp [def]` shape as the proofs that `Bounds.lean` already shows working). If `core-bridge-prove` fails, the first suspect is a `simp [event_due]`-style proof that does not match the extracted shape in `.raven/rt/Core.lean`. Review items R1 (remaining 20+ procedures), R2 and most of R3 are unchanged and still open.

Pass 6: again no toolchain command could run and the `.raven` log symlink target was unreadable, so the cause of the failed verify is still unknown and nothing was compiled or executed. Two edits to `check.py`, both removing assumptions that could fail for reasons unrelated to production code: (1) the mutant Lean leg now maps each Lean `file:line: error` back to the enclosing `theorem NAME` (`failing_theorems`) instead of requiring the name to be printed verbatim, since Lean's diagnostics do not normally print it; (2) if `quint test --out-itf` does not write the exact requested path, exactly one fresh `*directed_*.itf.json` is accepted and renamed. Neither changes production Odin, Lean proofs or specs. The next verify run's first failing step in `.raven/rt/*.log` is the thing to fix.

Pass 8: the same restrictions held again. `mise exec -- python -B odin/rt/check.py` was refused (approval required), `.raven/port-check.log` could not be read (it symlinks to a volume outside the allowed directories), and `ls .raven` was refused. No source, proof or spec was changed, for the reason given in pass 7. Still open per `review-loop.md`: R1 (proofs over the other 21 extracted procedures), R2 (Clock/Trainer and Transport Quint specs, ring close/drain, `raven-quint codegen`), the R3 directed traces for the transport model, and R5/R7 documentation. Whoever can run `check.py` should start with the first FAIL line in `.raven/rt/*.log`.

Pass 7: the same restrictions held. `mise exec -- odin version`, `mise exec -- python -B odin/rt/check.py` and reads of `.raven/port-check.log` were all refused (approval required, `.raven` symlinks outside the allowed directories). The package was re-read and `replay/main.odin` exists, so the driver-missing case does not apply. No source, proof or spec was changed, deliberately: an unverified Lean theorem that does not match the extracted shape would fail the whole `core-bridge-prove` step, and the cause of the failing verify is still unseen. The verify node should report the first failing step from `.raven/rt/*.log` (start with `core-bridge-prove`, `quint-directed-*`, `odin-bench-speed`).

Pass 8: the same restrictions held (no toolchain command ran; `.raven/port-check.log` and `.raven/rt/Core.lean` are behind symlinks outside the allowed directories). Re-reading the tree showed that the review's R3/R5/R7 gaps were already closed by earlier passes (`check.py` has directed traces, list/op tamper and the mutant stage; `clock_sample_to_tick_matches_linear_inverse_search` and the 15-report `-o:speed` benchmark exist; both docs are current). Three extra `simp` theorems for `ring_slot`, `ring_transfer_count` and `mask_keep` were tried and reverted, because they could not be checked against the extracted `Core.lean`. No source changed. Next verify: read the first failing `.raven/rt/*.log` and fix that step.

### Still open

- **R1** Lean proofs over the extraction for the checked (`Option`-valued) procedures: `event_offset`, `frames_until`, `loop_wrap_tick`, `ring_first_chunk`, `ring_free_space`, `ring_capacity_for`, `trainer_steps`, `mask_release`, `sat_incr_u32`, and the remaining unchecked ones (`ring_*`, `note_*`, `mask_keep`, `needs_rebase` value, `block_end` beyond `Bounds.lean`).
- **R2** Quint specs for Clock/Trainer and Transport with their replay drivers; `close`/`abandoned`/`drain` in `ring.qnt` and `u64`-rollover seeding in `ring_driver.odin`; `raven-quint codegen` + `check-codegen` instead of the hand-written decoders; Quint specs importing the extracted `core.qnt` (the mutant stage therefore has no Quint-invariant leg yet: the hand-written specs do not read `rt_core`).
- **R3** Mutants for the other layers (ring wrap, clock rounding); a Quint counterexample leg once R2 links the specs to `core.qnt`.

Test command that leaves an executable: `mise exec -- odin test odin/rt -out:.raven/rt/tests -keep-executable -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

The concurrency tests have an in-process 30 s monotonic watchdog that cancels and joins. A worker that ignored cancellation is not covered by it; `check.py` runs every step under a hard subprocess timeout.

## Layout

| Path | Contents |
|---|---|
| `odin/rt/core/decisions.odin` | Package `rt_core`: pure integer decisions for the Raven IR core fragment (saturating add, ring distance/slot/chunking, capacity rounding, due/offset, deadline floor, pending boundary, loop wrap, trainer steps, note-mask partition). Called by the hot paths, so the extracted text describes running code. |
| `odin/rt/util.odin` | `is_finite`, `speed_is_valid`, `round_half_up_u64`, stable merge sort in caller scratch, block-size limits. |
| `odin/rt/ring.odin` | SPSC ring. |
| `odin/rt/clock.odin` | `Tempo_Map`, conversions, `Speed_Trainer`. |
| `odin/rt/scheduler.odin` | `Sample_Scheduler`. |
| `odin/rt/notes.odin` | `Active_Notes`, `Note_Action`. |
| `odin/rt/transport.odin` | `Transport`, commands, snapshot. |
| `odin/rt/*_test.odin`, `odin/rt/core/decisions_test.odin` | Tests (compiled only by `odin test`). |
| `odin/rt/proofs/` | Lean files (`CoreBridge.lean` is over the extraction, the rest are standalone models). |
| `odin/rt/spec/` | Quint models with `witness_*` reachability values and `directed_*` runs. |
| `odin/rt/replay/` | Typed `quint-odin` ITF replay driver for ring and scheduler. |
| `odin/rt/check.py` | Verification driver; logs under `.raven/rt/`. |

## Ownership and concurrency

- Every buffer is caller owned: ring backing, tempo segments, sort scratch, event storage, seek checkpoints. Nothing allocates anywhere in the package, including preparation.
- Preparation procs (`ring_init`, `tempo_map_init`, `scheduler_init`, `transport_init`) validate first and write the target last; a failure leaves the live instance untouched (storage passed in may be scribbled, so it must not alias a published instance). Required counts come from `ring_backing_bytes`, `tempo_map_required_segments`/`_scratch`, `transport_required_checkpoints`, with overflow checks.
- Ring: one `Producer` and one `Consumer` handle per role (copyable values, so uniqueness is a host obligation, documented in `ring.odin`). Counters are `u64` on separate cache lines (`Padded_U64`, 64-byte aligned), loaded relaxed for the own side and acquire for the peer, published with release after the payload copy. `#assert` requires a 64-bit target. Full push returns `false` and the caller retains the value; nothing older is overwritten.
- Transport/scheduler state belongs to the audio thread. Commands arrive through the ring and are applied by `transport_apply_command` or `transport_drain_commands(t, rx, sink, budget)`, which applies at most `min(entry count, budget)` commands, so a refilling producer cannot extend the work.
- Sinks are procedure-pointer structs with a `user` pointer. They borrow event payloads for one call. Callbacks also receive the block frame `offset`.
- Hot-path procs do bounded work: ring transfers are at most two copies plus one publication; clear/discard/drain loops are bounded by capacity; `process_block` is bounded by `2F + 2` wraps with `O(log segments + log N)` per wrap; seek is a binary search, one checkpoint and fewer than K note updates plus at most 2048 releases.

## Behaviour notes (versus the reference crate)

Kept from the reference: power-of-two capacity (0 maps to 1), FIFO, two-chunk bulk copies, scheduler `(sample, order)` order and exclusive-end block semantics, tick/sample conversions, trainer cadence and clamp, carry/release-all seek, loop wrap with trainer update, the sub-sample progress guard.

Changed on purpose:

- **Ring** has explicit close flags (advisory abandonment), `peek` returns a copy, `consumer_discard` visits a cleared prefix (tokens destroyed once by the host), `consumer_drain` has a budget (a nil `apply` consumes nothing), and `ring_init_at` can seed counters near rollover for tests. No `Arc`; no allocation.
- **Tempo map** validates every input (including superseded ones), reports distinct errors (rate, PPQN, BPM, trainer, slope, segment base, storage), rejects unusable slopes and a timeline whose `u64` tick horizon overflows `f64`, and saturates overflowed conversions instead of mapping them to tick 0 or an immediate event. Seconds are `b_i + (t - t_i) * d_i`; samples are `seconds * rate / speed`.
- **Scheduler** is stable by input index, returns a status for out-of-range frame counts or a missing callback/sink before any mutation, and reports the in-block offset to the sink. At playhead saturation the whole request still renders; an event at `u64` maximum stays pending.
- **Transport** uses a run anchor (unrounded seconds) plus frames rendered since; deadlines are rounded from the anchor, so block splits and events never reset the phase. Deviations that matter:
  - A loop end that coincides with the end of a block is kept as `pending_wrap` and resolved at offset 0 of the next playing block (the reference could lose it). Pause preserves it; seek, `SetLoop` and `Stop` clear it. A pre-end event that renders exactly to the loop-end frame also sets it.
  - An event strictly before the loop-end tick is clamped to the wrap deadline so quantization can never put it behind the wrap; an event at the end tick loses to the wrap.
  - `Stop` re-anchors at tick 0, restores the pass-zero trainer speed when a trainer is enabled and otherwise keeps the manual speed; elapsed samples and configuration are kept.
  - `SetLoop` enables only when requested and `start < end`.
  - `SetSpeed` and trainer endpoints must also keep `speed/rate` and `rate/speed` finite and positive, otherwise the command is ignored.
  - Elapsed samples are added at the end of a block (saturating); paused blocks render one tail span.
  - Run counters rebase (exact re-anchor) beyond 2^40 frames at the next block start; this can shift later deadlines by sub-sample amounts and is documented here rather than hidden.
  - `transport_init` rejects timelines whose last event needs `>= 2^53` frames at speed 1 (`Unrepresentable_Timeline`), a non-finite sample rate, and `ppqn == 0`.
- Notes are `[16][2]u64` (256 bytes) so the bit decisions extract as `u64`; enumeration is `notes_next` with an integer cursor (no callbacks; a negative cursor starts at zero).

## Correspondence to proofs and models

| Production | Lean (`odin/rt/proofs`) | Quint (`odin/rt/spec`) | Native tests |
|---|---|---|---|
| `rt_core.ring_*` | `RingBuffer.lean` (reference); `RingExtra.lean`: wrapped distance, rollover, slot stability, free-slot disjointness, two-chunk split, bulk append/take/drop | `ring.qnt` (mod-32 counters near rollover, capacity 4; no close/drain yet) | `core/decisions_test.odin`, `ring_test.odin`, `concurrency_test.odin` |
| `rt_core.sat_add`, `block_end`, `event_due`, scheduler loop | `Scheduler.lean`, `SchedulerExtra.lean`; **over the extraction:** `tests/rt_schedule/Bounds.lean` (`sat_add_exact`, `block_end_total`) and `CoreBridge.lean` (`event_due_iff`, `event_due_at_end_false`) | `scheduler.qnt` | `scheduler_test.odin` incl. differential per-frame scan |
| `rt_core.boundary_*`, `event_precedes_wrap`, `loop_is_active` | **over the extraction:** `CoreBridge.lean` | none | loop tests |
| `rt_core.trainer_steps`, `speed_trainer_ratio_for_pass` | `Transport.lean`, `TransportExtra.lean` (standalone) | none | `clock_test.odin` against a basis-point model |
| `rt_core.mask_*`, `notes_*` | `Transport.lean`, `TransportExtra.lean` (standalone) | none | `transport_test.odin` |
| `rt_core.loop_wrap_tick`, `transport_do_wrap` | `wrapLoopTick_in_bounds` (standalone); native wrap `t = e -> start` | none | loop tests |
| `tempo_*` conversions | none (floating point) | none | exact `u128` rational forward comparison and linear inverse search in `clock_test.odin` |

Standalone Lean models are over mathematical values and are written independently of the Odin source; only `Bounds.lean` and `CoreBridge.lean` talk about extracted text. Floating-point conversions, atomics, callbacks and weak-memory behaviour are outside every proof and rely on the native tests and the compiler/atomic implementation.

## Test inventory

Ring: capacity 0/3/8 and rounding table, short backing, capacity and size overflow, untouched ring on failure, cache-line layout, full/empty/peek/rejected, capacity 1, bulk wrap, randomized differential versus an array model across seeded counters near rollover, double rollover, token exactly-once, both close orders, drain budget/order/nil apply, zero allocation.

Concurrency: real producer/consumer threads, start barrier, fixed seeds, forced-full/forced-empty phases, paired checksum words, C=64 scalar (100,000) and mixed, C=1 and C=4 near rollover, concurrent refill during discard/drain, cancel negative control, counting allocators on both threads, finite spin budgets, 30 s monotonic watchdog with cancel and join.

Clock: all validation errors and priorities, superseded invalid entries, slope/base/horizon/storage errors, map untouched on failure, dedupe/implicit zero/exact joins, one-hour no-drift, roundtrip sweep, exact `u128` rational forward comparison at 44.1/48 kHz with fractional BPM, **linear inverse search for `sample -> tick`**, half-up rounding table, invalid speeds, saturation, trainer ramps versus basis points, zero allocation.

Scheduler: reference fixture, tie order by input index, empty/zero/last-frame, seek and replay with ties, saturation at maximum, status errors (including nil sink) without mutation, differential scan, differential run against the compiled Rust reference (61,440 schedules), zero allocation.

Transport: note bitset over all 2048 keys, difference model, carry versus release-all, checkpoint intervals versus brute force, queued commands through the ring, paused tails, reference loop with trainer, splits and per-frame runs, pending wrap across pause, equal-rounded loop distance, quantized end ties, disabled/reversed regions, seek at/beyond end, several wraps per block, pass saturation, sub-sample guard, dense ties, tempo-change events, speed change re-anchoring, trainer install/disable/stop, status errors, init validation, zero allocation, five-scenario timing report.

Hand-derived expected values that should be the first suspects if a test disagrees: speed 200 loop `[10,22)` and `[10,21)`, the 667-frame pass at 0.75x, and the 3750/6250 frame events after the speed change.

## Not done

- Everything listed under "Still open" above.
- Any change to `mise.toml` (left to the coordinator).
