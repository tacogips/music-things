# Implementation notes: streaming SMB pitch shifter

Implemented from the approved `design.md` / `design-review.md` under
`.riela/workflows/smb-shift/README.md`, against pinned reference
`fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch/src/smb.rs`.
All execution results are owned by the separate Riela verify step;
no check is claimed from this editing pass, and evidence lives under
the configured Raven home (no non-isolated scratch paths are cited).

## Deliverables

| File | Contents |
| --- | --- |
| `smb.odin` | Production package: lifecycle, tick streaming, exact reference FFT/phase-vocoder numerics, finite drain. Imports only `core:math`. Complete Stephan Bernsee copyright/Wide Open License notice preserved at the top. |
| `smb_test.odin` | Tracked Odin tests (see `tests.md`). |
| `consumer/main.odin` | Public consumer: fresh-directory `input.f32` in, eight `<case>-<group>.f32` out, allocation-counted, exact success marker. |
| `replay/main.odin` | Quint ITF replay runner for `stream.qnt` (N=8,D=2) against production, printing `Replayed <count> traces`. |
| `controls.py` | Isolated Lean-vector differential, clean runs in both build modes, staged bench execution, phase/bin and streaming mutations, corrupted-replay control; prints `SMB_CONTROLS_OK` once. |
| `bench/main.odin` | Timing diagnostics (median/p99/max per case); executed by `controls.py` at `-vet -o:speed`; no speedup claim. |
| `design.md`, `design-review.md`, `proofs/Shifter.lean`, `stream.qnt` | Approved design artifacts, unmodified. |

## API as implemented

`required` / `init` / `latency` / `snapshot` / `process` / `pending` /
`flush` / `reset` / `deinit` exactly as designed, with statuses `Ok`,
`Inactive`, `Already_Live`, `Frame_Range`, `Not_Power_Of_Two`,
`Bad_Osamp`, `Bad_Shift`, `Bad_Rate`, `Bad_Slice`, `Overflow`,
`Short_Storage`, `Length`, `Short_Output`, `Overlap`, `Nonfinite`,
`Sample_Range`. Validation order follows the design: lifecycle, then
config, then slice validity, then size/length, then overlap, then the
first invalid sample. Every error returns zero counts and leaves the
handle, work and outputs byte-identical.

Work is one caller slice partitioned in order into input N, output H,
FFT 2N, accumulation 2N, and six B-length phase/magnitude/frequency
arrays (`5N+H+6B` elements, max 73734). Surplus storage is never
written. `deinit` is idempotent including nil and frees nothing.

`process` emits `output[p]` before advancing the slot and runs one
frame at each hop crossing, counting actual hops. `flush` feeds
exactly `pending` zeros through the same tick, writes only that
prefix, reports actual (including silent) hops, then resets; clean or
repeated flush is a zero no-op, a short buffer is retryable, and new
input after flush starts a fresh stream. Behavior after flush is
therefore identical to a fresh `init` with the same config.

## Numerical port decisions

Operation order and narrowings mirror `smb.rs` statement by statement
(design-review detail 4): periodic Hann in f64 narrowed to f32,
unnormalized radix-2 FFT (forward -1, inverse +1) with reference
bit-reversal/twiddle recurrence, doubled f32 magnitude, f32 atan2,
f64 phase reduction with the i64 odd-quotient adjustment
(`qpd += qpd & 1` / `qpd -= qpd & 1`, preserving two's-complement
behavior for negative odd quotients), ascending bin remap through
`destination_bin` with last-contributor frequency overwrite, unwrapped
summed phase including silent bins, f64 overlap-add narrowed to f32,
and forward overlap-safe accumulation/input slides via `source_slot`.
Bit reversal in `fft_transform` builds the reversed index with the
production `append_bit` helper (`rev = append_bit(rev, x); x >>= 1`,
`j = 2*rev`, swapping complex pairs `pair_at(k)`/`pair_at(j/2)` when
`k < rev`), and butterflies go through `butterfly_indices(base, span,
lane)` with `(i-j)/2` as base and `j/2` as lane, so every production
call satisfies the Lean `butterflyBounds` premises (`base + 2*span <=
frame`, `lane < span`) and the Lean `vectors` rows exercise the same
helpers the FFT uses. No fast-math transforms are applied by the
source; both `-o:none` and `-o:speed` are exercised by the verifier.

Slice checks are overflow-safe per design-review note 3: negative
lengths, nonempty nil/misaligned data (`Bad_Slice`), then element-count
and endpoint overflow (`Overflow`) before any multiplication, with
overlap compared against the handle size and the full bound work slice.
Empty spans never overlap.

## Replay and controls

`replay/` uses the quint-odin typed driver with hand-written decoders:
only `op` and `n` drive production calls; `prior`/`activeBefore` are
the real pre-state snapshot, and post-state slot/dirty/status/written/
hops plus `pending` and `latency` (4 for N=8,D=2; pending 0 clean, 12
dirty at slot 0, else `16-slot`) are compared every step, including
after `init`. Silent prefixes are checked numerically
(`sample == 0` and finite, accepting `-0.0` per design-review note 2)
while canary suffixes, all error-path outputs, and the work buffer on
every error step (`bad`, `short`, failed `flush`, and any
`status != .Ok`) are checked bitwise against a pre-call snapshot.
Buffers are freed unconditionally on cleanup, including after a
failed `init`.

`controls.py` stages a copy of the package under the fresh evidence
directory (plus a quint-odin symlink for the replay build), evaluates
all 14 Lean `vectors` rows via a scratch `#eval` copy, and compares
them against a staged test driver using production helpers and real
process/flush/snapshot calls in both `-o:none` and `-o:speed` clean
runs. It builds and runs the staged `bench` package with
`-vet -o:speed` into the evidence directory, requiring exit 0, no
crash markers, and exactly the three `bench name=... samples=...
iterations=... hops_per_iter=... median_ms=... p99_ms=... max_ms=...`
lines. It then runs the phase/bin mutation (`candidate <= n / 2` to
`<`), the streaming mutation (`h - p` to `h - p - 1` in hop padding),
and a corrupted intermediate replay observation, requiring for each
suite mutation the Odin runner's `Finished ... <n> tests failed.`
summary (never a compile error, crash or timeout) and a restored
pass. The workspace `smb.odin` hash is checked unchanged at the end.

## Verification status

This pass repairs the five findings of the independent final review
in `review.md`: replay `pending`/`latency` and error work-buffer
checks, the `flush_drain` silence/last-sample oracle and the
surplus/handle/reverse overlap and max-frame finiteness checks, the
`append_bit`/`butterfly_indices` production wiring in `fft_transform`,
the executed benchmark and hardened mutant/vector assertions in
`controls.py`, and report hygiene in this file and `tests.md`. No
executable check was run in this editing step; re-verification of
deps, both unit-test modes, both consumer modes, the 100-trace
replay, Lean, Quint and `controls.py` is pending the separate Riela
verify step, whose log under the configured Raven home supersedes
all earlier evidence. No result is claimed here.
