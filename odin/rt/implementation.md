# Realtime playback kernel: implementation

Implements `design.md` for dev-2026-12 on macOS. All paths are relative to the repository root. Only `odin/rt` was touched.

## Status

Verified by `odin/rt/check.py` (coordinator log `$(raven home)/port-check.log`, per-step logs `$(raven home)/rt/*.log`): 9/9 core tests, 69/69 native tests with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, 6/6 standalone Lean proofs, Raven IR extraction/freshness over `odin/rt/core` (28 procedures, 23 obligations), Lean proofs over the extracted `RtCore` for all 28 procedures (`proofs/CoreBridge.lean` + `tests/rt_schedule/Bounds.lean`), read-only `raven-quint check-codegen` for all four models' adapters, Quint `safe` runs plus reachability witnesses and directed traces for `ring`/`scheduler`/`clock`/`transport`, ITF replay of witness/directed/random traces against production Odin (tamper rejection for scalars, list fields, `op`, and action input arguments), and a staged `event_due` mutant that fails Lean by theorem name, diverges in replay, and violates the Quint `safe` invariant. See `tests.md` for the check inventory.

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
| `odin/rt/replay/` | Typed `quint-odin` ITF replay drivers for ring, scheduler, clock and transport. |
| `odin/rt/check.py` | Verification driver; logs under `$(raven home)/rt/`. |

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
| `rt_core.ring_*` | `RingBuffer.lean` (reference); `RingExtra.lean`: wrapped distance, rollover, slot stability, free-slot disjointness, two-chunk split, bulk append/take/drop; **over the extraction:** `CoreBridge.lean` (length/advance/slot/full/transfer/free-space/first-chunk/capacity incl. fault `none` cases) | `ring.qnt` (mod-32 counters, capacity 4, close/abandoned/budgeted drain/discard; transfer counts and first-chunk faults from extracted `rt_core`; replay seeds cross the production u64 rollover) | `core/decisions_test.odin`, `ring_test.odin`, `concurrency_test.odin` |
| `rt_core.sat_add`, `block_end`, `event_due`, scheduler loop | `Scheduler.lean`, `SchedulerExtra.lean`; **over the extraction:** `tests/rt_schedule/Bounds.lean` (`sat_add_exact`, `block_end_total`) and `CoreBridge.lean` (`event_offset`/`frames_until` total exact forms, `event_due_iff`, `event_due_at_end_false`) | `scheduler.qnt` (uses extracted `block_end`/`event_due`/`event_offset`; mutant breaks `complete_ok`) | `scheduler_test.odin` incl. differential per-frame scan |
| `rt_core.boundary_*`, `event_precedes_wrap`, `loop_is_active`, `needs_rebase` | **over the extraction:** `CoreBridge.lean` | `transport.qnt` (`loop_is_active` on set_loop) | loop tests |
| `rt_core.trainer_steps`, `speed_trainer_ratio_for_pass` | `Transport.lean`, `TransportExtra.lean` (standalone); **over the extraction:** `CoreBridge.lean` (`trainer_steps_exact`, totality) | `clock.qnt` (extracted `trainer_steps` + independent clamp formula), `transport.qnt` (trainer pass speeds) | `clock_test.odin` against a basis-point model |
| `rt_core.mask_*`, `notes_*` | `Transport.lean`, `TransportExtra.lean` (standalone); **over the extraction:** `CoreBridge.lean` (`mask_release_exact`, partition `release + keep = current`, disjointness, `note_bit`/`note_word`/`note_key_valid`) | `transport.qnt` (carry/release-all note sets as sorted key lists) | `transport_test.odin` |
| `rt_core.loop_wrap_tick`, `transport_do_wrap` | `wrapLoopTick_in_bounds` (standalone); **over the extraction:** `CoreBridge.lean` (`loop_wrap_tick_in_range`, identity case, totality); native wrap `t = e -> start` | `transport.qnt` (wrap target/fault from extracted `loop_wrap_tick`), `clock.qnt` wrap queries | loop tests |
| `tempo_*` conversions | none (floating point) | `clock.qnt` (exact scaled-integer rational reference, half-up rounding, both directions and speeds 50/100/200 bps) | exact `u128` rational forward comparison and linear inverse search in `clock_test.odin` |

Standalone Lean models are over mathematical values and are written independently of the Odin source; only `Bounds.lean` and `CoreBridge.lean` talk about extracted text. All four Quint specs import the extracted `core.qnt` for the decisions they call and state the remaining behaviour independently (FIFO list, interval filter, rational fold over the change list, per-frame transport fold). Floating-point conversions, atomics, callbacks and weak-memory behaviour are outside every proof and rely on the native tests and the compiler/atomic implementation.

## Test inventory

Ring: capacity 0/3/8 and rounding table, short backing, capacity and size overflow, untouched ring on failure, cache-line layout, full/empty/peek/rejected, capacity 1, bulk wrap, randomized differential versus an array model across seeded counters near rollover, double rollover, token exactly-once, both close orders, drain budget/order/nil apply, zero allocation.

Concurrency: real producer/consumer threads, start barrier, fixed seeds, forced-full/forced-empty phases, paired checksum words, C=64 scalar (100,000) and mixed, C=1 and C=4 near rollover, concurrent refill during discard/drain, cancel negative control, counting allocators on both threads, finite spin budgets, 30 s monotonic watchdog with cancel and join.

Clock: all validation errors and priorities, superseded invalid entries, slope/base/horizon/storage errors, map untouched on failure, dedupe/implicit zero/exact joins, one-hour no-drift, roundtrip sweep, exact `u128` rational forward comparison at 44.1/48 kHz with fractional BPM, **linear inverse search for `sample -> tick`**, half-up rounding table, invalid speeds, saturation, trainer ramps versus basis points, zero allocation.

Scheduler: reference fixture, tie order by input index, empty/zero/last-frame, seek and replay with ties, saturation at maximum, status errors (including nil sink) without mutation, differential scan, differential run against the compiled Rust reference (61,440 schedules), zero allocation.

Transport: note bitset over all 2048 keys, difference model, carry versus release-all, checkpoint intervals versus brute force, queued commands through the ring, paused tails, reference loop with trainer, splits and per-frame runs, pending wrap across pause, equal-rounded loop distance, quantized end ties, disabled/reversed regions, seek at/beyond end, several wraps per block, pass saturation, sub-sample guard, dense ties, tempo-change events, speed change re-anchoring, trainer install/disable/stop, status errors, init validation, zero allocation, five-scenario timing report.

Hand-derived expected values that should be the first suspects if a test disagrees: speed 200 loop `[10,22)` and `[10,21)`, the 667-frame pass at 0.75x, and the 3750/6250 frame events after the speed change.

## Trust boundary

Extracted Lean/Quint text, the Odin compiler, Lean, standalone Quint (Rust simulator) and the native tests are trusted; randomized Quint simulation covers the stated bounds (depth 32, fixture event sets), not unbounded traces. Weak-memory atomic ordering, IEEE-754 rounding beyond the exact fixtures, and callback deadlines remain host/compiler obligations documented in `design.md`.

## Not done

- Any change to `mise.toml` (left to the coordinator).
