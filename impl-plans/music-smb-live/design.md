# Routine SMB verification

Add `test:smb` to root `test`. Give it the existing `build:port-raven`
dependency and one foreground command, `.raven/raven builds run -- python -B
scripts/test_smb.py`. Preserve `builds:prepare`, `build:port-raven`, and the
approved bridge, CLI links, submodule, and `verify:rt-core` integration.
Raven owns the private run and cleanup. The outer Riela command gate owns
interruption and captures the complete task log and terminal status, including
prerequisite failures. SMB evidence starts after prerequisites succeed.
Run routing and rejection tests once before proof with private scratch. Failure propagates.

## Fresh admission

- Reuse the existing foreground verifier's proof and implementation bodies as
  two synchronous phases in one Python invocation. Stop on a failed command,
  false phase result, missing evidence, or processing error. Keep the 5,400s
  command timeout and existing nested control timeouts. Use the existing runner
  for command results and timeout output, and direct calls for phase results.
- Before proof, snapshot the verifier's HEAD input trees, Lean and Quint helper
  trees and their linked targets, the routing test, and this reviewed
  `impl-plans/music-smb-live/design.md`. Record path inventory, inode, ctime
  and content hashes, including the three package contract hashes for
  `odin/smb/design.md`, `proofs/Shifter.lean` and `stream.qnt`.
  Skip only the existing metadata/output exclusions and exact generated
  `cli/raven-boot` and concurrent `odin/pitch/pitch.odin` in routine mode.
- Run Raven Lean prove on the exact pristine source, require the unique
  positive theorem axiom-audit marker, then run Raven Quint check on the
  pristine model. Compare the full original snapshot, including this design,
  and contract at the verifier boundary before implementation and after checks.
- Keep the nonroutine Riela `--prove` and verify entry points at HEAD semantics,
  including preparation, proof stamp publication and validation, proof rerun
  on verify, retained evidence, JSON result and its existing retry routing.
  The routine uses fresh proof evidence and leaves the Riela stamp alone.

## Checks and evidence
- Keep handoff and dependency checks, seeded memory-checked `-vet` Odin tests
  and consumer runs in both optimization modes, exact markers, oracle
  self-tests, and all pristine, precise rejection and restored mutation checks.
  Use `oracle.prepare` for the quantized stimulus and `oracle.compare` to read
  the committed `c1` and `c2` Rust renders at the pinned revision and independently
  check Odin output with the existing sample limits and exact chunk parity.
- Keep the 100-trace Raven replay check. In routine mode use the pinned CLI's
  equivalent commands through the existing verifier runner so outputs stay in
  the private run. Generate with pinned Quint Rust, invariant `safe`, 100
  samples and traces, depth 60, seed 12345 and verbosity 1. Require 100 fresh
  regular non-symlink ITFs, build the real Odin runner once with the existing
  flags, replay those paths once in sorted order and require the unique
  full-line `Replayed 100 traces` marker. Keep the nonroutine Raven invocation.
- Put routine binaries, fixtures, trace sets, state, command logs and tool
  scratch under the supplied `RAVEN_RUN_DIR`, including private `TMPDIR` and
  Lean module output. Run the proof from a private working directory with links
  to the unchanged source and audit helper so relative audit scratch stays private.
  Retain verifier-owned intermediates on failure and let
  Raven remove the run on success. Create a unique compact log exclusively in
  Raven home and announce its path before checks. Record phases, evidence counts,
  contract hashes and a deterministic snapshot digest that includes this design.
  Flush the verdict and verify the announced path names the original regular
  file (same device and inode, no symlinks) with the full terminal record at EOF.
  Require successful close. Evidence failures return nonzero. Task success requires
  zero outer Riela exit and complete capture. Record that status and log path.

## Regression and scope

Keep mocks for phase order, single execution, failed or false phases, private
paths and input drift, including design changes at both comparisons. Verify the
design digest binding and rejection of removed, replaced (even with a pass
record), or incomplete logs. Only Riela runs the real `mise run test:smb` gate.
Document the task, prerequisites and evidence in README. Limit changes to that
file, mise.toml, scripts/test_smb.py, tests/test_smb_routing.py and SMB workflow
verification scripts. Preserve product code and pinned references.
