# music-things

## Odin migration

[Migration status and handover](docs/handover.md)

The [design contract](odin/rt/design.md) covers the first application
package. The [real-time engine](.riela/workflows/rt-engine-loop) has passed
review for clock, transport, ring and scheduler. The [streaming pitch tracker](odin/pitch/design.md) has passed
[package review](odin/pitch/review.md). Run `mise run test:pitch` to compare
the tracker with 15 archived fixtures, replay the streaming model and
verify that corrupted traces and an altered estimator fail. Each run
records its evidence in a private `.raven/pitch-check.*` directory.
Use a checkout with Git history to prepare the archived Rust sources for review.
The application tests use the pinned Raven submodule.

```sh
git submodule update --init --recursive
mise install
mise run build:port-raven
mise run port:reference
riela workflow validate rt-engine-loop --workflow-definition-dir .riela/workflows
riela workflow validate pitch-track --workflow-definition-dir .riela/workflows
```

## Verification examples


Proof-driven Odin starter for macOS with Xcode command line tools and mise.
Run from the project root. Review the configuration before trusting it.

```text
mise trust
mise install
git submodule update --init --recursive
mise run builds:prepare
mise run verify:formal
mise run test
```

`builds:prepare` builds the pinned CLI in ignored `bin/`, then runs
`raven builds prepare` and `raven init`. From an activated mise shell, use
`raven verify --list` to see the project plan or `raven verify odin/dsp` to
check a package. Prefix Raven commands with `mise exec --` outside an
activated shell. The realtime models import a generated module. Run
`mise run prepare:rt-model` before invoking Raven directly on those models.

`mise run verify:formal` runs the project plan and prepares the realtime
module. `mise run test` also runs native tests and failure controls. The
first TLC check may require Quint to download its checker. See the
[Raven migration inventory](docs/migration/ravenuse-music-things.md).

## Build output

For a fresh checkout, `mise run builds:prepare` and tasks that depend on it prepare
two local links. `.raven` points to `~/.builds/raven/<directory>-<hash>/` and
`_apalache-out` points to its `_apalache-out` subdirectory. The hash is
the first 16 hex digits of SHA-256 of the canonical checkout path. Same-name
clones and worktrees have distinct paths. Switching branches in place
reuses the same directory. Set `RAVEN_BUILD_ROOT` before the first run to
choose another parent. The CLI binaries stay in ignored `bin/`.
Without an explicit storage policy, an existing local `.raven` directory is
preserved and preparation does not create the paired `_apalache-out` link.

The CLI sources follow the pinned Raven submodule. Initialize submodules
before building. With explicit storage settings, a local output directory
or a mismatched link stops the build. Compare `raven home` with
`raven builds path` and stop writers before `mise run builds:migrate`.
Migration refuses to combine two nonempty output trees.

Use `raven builds run -- PROGRAM [ARG...]` for disposable test output.
Write temporary files to the child process’s `RAVEN_RUN_DIR`. Raven keeps
failed runs and removes this directory on success. Keep durable reports
outside the run directory. See `raven skill prompt` for usage. The Lean-specific `RAVEN_LEAN_OUT` and `RAVEN_LEAN_OLEAN` settings
still override their respective defaults.

## Odin build output

Use the `odin` mise task for standalone Odin packages. It sends executables,
test binaries, and libraries to `~/.builds/odin/<package>-<path-hash>/`. The hash
comes from the absolute package path so separate checkouts and same-named
packages get separate directories. Set `ODIN_BUILD_ROOT` to use another root.

```text
mise run odin build replay
mise run odin test path/to/package
mise run odin build path/to/library -build-mode:static
mise run odin build path/to/library -build-mode:shared
```

Use `mise run odin run path/to/package` to run a program, or
`mise run odin -- run path/to/package -- arg1` to pass it an argument.
Odin removes executables from `run` and `test` after they finish unless you pass
`-keep-executable`. Raven verification uses `.raven/` for its integration
outputs and traces.

## From Odin to Quint and Lean

Start with a pure Odin package or an explicit state transition. Use the
compiler check and inspect the reported arithmetic obligations.

```text
raven-ir check examples/gate_controller
raven-ir obligations examples/gate_controller
raven-ir extract-quint examples/gate_controller -o .raven/gate.qnt
raven-quint check .raven/gate.qnt
raven-ir extract-lean examples/gate_controller -o .raven/Gate.lean
raven-lean olean .raven/Gate.lean
```

The extraction is restricted to the supported verification fragment. Keep
independent Quint invariants and Lean proofs in separate files. Use
`raven-ir check-quint SOURCE OUTPUT` and `raven-ir check-lean SOURCE OUTPUT`
to detect stale generated models. Typechecking generated definitions alone
does not establish a property of your implementation.

### Checked array updates

The advanced fragment supports fixed arrays, slices, concrete generic
instances and restricted mutable borrows. Try the grid example with
checked indexing and arithmetic.

```text
raven-ir check --fragment=advanced examples/fixed_arrays
raven-ir extract-quint --fragment=advanced examples/fixed_arrays -o .raven/grid.qnt
raven-quint check .raven/grid.qnt
raven-ir extract-lean --fragment=advanced examples/fixed_arrays -o .raven/Grid.lean
raven-lean olean .raven/Grid.lean
```

Quint requires finite bounds for loops and recursion. Check
`raven-ir bounds --fragment=advanced PACKAGE` and supply
`--quint-bound PROC=K` where needed. Treat a bound failure as a distinct
outcome and prove the bound separately if the application requires it.

## Quint to Odin

```text
raven-quint check specs/counter.qnt
raven-quint verify specs/counter.qnt --backend tlc --invariant safe
raven-quint simulate specs/counter.qnt safe 10 30 42
raven-quint test specs/counter.qnt safe 10 30 42
```

The last three arguments select trace count, step bound and seed. Each run
prints a fresh directory. Use `raven-quint replay PATH.itf.json` to repeat a
trace or `raven-quint shrink PATH.itf.json NEW.itf.json` to save the shortest
failing prefix of a deterministic step mismatch. The original stays intact.

The counter saturates at ten and resets to zero. In replay/main.odin, register
callbacks in a quint-odin Model parameterized by your state type. The selector
names a string field of each ITF state. The first operation must be init.
Callbacks consume inputs from the current row. The comparator checks the
independently computed state on every row. Use q.integer for signed 64-bit
integers including ITF #bigint. Other values are raw Odin JSON unions.
Set RAVEN_RUNNER to select another runner package. TLC checks the model.
Replay checks only the sampled executions of the implementation.

## Lean to Odin

```text
raven-lean prove proofs/Verified.lean
raven-lean bindings
raven-lean build
raven-lean run
```

The example proves an upper bound and preservation below the limit for UInt32
clamp. Odin calls the compiled function after Lean initialization. The ABI
generator accepts raven_ exports with supported fixed-width scalar C types.
Review generated lean-odin/lean.odin when signatures change. Build rejects
stale bindings. Use relative alphanumeric module paths and a single standalone
Lean module. The local executable uses the project library and pinned Lean
runtime. Rebuild after moving the checkout. The proof covers the Lean function.
The host, compiler, FFI and memory management remain trusted.

Use `raven quint codegen --all` and `raven lean bindings --all` to renew
the checked-in adapters and bindings.

### SMB verification

Initialize the Raven submodule and fetch the pinned Git fixture history before running the checks. Run `mise run test:smb` to prove the SMB contract and run its implementation, controls, and native oracle checks. The command prints its evidence log under Raven home. It also runs as part of `mise run test`.

## Audio DSP scope

The Odin DSP package provides audio primitives including an in-place complex FFT and windowed magnitude and octave-band analysis. Prepare FFT plans outside the audio thread and supply processing buffers. Run `mise run test:dsp` for the DSP checks.

SMB is a separate pitch-shifting port with its own interleaved transform convention and license. Run `mise run test:smb` for its checks.

### Analyzer verification

Run `mise run --jobs 1 test:analyzer` for the analyzer proof, bounded model
check, seeded production replays, Rust oracle comparison and consumer checks.
Command logs are recorded under `.raven/analyzer-gate`; the five-transition
TLC check covers the compact ring-position model.

### Utility effects verification

Run `mise run test:fx` to check the public effects and consumer in checked builds
(also optimized ones with `ODIN_CHECK_RELEASE=1`), compare all eight effects with the archived Rust reference,
audit the parameter-write Lean proof, and run the bounded Quint model and replay
controls. Command logs and exit statuses are in `.raven/fx-gate`; replay logs
are in `.raven/fx-replay-check-runs`. The Lean proof models integer parameter
writes and assumes descriptor validity and floating-point substitution. The
Quint model covers bounded control transitions, not audio processing. Audio
comparisons allow a small floating-point tolerance; they do not assert bitwise
identity with Rust.

The `odin/fx/eq` package provides caller-owned stereo equalizers. Prepare a
processor with a supported kind and sample rate from 8,000 through 96,000 Hz,
then set controls and process disjoint left and right buffers. Calls must be
serialized between blocks; bypass passes samples through and freezes history.

Run `mise run --jobs 1 test:eq` for the EQ proof, model, production replay,
consumer checks and Rust audio comparison. The gate reports each command's exit
status and durable log path under a fresh `.raven/eq-evidence.*` directory.
Raven removes successful managed scratch by default, retains failed scratch, and
honors a caller-supplied `RAVEN_KEEP_TEST_SCRATCH` setting. Seeded model runs use
17 and 41. The Lean proof covers slot indexing; audio and replay checks provide
separate evidence for runtime behavior.

Run `mise run --jobs 1 test:delay-fx` for the delay package tests, consumer,
Rust comparison, Lean proof and Quint model and replay checks. Command logs
and exit statuses are retained under `.raven` in a delay evidence directory.
