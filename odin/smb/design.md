# Streaming SMB pitch shifter

Design for review. The parent baseline is 4f8cb7b with the workflow at
0726568. Reference revision fd3d57a20411a9884e01310d8dfc867d1c63ee2f
supplies crates/pitch/src/smb.rs, tests/smb_parity.rs, smb_no_alloc.rs,
common, the SMB C++ harness and completed plan 17a. Preserve the source
path and **complete** Stephan Bernsee notice in every derived source copy.

> COPYRIGHT 1999-2009 Stephan M. Bernsee <smb [AT] dspdimension [DOT] com>
>
> The Wide Open License (WOL)
>
> Permission to use, copy, modify, distribute and sell this software and its
> documentation for any purpose is hereby granted without fee, provided that
> the above copyright notice and this license appear in all source copies.
> THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT EXPRESS OR IMPLIED WARRANTY OF
> ANY KIND. See http://www.dspguru.com/wol.htm for more information.

## One stream per caller-owned Shifter

Use one headless smb package with private FFT and framing helpers, Odin
base/core math and memory only. External consumer and replay import smb.
Keep RT, pitch detection, files, devices, Rust, UI, Raven and verification
tools out of the library. Target pinned Odin on 64-bit macOS.

| Public call | Return and effect |
|---|---|
| required(c: Config) | (int, Status) in f32 elements |
| init(s: ^Shifter, c: Config, work: []f32) | Status, validate then bind and clear |
| latency(s: ^Shifter) | (int, Status) FIFO delay L |
| snapshot(s: ^Shifter) | (State, Status), by value with slot int and dirty bool |
| process(s: ^Shifter, input, output: []f32) | (written, hops: int, status: Status), consume and emit exactly len(input) |
| pending(s: ^Shifter) | (int, Status), exact flush capacity |
| flush(s: ^Shifter, output: []f32) | (written, hops: int, status: Status), drain once and restart |
| reset(s: ^Shifter) | Status, discard stream and clear all work, retaining config |
| deinit(s: ^Shifter) | Forget bindings, idempotent including nil, no free |

Config fixes frame N and osamp D (int), shift and sample_rate (f32).
Use MAX_FRAME_LENGTH = 8192. H=N/D, L=N-H, B=N/2+1. Partition work
in order into input N, output H, interleaved FFT 2N, accumulation 2N,
last and summed phase B each, analysis and synthesis magnitude and
frequency B each. Exactly 5N+H+6B floats, at most 73734 (294936 bytes).
Ignore surplus storage for writes. No frame-sized stack objects.
Caller provides a zero handle and stable aligned addressable memory,
checks allocation before init, releases on failure or after deinit.
One exclusive borrower of the entire work slice until deinit. Never
copy or modify live handles, relocate backing, reenter or call concurrently.
Borrow block slices only until return. No allocation, locks, IO or
callbacks in the package. Setup/reset cost O(N), block cost O(samples
+ hops × N log N), plus reset on successful nonempty flush.

### Validation order and atomic errors

Return Ok on success. Errors return zero counts or zero value, leaving
handle, work and outputs byte-identical. Failed init takes no ownership.
Check in this order where applicable.

1. Nil handle or use before init/after deinit gives Inactive. Reinit
   gives Already_Live. Deinit is the exception described above.
2. Frame outside 2..8192 gives Frame_Range, then non-power-of-two gives
   Not_Power_Of_Two. Require 1 ≤ D ≤ N before testing N mod D = 0,
   else Bad_Osamp. Require finite shift in [0.125,8] (Bad_Shift) and
   finite rate in [1,768000] Hz (Bad_Rate). These explicit audio ranges
   bound frequency arithmetic and conversions omitted by the Rust checks.
3. For each supplied slice reject negative length, nonempty nil or
   misaligned data (Bad_Slice), byte length above max(int) or uintptr
   endpoint overflow (Overflow). Check before multiplication/addition.
   Actual backing validity is a caller precondition. Require sufficient
   work (Short_Storage), equal process lengths in either direction
   (Length), flush capacity ≥ pending (Short_Output). No zip truncation.
4. Reject overlap of any nonempty half-open byte spans including exact
   in-place, partial, handle, full work and full IO spans (Overlap).
   Adjacent spans and empty slices are safe. Scan input before any
   write, first invalid sample wins. NaN or infinity gives Nonfinite,
   finite magnitude above 1 gives Sample_Range. Accept signed zero,
   subnormals and endpoints. Output is raw f32 and can exceed unity.
   Never silently clamp, discard invalid samples or convert audio to i16.

## Tick and finite drain

Start slot p=0, dirty=false and all arrays zero. Each accepted sample
sets dirty, writes input[L+p], emits output[p] **before** advancing,
and increments p. At H, set p=0 and execute one frame, counting that
actual call in hops. Empty process is a no-op even on a dirty stream.
No lifetime counter. For k samples the final slot r and transforms q
satisfy p+k=qH+r, 0≤r<H. L is the reference latency (768 and 1792
for the fixtures). The initial output hop is zero even when L=0.
The window origin at frame end E is E−N and its first synthesis slot
is emitted at E, so the nominal alignment offset is N. Neither delay
predicts first audible energy for an arbitrary phase-vocoder signal.

Clean pending is zero. Otherwise pad P=0 at p=0 and H−p elsewhere.
For real length T>0 the last frame containing T−1 ends at E=T+P+L.
E is hop aligned, E−N<T and E+H−N≥T. Its full overlap-add support
exits in [E,E+N). Thus pending=P+L+N ≤ 16383 including queued audio,
even for an aligned end. Flush feeds exactly that many positive zeros
through the same tick, writes only that prefix, reports actual frames
including silent ones and resets. A short buffer permits retry. Repeated
flush returns zero. New input immediately starts a fresh stream.
Example for N=8,D=2 after five samples, p=1 and pending=15.
Four transforms run during flush. A capacity of 14 must leave all state intact.

## Numerical implementation obligations

Preserve the pinned operation order and rounding in both optimization
modes. No fast math, contraction or reassociation. Use periodic Hann
0.5−0.5 cos(2πk/N) evaluated in f64 then narrowed. Forward unnormalized
radix-two FFT sign −1, inverse +1. Reverse log2(N) bits by appending
low bits to j initially zero, swapping complex pairs once when i<j.
For spans 1,2,...,N/2 loop lane then base stepping 2 span, butterfly
base+lane with base+lane+span. Start twiddle (1,0) each stage, update
once per lane with f32 sin/cos of f32(π/span) and f32 products.

For bins 0 through Nyquist compute twice f32 sqrt of squared magnitude,
f32 atan2(imag,real), subtract saved phase then k times f32(2πH/N).
Save current phase. Truncate f64(delta)/π toward zero to i64, move odd
quotients one unit away from zero. Subtract π times adjusted quotient
in f64 then narrow. Scale by D in f32 then divide by 2π in f64 and
narrow before multiplying by f32 bin width rate/N and adding k widths.
Clear synthesis bins. Truncate f32(k*shift) to int, drop above Nyquist,
sum magnitudes in ascending k, last contributor overwrites frequency
with analyzed frequency times shift. Subtract destination center and
divide by width in f32, multiply by 2π/D in reference f64 order then
narrow, add expected advance and accumulate phase in f32. Preserve
unwrapped history including silent bins. Long streams can lose phase
resolution. Use f32 cos/sin, zero FFT [N+2,2N), inverse transform.
Add 2*window*real/((N/2)*D) to accumulator in f64 then narrow.
Copy first H to output, slide H..H+N of accumulation and H..N of input
to zero offset with overlap-safe forward copies. Upper accumulation
half stays zero.

Candidate ≤32768, phase residual before reduction below 26000 in
magnitude, width ≥1/8192 and denominator in 1..33554432. Normalized
input and 13 stages leave ample f32 square headroom even at a conservative
factor four per stage. Bounded phase increments eventually round away
at large f32 phase. Check finite behavior and drift empirically. These
are engineering bounds, with no theorem of floating-point accuracy.

## Executable dependencies and acceptance

* proofs/Shifter.lean imports Std only. fifo connects latency and tick
  to accounting by induction. partition composes actual tick folds.
  finishHop feeds drain and lastWindow. The endpoint inequalities hold
  for any origin T. Apply them to the last real sample only when dirty,
  with T positive and p the remainder from accounting starting at zero.
  For a clean stream use the zero branch of tailCount.
  retry and drained specify atomic
  flush. reverseStep doubles the index bound from 1 to N, pairBounds,
  butterflyBounds, slide, remap and dropHigh constrain actual array accesses.
  Native validation must establish premises including stage tiling and
  the rounded candidate. No theorem about pointer provenance, FFT values
  or compiled code. Keep Lean out of runtime.
* Mirror **every** vectors row in native tests. In controls.py evaluate
  the same Lean definitions via a scratch copy with appended #eval rows
  under the fresh evidence directory, compare ordered exact tuples with
  a test driver using production helpers and process/flush/snapshot.
  Require exact row ids, cardinality and values, including rejection,
  maximum endpoints and both remap outcomes. Prime nonzero slots through
  real calls. No duplicate native formula as actual result.
* stream.qnt fixes N=8,D=2. Replay init and every step of all 100 ITFs
  using only op,n and the fixed stimulus rules in the model. Compare
  prior/activeBefore against real pre-state, slot/dirty, status, written,
  actual hops, pending and latency after each call. Require silent prefix,
  unchanged suffix canaries and byte preservation on errors. Reject
  malformed, missing, reordered or truncated evidence. Exercise directed
  wrap, multi-hop, reset, failed drain and recovery in addition to seed
  12345 depth 60. Run standalone Quint Rust simulation and bounded TLC
  for safe, recording bounds separately. Preserve and minimize failures.
* Independently test invalid configs, both mismatch directions, aliases,
  late NaN/±Inf, range edges, canaries, allocation failure at caller,
  reinit, teardown, two instances, min/max N, D=1 and H=1. Compare
  impulses at every residual position and tones, silence and noise to
  explicit zero extension through the tail and an extra silent hop.
  Check partitions bitwise, dirty reset and back-to-back reuse. Check
  FFT against small direct DFT and bin collisions independently.
  Calibrate counters on both context allocators then require zero calls
  including resize/free on first and repeated process, reset, flush and
  errors. Benchmark optimized batches outside hot calls with sizes,
  hop counts, iterations, median, p99 and maximum. No speedup inference.
* Riela prove gate owns Raven Lean axiom audit and Quint check, then
  stamps the three reviewed files. Full verify.py repeats these, checks
  consumer dependencies, seeded -vet tests and oracle in none and speed,
  replay and controls. In isolated copies mutate one phase/bin decision,
  one tick boundary and one intermediate replay observation. For each
  require pristine pass, precise assertion or mismatch, restored pass.
  Reject crashes, compile errors, timeout, stale or missing evidence.
  controls.py takes one fresh directory and prints SMB_CONTROLS_OK once
  only after all checks. Include test_oracle.py and repository mise run
  test at integration. Keep binaries, logs and traces in configured Raven
  home. Record versions, commands, final exits, complete paths, counts
  and peak errors. All checks pending for these files.

## External consumer handoff

Provide consumer/ as a runnable public import example. Take one fresh
directory argument. Require exactly 44100 bytes in input.f32, decode
11025 little-endian f32 samples already quantized by the verifier.
Never access references or requantize. At 44100 Hz use c1 (1.5,1024,4)
and c2 (0.75,2048,8). For each allocate required work outside measurement,
init and defer deinit before releasing storage. Start each group fresh.
Render single in one call, uniform in 256s, uneven repeating 1,17,513,3,1024
and reset after dirtying with 777 samples then resetting and rendering
in 256s. Take exact final remainders. Check every status, per-call count,
total and zero process allocations including warmup. Write exactly the
real prefix without flush as little-endian f32 to eight separate files
named <case>-<group>.f32. Check writes and closes. Print exactly once
on success

    SMB_CONSUMER_OK samples=11025 fixtures=2 allocations=0

The independent oracle checks raw stimulus FNV 4ed50bb4be37bb1a before
quantization, identical bytes across groups, finite |output×32768|<32767
and peak absolute difference ≤3 LSB after truncation against pinned Git
i16 fixtures. Flush belongs in separate tests.
