# Implementation notes: streaming DYWA pitch tracker

Implemented from the approved `design.md` / `design-review.md` under
`.riela/workflows/pitch-track/README.md`, against pinned reference
`fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch` (34 archived
files verified byte-for-byte against the pin by `check.py`).

## Deliverables

| File | Contents |
| --- | --- |
| `pitch.odin` | Production package: lifecycle, streaming, DYWA wavelet + dynamic port. Imports nothing. Full Antoine Schmitt notice preserved at the top. |
| `pitch_test.odin` | 16 tracked Odin tests (see `tests.md`). |
| `harness/main.odin` | External consumer program (package `main`, imports `pitch`): `fixture` stimulus/FNV/partitions, `replay` Quint-protocol replay, `allocprobe` delegating allocator counts, `bench` release timings. Not part of the production package. |
| `check.py` | Strict fail-closed verification driver (see below). |
| `design.md`, `design-review.md`, `Tracker.lean`, `tracker.qnt` | Approved design artifacts, unmodified in this phase. |

## API as implemented

`init` / `deinit` / `reset` / `snapshot` / `required` / `push` /
`compute` exactly as designed, plus one documented status addition:
`Overlapping` for forged or aliased slices (storage-vs-storage,
storage-vs-tracker, input/output-vs-tracker/storage/each-other),
which the design requires to be disjoint but assigns no status.
Validation orders are documented on each proc in `pitch.odin` and
covered by tests:

- `init`: `Inactive` (nil) → `Already_Live` → `Not_Power_Of_Two` →
  `Window_Range` [1024, 2^31−1] → `Bad_Hop` → `Bad_Rate` → `Overflow`
  (byte lengths) → `Short_Storage` (lengths or nil data) →
  `Overlapping`. Failure leaves the tracker untouched.
- `push`: `Inactive` → malformed input `Bad_Length` / output
  `Short_Output` → `Overflow` → `Short_Output` → `Overlapping` →
  `Nonfinite`. Every failure leaves state, scratch and output
  untouched and returns `(0, status)`; retry is safe.
- `compute`: malformed `Bad_Length` → `Short_Input` → `Overlapping` →
  `Nonfinite` (first W samples only; nonfinite suffix is ignored).
  Shares dynamic history with `push`, leaves stream positioning and
  ring untouched.
- `deinit` is idempotent `Ok` (nil tracker: `Inactive`).

`Frame` is a flat `{start, hz, confidence}` record (the design's
Estimate-plus-start). `State` adds the post-decision `confidence` to
the five Quint fields.

## Numerical port decisions (design-review notes 1–3)

1. **Empty-weight level (`nd == 0`)**: invalidates the mode
   (`has_mode = false`) and continues downsampling, matching Rust's
   `avg = NaN; mode = NaN` path without dividing by zero.
2. **Saturating conversions**: `delta` and dynamic `trunc_i32` clamp
   in `f64` before casting (`saturate_i32`; NaN → 0, matching Rust
   `as` semantics), and dynamic widens to `i64` before `abs`, so
   `i32` minimum cannot overflow. Histogram/scoring use `i64`.
3. **Malformed slices**: nonzero-length slices with nil `raw_data`
   are rejected before dereferencing (`init`: `Short_Storage`;
   `push`/`compute` input: `Bad_Length`; output: `Short_Output`),
   while empty/nil slices with zero needed length are allowed.

Scoring uses the designed O(W) sliding integer sum (identical sums
to the Rust nested loop, including the `i == 2*best` tie rule),
with the averaging loop clipped to the same index range in the same
order. An extreme finite sample rate (delta saturates to
`max(i32)`) therefore completes in O(W) per level; covered by a
native test with `sample_rate = max(f32)`.

## Review fixes (final-review retry)

Addressing `review.md` (CHANGES REQUESTED) findings 1-3 plus its
non-blocking notes:

1. **Visibility**: all 15 internal helpers in `pitch.odin` are now
   annotated: `@(private = "package")` for `is_finite_f64`,
   `is_finite_f32`, `saturate_i32`, `abs_trunc_f64`, `apply_dynamic`
   (called by tracked tests), and `@(private = "file")` for `abs_f64`,
   `byte_range`, `ranges_overlap`, `slice_range_overlaps`,
   `tracker_range_overlaps`, `storage_overlaps`, `frames_at`,
   `input_overlaps_tracker`, `finish`, `wavelet`. Verified from the
   external harness package: referencing `pitch.wavelet` fails with
   "'wavelet' is not declared by 'pitch'", while the harness builds
   and runs against only the public surface (`Config`, `Storage`,
   `Status`, `Estimate`, `Frame`, `State`, `Tracker`, `init`,
   `deinit`, `reset`, `snapshot`, `required`, `push`, `compute`).
   `check.py` enforces the annotations in a `package-visibility` step
   and, in `package-visibility-external`, compiles a fresh external
   probe package under its temp dir: referencing `pitch.wavelet` must
   be rejected with "'wavelet' is not declared by 'pitch'", while a
   probe naming only the public surface must compile.
2. **Tracked fixture parity**: `pitch_test.odin` now contains
   `fixture_parity` (pinned `pitch_stimulus`, FNV `4ed50bb4be37bb1a`,
   all 15 expected pitches for W=1024/2048, exact-zero classification,
   voiced relative error <= 1e-9, across compute, whole push,
   300-sample, single-sample and mixed/empty partitions, and reset),
   `nondivisor_hop_oracle` (H=1 across multiple ring wraps plus
   non-divisor H=300 and H=173 with W=1024, whole/chunked push vs
   chronological compute oracle), and
   `near_max_total_frame_completion` (a frame completes at total
   `max(u64)-255` starting from `max(u64)-256` without overflow).
3. **Benchmark harness**: `run_bench` preallocates one 16-frame output
   buffer outside the timed loops (no per-chunk `make`/leak), calls
   `pitch.reset` before each case (so `compute_silence` no longer
   inherits voiced dynamic state; its sink is now pure silence), and
   frees harness allocations. Replay hardening: snapshot checked
   immediately after `init`, `parse_int_strict` fails closed on
   unparseable integers, and `n`/`need` are bounds-checked against
   the zero/output buffers before slicing.
4. **Arithmetic hardening**: extrema spacing uses explicit
   `i64(i) > i64(last_min) + i64(delta)` (and `last_max`), and
   `byte_range` rejects negative lengths/element sizes and uintptr
   addition wraparound.

## Verification (`check.py`)

Run: `mise exec -- python -B odin/pitch/check.py` from the repo root.
Fresh evidence is generated in a private temp directory under
`TMPDIR` on every run (nothing reused); logs go to `.raven/pitch`
when writable, else the temp dir (printed). Steps: pin archive
byte-compare + fixture budget; strict fixture-expectation parse;
zero-import production check; `odin check` (production and harness,
both `-vet`); Odin tests under `-vet` in debug
(`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), `-o:none` and `-o:speed`
modes; Lean prove with
axiom audit (51 declarations / 33 theorems at time of writing);
Quint check, 4 directed tests and seeded run with fresh ITF export,
exhaustive TLC; harness fixture parity (all 15 pinned pitches,
FNV `4ed50bb4be37bb1a`, exact zero classification, relative error
≤ 1e-9, whole/300/single/mixed partitions identical to compute,
reset reproduction); external allocator probe (all modes 0);
release timings (4 cases); strict ITF schema validation and
per-step Odin replay of all 5 traces with coverage requirements
(wrap, overlap, multi-output, empty push, reset, seeded counts);
targeted corrupted-trace controls (wrong start/cursor/reset-remaining/
n, unparseable integer, out-of-range n, reordered, truncated, corrupt
ITF schema); and a source-mutation
control (wavelet threshold `0.75 → 0.99` must fail fixture
verification precisely, then the hash-identical restored source must
pass again, restored in `finally`).

### Sandbox records (worker environment)

The worker sandbox blocks writes under the `.raven` symlink target
and macOS confstr temp dir, Apalache's TCP bind, and mise's default
state/cache dirs. `check.py` therefore: falls back to temp-dir logs;
redirects mise state/cache under its temp dir when the defaults are
unwritable (installed tools untouched); retries Lean prove once, on
any first failure, in a staged tree with a real writable `.raven`
(byte-identical copies; passes); retries TLC once, on any first
failure, behind a runtime-generated `mktemp` shim in a space-free
`/tmp` root with a staged `_apalache-out` workdir. Both retries must
pass the same strict checks as the first attempts (no skip). The
TLC retry still cannot complete in this sandbox because the
Apalache server's socket bind is denied (`SocketException:
Operation not permitted`); that step remains strict and is expected
to run in the command-step environment. The identical
`tracker.qnt` (unmodified since design review) passed exhaustive
TLC there during design review: 265,790 states generated, 31,456
distinct, depth 258, 0 violations (`.raven/pitch/design-review/`).

`mise run test` / the full `verify.py` sequence cannot complete in
this worker sandbox: with mise state redirected it reaches the
`.raven/raven` linker write, which the sandbox denies (symlink
target outside the writable roots), and TLC's socket bind is
denied. That is environmental; the design-review baseline ran
`mise run test` green (186.84s) in a command-capable environment,
and this phase adds only new files under `odin/pitch/`. Note the
verify driver runs `odin test odin/pitch -vet -o:none/-o:speed`;
`check.py` now mirrors those `-vet` modes (plus a harness `-vet`
check), which caught and fixed shadowed declarations in the tests
and unused declarations in the harness bench.

### Local run result

Latest worker run (final-review retry, complete log retained by the
driver): every step passes except
`quint-tlc` (sandbox bind, above), so the run ends
`PITCH_FAILED failures=1` locally with
`replay_ok=True controls_ok=True mutation_ok=True`, `tests=16`
(including the new tracked `fixture_parity`,
`nondivisor_hop_oracle` and `near_max_total_frame_completion`
tests in debug/none/speed modes), `package-visibility` PASS and
`package-visibility-external` PASS (external probe rejects
`pitch.wavelet`, public surface compiles), plus the
`unparseable-int` and `n-out-of-range` corrupted-trace controls
PASS, and prints no success marker. Timings are printed as diagnostics
only (no performance claims); `compute_silence` sink is now
`-2000` (pure silence). See `tests.md` for the per-step evidence
list. The command-step environment reruns the full driver
(including TLC) into `.raven/pitch-check.log`.
