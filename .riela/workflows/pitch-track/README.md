# Streaming pitch detection

Read AGENTS.md, Odin coding and package design skills, Raven Lean and Quint
skills, and the archived Rust implementation and every relevant test under
$(raven home)/port-reference/crates/pitch. The pinned source is
fd3d57a20411a9884e01310d8dfc867d1c63ee2f. Use git show if necessary.
Work exclusively in odin/pitch. No workflow, submodule or RT edits, commits,
pushes, new dependencies, or unverified performance claims. Target Odin
dev-2026-12. Use Raven home for evidence, binaries and generated traces.
Use a private temporary directory under the hashed checkout build root.
If a worker sandbox blocks a command, record it and continue source work.
The command step independently runs the real checks and writes $(raven home)/pitch-check.log.

Port the full DYWA tracker with Odin ownership and caller-controlled storage,
bounded no-allocation analysis, arbitrary streaming blocks, overlap, reset,
confidence and octave correction. Account explicitly for every output when
one push crosses multiple hops. Include invalid configuration, finite samples,
empty blocks, silence, changing signals, overflow and teardown. Keep FFT
effects in a separate later package. Preserve numerical behavior validated
by tests and improve the interface where justified. No Rust at runtime.

Required deliverables under odin/pitch:
* design.md with traceability to the archived code and tests, ownership,
  arithmetic bounds, numerical contract, stream invariant, fixture plan.
* Tracker.lean proving meaningful framing, hop, reset and index properties.
  tracker.qnt with the stream state machine, invariant safe, named examples
  ending Test and explicit wrap, overlap and reset coverage.
* Production package and tracked Odin tests, including no allocation under
  repeated calls, complete fixture parity and chunking invariance.
* check.py must exit nonzero on any missing result, mismatched or stale
  evidence, skip, timeout, crash or unexpected failure. Compare all 15
  pitches for both window sizes from the pinned original fixtures collectively
  (classify zero exactly and enforce relative error <= 1e-9 on voiced frames).
  Verify stimulus FNV and all frame offsets. Replay generated Quint ITF
  against actual Odin, check every step and reject targeted corrupted
  traces. Require pristine, precise mutation failure and restored baseline.
  Include measured release timings, allocator counts and all diagnostics.
  Only print PITCH_VERIFIED fixtures=15 replay=ok controls=ok after success.
* implementation.md and tests.md. Read the previous review and check log
  on every retry. No hardcoded checkout or disk paths.

Preserve the full Antoine Schmitt copyright and permission notice from src/dywa.rs
in the derived source. Do not bring in a copyleft dependency.
