# Realtime playback kernel

Design review against the supplied fd3d57a snapshot in `.raven/port-reference/crates/rt`. The contract comes from `src/lib.rs`, all four module sources and their inline tests, and `formal/{RingBuffer,Scheduler,Transport}.lean`. The checks below are acceptance criteria. This stage contains no implementation or verification results.

## Scope and ownership

One reusable Odin package for dev-2026-12 on macOS, usable by a Metal host. The host supplies frame counts and sinks. No device, timer, graphics, file, UI or service integration. A host can use the sample scheduler independently of the musical transport. Both expose synchronous event and render callbacks. Transport additionally emits synthetic note releases. Use typed payloads and a pure note classifier so control events and arbitrary host data survive unchanged.

| Owner | Lifetime and access |
|---|---|
| Host during preparation | Supply stable, aligned state, ring slots, event and segment storage, sort scratch and seek checkpoints. Report required counts with checked size arithmetic. Validate before publishing. Return typed errors for invalid data, overflow or short storage. A failed build leaves the live instance untouched. Scratch expires after preparation. |
| Host during playback | Keep published timelines, tempo maps, checkpoints and payload referents immutable and alive through the final callback. No overlapping mutable buffers, relocation, reset or reclamation while in use. Replace instances only at quiescence. |
| Control thread | Sole command producer. On full, retain the rejected command and report failure. Never overwrite an older command. |
| Audio thread | Sole consumer and sole writer of scheduler, transport, cursor, note bits and sink state. Apply commands directly here or drain once before rendering. Copy snapshots to a separate SPSC channel for another thread. No concurrent reads of mutable state. |
| Sink | Borrow event data and output spans for the call only. No reentry, mutation of inputs or retained pointers. Require bounded realtime-safe callbacks. Test recorders use fixed storage and fail explicitly on exhaustion. |

All hot paths, including errors, seek, clear, getters, callbacks and command application, must use fixed storage and bounded stack. No allocation, resizing, freeing, formatting, logging, OS calls, locks, waiting or retry-until-success. Preparation may sort in caller storage. Check frame and timeline limits at setup or entry before mutation. Choose limits from the host's block budget and measurements. No silent event truncation.

## Reviewed invariants

### R — SPSC ring

* Round the requested minimum up to a power of two C, with zero mapping to one. Reject unrepresentable capacity, byte size or insufficient backing. Use all C slots. Keep independently aligned and padded read and write counters on separate cache lines. Require native lock-free aligned u64 atomics.
* For logical counters R and W, `R ≤ W ≤ R+C`. Store each modulo 2^64 with C below 2^63. Unsigned wrapping distance gives occupancy. Since C divides 2^64, masking with C−1 selects the same slot before and after rollover. Any free write position differs from each unread position by a positive distance less than C, so their slots differ.
* Each endpoint loads its own counter relaxed and the peer's with acquire. Write complete payloads before release-publishing W. Read complete payloads before release-publishing R. Those two edges protect initialization and reuse respectively. A stale peer observation can reduce the transfer. Never infer slot ownership from an unrelated observer's snapshot.
* Push/pop one or transfer the maximal available prefix from one snapshot in at most two nonoverlapping copies and one publication. Preserve FIFO and untouched destination suffix. Empty pop/peek and full push leave state unchanged. Peek returns a copy without advancing. Both endpoints expose capacity, approximate length, free space, empty, full and peer abandonment. Consumer clear discards only the acquired prefix. Command drain applies at most the entry count, optionally capped by a caller budget, FIFO. Concurrent refills wait for the next drain.
* Odin handle copies cannot enforce unique ownership. Bind one endpoint per role, transfer only while idle and prohibit concurrent aliases. Explicit terminal close release-publishes a flag observed with acquire by the peer. Producer close permits draining. Abandonment is advisory as in the reference. Reclaim only after both roles stop. Use copy-safe values or host-owned handles. For resource tokens transfer responsibility on successful push/pop only, treat peek as borrowed, and provide bounded discard visitation for clear and quiescent teardown. Defer resource destruction to the host outside realtime execution.

### C — clock and trainer

Validate positive finite sample rate and every BPM, nonzero u32 PPQN and nonempty input, including superseded entries. Preserve distinct rate, PPQN, BPM and trainer errors. Support a constant map. Stable-sort u64 ticks, keep the last input at each tick and extend the earliest winning BPM back to zero if necessary. Expose rate, PPQN and active BPM. Reject unusable derived slopes or non-increasing/nonfinite segment bases.

For segment i starting at tᵢ, slope dᵢ = 60 / (BPMᵢ × PPQN). Start with b₀ = 0 and accumulate bᵢ₊₁ = bᵢ + (tᵢ₊₁ − tᵢ)dᵢ in unscaled seconds. Binary-search the last start ≤ query in the appropriate domain. Seconds are bᵢ + (t − tᵢ)dᵢ. Samples are seconds × rate / speed. Invert with seconds = samples × speed / rate and tick = tᵢ + (seconds − bᵢ)/dᵢ. Subtract integer ticks before conversion. Never sum rounded frames. Provide fractional and nearest integer conversions, rounding nonnegative halves upward and clamping before u64 conversion. Nonpositive or nonfinite sample inputs give zero. Invalid conversion speed uses 1. Invalid SetSpeed leaves state unchanged.

Use f64 for fractional time. Document precision limits beyond 2^53 and reject transport configurations whose required boundaries cannot be distinguished or whose arithmetic becomes nonfinite. Keep integer ordering exact. Check extreme conversions before narrowing. Never turn overflow into an immediate event.

Trainer start and target must be positive finite, step finite and nonnegative, passes per step positive. For zero-based pass p apply floor(p / passesPerStep) steps toward the target, clamped there. Equal endpoints and zero step remain constant. Compute from p each time.

### S — sample scheduler

Stable order is (absolute u64 sample, u32 order, original input index). Start at zero. Seek sets the playhead and lower-bounds the cursor, including all ties at the destination. Remaining = length − cursor and finished iff remaining is zero.

For F frames from P, E = saturating_add(P,F). Emit exactly the sorted subsequence in [P,E), once per traversal. Render positive contiguous gaps and tail covering offsets [0,F) exactly once. Dispatch all ties before rendering their frame. Zero frames change nothing. Commit P′ = E. At saturation still render the entire request. An event at u64 maximum remains pending under this exclusive-end convention. Seek costs O(log N), processing O(1 + due events).

### T — transport

Initial snapshot is stopped at tick and elapsed sample zero, speed 1, pass zero. Loop and trainer are off, policy is CarryHeldNotes, cursor and notes empty. Sort by (tick, order, input index). Keep elapsed samples separate from musical time. Every positive block adds F with saturation even when paused or stopped. Zero frames do nothing. Paused/stopped blocks render one tail span without moving tick or cursor.

| Command | Effect |
|---|---|
| Play / Pause | Resume in place. Pause releases all sounding notes once and freezes musical position. Resume does not reconstruct voices. |
| Stop | Pause, release, reset tick, cursor, pending wrap and pass. Restore trainer pass-zero speed if enabled. Otherwise preserve speed. Keep elapsed samples and configuration. |
| SeekTick / SetSeekPolicy | Seek immediately under the current policy, clearing pending wrap and lower-bounding the cursor. Preserve playing flag, elapsed samples and pass. A policy change affects future jumps only. |
| SetLoop | Replace the region and invalidate any old pending wrap. Enable only when requested and start < end. Playback before start may enter naturally. An explicit seek at or beyond end does not itself trigger a wrap. |
| SetSpeed / SetSpeedTrainer | Change speed at the current musical position. Installing a valid trainer resets pass and applies its initial speed. Disabling resets pass and retains speed. Manual speed holds until the next trainer update. |

Track 16 × 128 keys in 256 bytes. On/off sets/clears one bit before event delivery. Other and invalid keys leave bits alone and still deliver payloads. Invalid queries return false. Support count, clear, membership, ascending enumeration and ascending difference by channel then pitch. At destination t, B is the fold of events strictly before t. For sounding set A, carry emits A ∖ B and keeps A ∩ B. ReleaseAll emits A and keeps nothing. Never synthesize missing note-ons. Precompute a prefix bitset every K events (K positive), so a seek costs a binary search, one checkpoint and fewer than K updates plus fixed bitset work and at most 2048 releases.

Anchor each constant-speed run at its unrounded musical seconds and count rendered frames since that anchor. Compute event and loop deadlines by nearest-frame conversion from the anchor, subtracting elapsed run frames with a floor of zero. Re-anchor on seek, wrap and speed change. Derive fractional tick by inverse conversion. Do not reset phase at events or block splits. Prevent run-counter overflow by checked rebasing. Use the cursor to distinguish already dispatched events from pending events rounded to the same frame.

Only a boundary strictly inside the remaining frames fires now. Compare ticks before rounding. All events strictly before loop end precede the wrap, even if quantized to its frame. End-tick events lose to the wrap. Increment pass saturating at u32 maximum, update trainer, seek to start under policy, then dispatch start events. Preserve a pending end when its deadline equals block end, including earlier events quantized there. Resolve those events then wrap at offset zero of the next playing block. This fixes the reference's strict current-tick check which can lose a wrap at an exact split. Pause preserves this pending boundary.

Each iteration consumes frames, advances the cursor, or wraps. Allow one wrap without frame progress. On a second consecutive zero-distance wrap render the remainder as tails, hold position and finish, matching the reference progress guard. Reset the guard after positive rendering. For F > 0 there are at most F positive-distance wraps and F+1 zero-distance wraps, hence at most (2F+2) traversals of N events. Include O(log segments) per boundary and seek cost per wrap in admission measurements. Dense ties and short loops require explicit worst-case testing.

## Proof and model correspondence

Write independent Lean 4.36 contracts over mathematical values. Prove the following for arbitrary valid inputs, without placeholders or added axioms. Audit dependencies allowing only propext, Classical.choice and Quot.sound.

| Reference | Obligations and bridge to production |
|---|---|
| RingBuffer | Valid initialization, push/pop preservation, success length ±1, free-slot disjointness and empty push/pop identity. Relate logical positions to wrapped distance and masked slots. Compare bulk results against list append/take/drop. |
| Scheduler | For a recursive split trace prove total rendered frames and exact natural playhead advancement. For sorted remaining events ≥ P prove emitted sample/payload membership at the exact timestamp, including predicate weakening. Check completeness and tie sequence against interval filtering. Relate natural addition to native saturation separately. |
| Transport | Prove integer basis-point trainer bounds and monotonicity in both directions, held preservation, stale release, carry partition and disjointness, and ReleaseAll emptiness. Prove s + (t−s) mod (e−s) lies in [s,e) for s < e and t ≥ s, with identity before end. Native wrap uses t = e and processes remaining frames at the new speed. Arbitrary seeks are separate. |

Extract real production integer decisions (such as due comparison, saturating advance and note partition) in a small pure Odin package used by the hot path. Mark checked and intentional wrapping arithmetic explicitly. Run Raven IR native check, obligations, Quint and Lean extraction and freshness checks with identical fragment flags. Prove extracted results against independent formulas including fault cases and unchanged state on rejection. Keep atomics, callbacks and floating arithmetic outside extraction. Inspect generated definitions. Test native calls against independent arithmetic, including maxima. Any Lean ABI calls belong only in verification after one initialization.

Use a handwritten Quint harness with init, previous state, operation, all inputs, outputs, fault flag and step count in each post-state. Compare extracted decisions to independent predicates. Require no unexpected overflow and the R/C/S/T invariants after init and every action. Start with capacity 4, counters seeded near rollover, ≤6 timeline events, two keys, two tempo segments, speeds ½, 1 and 2, blocks 0–8 and depth 32. Encode exact rational times with scaled integers. Use separate directed fixtures for wider boundaries. Include reachability witnesses for full, wrap, ties, pause, both seek policies and trainer clamp.

| Quint observation | Native replay source |
|---|---|
| FIFO list, endpoints, accepted count, popped prefix, peek, flags | Actual ring operations and quiescent logical slot order from test inspection, with counters compared modulo their width |
| Map queries and pass ratios | Production map and trainer on the same rational fixture, comparing rounded results exactly |
| Cursor, playhead, remaining, finished, ordered output | Scheduler getters and recorded render spans and payload IDs in call order |
| Commands queued/applied, loop, policy, trainer, pending boundary, snapshot, cursor, active keys, ordered output | Real command ring, transport and sink recording frame offsets, payloads and releases, with read-only test inspection of internal state |

Use `quint-odin` typed Driver callbacks. Decode only inputs into actions. Initialize fresh production state per trace. Copy retained inputs before row expiry. Compare every observable at row zero and after each action. Fail on missing or malformed fields, invalid actions, empty traces, recorder overflow or mismatch with step and field. Never source actual values from expected data. Replay clean directed and seeded random ITF, then independently alter an initial field, a later expected event/order and an action. Require nonzero rejection at the affected step. Preserve originals, seed and minimized reproducer under `.raven`. Mutate a production comparison in a staged copy and require replay divergence, an invariant counterexample and named proof failure for the affected decision.

## Acceptance matrix

| Area | Synthetic cases and required results |
|---|---|
| Ring | Requests 0/3/8 give 1/4/8. Reject short backing and overflow. Fill all slots, reject 99 intact, repeated peek, empty operations, partial and empty slices. Advance five in eight, push nine and read the first eight across wrap. Seed near u64 max and cross it twice with separate fixtures. Check both close orders, drain after close, one popped plus four discarded tokens exactly once and three cleared exactly once. |
| Concurrency | Two real threads transfer 100,000 sequential IDs at C=64 plus mixed scalar/bulk runs at C=1 and 4 near rollover. Fixed seed, start barrier, deterministic batch sizes, paired checksum words, forced full/empty phases and free running phase. Assert exact FIFO, no tears, loss or duplicates, final empty and both completions. Test concurrent refill during clear/drain. Harness checks atomic cancellation on every retry, finite retry budget and a monotonic 30 s watchdog. Cancel and join on failure. Enforce a hard foreground process timeout with termination and reap for a hung worker. No timing sleeps as correctness conditions. |
| Clock | Reject zero, negative, NaN, infinity, empty changes, zero PPQN and invalid trainers. Test implicit zero, duplicates and exact joins. At 48 kHz/480 PPQN/120 BPM, 3,456,000 ticks give 172,800,000 frames, double at half speed. Changes to 60 and 240 at 960 and 1920 give 1, 3 and 3.5 seconds at 960, 1920 and 2880. Sweep 0…3840 by 120 at 0.5/0.75/1/1.5 with fractional roundtrip error < 1e−9 tick. Check both ramp directions, cadence, zero step, clamp and maximum pass. |
| Independent arithmetic | Use checked wide rational sums over raw change intervals and linear inverse search, integer quotient/remainder for half-up rounding and basis-point trainer arithmetic. No production conversion helpers. Include 44.1 kHz, fractional BPM, half frames and neighbors, extreme finite inputs, invalid speeds and saturation. Compare integer outputs exactly on representable fixtures and report fractional error separately. |
| Scheduler | Unsorted fixture at 0,64,64,128 yields event 1, render (0,64), events 2 then 3, render (64,64), event 4 only in next block. Equal order preserves source order. Check empty, zero, last frame, maximum saturation, seek to 50 in [10,50,100], seek back to zero and replay. Differentially compare contiguous coverage and ordered events with a per-frame scan. |
| Notes and commands | Exercise all keys, 15/127, invalid 16/128, repeated on/off, Other, enumeration and difference. At sample 100 seek to tick 500 with 60 held until 1000 and 64 until 300. Carry releases only 64, ReleaseAll releases 60 then 64. Check exact-target events, checkpoint edges and absent voices. Queue speed 2 then Play, expect ticks 0/4 at frames 0/100. Pause twice, render 256 tails, resume, stop and verify elapsed samples. |
| Loops | At 50 frames/tick, loop [10,20), seek 10, trainer 0.5→1 by 0.5 each pass, events 10/15/18. Over 13 × 128 frames expect 0,500,800,1000,1250,1400,1500 and pass 2. Repeat as one block and splits at 1000 and 1500. Compare absolute outputs, notes and snapshot. Include end ties, tempo change, disabled/reversed region, seek beyond end, pending pause, several wraps per block, pass saturation and sub-sample guard. |
| Allocation and efficiency | Install exact counting wrappers for both context and temporary allocators on each participating thread around hot calls including sinks, failure paths and first use. Count attempts, alloc, resize, free, free-all and bytes, including nonzeroed variants. Calibrate both with positive controls outside measurement. Require zero calls and bytes, independent of net live memory. Audit explicit allocator bypasses, foreign calls and atomic lowering. Preallocate recorders. Time batches outside callbacks in optimized builds, report configuration, iterations, median, p99, maximum, operations and storage for empty, dense, wrap, seek and full drain at 64/128/512 frames. Compare with F/rate and report overruns. |

## Execution and evidence

Run focused checks in the foreground after implementation. The coordinator owns `mise run build:cli` and `mise run test`. The bootstrap writes outside `.raven` by default, so reuse prepared tools or stage the checkout under `.raven` for bootstrap. Keep all generated adapters, extractions, traces, binaries and logs there. No dependency installation, network, Node or TypeScript. Example commands assume prepared paths and a staged harness importing the extraction.

```sh
mise exec -- odin test odin/rt -out:.raven/rt/tests -custom-attribute:raven_checked,raven_wrap
bin/raven ir check odin/rt/core
bin/raven ir obligations odin/rt/core
bin/raven ir extract-quint odin/rt/core -o .raven/rt/core.qnt
bin/raven ir check-quint odin/rt/core .raven/rt/core.qnt
bin/raven ir extract-lean odin/rt/core -o .raven/rt/Core.lean
bin/raven ir check-lean odin/rt/core .raven/rt/Core.lean
bin/raven lean prove .raven/rt/Proofs.lean
bin/raven quint check .raven/rt/rt.qnt
mise exec -- quint run .raven/rt/rt.qnt --backend rust --invariant safe --max-samples 100 --n-traces 100 --max-steps 32 --seed 42 --out-itf '.raven/rt/random/{seq}.itf.json'
.raven/rt/replay .raven/rt/directed/*.itf.json .raven/rt/random/*.itf.json
```

Generate directed ITF with the same standalone Quint 0.35 Rust backend and fixed action sequences. Check generated adapter freshness and build the native runner before replay. Require expected trace counts and nontrivial step coverage. Report randomized simulation separately from any offline bounded verification. Lean covers mathematical contracts and explicitly linked extracted text. Sequential traces do not prove weak-memory safety, IEEE rounding or callback deadlines. Those depend on the compiler, atomic implementation, host contracts and native tests.

Record each command, tool versions, bounds, seed, trace count, final exit status and complete relative log path under `.raven/rt`. Wait through exit. Missing tools, incomplete logs, timeouts and skipped checks cannot count as passes. Report expected negative failures separately.
