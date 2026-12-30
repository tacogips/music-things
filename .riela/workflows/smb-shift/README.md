# Streaming audio pitch shifter

Use AGENTS.md, odin-coding, odin-package-design, raven-lean and raven-quint.
Start at 4f8cb7b. Inspect fd3d57a20411a9884e01310d8dfc867d1c63ee2f
crates/pitch/src/smb.rs, tests/smb_{parity,no_alloc}.rs, tests/common,
tools/pitch-harness/smb and impl-plans/completed/behringer-oss-ports-17a-pitch-smb.md.
The crate is also staged under $(raven home)/port-reference. Read odin/pitch and
odin/rt designs for ownership conventions. Only write under odin/smb.
Use the configured hashed build root and Raven home for scratch and evidence.
Never change workflows, fixtures, dependencies or Git state. No network.
Preserve Stephan Bernsee's complete copyright and Wide Open License notice
from smb.rs in source copies. No additional libraries. No UI or Rust FFI.

Provide a real, independent Odin SMB pitch shifter, preserving all useful
functionality. Specify bounded caller storage, errors, supported parameters,
checked input and output lengths, overlap/alias policy and exact latency.
Handle varying input sizes, zero-length calls, hop crossings, state reset,
drain/flush including residual samples, and back-to-back streams. Document
the behavior after flush. Keep realtime processing free of allocation,
locking and IO. Exercise maximum frame size, malformed inputs and nonfinite
values without panicking. Keep code testable independently of the RT engine.
Avoid copying Rust abstractions or silently clipping mismatches.

Read verify.py, oracle.py and the prompts before designing. Prove the real
streaming, bounds and indexing decisions in proofs/Shifter.lean with
differential vectors checked against production. Keep numerical accuracy
claims separate. In stream.qnt model hop transitions, wrap, reset, draining,
bad input and recovery. Invariant safe. Implement replay/ comparing actions,
state and effects against production on every step of all 100 traces.
Exercise directed edge cases. Provide independent Odin tests with allocation
instrumentation for real process, reset and drain paths. Benchmark without
claiming speedups absent comparison. Include public example and handoff.

consumer/ takes a fresh directory argument. Read input.f32 from it, exactly
11025 little-endian f32 values already quantized per the original stimulus.
Use the actual production API, no access to expected data. At 44100 Hz render
c1 (shift 1.5, frame 1024, osamp 4) and c2 (0.75, 2048, 8). For each case
write <case>-<group>.f32 containing exactly 11025 little-endian f32 outputs
without appended tail. Groups: single (one block), uniform (256), uneven
(repeating unequal blocks including 1, odd, and multi-hop) and reset (dirty
the state then reset and process). Verify no process allocations, successful
status and output length in each path. Print exactly
SMB_CONSUMER_OK samples=11025 fixtures=2 allocations=0
once on success. The independent verifier checks original Git fixtures,
peak error <= 3 LSB after truncation, no saturation or nonfinite samples,
and bit-identical output across all groupings. Test flush separately.

controls.py receives one fresh directory. Run isolated mutations targeting
a phase/bin decision, a streaming transition and corrupted replay evidence.
Require clean pass, specific intended failure and restored pass. Never count
compile errors, missing files, crashes, timeouts or baseline failures. Print
SMB_CONTROLS_OK once on success. Review the real output from all checks,
including both build modes. Never substitute a canned result.
