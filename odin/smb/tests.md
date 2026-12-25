# Tests: streaming SMB pitch shifter

All execution is pending the separate Riela verify step in this
round; no executable check was run in this editing step, so every
result below is a claim about test intent, not an observed pass.
The bin-collision check pins the exact remap sums (bins 4 and 5
remap to bin 2 at shift 0.5, and the bin-3 tone's Hann sidelobe
makes `ana_magn[4]` nonzero). This pass adds the review repairs:
the `flush_drain` oracle now includes silence, an impulse at the
final real sample for every residual position, and numeric silence
on the extra hop after `pending`; overlap checks cover the surplus
work tail, flush into the handle and surplus, and reverse partial
overlap; and the max-frame test asserts all outputs finite.
The separate Riela verify step owns all execution evidence for
the current tree.
The table below also includes `reset_after_error_recovers_fresh`,
`empty_span_and_cross_instance_edges`,
`pending_and_hops_exhaustive_sweep` and
`flush_retry_after_errors_matches_zero_extension`,
`max_frame_flush_at_pending_bound`, `first_invalid_reverse_order`
and `partition_h1_and_l0_corners`; all rows are pending the
separate Riela verify step for the current tree.

## Tracked Odin tests (`smb_test.odin`)

Run by the verifier as `odin test odin/smb -vet -o:none` and
`-o:speed` with `ODIN_TEST_RANDOM_SEED=12345` and
`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

| Test | Covers |
| --- | --- |
| `vectors` | Every Lean `vectors` row through real process/flush/snapshot calls (advance, rover at max frame, both flush outcomes, both tail maxima) plus the production `destination_bin`, `butterfly_indices`, `append_bit`, `source_slot` and `tail_count` helpers. |
| `invalid_config` | Frame range / power-of-two, osamp 0/negative/>N/non-divisor, shift and rate boundaries and nonfinite values, boundary-valid configs, exact max storage 73734, short/empty/nil/negative/huge/misaligned work slices. |
| `lifecycle` | Nil handle for every op, idempotent `deinit` including nil, double init, use after deinit, reinit after teardown. |
| `tick_and_latency` | Latencies 768/1792 and small cases, slot/hop progression, empty process as a no-op on clean and dirty streams, zero initial hop at L=0. |
| `errors_atomic` | Length mismatches both directions, exact/partial/reverse-partial/work/handle/surplus-tail overlaps and adjacent-span acceptance, late NaN/+Inf/-Inf, sample range, first-invalid-wins, forged nil/negative/huge slices, endpoints ±1, signed zero and subnormals, canary/state/work preservation, retry. |
| `flush_drain` | Clean/repeated flush, spec example (15 pending, 4 hops, short-buffer retry, flush-into-handle `Overlap`), flush into the surplus tail (`Overlap`, retry succeeds), zero-extension oracle for tone/noise/impulse/silence at every residual position (impulse also at the final real sample `total-1`) through the tail plus one extra silent hop asserted numerically zero and finite, back-to-back reuse after flush. |
| `partition_invariance` | Single vs 1-sample, 256-uniform and uneven (0/odd/multi-hop) partitions bit-identical for three configs; nonzero output energy. |
| `reset_and_reuse` | Dirty-then-reset snapshot/pending, used-work zeroing with surplus untouched, bitwise reproduction of a fresh stream. |
| `fft_matches_direct_dft` | Forward FFT vs independent f64 DFT at N=8/16/64, inverse roundtrip, bin-collision remap at shift 0.5 with exact expected accumulation (`syn_magn[1] == ana_magn[2]+ana_magn[3]`, `syn_magn[2] == ana_magn[4]+ana_magn[5]` from Hann sidelobes, last-contributor frequency overwrite). |
| `extremes_and_two_instances` | Minimum frames (D=1, D=N), maximum 8192 frame hop/pending counts with `all_finite(out)` asserted over the whole output, finite outputs, interleaved two-instance independence. |
| `no_allocation_and_caller_failure` | Counting failing allocator calibrated on both context allocators, zero calls across repeated process/reset/flush/errors and first use, caller allocation failure yielding `Short_Storage` then successful init. |
| `counterexample_boundaries_and_precedence` | One-ULP-outside shift/rate/sample boundaries (0.125, 8, 1 Hz, 768000 Hz, ±1), negative and signaling NaN payloads as `Nonfinite` (input buffers named `inp`; `in` is an Odin reserved word and was the parse failure in the latest verify log at the deps check); validation precedence where errors compete: `Already_Live` over bad config/short storage at init, config over storage size, `Short_Storage` over handle overlap at init, full-size handle-overlapping work as `Overlap` leaving the handle inactive, `Inactive` over `Bad_Slice`, `Length` over `Overlap`, `Overlap` over the nonfinite scan, `Short_Output` over `Overlap` at flush, sufficient overlapping flush output atomic, forged nil/huge flush slices as `Bad_Slice`/`Overflow`. |
| `ownership_preservation` | Caller input preserved bitwise on success and on error; surplus storage beyond `required` untouched through init/process/flush (canary); flush writes only the pending prefix (suffix canary intact); `deinit` writes nothing to caller storage; the same storage handed to a new shifter with a new config reproduces a fresh stream bitwise; a failed reinit attempt on a live shifter leaves its stream bitwise continuous. |
| `numerical_oracles` | FFT at N=256 vs an independent f64 direct DFT (relative tolerance); silence maps to numeric zero; DC, Nyquist-alternating and subnormal-scale inputs stay finite over 16384 samples; one second of sine stays finite with plausible RMS; shift 1.0 best-lag correlation > 0.75 against the input sine over all lags in [0, 2048); shift 2.0 dominant Goertzel energy at the doubled frequency (> 2x the original-frequency power, maximal among {0.5, 1, 1.5, 2, 3} x f0). |
| `model_replay_accounting` | 400-step seeded pseudo-random operation replay (process lengths 0-299, short/exact/oversized flush attempts, reset, empty process) for N=8/D=2 and N=64/D=4 against an independent slot/hop/pending model re-derived from the tick rules in the test file; snapshot, pending, latency, written and hops compared after every step; failed flushes checked atomic against a work clone, successful flush suffixes canary-checked. |
| `temp_allocator_calibration` | Explicit temp-allocator allocation counted by the shared counter (positive control); with both context allocators failing, repeated process/reset/flush/`Already_Live` init succeed with zero allocator calls. |
| `butterfly_flat_regression` | Regression for the last verify failure (`smb-shift-verify.log` exit 1 at the deps check): pins the flat `(a0,a1,b0,b1)` `butterfly_indices` signature against `pair_at(i) = (2i, 2i+1)` at stage boundaries, `destination_bin` over candidates -1..9 for N=8, and `tail_count` vs the independent `model_pending` oracle over an (N,H,slot,dirty) grid. The reserved-word `case` class from the same log is a compile-time regression only (consumer/bench builds under the verifier). |
| `fft_impulse_and_dc` | Analytic FFT oracles at N=16/128: unit impulse has flat unit magnitude in every bin; constant 0.25 has bin-0 magnitude N·0.25 and ~zero energy elsewhere. |
| `config_precedence_and_failed_init_preservation` | Multi-fault configs pin the validation-stage order (Frame_Range, then Not_Power_Of_Two, then Bad_Osamp, then Bad_Shift, then Bad_Rate) through `required`; every failed `init` (config, short storage, misaligned slice, handle overlap) leaves caller work byte-identical (canary clone) and the handle inactive, and a later good init on the same bytes succeeds and clears the used prefix. |
| `process_flush_edge_precedence` | Live nil/nil zero-length process is an Ok no-op; Bad_Slice precedes Length; misaligned process/flush outputs are Bad_Slice; forged endpoint-overflow slices (largest aligned address at or below `max(uintptr)`) are Overflow before any sample is touched; handle-as-input is Overlap; nil flush on a dirty stream is Short_Output while nil clean flush is Ok and work-overlapping clean flush is Overlap; after deinit every op except `deinit` is Inactive with zero counts. |
| `replay_quint_directed` | Directed replay of the Quint `recoveryTest` sequence (process 3, bad Nonfinite, short Length, process 10, flush 14/15, clean flush 0, process 4/0/1, reset) plus a flush-capacity sweep (0, 11–14 short and atomic against work clone and output canary, 16 exact-by-prefix with suffix canary) at N=8/D=2, checking slot/dirty/pending/latency after every step against expectations written out from the tick rules. |
| `allocation_failure_all_paths` | With both context allocators failing and counting, init, Already_Live reinit, process Ok/Overlap/Length/Nonfinite/Bad_Slice, flush Short_Output/Overlap/Ok, reset, all queries on a zero handle (Inactive), deinit, reinit, and nil deinit all succeed with their specified statuses and zero allocator calls. |
| `numerical_analytic_oracles` | Hand-computed N=2/N=4 DFT spectra; bin-centered cosine energy only in bins k/N−k at magnitude N·amp/2; Parseval identity for the unnormalized FFT at N=64; shift 0.5 dominant Goertzel energy at the halved frequency; boundary shift/rate pairs (0.125 at 768000 Hz, 8 at 1 Hz) over 16384 samples stay finite, bounded, and nonzero in the tail. |
| `helper_grids` | `destination_bin` over every candidate for N ∈ {2,4,16,64,8192}; `pair_at`, `append_bit`, and `source_slot` over dense grids against their defining formulas; `butterfly_indices` over stage grids under the Lean bounds premise, including the `< 2N` index bound. |
| `required_formula_and_endpoint_regression` | Regression for the last verify failures: `required` pinned by deriving `5N+H+6B` at every osamp divisor for N ∈ {2,8,64,1024,8192} (max 73734 at N=8192/osamp 1, 65543 at osamp 8192) instead of one hand constant, and endpoint-overflow (`Overflow`, atomic state and input) on the process output slice, complementing the input/flush-output positions in `process_flush_edge_precedence`. |
| `reset_after_error_recovers_fresh` | Error-then-reset recovery: after dirtying the stream, each of late-NaN `Nonfinite`, `1.5` `Sample_Range`, length-mismatch `Length` and 1-sample `Short_Output` flush is attempted, then `reset` must leave a clean snapshot with zero pending and the following 512-sample render must be bitwise identical to a fresh shifter; repeated for all four kinds on one shifter, plus the same reset/process/short-flush recovery under both failing caller allocators with zero counted calls. Complements `errors_atomic` (retry on the same stream) and `reset_and_reuse` (reset with no intervening error). |
| `empty_span_and_cross_instance_edges` | Forged empty-slice counterexamples: empty slices at a misaligned address and at the handle address are Ok no-ops for `process` (empty spans never overlap and never `Bad_Slice`), while an empty misaligned flush output is `Short_Output` on a dirty stream and Ok on a clean one; negative-length process-output and flush-output slices are `Bad_Slice` (flush before `Short_Output`) with state unchanged, complementing the negative-input case in `errors_atomic`; live `required`/`latency`/`snapshot`/`pending` queries succeed with zero allocator calls under both failing caller allocators; and resetting/flushing one interleaved instance leaves a second instance's snapshot, pending and post-reset stream bitwise intact. |
| `pending_and_hops_exhaustive_sweep` | Exhaustive per-sample accounting (complementing the sampled steps of `model_replay_accounting`): for N=64/D=4, N=16/D=16 (H=1, L=15) and N=16/D=1 (H=16, L=0), after every 1-sample `process` through three full hop cycles, slot (`total mod H`), dirty, per-call hops (1 exactly at slot wrap) and pending (`L+N` plus `H-slot` when slot ≠ 0, re-derived in the test from the tick rules, never via `tail_count`) are checked, plus clean latency/pending/snapshot at start; a second phase checks multi-sample block hops (`(slot+n)/H`) for block sizes 0, 1, 5, 16, 17, 33, 64, 3. |
| `flush_retry_after_errors_matches_zero_extension` | Flush-error retry chain at N=64/D=4 after 37 samples (slot 5, pending 123): a sufficient work-overlapping flush (`Overlap`), a one-short flush and a nil flush (`Short_Output`) each return zero counts and leave snapshot, pending, work bytes and the output canary bitwise unchanged; the retried sufficient flush then succeeds with hops `(slot+pending)/H = 8`, writes only the pending prefix (suffix canary intact), ends clean, matches a fresh twin's explicit zero-extension tail and prefix outputs bitwise, is followed by an Ok zero repeated clean flush, and the post-flush stream reproduces a fresh stream bitwise. |
| `max_frame_flush_at_pending_bound` | Max-frame drain at the design pending bound (N=8192, D=1, L=0): one real sample gives slot 1 and pending 16383; a one-short flush is `Short_Output` with zero counts and bitwise-unchanged state/work/output canary, the exact flush reports 2 hops, writes only the pending prefix (suffix canary intact), is finite throughout, ends clean with pending 0, and a repeated clean flush is an Ok zero no-op; a 9000-sample tone twin (slot 808, pending 15576, 2 hops) matches explicit zero extension bitwise. |
| `first_invalid_reverse_order` | Reverse first-invalid ordering (complementing the range-before-NaN case in `errors_atomic`): Nonfinite-before-range pairs at indices (1,4), (0,2) and (3,5) report `Nonfinite`, range-before-Nonfinite pairs at (1,3) and (2,6) report `Sample_Range`; every failed call returns zero counts and leaves snapshot, work bytes and the output canary bitwise unchanged on a primed dirty stream. |
| `partition_h1_and_l0_corners` | Partition invariance at the hop corners absent from `partition_invariance`: H=1 (N=32/D=32 and N=64/D=64) and L=0 (N=16/D=1) renderings of one tone in single-block, 1-sample, uniform-256 and uneven partitions are bitwise identical, with nonzero output energy past the frame size. |

Reproducible run (executed by the separate verify step, results pending
in this editing step): `odin test odin/smb -vet -o:none` and
`odin test odin/smb -vet -o:speed`, each with
`ODIN_TEST_RANDOM_SEED=12345` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
The replay and controls evidence is produced by `replay/` (all 100
Quint traces) and `controls.py` under the verifier's fresh evidence
directory; no trace, binary or log is written into the package tree.

Results for the current tree remain pending the separate Riela
verify step; no earlier log is cited as evidence here.

## External checks (verifier-owned)

- `consumer/`: 11025-sample renders c1/c2 × single/uniform/uneven/
  reset, 11025 outputs each, zero process allocations, exact marker,
  compared by the independent oracle (≤3 LSB peak, finite,
  unsaturated, bit-identical across groupings).
- `replay/`: all 100 seeded Quint traces (depth 60, seed 12345)
  compared step by step against production pre/post state, status,
  written, hops, pending and latency, with canary checks and
  bitwise work-buffer preservation on error steps.
- `controls.py`: Lean `#eval` differential rows vs the production
  driver in each planned build mode (`-o:none`; also `-o:speed` with
  `ODIN_CHECK_RELEASE=1`), phase/bin and streaming mutations
  (each requiring the runner's failed-tests summary) plus corrupted
  replay evidence, each with precise failure and restored pass,
  all isolated under the fresh evidence directory.
- `bench/`: with `ODIN_CHECK_RELEASE=1` only, built and run by
  `controls.py` from the staged copy
  with `-vet -o:speed` into the evidence directory; median/p99/max
  batch timings per config (diagnostics only, no speedup claim).
