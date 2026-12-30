# Streaming DYWA contract

Target Odin dev-2026-12. The reference throughout is
`fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch`, read from
`$(raven home)/port-reference`. The two consumers in tests/dywa_parity.rs are
an ordered offline window loop and a variable-block audio stream. Both
need a single history of decisions in frame order. Keep one headless
`pitch` package with private analysis helpers and contiguous scratch.
Only Odin base/core math is needed. No device, RT, FFT, Rust, file I/O,
Lean, Quint or replay dependency. Leave src/smb.rs and src/stft for a
later effects package. Copy the **entire** Antoine Schmitt copyright,
permission and warranty notice from src/dywa.rs into the derived source.

## Proposed public surface

| Operation | Result and effect |
| --- | --- |
| init(t: ^Tracker, c: Config, s: Storage) | Status. Bind a fresh zero tracker after validation. Reject a live tracker. |
| required(t: ^Tracker, n: int) | (int, Status). Exact output slots for n samples, no mutation. |
| push(t: ^Tracker, input: []f32, out: []Frame) | (written: int, status: Status). Consume the whole block on success. Write only the ordered prefix out[:written]. |
| compute(t: ^Tracker, input: []f32) | (Estimate, Status). Analyze the first W samples once. Ignore the suffix. Share dynamic history with push, leave stream positioning and ring untouched. |
| reset(t: ^Tracker) | Status. Restart the stream and history with the same storage and configuration. |
| snapshot(t: ^Tracker) | (State, Status). Copy total, cursor, filled, remaining, emitted and confidence for diagnostics. |
| deinit(t: ^Tracker) | Clear all bindings and state. Idempotent even after failed init. |

Config holds sample_rate f32, window and hop int. Estimate holds hz f64
and post-decision confidence i32. Frame adds start u64 to Estimate.
State uses u64 for total and emitted, int for buffer indices/countdowns.
A zero pitch is a valid output. No completed frame means written = 0.
The Rust push returns only the last Option, losing earlier results to
the caller. A caller needing that interface can take out[written-1]
when written > 0. No flushing or padding partial tails.

Storage supplies five disjoint, naturally aligned slices, each at least
W elements. Use the first W of ring []f32, sam []f64, distances []i64,
mins and maxs []i32 (28W payload bytes). Require real addressable slices
and check each byte length against max(int) before sizing. Caller owns,
allocates and releases all memory, with rollback on partial allocation.
Tracker exclusively borrows it from successful init through deinit.
Never copy a live tracker, call concurrently, resize or alias this memory.
The tracker object, inputs and outputs must also be disjoint. Block slices
are borrowed only for the call. Outputs are values. No allocator, temporary
allocator, growing containers or per-window stack arrays. Reset need not
wipe scratch. Every ring slot is overwritten before the next read, sam
is copied in full, histogram cleared per level and extrema read by count.

Follow src/error.rs and PitchTracker::new in order. Reject nonpositive
or non-power-of-two W (Not_Power_Of_Two), W outside [1024, 2^31-1]
(Window_Range), H outside [1,W] (Bad_Hop), nonfinite or nonpositive
rate (Bad_Rate), unrepresentable lengths (Overflow), short buffers
(Short_Storage). Failed init borrows nothing new. Reject nil state or
use outside the live interval (Inactive), double init (Already_Live),
negative n (Bad_Length), compute shorter than W (Short_Input).
Preflight push with required, then capacity (Short_Output), then scan
all consumed samples for NaN or either infinity (Nonfinite). Apply the
same finite check to compute's first W. Every failure leaves state,
scratch and output unchanged and returns zero result/count. Retry with
the same input is safe. Empty push on live state succeeds even at max
total. Only Ok permits using the returned estimate.

## Framing and arithmetic

Let T be accepted stream samples since reset. Define F(T) = 0 before W,
otherwise 1 + floor((T-W)/H). Frame k covers [kH,kH+W). Each push
of n emits precisely indices [F(T),F(T+n)) including every silent or
held decision. Preflight n <= max(u64)-T before adding. Subtract W
only after reaching it. F fits u64 since F(T) <= T, and its difference
fits int since at most n frames complete. No absolute future deadline
needs to fit in u64.

Maintain cursor = T mod W, filled = min(T,W), emitted = F(T) and
remaining = W-T before full, otherwise H-((T-W) mod H). Initially
(0,0,0,W). Write one sample at cursor, advance modulo W, saturate
filled at W, increment T and decrement remaining. At zero, copy W
values from ring[(cursor+i) mod W] in time order, finish once,
write start = T-W, increment emitted and reload H. Thus no stale read
after reset and no skipped history update. Work per block is linear
in n plus analysis for each completion. Cursor+i <= 2W-2 fits i32
since the largest admissible W is 2^30. Use i64 for signed analysis
arithmetic and widen before adding, multiplying or negating.

Tracker.lean proves the completion equivalence, first and subsequent
hop counts, one-sample update, capacity, exact block interval and
partition law over naturals. The reset theorem discards arbitrary
history (abstract pitch token), restores initial phase and fresh count.
readIndex links the circular read to its absolute sample, pairIndex and
distanceIndex bound downsampling and histogram access. Storage validity,
machine conversions, actual ring contents and floating-point behavior
remain native test obligations.

tracker.qnt uses W=1024, H=256, 44100 Hz silence and T <= 4096 to bound
exploration. It advances by countdown and compares with independent
enumeration of absolute frame ends in safe. The bound is model-only.
Replay init, reset and push using only op and n, with n zero for
non-push actions. Check every post-state including init against actual
snapshot fields and ordered starts from the returned prefix, plus exact
silent Hz. Validate schema, action domain, trace length and transitions.
Reject missing, reordered, truncated or corrupted observations, including
a wrong intermediate start, wrong cursor, input length and reset state.
Require directed wrap, overlap, multiple outputs, empty and reset traces
as well as seeded runs. Silence tests positioning only. Test ring content
and dynamic transitions separately with changing signals.

## Numerical contract from src/dywa.rs

* finish runs wavelet then dynamic exactly once per window. Widen f32
  samples and rate to f64. Preserve evaluation order without fast math
  or reassociation. Sum DC left to right and start both extrema at zero.
  Compute threshold once as 0.75 times max(maximum-DC, DC-minimum).
  Even W times the largest finite f32 is below 2^159 in magnitude.
* At levels 0 through 5 use count = W >> level. Truncate
  rate/(3000 * 2^level) toward zero with saturation to i32 max before
  integer conversion. Keep delta zero when appropriate. Scan from i=2,
  using DC-relative samples and the exact crossing flags, previous
  derivative gate (> -1000), last extrema initialized to -1000000,
  derivative sign reversals, inclusive magnitude threshold at current i
  and strict spacing i > last+delta. Stop if neither kind was found.
* Clear W bins. For each polarity count distances to the next one and
  next two extrema when present. Sorted indices give 1 <= distance < count.
  At most 4W votes, so bin, sum and idx*votes fit i64 (<= 2^62).
  Score candidates 0..count-1 by inclusive radius delta clipped to that
  range. Use a sliding integer sum, removing and adding only in-range
  bins, to bound each level by O(W) even at extreme rates. First largest
  wins except an equal score at twice the current best replaces it.
  Average positive bins in increasing index order around best clipped
  to [0,W), accumulating f64(idx*votes) and f64(votes) separately.
  Empty weight invalidates this level's mode and continues downsampling,
  matching failed NaN comparisons without dividing by zero.
* For a valid previous mode and valid average, accept when
  abs(2*average-mode) <= 2*delta. Return rate/(2^(level-1)*mode).
  Otherwise replace mode and average adjacent pairs in place left to
  right. No agreement yields raw zero. Valid modes are positive.
* dynamic starts with previous absent and confidence -1. For voiced p
  test closeness to candidate c by abs(trunc_i32(previous-c))/c
  strictly below f64(0.2_f32). Saturate before conversion and widen
  before absolute value to avoid signed minimum overflow. This and
  widened histogram math define extreme cases where Rust could overflow.
  Acquire p at confidence 1 if absent. A close p replaces previous and
  increments confidence up to 5. Otherwise at confidence >=3 try 2p,
  then p/2, retaining confidence on a match and storing the corrected
  value. On mismatch with positive confidence hold previous and decrement,
  otherwise acquire p at 1. Raw zero with previous present holds and
  decrements while positive, then clears previous on the next zero at
  confidence 0. With no previous, silence leaves history unchanged.
  Return zero whenever post-confidence <1, even on the decrement to 0.

## Acceptance plan

1. Verify archived bytes against the pin. Reproduce tests/common/stimulus.rs
   pitch_stimulus exactly (11025 samples, f64 chirp and harmonic,
   xorshift32 seed 0x9e3779b9, final f32 rounding). Follow common/fnv.rs
   and stimulus_checksum.rs with wrapping FNV-1a64 on little-endian f32
   bytes. Require 4ed50bb4be37bb1a and fixtures/dywa/meta.txt agreement.
   Reuse originals within fixture_budget.rs's 600000-byte ceiling.
2. Parse every fixtures/dywa/pitches.txt triple strictly. Require exactly
   10 rows for W=1024 and 5 for 2048 in order, offsets kW, no duplicates
   or extra rows. At H=W and 44100 Hz compare fresh ordered compute and
   push streams to all 15 rows. Require finite values, exact zero class,
   voiced relative error <= 1e-9 and identical native decisions across
   partitions including 300-sample chunks, single samples, empty blocks
   and one whole push. Check reset reproduces first results.
3. Extend dywa_parity.rs invalid cases (1000, 512, hops 0 and 1025)
   through all failures above, including late bad input, one slot short,
   untouched canaries, maximum counter and reuse after teardown. Compare
   overlap H=1, 256 and nondivisor hops to independent chronological
   compute slices across wraps. Cover silence, DC, very small and large
   finite rates/samples, changing tones, dropouts and reset mid-hop.
   Drive dynamic directly with scripted raw pitches for saturation,
   both octave branches, truncation boundaries and decay to absence.
4. Extend dywa_no_alloc.rs (2048 constant samples at 0.1, W=1024,
   H=256) with repeated voiced and silent compute, push and reset under
   counting allocators. Require zero allocations/reallocations, no leaks
   or invalid frees in tracked debug and speed tests. Measure release
   timings separately with workload and counts. Exercise public imports
   externally and inspect dependencies.
5. Later check.py must require fresh complete diagnostics, expected
   result counts, actual ITF replay and targeted rejection reasons.
   Run pristine, precise failing mutation and restored passing baseline,
   checking source identity and restoring even on failure. Fail closed
   on skips, stale or missing evidence, timeout, crash or unrelated
   failures. Reserve the workflow success marker for full verification.
