# Streaming SMB pitch shifter: independent final review

Scope: `odin/smb/smb.odin`, `odin/smb/smb_test.odin`, `odin/smb/consumer/main.odin`, `odin/smb/replay/main.odin`, `odin/smb/controls.py`, `odin/smb/bench/main.odin`, `odin/smb/implementation.md`, `odin/smb/tests.md`, and fresh verification evidence in `.raven/smb-shift-verify.log` and `.raven/smb-shift.sr2_qu8v/`, reviewed against `.riela/workflows/smb-shift/README.md`, `.riela/workflows/smb-shift/{verify,oracle}.py`, `odin/smb/design.md`, `odin/smb/design-review.md`, `odin/smb/proofs/Shifter.lean`, `odin/smb/stream.qnt`, `AGENTS.md`, and the pinned reference `fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/pitch/src/smb.rs`.

## Verdict: APPROVED (`approved: true`)

All five blocking defects from the previous review round have been resolved without modifying the stamped contract (`design.md`, `proofs/Shifter.lean`, `stream.qnt`). Independent inspection of the full `odin/smb/` tree, fresh verification log (timestamp `2026-12-18 17:31:28`, strictly after the last file edit at `17:23:57`), control sub-logs, fixture binaries, and malformed-trace probes confirms every design, proof, model, parity, isolation, and executable-control requirement is met with no blocking findings remaining.

---

## Resolution of Prior Blocking Findings

1. **Replay `pending`, `latency`, error work-buffer preservation, and `init` cleanup (`odin/smb/replay/main.odin`) — Resolved**
   - `compare_state` (lines 334–351) now calls `smb.latency(&st.sh)` (requiring `(4, .Ok)`) and `smb.pending(&st.sh)` (requiring `(expected_pending, .Ok)` with `0` clean, `12` dirty at slot 0, else `16 - slot`) on `init` (step 0) and every subsequent step, recording mismatches via `q.check_field`.
   - `State` preallocates `work_before` alongside `work` in `apply_init`, snapshots `st.work` before `process`, `flush`, `bad`, and `short`, and enforces `bits_eq(st.work_before, st.work)` whenever `status != .Ok`.
   - `cleanup_state` (lines 190–207) frees `work`, `work_before`, `in_buf`, and `out_buf` unconditionally when non-nil, including on a failed `smb.init`.
2. **Drain oracle silence/last-sample coverage and alias/max-frame assertions (`odin/smb/smb_test.odin`) — Resolved**
   - `flush_drain` (lines 531–591) now exercises tone, noise, impulse (including an impulse at the final real sample `total - 1` for every residual position `0 ..< 16`), and silence (`sigs[3]`), verifying bitwise match against explicit zero extension and asserting `v == 0 && is_finite_f32(v)` for every sample of the extra silent hop `ext_out`.
   - Added `Overlap` checks for surplus tail `work[need:]` in `process` and `flush`, flush output overlapping `&sh`, reverse partial overlap (`buf[4:12]` vs `buf[:8]`), and `all_finite` over the `N=8192` output in `extremes_and_two_instances`, plus three additional tests (`max_frame_flush_at_pending_bound`, `first_invalid_reverse_order`, `partition_h1_and_l0_corners`) bringing the tracked suite to 32 tests (matching `tests.md` 1-to-1).
3. **Production/proof helper wiring in `fft_transform` (`odin/smb/smb.odin`) — Resolved**
   - `fft_transform` (lines 367–381) now computes bit reversal using `append_bit` (`rev = append_bit(rev, x); x >>= 1; j = 2 * rev`) and swaps `pair_at(i / 2)` with `pair_at(j / 2)` when `i < j`, matching `smb.rs` exactly and keeping `append_bit` live in production.
   - Butterfly indexing (line 397) now calls `butterfly_indices((i - j) / 2, le2 / 2, j / 2)` so every production call satisfies `Shifter.lean`'s `butterflyBounds` premises (`base + 2*span <= frame` and `lane < span`).
4. **Executed benchmark and control hardening (`odin/smb/controls.py`) — Resolved**
   - `controls.py` builds and runs the staged `bench` package with `-vet -o:speed` into the fresh evidence directory (`bench-build.log`, `bench-speed.log`), requiring exit 0, no crash markers, and all three formatted lines (`c1_1024_4`, `c2_2048_8`, `small_256_1`).
   - `clean-speed` now runs `require_vec_match(lean_rows, clean_speed_text, "clean-speed")`.
   - Both suite mutations (`mutant-bin` and `mutant-stream`) now require `Finished [1-9]\d* tests? in .*[1-9]\d* tests? failed\.` alongside no crash markers and specific expected failure text.
   - `DRIVER_SRC` line 213 now formats `d2` instead of hardcoding `5`.
5. **Report hygiene (`odin/smb/implementation.md`, `odin/smb/tests.md`) — Resolved**
   - Zero hardcoded checkout paths, `/tmp` references, or stale test counts (`27/27`, `28 tests`, `29/29`) remain in `odin/smb/` outside historical review notes.
   - Both reports accurately describe the current implementation, all 32 tracked tests in exact order, replay checks, staged benchmark execution, and verifier-owned evidence under configured Raven home.

---

## Independent Verification Summary

| Check | Fresh Evidence & Independent Cross-Check | Result |
|---|---|---|
| Scope, Git & contract stamp | `git status --short`: only `?? odin/smb/`; `git diff --stat`: empty; `.raven/smb-shift-contract.json` SHA-256 matches `design.md`, `proofs/Shifter.lean`, `stream.qnt` byte-for-byte | Pass |
| Bernsee WOL notice & numerics | Verbatim match of `smb.rs` L6–14 in `smb.odin` L6–14; statement-by-statement check of Hann window, radix-2 FFT, phase reduction, bin remap, unwrapped phase, OLA, and overlap-safe slides | Pass |
| Package boundaries & API surface | `smb.odin` imports only `core:math`; public exports restricted to `MAX_FRAME_LENGTH`, `Config`, `Status`, `State`, `Shifter`, and the 9 designed procedures; `deps.py` clean on `odin/smb`, `odin/smb/consumer`, and `odin/smb/bench` | Pass |
| Lean proof & Quint check | `.raven/smb-shift-verify.log`: `Shifter.lean` (`54` declarations, `37` theorems, standard axioms only), `stream.qnt` check exit `0` | Pass |
| Unit tests (`-o:none` & `-o:speed`) | `.raven/smb-shift-verify.log`: `32/32` tests pass in both modes with `-vet`, seed `12345`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (`12.46s` none, `652.98ms` speed) | Pass |
| Consumer parity & bit-identity | `.raven/smb-shift-verify.log`: `SMB_CONSUMER_OK samples=11025 fixtures=2 allocations=0` in both modes; all 8 outputs `peak LSB 1` (`<= 3`); independent SHA-256 check confirms all 8 files per case (`c1`, `c2`) are 44,100 bytes and bit-identical across all 4 groupings and both `-o:none`/`-o:speed` | Pass |
| 100-trace Quint replay & malformed probes | `.raven/smb-shift-verify.log`: `Replayed 100 traces` exit `0` (100 traces verified in `.raven/traces.5693234480`); independent probes of `.raven/smb-shift.sr2_qu8v/controls/replay-bin` (under `.raven/smb-review-probes/`) rejected missing file (`READ`), truncated JSON (`PARSE`), missing field (`DECODE`), extra field (`DECODE`), out-of-domain action `n` (`DECODE`), and reordered init (`ACTION_REJECTED`) with exit `1`, while passing clean trace with exit `0` | Pass |
| Executable controls & benchmark | `.raven/smb-shift-verify.log`: `SMB_CONTROLS_OK` exit `0`; sub-logs in `.raven/smb-shift.sr2_qu8v/controls/` verified: 14 Lean `#eval` rows matched in both `-o:none` (`33/33`) and `-o:speed` (`33/33`), `bench-speed.log` exit `0` with all 3 cases (`c1_1024_4` median `5.068ms`, `c2_2048_8` `58.523ms`, `small_256_1` `0.991ms`), `mutant-bin` (`4/33` failed cleanly on `destination_bin`/`vectors`), `mutant-stream` (`10/33` failed cleanly including `flush_drain`, `vectors`, `model_replay_accounting`), `replay-corrupt` (`exit 1`, `step 2`, `STATE_MISMATCH`, `field slot: expected 1 actual 0`), and all restored baselines passing | Pass |
| Workflow oracle self-test | `.raven/smb-shift-verify.log`: `test_oracle.py` 2/2 tests `OK`, exit `0` | Pass |

## Non-Blocking Notes

- As noted previously, adding 1–2 untimed warmup iterations in `odin/smb/bench/main.odin` and explicitly calibrating `context.temp_allocator` alongside `context.allocator` in `odin/smb/consumer/main.odin` would further tighten diagnostics, but neither affects correctness, parity, or verification gates.
