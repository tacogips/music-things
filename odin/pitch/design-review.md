# Streaming DYWA pitch tracker: independent design review

Scope: `odin/pitch/design.md`, `odin/pitch/Tracker.lean`, and `odin/pitch/tracker.qnt`, reviewed independently against `.riela/workflows/pitch-track/README.md`, `AGENTS.md`, `.agents/skills/odin-package-design/SKILL.md`, `.claude/skills/{odin-coding,raven-lean,raven-quint}/SKILL.md`, and the pinned archived Rust implementation and tests under `.raven/port-reference/crates/pitch` (commit `fd3d57a20411a9884e01310d8dfc867d1c63ee2f`, verified 34/34 files intact).

## Verdict: APPROVED

The specification, Lean proofs, and Quint state machine satisfy the design-phase contract with no blocking defects and are ready for Odin implementation and testing under `odin/pitch`.

---

## Independent Verification Evidence

Pinned toolchain observed in foreground runs:
- Odin: `dev-2026-12-nightly:709b1cf`
- Quint: `0.35.0` (`--backend=rust` and `--backend=tlc`)
- Lean: `4.36.0` (`arm64-apple-darwin24.6.0`)

| Check | Command | Exit | Result | Complete Log |
|---|---|---:|---|---|
| Reference pin check | `git show fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch/...` vs `.raven/port-reference/crates/pitch` | 0 | 34/34 archived files match pin byte-for-byte | verified inline |
| Rebuild pinned Raven CLI | `mise run build:port-raven` | 0 | Built `.raven/raven` cleanly (1.69s) | `.raven/pitch/design-review/build-port-raven.log` |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/pitch/Tracker.lean` | 0 | 51 declarations, 33 theorems, only `propext`/`Classical.choice`/`Quot.sound` | `.raven/pitch/design-review/lean-prove.log` |
| Raven Quint check | `mise exec -- .raven/raven quint check odin/pitch/tracker.qnt` | 0 | Parse and typecheck clean | `.raven/pitch/design-review/quint-check.log` |
| Quint named tests + ITF export | `mise exec -- quint test odin/pitch/tracker.qnt --backend=rust --seed=41 --match='Test$' --out-itf='.raven/pitch/design-review/itf-{test}.json'` | 0 | 4/4 passing (`wrapTest`, `overlapTest`, `multiTest`, `resetTest`) and 4 ITF traces exported | `.raven/pitch/design-review/quint-test.log` |
| Quint randomized simulation + ITF export | `mise exec -- quint run odin/pitch/tracker.qnt --backend=rust --seed=41 --max-samples=500 --max-steps=60 --invariant=safe --verbosity=1 --out-itf=.raven/pitch/design-review/itf-seeded.json` | 0 | 500/500 traces, 0 violations; exported 61-state trace (`max_total=3972`, `max_emitted=12`, 13 multi-output steps) | `.raven/pitch/design-review/quint-run.log` |
| Quint exhaustive TLC model check | `mise exec -- .raven/raven quint verify odin/pitch/tracker.qnt --backend tlc --invariant safe` | 0 | Exhaustive BFS: 265,790 states generated, 31,456 distinct states, depth 258, 0 violations (6.5s) | `.raven/pitch/design-review/quint-tlc.log` |
| Repository baseline tests | `mise run test` | 0 | All repository checks passed (69 RT native tests, RT core Lean/Quint verification, Raven verify, `build_paths.py`, `negative.py`, IR examples; 186.84s) | `.raven/pitch/design-review/repo-test.log` |

Additional hygiene checks:
- `git status -s`: only `odin/pitch/` is untracked; no production code added and no edits outside `odin/pitch`.
- Hardcoded checkout/disk path scan across `odin/pitch/*`: none found.

---

## Specification Review (`odin/pitch/design.md`)

1. **Package boundary & ownership**:
   - Single headless `odin/pitch` package using only Odin `base`/`core` math, keeping `src/smb.rs` and `src/stft` out of scope for a later effects package, with no runtime Rust, RT, I/O, or verification dependencies.
   - Caller-controlled `Storage` (`ring []f32`, `sam []f64`, `distances []i64`, `mins []i32`, `maxs []i32`; `28 * W` payload bytes) eliminates hidden allocation inside the package and cleanly separates lifecycle (`init` -> live -> `deinit`, idempotent teardown, `Already_Live`/`Inactive` guards).
   - Explicitly requires preserving the full Antoine Schmitt MIT copyright, permission, and warranty notice from `src/dywa.rs`.

2. **API & multi-hop streaming contract**:
   - Replacing Rust's lossy `push(&mut self, &[f32]) -> Option<f64>` with `required(t, n)` + `push(t, input, out) -> (written, status)` writing ordered `Frame{start, hz, confidence}` records directly solves the multi-hop frame-loss problem while preserving a trivial wrapper (`out[written-1]`) for last-only callers.
   - Validation order matches `src/error.rs` and `PitchTracker::new` (`Not_Power_Of_Two` including `W <= 0`, `Window_Range` `[1024, 2^31 - 1]`, `Bad_Hop` `[1, W]`, `Bad_Rate`, `Overflow`, `Short_Storage`), plus runtime guards (`Inactive`, `Already_Live`, `Bad_Length`, `Short_Input`, `Short_Output`, `Nonfinite`) with a strict no-mutation guarantee on every failure path.

3. **Arithmetic & numerical parity with `src/dywa.rs`**:
   - Verified line-by-line against `.raven/port-reference/crates/pitch/src/dywa.rs`:
     - DC mean left-to-right sum and `max`/`min` initialized to `0.0`, `threshold = 0.75 * max(max - dc, dc - min)`; max magnitude `< 2^158 < 2^159`, safe in `f64`.
     - Levels `0..5` (`count = W >> level >= 32`), zero-crossing flags (`s1 <= 0 && s > 0`, `s1 >= 0 && s < 0`), `previous > -1000.0` derivative gate, `last_min`/`last_max = -1_000_000`, `|s| >= threshold` at current `i`, strict spacing `i > last + delta`, early break on `nm == 0 && nx == 0`.
     - `i64` histogram (`<= 4W <= 2^32` votes, `idx * votes <= 2^62`), exact O(W) sliding integer sum for candidate scoring (mathematically identical to the nested loop in `dywa.rs` and avoids `O(W * 2^31)` hangs at extreme finite sample rates), tie-break `i == 2 * best`, clipped `[max(0, best - delta), min(W - 1, best + delta)]` averaging loop in increasing order, and in-place left-to-right pair downsampling.
     - `dynamic` preserves `error = f64(0.2_f32)`, integer-truncated difference closeness `abs(trunc_i32(prev - c)) / c < error`, confidence `[0..5]` (initial `-1`), octave `2p` then `p/2` at `confidence >= 3`, hold-and-decrement on mismatch/silence, return `0.0` whenever post-confidence `< 1`, and clearing `prev` on a subsequent zero at `confidence == 0`.
     - Deliberate hardening differences from Rust (`i64` histogram/scoring arithmetic, saturating `delta`, saturating `trunc_i32` widened to `i64` before `abs`) are bit-identical to Rust on all non-overflowing inputs (including all 15 fixtures and normal audio ranges) while eliminating signed overflow/UB and extreme-rate hangs in Odin.

4. **Fixture & acceptance plan**:
   - Explicitly traces `tests/common/stimulus.rs` (`11025` samples, seed `0x9e3779b9`), `tests/common/fnv.rs`, `tests/stimulus_checksum.rs` (`4ed50bb4be37bb1a`), `tests/fixtures/dywa/meta.txt`, `tests/fixtures/dywa/pitches.txt` (all 15 rows: 10 for `W=1024`, 5 for `W=2048`), `tests/fixture_budget.rs` (`<= 600_000` bytes), `tests/dywa_parity.rs`, and `tests/dywa_no_alloc.rs`.

---

## Proof & Model Review

### `odin/pitch/Tracker.lean`
- **Relevance**: Directly proves the core streaming and indexing invariants needed by the implementation over arbitrary `Nat` parameters:
  - Framing equivalence (`completed`: `k < frames w h t ↔ k*h + w ≤ t`), boundary/hop counts (`first`, `hop`), monotonicity (`monotone`), single-sample step (`tick`), caller capacity bound (`capacity`: `due w h t n ≤ n`), exact multi-hop emission interval (`block`), chunking invariance (`partition`), reset (`fresh`), circular read unwrapping (`readIndex`), downsampling pair indices (`pairIndex`), and distance histogram indices (`distanceIndex`).
- **Soundness**: Zero `sorry`, zero custom axioms (audited via `.raven/raven lean prove`).
- **Scope boundaries (correctly acknowledged in `design.md`)**:
  - `tick` is stated in terms of `frames w h t * h + w` rather than an explicit `remaining` countdown variable (while `tracker.qnt` exhaustively checks `total + remaining == w + emitted * h` via TLC).
  - `fresh` models reset on a minimal `Stream` struct without a transition function, and `readIndex` proves modular slot identity without explicitly encoding ring-buffer contents. Native tests must therefore verify ring-buffer overwrite recency, dynamic history reset (`prev_pitch`, `confidence`), storage validity, and IEEE-754 behavior.

### `odin/pitch/tracker.qnt`
- **Model & invariant**: Models `init`, `reset`, and `push(amount)` over `W = 1024`, `H = 256`, `limit = 4096`, and `blocks = {0, 1, 255, 256, 300, 768, 1023, 1024, 1792}` (including non-divisor chunk `300` from `dywa_parity.rs` and multi-hop `1792`). The `safe` invariant checks the countdown transition against an independent oracle `ends(t)` enumerating absolute window end offsets.
- **Verification**: Passes `raven quint check`, all 4 named tests (`wrapTest`, `overlapTest`, `multiTest`, `resetTest`), 500 randomized Rust-simulator traces, and exhaustive TLC BFS (31,456 distinct states, 0 violations).
- **Replay feasibility**: Both `quint test --out-itf` and `quint run --out-itf` produce clean ITF traces with variables `["cursor", "emitted", "filled", "n", "op", "remaining", "starts", "total"]`, directly replayable against `snapshot` and `push` outputs.

---

## Non-Blocking Implementation & Test Notes

No blocking issues were found. Keep these concrete points in mind during `implement` and `test`:

1. **Empty-weight level handling (`nd == 0`) in `wavelet`**: When extrema exist (`nm > 0 || nx > 0`) but no valid distance pair falls in `[best - delta, best + delta]` (e.g., `nm == 1 && nx == 0`), `nd == 0`. Ensure this **invalidates** `mode` (e.g., `has_mode = false`) rather than preserving the prior level's `mode`, matching `dywa.rs` (`avg = NaN; mode = NaN`) before downsampling to the next level.
2. **Float-to-int saturation in Odin (`delta` and `trunc_i32`)**: Out-of-range float-to-integer casts are undefined in Odin/LLVM. Clamp/branch in `f64` *before* casting (`raw >= f64(max(i32))` for `delta`; clamp `v` against `f64(min(i32))` and `f64(max(i32))` before casting to `i32` and widening to `i64` before `abs` in `dynamic`).
3. **Slice nil-data checks on nonzero lengths**: In `init`, reject `raw_data(s.*) == nil` as `Short_Storage`; in `push` and `compute`, guard against malformed nonzero-length slices with nil data pointers (`len(input) > 0 && raw_data(input) == nil` or `needed > 0 && raw_data(out) == nil`) before dereferencing, while still allowing nil/empty slices when `len == 0` / `needed == 0`.
4. **Directed + seeded ITF replay coverage in `check.py`**: Because `step` weights `reset` and `push` equally, replay **both** the 4 directed `quint test` ITF traces (`wrapTest`, `overlapTest`, `multiTest`, `resetTest`) and seeded `quint run` traces, asserting non-trivial step/wrap/multi-output coverage as well as targeted rejection of mutated/corrupted traces.
5. **Countdown and dynamic state coverage in native tests**: Because `Tracker.lean` does not encode `remaining` or `dynamic` transitions, include native tests for `remaining` across `T < W`, `T == W`, `T > W`, `H = 1`, non-divisor `H`, `T` approaching `max(u64)`, ring content across multiple wraps, and direct unit tests of every `dynamic` branch (acquisition, saturation at 5, `2p`/`p/2` octave branches at `confidence >= 3`, `trunc_i32` boundaries including extreme difference saturation, decrement-to-0 returning `0.0`, and clearing `prev` on a second silence at `confidence == 0`).
