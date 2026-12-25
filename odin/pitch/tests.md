# Tests: streaming DYWA pitch tracker

## Tracked Odin tests (`pitch_test.odin`, 16 tests)

Run: `odin test odin/pitch` (also run by `check.py` under `-vet` with
`-o:none`; with `ODIN_CHECK_RELEASE=1` also in the modeless debug and
`-o:speed` builds, mirroring the verify driver's `-vet` invocations).

| Test | Covers |
| --- | --- |
| `invalid_config` | Window 0/negative/1000 (`Not_Power_Of_Two`), 512 and 2^31 (`Window_Range`), hop 0/negative/>W (`Bad_Hop`), rate 0/negative/NaN/Inf (`Bad_Rate`); each short storage slice and forged nil-data slice (`Short_Storage`); aliased storage (`Overlapping`). Failed init leaves the tracker inactive. |
| `lifecycle` | Nil tracker for every op (`Inactive`); idempotent `deinit` incl. after failed init; double init (`Already_Live`); reuse after teardown. |
| `required_and_multihop` | Exact `required` counts (0/1023/1024/1792 samples); countdown progression at 1023→1024; one push of 1792 silence samples emitting 4 frames with starts 0/256/512/768; empty push. |
| `countdown_invariant` | `total + remaining == W + emitted*hop`, `cursor == total mod W`, `filled == min(total, W)` after varied pushes for hop 1/256/1024 (incl. T<W); hop=1 emits starts 0..6. |
| `chunking_invariance_and_oracle` | Chirp signal, 8192 samples, W=1024 H=256 (29 frames, ≥20 voiced): whole push vs 300-sample, single-sample and mixed (0,300,1,17,1024,255) partitions, bit-identical frames; push frames equal an independent chronological `compute` oracle on a fresh tracker, across many ring wraps. |
| `errors_leave_state_untouched` | Short output (canaries intact), late NaN and Inf in push (`Nonfinite`, state/output untouched, retry succeeds), short/NaN `compute`, NaN-only-in-suffix `compute` succeeds, ring-as-input (`Overlapping`). |
| `max_total_and_malformed` | At `total = max(u64)`: empty push and `required(0)` succeed; any positive push/`required` is `Overflow`; forged nil-data slices rejected (`Bad_Length`). |
| `compute_shares_dynamic_not_stream` | Repeated `compute` advances confidence 1→2 (shared dynamic), stream positioning unchanged; silence after voiced `compute` holds pitch with decremented confidence. |
| `dynamic_branches` | Every `apply_dynamic` branch: acquire, close increment saturating at 5, truncation boundary (25/125.9 close where untruncated ratio is not), octave 2p and p/2 at confidence ≥3, octave gate below 3, mismatch decrement-to-0 returning hz 0, reacquire at confidence 0, silence hold → decrement-to-0 → clear prev, fresh silence (confidence −1), extreme-difference saturation close match. |
| `arithmetic_saturation` | `saturate_i32` (±huge, truncation, NaN→0), `abs_trunc_f64` (i32 min widened to 2147483648, max, truncation), finite checks. |
| `extremes_and_signals` | DC constant (hz 0, confidence −1); voiced→dropout decay through hold/decrement/clear; huge (1e30×) and tiny (1e-30×) samples; max finite rate (delta saturation, sliding window completes) and tiny rate (delta 0). |
| `reset_mid_hop` | Reset after a partial multi-frame push restores the exact initial snapshot and reproduces a fresh tracker's first frame. |
| `no_allocation_repeated` | Failing counting allocator installed as context/temp allocator around 50 rounds of voiced+silent `compute`/`push`/`reset`/`snapshot`/`required`/`deinit`: zero allocator calls (positive control verifies the counter). |

| `fixture_parity` | Tracked (in `odin test odin/pitch`, bad-memory tracked) replica of pinned `pitch_stimulus`: FNV `4ed50bb4be37bb1a` verified; all 15 pinned pitches (10x W=1024, 5x W=2048) compared with exact-zero classification and voiced relative error <= 1e-9 across sequential `compute`, reset-first-frame, whole push, 300-sample, single-sample and mixed/empty partitions. |
| `nondivisor_hop_oracle` | Whole push vs independent chronological `compute` oracle: H=1 over 3072 samples (2049 frames, multiple ring wraps, >=100 voiced) and non-divisor H=300/H=173 with W=1024 over 8192 samples, plus 300-sample chunked push reproducing whole push bit-identically. |
| `near_max_total_frame_completion` | Stream placed at `total = max(u64)-256, remaining = 1`: `required(1)=1`, one sample completes a frame at `max(u64)-255` with correct start and no overflow. |

## External harness checks (`check.py`, via `harness/main.odin`)

- **Fixture parity**: harness regenerates `pitch_stimulus` exactly
  (11025 samples), FNV-1a64 `4ed50bb4be37bb1a` matches pinned
  `meta.txt`; all 15 pinned pitches (10× W=1024, 5× W=2048) compared
  collectively — exact zero classification, voiced relative error
  ≤ 1e-9, every frame offset `kW` checked; whole-push, 300-sample,
  single-sample and mixed partitions bit-identical to sequential
  `compute`; reset reproduces first frame per window.
- **Allocator probe**: delegating counting allocator around repeated
  voiced/silent compute/push/reset/snapshot/required/deinit in the
  external harness — alloc/resize/free/other all 0.
- **Release timings** (diagnostics only, `-o:speed` harness):
  `compute_voiced`/`compute_silence` 2000 iterations, `push_voiced`/
  `push_silence` 50 whole-stimulus passes; output buffer preallocated
  once outside the timed loop and `reset` called before each case
  (pure-silence `compute_silence` sink); completeness required,
  values printed, no performance claim made.
- **Dependency check**: production `pitch.odin` contains no imports;
  the harness (external `main` package importing `pitch`) proves the
  public API is usable externally.
- **Vet checks**: `odin check odin/pitch -no-entry-point -vet` and
  `odin check odin/pitch/harness -vet` both pass (no shadowed or
  unused declarations).

## Model and proof checks (`check.py`)

- Lean: `raven lean prove odin/pitch/Tracker.lean` — axiom audit ok,
  51 declarations / 33 theorems (standard axioms only).
- Quint: `quint check`; directed tests `wrapTest`, `overlapTest`,
  `multiTest`, `resetTest` (4 passing, ITF exported); seeded run
  (seed 41, 500 samples, 60 steps, invariant `safe`, ITF exported);
  exhaustive TLC (`--invariant safe`) — see `implementation.md` for
  the worker-sandbox bind limitation and the design-review TLC
  evidence (265,790 generated / 31,456 distinct states, 0 violations)
  on the unmodified `tracker.qnt`.
- **ITF replay**: strict schema validation (vars, indices, bigint
  fields, model block domain, zero init/reset post-states), then
  every step replayed against actual Odin silence streams checking
  snapshot fields, ordered starts and hz == 0. Coverage required:
  wrap, overlap (remaining==1), multi-output, empty push, resets,
  seeded trace (≥50 steps, ≥20 pushes, ≥10 resets, ≥5 multi-output,
  max_total > 3000). Latest run: directed 3/3/2/6 steps, seeded
  60 steps (34 pushes, 26 resets, 13 multi-output) — all match.
- **Corrupted-trace controls** (each must be rejected with the
  named field): wrong intermediate start, wrong cursor, wrong
  reset remaining, wrong input length n, unparseable integer token,
  out-of-range n, reordered steps, truncated protocol (step-count
  mismatch), corrupt ITF `vars` and state index.
- **Package visibility** (`package-visibility` +
  `package-visibility-external`): all 15 helpers carry the required
  `@(private)` annotations (textual check) and a compiler-checked
  external probe importing `pitch` via a collection must reject
  `pitch.wavelet` ("'wavelet' is not declared by 'pitch'") while a
  probe naming only the public surface compiles. Odin test-count
  gate requires >= 16 tests, identical in every mode.
- **Mutation control**: threshold `0.75 → 0.99` in `wavelet` must
  fail the 15-row fixture comparison (15 mismatches, no FNV/offset
  errors); source restored hash-identical in `finally`; restored
  baseline passes again.

## Latest local evidence

Test-phase run (`mise exec -- python -B odin/pitch/check.py`, in the
foreground, no manual mise env — `check.py` now redirects mise
state/cache under its temp dir when the defaults are unwritable):
every step passes except `quint-tlc`, ending
`PITCH_FAILED failures=1` with `replay_ok=True controls_ok=True
mutation_ok=True` and no success marker. The TLC failure is the
worker-sandbox socket bind (`Failed to bind ... Operation not
permitted` in both attempts); Lean (51 declarations / 33 theorems),
Quint check/test/run, fixtures (15/15), allocator probe (all zero),
replay (3/3/2/6 directed, 60 seeded), all corrupted-trace controls
and the mutation/restore control pass on the real package. The
final-review retry run adds `package-visibility` and the three
new tracked tests above (16/16 in all modes); bench sinks are now
`compute_silence=-2000` (pure silence) with no in-loop allocation.
Test-phase rerun (`/tmp/pitch-check-test2.log`, exit 1): every step
passes except sandbox-bound `quint-tlc`, including the new
`package-visibility-external` probe and the `unparseable-int` /
`n-out-of-range` replay controls; `tests=16`, `replay_ok=True
controls_ok=True mutation_ok=True`. Odin
tests: 16/16 pass in debug, none and speed modes, all under `-vet`
(the `-vet` runs caught and fixed a shadowed `st` in
`required_and_multihop` plus harness shadows/unused declarations).
`mise run test` / the full `verify.py` sequence cannot complete in
this sandbox (`.raven` symlink target and socket bind are denied),
exiting 1 at mise's own state-cache write before any test
(`/tmp/pitch-mise-test.log`); they run in the command-step
environment. The checked `.raven/pitch-check.log` on disk is still
the pre-fix command-step log (13 tests, `push_silence=157.380ms`)
and must be rewritten by that command step — it is stale evidence
for the current 16-test sources. See `implementation.md`.
