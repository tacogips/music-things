# Streaming SMB pitch shifter: independent design review

Scope: `odin/smb/design.md`, `odin/smb/proofs/Shifter.lean`, and `odin/smb/stream.qnt`, reviewed independently against `.riela/workflows/smb-shift/README.md`, `verify.py`, `oracle.py`, `AGENTS.md`, `.agents/skills/odin-package-design/SKILL.md`, `.claude/skills/{odin-coding,raven-lean,raven-quint}/SKILL.md`, `odin/pitch/design.md`, `odin/rt/design.md`, and the pinned archived Rust/C++ reference at commit `fd3d57a20411a9884e01310d8dfc867d1c63ee2f` (`.raven/port-reference/crates/pitch`, `tools/pitch-harness/smb`, and `impl-plans/completed/behringer-oss-ports-17a-pitch-smb.md`).

## Verdict: APPROVED

The design contract, Lean 4 proofs, and Quint state machine satisfy all scope, ownership, numerical, error-handling, proof, model, and consumer handoff requirements with no blocking defects. They are ready for implementation and testing under `odin/smb`.

---

## Independent Verification Evidence

Pinned toolchain observed in foreground runs:
- Baseline commit: `07265681bba87a1f19e7f97ab773a4e6b4adba74` (workflow on `4f8cb7b` parent)
- Reference pin: `fd3d57a20411a9884e01310d8dfc867d1c63ee2f`
- Odin: `dev-2026-12-nightly:709b1cf`
- Lean: `4.36.0` (`arm64-apple-darwin24.6.0`, commit `611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9`)
- Quint: `0.35.0` (`--backend=rust` and `--backend=tlc`)

| Check | Command | Exit | Result | Complete Log |
|---|---|---:|---|---|
| Reference pin integrity | `git show fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch/...` vs `.raven/port-reference/crates/pitch` | 0 | 34/34 archived files match pin byte-for-byte | verified inline |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/smb/proofs/Shifter.lean` | 0 | 54 declarations, 37 theorems, zero `sorry`, only `propext`/`Classical.choice`/`Quot.sound` | `.raven/smb/design-review/lean-prove.log` |
| Lean `#eval` executability | `mise exec -- lean .raven/smb/design-review/EvalTest.lean` (scratch copy with all 14 `vectors` `#eval` rows) | 0 | All 14 differential rows evaluate cleanly without extra imports or instances | `.raven/smb/design-review/lean-eval.log` |
| Raven Quint check | `mise exec -- .raven/raven quint check odin/smb/stream.qnt` | 0 | Parse and typecheck clean | `.raven/smb/design-review/quint-check.log` |
| Quint directed test + ITF | `mise exec -- quint test odin/smb/stream.qnt --backend=rust --out-itf='.raven/smb/design-review/itf-{test}.json'` | 0 | `recoveryTest` passed (`10000` test runs); exported 12-state ITF trace | `.raven/smb/design-review/quint-test.log` |
| Quint seeded simulation | `mise exec -- quint run odin/smb/stream.qnt --backend=rust --invariant=safe --max-samples=100 --n-traces=100 --max-steps=60 --seed=12345 --verbosity=1 --out-itf='.raven/smb/design-review/seeded-{seq}.itf.json'` | 0 | 100/100 traces, 0 violations; covers `init` (100), `process` (1225), `flush` (1199: 193 dirty `Ok`, 219 `Short_Output`, 787 clean `Ok`), `reset` (1170), `bad` (1194), `short` (1212), `max_hops=4` | `.raven/smb/design-review/quint-run.log` |
| Quint exhaustive TLC check | `mise exec -- .raven/raven quint verify odin/smb/stream.qnt --backend tlc --invariant safe` | 0 | Exhaustive BFS: 1,297 states generated, 81 distinct states, depth 4, 0 violations | `.raven/smb/design-review/quint-tlc.log` |
| Workflow oracle/verify tests | `mise exec -- python -B .riela/workflows/smb-shift/{test_oracle,test_verify}.py` | 0 | Both workflow harness test suites pass | `.raven/smb/design-review/test-{oracle,verify}.log` |

Hygiene checks:
- `git status -s`: only `odin/smb/` is untracked; `_apalache-out` and `.raven` resolve inside configured build storage; no workflow, fixture, or Git state modified.
- Hardcoded disk/checkout path scan across `odin/smb/`: none found.

---

## Specification Review (`odin/smb/design.md`)

1. **Package boundary, licensing, and ownership**:
   - Single headless `odin/smb` package using only Odin `base`/`core` math and memory, with private FFT and framing helpers; `consumer/` and `replay/` import `smb` externally. Satisfies `odin-package-design` and `verify.py`'s `deps.py odin/smb/consumer --require odin/smb --forbid vendor/raven` check.
   - Preserves the complete verbatim Stephan M. Bernsee copyright and Wide Open License notice and source path from `crates/pitch/src/smb.rs`.
   - Caller owns the `Shifter` handle and one contiguous `work: []f32` buffer sized by `required(c)` (`5N + H + 6B <= 73734` floats = 294,936 bytes, with surplus ignored for writes and reserved against aliasing). Lifecycle (`init` -> live -> `deinit`, idempotent `deinit` including `nil`, zero allocation/locks/IO/callbacks in hot paths) matches `odin/pitch` and `odin/rt` conventions.

2. **Public API, validation order, and atomic errors**:
   - The 9 public procedures (`required`, `init`, `latency`, `snapshot`, `process`, `pending`, `flush`, `reset`, `deinit`) cover all functional requirements from `smb.rs` plus checked lengths, finite drain, and snapshots without copying Rust's `Vec` ownership or silent `zip` truncation.
   - Strict four-step validation order (`Inactive`/`Already_Live` -> `Frame_Range`/`Not_Power_Of_Two`/`Bad_Osamp`/`Bad_Shift`/`Bad_Rate` -> `Bad_Slice`/`Overflow`/`Short_Storage`/`Length`/`Short_Output` -> `Overlap` -> `Nonfinite`/`Sample_Range` first-error-wins) resolves every multi-fault tie unambiguously and guarantees byte-identical state, work, and output buffers on every error.
   - Explicit parameter domains (`N` power of two in `2..=8192`, `1 <= D <= N` dividing `N`, finite `shift` in `[0.125, 8]`, finite `sample_rate` in `[1, 768000]`, normalized finite input in `[-1, 1]`) strictly bound all derived arithmetic (`candidate <= 32768`, `|tmp| < 26000` before phase reduction, `freq_per_bin >= 1/8192`, `(N/2)*D in 1..=33554432`, ample `f32` magnitude-squared headroom) without silently clamping or altering valid audio or fixture inputs (`|stimulus| <= 0.5`).

3. **Tick semantics and finite drain**:
   - Verified directly against `crates/pitch/src/smb.rs`: emitting `output[p]` before advancing and triggering `process_frame()` when `p` reaches `H` matches `smb.rs`'s `rover = L + p`, `input[rover] = sample`, `*out = output[rover - L]`, and `if rover >= frame { rover = L; process_frame() }`.
   - Verified drain formula from first principles: for any dirty stream of real length `T > 0` with `T = q*H + p` (`0 <= p < H`), `P = (0 if p == 0 else H - p)` aligns `T + P` to a hop boundary, `E = T + P + L` is the exact last hop-aligned frame end whose analysis window `[E - N, E)` contains `T - 1` (while `[E + H - N, E + H)` starts at or past `T`), and its synthesis support exits in `[E, E + N)`. Feeding `pending = P + L + N <= 16383` positive zeros through the same tick emits all residual overlap-add audio (with trailing silent frames contributing `0` to `accum`), ends cleanly on slot `0`, reports actual frames including silent ones, and resets all work arrays so back-to-back streams start identically to a fresh `init`.

4. **Numerical parity with `crates/pitch/src/smb.rs`**:
   - Verified statement-by-statement against `smb.rs` lines 124-228: periodic Hann window in `f64` narrowed to `f32`, unnormalized radix-2 FFT (forward `-1`, inverse `+1`, bit-reversal pair swap for `i < j`, lane-outer / base-inner butterfly stages with `f32` twiddle recurrence from `f32(pi/span)`), `f32` `sqrt` doubled in `f64`/narrowed, `f32` `atan2(imag, real)`, `f64` phase reduction with `i64` truncation toward zero and odd-quotient step away from zero, `f32`/`f64` bin-width scaling, ascending bin remap with `f32(k * shift)` truncation and last-contributor frequency overwrite, unwrapped `sum_phase`, upper FFT zeroing `[N+2, 2N)`, `f64` OLA accumulation narrowed to `f32`, and overlap-safe forward slides of `accum[H..H+N]` and `input[H..N]` keeping `accum[N..2N]` zero.

5. **Consumer handoff, tests, and controls**:
   - `consumer/` specification matches `verify.py` and `oracle.py` exactly: 44,100-byte `input.f32`, `c1 (1.5, 1024, 4)` and `c2 (0.75, 2048, 8)` at 44,100 Hz, four groups (`single`, `uniform` 256, `uneven` repeating `1, 17, 513, 3, 1024`, `reset` after 777-sample dirtying), 8 separate `<case>-<group>.f32` outputs without appended flush tail, allocation verification, and exact stdout marker `SMB_CONSUMER_OK samples=11025 fixtures=2 allocations=0`.
   - `controls.py` plan covers Lean `#eval` differential comparison against production helpers/API and the three required isolated mutations (phase/bin decision, tick boundary, intermediate replay observation) with clean pass / intended failure / restored pass.

---

## Proof & Model Review

### `odin/smb/proofs/Shifter.lean`
- **Coverage**: Proves the core streaming, drain, and indexing invariants over arbitrary `Nat` parameters: `fifo` (slot-to-rover correspondence, bounds, hop trigger equivalence, 1-step conservation), `accounting` (multi-sample conservation and slot bound), `partition` (chunking invariance), `finishHop`, `drain` (`tailCount < 16384`, exact hop-multiple alignment, full `N`-sample exit), `lastWindow` (`t <= e < t + n <= e + h`, `t + tailCount = e + n`), `retry`, `drained`, `remap`, `dropHigh`, `butterflyBounds` (non-aliasing and `< 2*n`), `reverseStep`, `pairBounds`, `slide`, and `vectors` (14 executable differential rows covering boundaries, rejection, maxima, and both remap outcomes).
- **Soundness and honesty**: Zero `sorry`, only standard Lean axioms. `design.md` accurately states the preconditions for applying `lastWindow` to positive dirty streams and keeps pointer provenance, IEEE-754 rounding, and compiled code outside theorem claims.

### `odin/smb/stream.qnt`
- **Model & invariant**: Fixes `N = 8, D = 2` (`H = 4, L = 4`, `shift = 1`, `rate = 44100`) and models `init`, `process(k)` (`{0, 1, 3, 4, 5, 10}`), `flush(cap)` (`{0, 11, 12, 13, 14, 15, 16}`), `reset`, `bad` (`Nonfinite`), and `shortBlock` (`Length`), plus directed `recoveryTest`. The `safe` invariant independently checks `tailSize`, slot/dirty invariants, buffer bounds, exact error preservation (`unchanged`), and `prior + written == 4 * hops + slot`.
- **Verification**: Passes `raven quint check`, directed `quint test` (`recoveryTest`), 100 seeded Rust-simulator traces (`depth 60`, `seed 12345`), and exhaustive TLC BFS (81 distinct states, 0 violations).

---

## Non-Blocking Implementation & Test Notes

No blocking issues were found. Keep these concrete details in mind during `implement` and `test` (note that `design.md`, `proofs/Shifter.lean`, and `stream.qnt` are immutable after the prove gate):

1. **Exact replay stdout marker for `verify.py`**: `verify.py` invokes `.raven/raven quint test odin/smb/stream.qnt safe 100 60 12345` with `RAVEN_RUNNER=odin/smb/replay` and matches `^Replayed 100 traces$` (full line). Ensure `odin/smb/replay` prints `Replayed <count> traces` on its own line (without trailing text) so `verify.py`'s regex matches cleanly.
2. **Signed zero on silent replay output**: During `replay/` checks of `stream.qnt` (all-zero valid inputs), `0.0 * cos(phase)` / `0.0 * sin(phase)` can produce IEEE-754 `-0.0`. Verify the emitted silent prefix numerically (`sample == 0.0` and finite) rather than requiring bitwise `+0.0`, while verifying suffix canaries and error-path output/work preservation bitwise.
3. **Overflow-safe slice and handle span checks in Odin**: Check `len(s) < 0` before any conversion, `len(s) > 0 && (raw_data(s) == nil || uintptr(raw_data(s)) % align_of(f32) != 0)` for `Bad_Slice`, `len(s) > max(int) / size_of(f32)` before multiplying by `size_of(f32)`, and `uintptr(raw_data(s)) > max(uintptr) - byte_len` before adding `byte_len` for `Overflow`. Treat `len == 0` spans as non-overlapping even when aliasing pointers, and always compare against the *full* `work` slice bound at `init` and the *full* IO slices.
4. **Two's-complement odd-quotient adjustment & exact rounding order**: Preserve `if qpd >= 0 { qpd += qpd & 1 } else { qpd -= qpd & 1 }` in `i64` (in Odin two's complement, `(-1) & 1 == 1`, moving negative odd quotients one unit away from zero to `-2`), and keep the exact `f64`/`f32` narrowing points in both `-o:none` and `-o:speed` builds.
5. **Isolated control mutations**: Ensure `controls.py` runs all three mutations (phase/bin decision, tick boundary, corrupted replay trace) strictly inside the fresh directory passed on the command line so the workspace contract files and `odin/smb` sources are never modified during `verify.py`'s `unchanged(...)` snapshot check.
