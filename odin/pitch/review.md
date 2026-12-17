# Streaming DYWA pitch tracker: independent final review

Scope: `odin/pitch/pitch.odin`, `odin/pitch/pitch_test.odin`, `odin/pitch/harness/main.odin`, `odin/pitch/check.py`, `odin/pitch/Tracker.lean`, `odin/pitch/tracker.qnt`, `odin/pitch/design.md`, `odin/pitch/design-review.md`, `odin/pitch/implementation.md`, `odin/pitch/tests.md`, `.raven/pitch-check.log`, and `.raven/pitch/*.log`, independently reviewed against `.riela/workflows/pitch-track/README.md`, `AGENTS.md`, `.agents/skills/odin-package-design/SKILL.md`, and the pinned Rust reference `fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch` under `.raven/port-reference/crates/pitch`.

## Verdict: APPROVED (`approved: true`)

All three blocking findings and all non-blocking hardening notes from the previous review have been resolved and independently re-verified against the fresh command-step `.raven/pitch-check.log` and `.raven/pitch/*.log` evidence. No blocking defects remain.

---

## Resolution of Previous Review Findings

1. **Production helper visibility (`odin/pitch/pitch.odin`) — RESOLVED**:
   - All 15 internal helpers are now private: 10 file-local (`@(private = "file")`: `abs_f64`, `byte_range`, `ranges_overlap`, `slice_range_overlaps`, `tracker_range_overlaps`, `storage_overlaps`, `frames_at`, `input_overlaps_tracker`, `finish`, `wavelet`) and 5 package-private for tracked unit tests (`@(private = "package")`: `is_finite_f64`, `is_finite_f32`, `saturate_i32`, `abs_trunc_f64`, `apply_dynamic`).
   - Independently verified all top-level declarations in `odin/pitch/pitch.odin`: only the 14 designed public declarations (`Config`, `Storage`, `Status`, `Estimate`, `Frame`, `State`, `Tracker`, `init`, `deinit`, `reset`, `snapshot`, `required`, `push`, `compute`) are exported.
   - Independently confirmed via external `odin check -collection:pitch=... -vet` probes that all 5 `@(private = "package")` helpers are rejected externally (`is not exported by 'pitch'`), complementing `check.py`'s `package-visibility-external` compiler probe (`'wavelet' is not declared by 'pitch'`, public surface compiles).

2. **Tracked Odin test coverage (`odin/pitch/pitch_test.odin`) — RESOLVED**:
   - Expanded from 13 to 16 tracked tests, all passing under `-vet` with `ODIN_TEST_TRACK_MEMORY=true` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in debug, `-o:none`, and `-o:speed` modes:
     - `fixture_parity`: exact `pitch_stimulus` replica (FNV-1a64 `4ed50bb4be37bb1a`), all 15 pinned pitches (10 for `W=1024`, 5 for `W=2048`, independently verified bit-for-bit against `tests/fixtures/dywa/pitches.txt`), exact zero classification, voiced relative error `<= 1e-9`, across sequential `compute`, `reset`, whole `push`, `300`-sample, single-sample, and mixed/empty partitions.
     - `nondivisor_hop_oracle`: compares `push` against an independent chronological `compute` oracle across multiple ring wraps for `H=1` (3072 samples, 2049 frames, `>= 100` voiced) and non-divisor hops `H=300` and `H=173` (`W=1024`, 8192 samples, whole and 300-sample chunked pushes).
     - `near_max_total_frame_completion`: verifies `required(1) == 1` and clean frame completion at `total = max(u64) - 255` from `max(u64) - 256` without overflow.

3. **Release timing benchmark harness (`odin/pitch/harness/main.odin`) — RESOLVED**:
   - `run_bench` preallocates `frames_buf` once outside the timed loop (`defer delete(frames_buf)`), frees all harness allocations cleanly, and calls `pitch.reset(&tracker2)` before each case.
   - Fresh `-o:speed` timings in `.raven/pitch/bench.log` and `.raven/pitch-check.log`: `compute_voiced=29.285ms` (`2000` iters), `compute_silence=10.942ms` (`2000` iters, `sink=-2000` pure silence), `push_voiced=273.720ms` (`50` passes), `push_silence=54.075ms` (`50` passes, `sink=0`).

4. **Non-blocking hardening notes — RESOLVED**:
   - `run_replay` asserts `snapshot(&tracker)` immediately after `pitch.init`, uses fail-closed `parse_int_strict`, and bounds-checks `n` and `need` before slicing; `check.py` verifies `control-unparseable-int` and `control-n-out-of-range`.
   - `pitch.odin` uses explicit `i64(i) > i64(last_min) + i64(delta)` / `i64(last_max) + i64(delta)` in `wavelet` and guards `length < 0`, `elem <= 0`, and `start + span < start` in `byte_range`.
   - `implementation.md` and `tests.md` are updated to reflect all changes.

---

## Independent Verification Summary

| Check | Evidence | Result |
|---|---|---|
| Scope & repo hygiene | `git status --short` shows only `?? odin/pitch/`; no workflow, submodule, or RT edits | Pass |
| Pinned reference integrity | Independent `git ls-tree` / `git show` compare of `fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch` vs `.raven/port-reference/crates/pitch` | Pass (34/34 files exact byte match; fixture budget 177,427 <= 600,000 B) |
| Antoine Schmitt notice | Line-by-line compare of `src/dywa.rs` L5-25 vs `odin/pitch/pitch.odin` L7-27 | Pass (21/21 lines exact match; zero copyleft deps) |
| Hardcoded path scan | Scanned all files under `odin/pitch/` | Pass (0 hardcoded checkout or disk paths) |
| Package boundaries & visibility | `deps.py` on `odin/pitch` (imports=none) and `odin/pitch/harness` (imports only `odin/pitch`); top-level export audit + external compiler probes on `@(private = "file")` and `@(private = "package")` helpers | Pass (only 14 public symbols exported) |
| Numerical & framing audit | Line-by-line review of `pitch.odin` vs `src/dywa.rs` and `design.md` (DC/threshold, 6 wavelet levels, O(W) sliding integer sum, `nd == 0` invalidation, `i64` histogram/extrema spacing, saturating `i32` casts, `apply_dynamic` branches, preflight atomicity, overlap checks) | Pass |
| Proofs & state machine | `Tracker.lean` (51 declarations, 33 theorems, standard axioms only); `tracker.qnt` (`raven quint check`, 4/4 named `*Test` runs, 500x60 Rust sim traces, exhaustive TLC BFS: 265,790 states generated / 31,456 distinct / depth 259 / 0 violations in `.raven/pitch/quint-tlc.log`) | Pass |
| Tracked Odin tests | 16/16 tests pass under `-vet` in debug, `-o:none`, and `-o:speed` with `ODIN_TEST_TRACK_MEMORY=true` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (zero leaks or bad frees) | Pass |
| Original 15-fixture parity | Independent check of `.raven/pitch/fixture.log` and `pitch_test.odin` constants vs pinned `tests/fixtures/dywa/{meta,pitches}.txt` | Pass (`fnv=4ed50bb4be37bb1a`, 15/15 rows exact offset match, `max_rel_err=0.000e+00`, whole/300/single/mixed partitions and reset match) |
| Allocator evidence | `pitch_test.odin` `no_allocation_repeated` (failing counting allocator + positive control) and `.raven/pitch/allocprobe.log` (delegating counter) | Pass (`alloc=0 alloc_non_zeroed=0 resize=0 free=0 other=0`) |
| Replay, controls & mutation | `.raven/pitch/replay-*.log` (4 directed + 60-step seeded trace covering wrap/overlap/multi/reset/empty), 9 corrupted-trace/schema controls rejected precisely, `0.75 -> 0.99` mutation rejected (15 fixture mismatches) and hash-identical source restored & passing | Pass |
| Full `.raven/pitch-check.log` | Reviewed all 248 lines: `build:port-raven`, `Tracker.lean`, `tracker.qnt` (check/test/run), `odin test` (`-o:none`, `-o:speed`), `check.py` (`PITCH_VERIFIED fixtures=15 replay=ok controls=ok`), `mise run test` (202.05s) — all exited 0 with no source drift | Pass |
