# Raven alone, without Java and without the link `.raven`

Raven is pinned at a3db4be. This slice changes how the project is checked and where output goes.
The behaviour of the audio packages does not change. It continues [the first step](ravenuse-music-things.md).

## 1. Gap at ba709ed

| Today | Where |
| --- | --- |
| `verify:formal` cannot start. `raven verify --list` ends with exit 2, because the pinned Raven refuses `"verify": ["--backend", "tlc"]` | `raven.json:5,7,9` |
| Tracked models read generated text through the link | `odin/rt/spec/{clock.qnt:13,ring.qnt:15,scheduler.qnt:14,transport.qnt:13}`: `from "../../../.raven/rt/core"` |
| `CoreBridge.lean`, the contracts over the code that runs, is proved by no task: `raven.json` skips it and names `odin/rt/check.py`, which `test` does not run | `raven.json:24`, `odin/rt/check.py` |
| Eight TLC checks are started by Python drivers, with a port helper of their own | `odin/dsp/formal_check.py:105,143,197`, `odin/fx/analyzer/gate.py:40`, `odin/fx/check.py:57`, `odin/fx/delay/gate.py:71`, `odin/fx/eq/gate.py:46`, `odin/pitch/check.py:549`; `scripts/quint_server.py` |
| The same drivers repeat proofs and type checks of `verify:formal` | section 5.4 |
| Raven is built twice, the second time into `.raven/raven` | `mise.toml:149` `build:port-raven` |
| Tasks, Python drivers and one shell script write to `.raven/` | `git grep -nE '[.]raven/' -- mise.toml '*.py' '*.sh' ':!vendor'` |
| Fresh clones make the links again | `mise.toml` `builds:prepare`; `.gitignore:1-2` |
| `deps.py` is older than Raven's copy | `.agents/skills/odin-package-design/scripts/deps.py` |
| CI has no Veil | `.github/workflows/verify.yml` |

Does not apply, one line each:

- Python helpers that Raven deleted: none is called. `git grep -nE 'build_paths|audit_axioms|bindings\.py|codegen\.py|shrink\.py|raven-setup|run_dir\.py' -- ':!vendor' ':!docs' ':!*.md'` finds nothing.
- Copies of Raven's tests, demo project or setup script: the earlier step removed them. `counter`, `replay`, `examples`, `specs`, `proofs`, `src` stay: `raven verify`, `build`, `run`, `test`, `test:itf`, `test:quint` and `tests/negative.py` use them.
- Tasks to remove: none. `verify`, `prove`, `model`, `replay`, `verify:lean` are already selections of `raven verify` or one `raven lean prove`.
- Apalache and `--max-steps` on unbounded models: none.
- Consumers with this repository as a submodule: none (section 9).
- Metal, windows, input: none.

## 2. Measured

Every model that TLC checks today was checked with both engines, no step bound, same `step` and invariant.
**Verdict and number of distinct states are equal in all ten.**

| Model | Step, invariant | TLC | Veil |
| --- | --- | ---: | ---: |
| `odin/dsp/Delay.qnt` | `boundedStep`, `safe` | 1,969 | 1,969 |
| `odin/dsp/Follower.qnt` | `boundedStep` = `step`, `safe` | 61 | 61 |
| `odin/dsp/FFT.qnt` | `boundedStep` = `step`, `safe` | 79 | 79 |
| `odin/fx/analyzer/ring_bounds.qnt` | `advance`, `invariant` | 512 | 512 |
| `odin/fx/dispatch.qnt` | `controlStep`, `invariant` | 59 | 59 |
| `odin/fx/delay/control.qnt` | `step`, `safe` | 7,148 | 7,148 |
| `odin/fx/eq/control.qnt` | `step`, `safe` | 210 | 210 |
| `odin/pitch/tracker.qnt` | `step`, `safe` | 31,456 | 31,456 |
| `specs/counter.qnt` | `step`, `safe` | 42 | 42 |
| `specs/kv_lease.qnt` | `step`, `safe` | 4,938 | 4,938 |

New, never checked completely in this project's tasks: `odin/smb/stream.qnt` 81 states (TLC and Veil), `odin/rt/spec/scheduler.qnt` 100,465 states (Veil, 100 s the first time).

No verdict within three minutes, so they stay simulated as today and must never be reported as proved:
`odin/rt/spec/clock.qnt`, `ring.qnt`, `transport.qnt` (Veil), and the wide steps `odin/dsp/Delay.qnt` `step`, `odin/fx/dispatch.qnt` `step` and `odin/fx/analyzer/machine.qnt` `advance`
(both engines; `machine` counts `clamped` without limit). The last three have the finite models of the table beside them. No Java entry is made for these: Java gave no verdict either or was never used.

All 26 `witness_*` values of the four RT models are violated under `raven quint refute`, by the simulator, with traces of 3 to 28 states.

Tried in a scratch copy whose path holds a space, with a private `RAVEN_BUILD_ROOT`, no `.raven` and the changes of 5.1 and 5.2:

- `raven verify --list`: 118 parts, 3 skipped, 0 unresolved, no "needs Java". The base with only its `verify` entries renamed: 73 parts, 5 skipped.
- Passed: the parts of `odin/fx`, `odin/pitch`, `odin/smb`, `odin/dsp`, the two extractions with their vectors, `Bounds.lean` and `CoreBridge.lean` (114 s).
- Not run as one whole: `raven verify` of the complete plan, the `examples` and `specs` replays and the RT replays. A2 does that.
- No link appeared.

## 3. User journey

```sh
git clone ... && cd music-things
git submodule update --init --recursive
mise trust && mise install
mise run builds:prepare
mise exec -- raven veil install      # once per machine, about 5 GB
mise run verify:formal
mise run test
```

`git status --short --ignored` then shows `bin/` and `quint-odin/`. Neither link exists.
An older checkout: `mise run builds:migrate` moves a real `.raven` directory and removes the links.
Without Veil `verify:formal` fails and names `raven veil install`. Nothing falls back to another engine.

## 4. Invariants

1. Each check of the base is still made: the same invariants over at least the same states, the same directed runs, seeds, traces, mutation controls, native tests and oracles.
2. Output goes to the directory that `raven home --create` prints. `.raven/X` becomes `<output>/X` with the same `X`, so names that were separate stay separate.
3. A driver loses a formal call only if `raven verify --list` has a part for the same file and the same claim. A call that claims more stays (5.4).
4. The checked-in extraction is never edited by hand. `verify:formal` fails when it is stale.
5. No verdict is adjusted. No action or invariant of a model changes; four import lines and comments do.
6. Raven's directory is looked up in one place per language: `scripts/raven_output.py`, and one `out=` line at the start of a task.

## 5. Changes

### 5.1 The extraction is checked in

`raven ir extract-quint odin/rt/core -o odin/rt/spec/core.qnt` and `raven ir extract-lean odin/rt/core -o odin/rt/proofs/Core.lean` (393 and 237 lines). Then:

- The four models import `from "./core"`.
- `tests/rt_schedule/Bounds.lean` starts with `import odin.rt.proofs.Core`. `odin/rt/proofs/CoreBridge.lean` starts with that line and `import tests.rt_schedule.Bounds`. Raven finds the root `.` by itself. The files are now whole proofs, so both `skip` entries go.
- Comments that say "extracted `.raven/rt/...`" name the new files.
- `odin/rt/core/decisions.odin`, header comment, two lines added: where its extraction is checked in and that `mise run prepare:rt-model` renews it. This is the only edit of a production Odin file, and it is a comment. It changes the source hash, so extract **after** it. Renew the four RT replay adapters with `raven quint codegen` after changing the model imports. Only their generated fingerprints change.

This makes discovery cover: freshness (`extraction`), native against Quint and Lean (`vectors`), the 57 definitions, both proofs.

### 5.2 `raven.json`

`version`, `replays` and `traces` stay as they are. `skip` goes. `models` becomes:

```text
odin/dsp/Delay.qnt                [{}, {"step": "boundedStep", "samples": 1, "verify": ["safe"]}]
odin/dsp/FFT.qnt                  {"verify": ["safe"]}
odin/dsp/Follower.qnt             {"verify": ["safe"]}
odin/fx/analyzer/machine.qnt      unchanged
odin/fx/analyzer/ring_bounds.qnt  {"step": "advance", "verify": ["invariant"]}
odin/fx/delay/control.qnt         {"verify": ["safe"]}
odin/fx/dispatch.qnt              [{"invariant": "invariant"}, {"step": "controlStep", "samples": 1, "verify": ["invariant"]}]
odin/fx/eq/control.qnt            {"verify": ["safe"]}
odin/pitch/tracker.qnt            {"verify": ["safe"]}
odin/rt/spec/clock.qnt            {"refute": [every witness_* of the file]}
odin/rt/spec/ring.qnt             {"refute": [every witness_* of the file]}
odin/rt/spec/scheduler.qnt        {"verify": ["safe"], "refute": [every witness_* of the file]}
odin/rt/spec/transport.qnt        {"refute": [every witness_* of the file]}
odin/smb/stream.qnt               {"verify": ["safe"]}
specs/counter.qnt                 as today with "verify": ["safe"]
specs/itf_showcase.qnt            unchanged
specs/kv_lease.qnt                {"verify": ["safe"]}
```

The first entry of each list is today's simulation and feeds the replay. The second exists for the check. The complete file is in the notes, `design/raven.json`. No `engine` entry.

### 5.3 `scripts/raven_output.py`, new

```python
def output() -> Path:   # absolute; runs <checkout>/bin/raven home --create --project <checkout>
```

The checkout comes from `__file__`. It never reads `RAVEN_OUTPUT_DIR`: that can belong to another project. If `bin/raven` is missing it exits with `bin/raven is missing; run mise run build:cli`; if Raven fails, with Raven's status; if the answer is not absolute, with a message.
Import the module, not the name: `import raven_output`, then `raven_output.output()`. `odin/fx/delay/gate.py:38` already has its own `output(path, name)`, and `odin/fx/delay/compare/run.py` a variable of that name. This document writes `output()` for short.
Call it when a driver runs, not at import: `tests/check_modes`, `test_smb_routing.py` and the workflow tests import drivers without Raven.

Rule P for the Python files, `git grep -nE "[.]raven" -- '*.py' ':!vendor'`:

| Found | Becomes |
| --- | --- |
| `'.raven/raven'` as a program | `'bin/raven'`, or `ROOT / 'bin/raven'` where it was joined to `ROOT` |
| `Path('.raven/X')`, `root / '.raven/X'`, `mkdtemp(dir='.raven')`, `Path('.raven').resolve(...)` | `output() / 'X'`, `dir=output()`, `output()` |
| `os.environ.get('RAVEN_RUN_DIR', '.raven')` | `os.environ.get('RAVEN_RUN_DIR') or output()`, still inside `Path(...)` |
| `mkdir` of `.raven` itself | removed; `home --create` makes it |
| a printed `.raven/{evidence.name}/{log.name}` | the absolute `log` |

Where the rule is not enough:

- `odin/fx/eq/gate.py`, `odin/fx/delay/gate.py`: `home = output().resolve(strict=True)`. The comparison with the link goes, `work.parent == home` stays.
- `odin/pitch/check.py`: `REF` is set in `main` like `TMP`. The `builds prepare` call goes. The fallback builds `build:cli`.
- `odin/rt/check.py`: `OUT` is set in `main` to `str(output() / 'rt')`; absolute paths, also with spaces, work with `raven ir` and `raven lean` (tried). See 5.4 for its bridge.
- `scripts/raven_workflow.py`: `prepare_raven` runs `build:cli` and returns `output()`; `prepare_storage` has no caller and goes. `.riela/workflows/smb-shift/verify.py`: `raven = 'bin/raven'`, and the `samefile('.raven')` test goes.
- `.riela/workflows/smb-shift/test_verify.py:80` expects `bin/raven`. Line 85 stays: the private proof directory must not get a link.
- `scripts/test_smb.py`: the log goes to `output()`. `tests/test_smb_routing.py`: each of the five places that made `<root>/.raven` makes `<root>/out` and patches `output` of `routine.raven_output` to return it, so the test never writes to the real output.
- `tests/_port_base_common.py`: `Harness` makes its directory in `output()`; the path is absolute, so the comment about relative paths goes.
- `odin/dsp/oracle/regenerate.sh`: the program goes to `$tmp`, which it already owns.
- `.riela/workflows/rt-engine-loop/replay_probe.py`: one absolute directory from `mkdtemp(dir=output())`; the comment about the link goes.
- `.raven/` stays in `tests/check_modes/check.py:21` and `.riela/workflows/smb-shift/evidence.py:13`. They skip an old local directory while scanning.
- `tests/check_modes/check.py` has two other edits, because `build:port-raven` no longer compiles (5.5): in `FLOORS` (line 30) `"mise odin commands"` goes from 4 to 3, and `"build:port-raven"` leaves `EXEMPT_TASKS` (line 23). The three commands left are in `build:raven`, `test:rt-reference` and `test:rt-native`, so the floor is still exact and losing one more fails. The other floors do not change. Tried in a scratch copy: without the edit `R7 scan: saw 3 mise odin commands, expected at least 4`; with it `check.py` passes and all 12 tests of `test_check.py` pass.

### 5.4 Formal calls that leave the drivers

Each is covered by the named part of `raven verify --list`. The notes repeat this table with the final log.

| Driver | Goes | Covered by |
| --- | --- | --- |
| `odin/dsp/check.py` | proofs of `Bounds.lean`, `FFT.lean` | `proof` of each |
| `odin/dsp/formal_check.py` | three `quint check`, proof of `Follower.lean`, three TLC runs | `model`, `check`, `proof` |
| `odin/fx/analyzer/gate.py` | `lean`, `tlc`, `directed` | `proof`, `check ring_bounds`, `model machine (4 runs)` |
| `odin/fx/check.py` | `projectionTest`, `quint-control` | `model dispatch (3 runs)`, `check dispatch` |
| `odin/fx/replay/check.py` | `quint-suite` | `model dispatch (3 runs)`; the two exports run the same tests again anyway |
| `odin/fx/delay/gate.py` | `lean-audit`, `quint-typecheck`, `quint-tlc` | `proof`, `model`, `check` |
| `odin/fx/eq/gate.py` | `proof`, `quint-check`, `tlc` | the same |
| `odin/pitch/check.py` | `quint-check`, `quint-tlc` | `model`, `check` |
| `tests/stage3_quint_connect.py` | the block "model checking (TLC)", with `SKIP_MODEL_CHECK` here and in `_port_base_common.py` | `check specs/counter.qnt`, `check specs/kv_lease.qnt` |
| `verify:rt-core` | extraction, both checks, `quint check`, `olean`, the joined proof | `extraction`, `vectors`, `model core.qnt`, `definitions Core.lean`, `proof Bounds.lean`, `proof CoreBridge.lean` |

Stay, because they claim more or produce input for native code:

- Every directed or seeded `quint test`/`quint run` with `--out-itf`, every replay, corruption and source mutant.
- `odin/dsp/check.py`: the false strict bound appended to `FFT.lean`.
- `odin/fx/check.py` `lean-audit`: it names five theorems that must exist.
- `odin/pitch/check.py` `lean-prove`: at least 40 declarations and 25 theorems.
- The SMB proof and type check: the contract stamp admits evidence only after them.
- `verify:rt-core`: `raven ir check` and `raven ir obligations`; no part of the plan prints the obligations.

`scripts/quint_server.py` loses its last caller, but **no tracked file is deleted in this slice**, so it stays. Only its docstring changes: no check of this project starts a Java server any more. Each driver that imports `tlc_endpoint` loses the import with the call. `odin/dsp/test_formal_interrupt.py:15` calls `quint_server.tlc_endpoint()` instead of `formal_check.tlc_endpoint()`; it already imports `quint_server`, and both its tests stay (tried in a scratch copy: 2 pass). Afterwards `git grep -lE 'quint_server|tlc_endpoint' -- ':!vendor' ':!docs'` names only these two files.

`odin/rt/check.py`: `core_bridge` checks the checked-in files (`ir check-lean`, `ir check-quint`), proves `Bounds.lean` and `CoreBridge.lean`, and stages the mutant. `write_concat` leaves out lines that start with `import `. The mutant extraction for Quint is written to `<stage>/odin/rt/spec/core.qnt`, so the staged `scheduler.qnt` needs no text replacement, and `raven quint refute <stage>/odin/rt/spec/scheduler.qnt safe` must exit 0. Its 26 witness runs stay because replay needs their traces, which `refute` does not export.

### 5.5 `mise.toml`

Rule R1, for each task whose `run` contains `.raven/`: the commands keep their order and become one script. Do not write `export X="$(...)"`; it hides a failure.

```toml
run = '''
set -eu
out="$(bin/raven home --create)"
<the former commands, `.raven/X` written as "$out/X">
'''
```

That is `test`, `port:reference`, `test:rt-reference`, `test:rt-native`. Keep every flag, define and output name, and keep the `flag=$(python3 -B scripts/odin_flags.py) || exit 2` lines as they are: `verify:check-modes` tests that form.

By hand:

| Task | New |
| --- | --- |
| `[tools]` | `java` goes |
| `builds:prepare` | `run = "bin/raven init"`; it also makes the output directory |
| `builds:migrate` | `run = ["bin/raven builds migrate --project .", "bin/raven builds unlink --project ."]`, description: "Move an old local output directory to Raven's and remove the old links, while idle" |
| `build:port-raven` | `depends = ["build:cli"]` and no `run`; description "Former name of build:cli". The name stays for the workflows. Needs the edit of `tests/check_modes/check.py` in 5.3, in the same step |
| `build:ir` | description without `.raven/raven-ir` |
| `prepare:rt-model` | `depends = ["build:cli"]`; the two extract commands of 5.1; description "Renew the checked-in extraction of odin/rt/core". Nothing depends on it, because it writes tracked files |
| `verify:rt-core` | no `shell`; `run = ["bin/raven ir check odin/rt/core", "bin/raven ir obligations odin/rt/core"]`; description "Check that the realtime decisions stay extractable and list their obligations" |
| `test:smb`, `test:dsp`, `test:analyzer`, `test:fx`, `test:eq`, `test:delay-fx` | `bin/raven builds run -- ...` |

Each task that runs `bin/raven`, directly or through `output()`, reaches `build:cli` through `depends`. `test:pitch`, `test:itf`, `test:quint` already do.

The task `verify:formal`, already in `[tasks.test] depends`, exactly:

```toml
[tasks."verify:formal"]
description = "Check every model, proof, generated file and replay; raven veil install once per machine"
depends = ["builds:prepare"]
run = "bin/raven verify --jobs 2"
```

`verify:check-modes` keeps its two commands and gets a third, a search that keeps the link out:

```sh
if git grep -nE '[.]raven/' -- '*.odin' '*.qnt' '*.lean' '*.py' '*.sh' mise.toml ':!vendor' ':!.agents' ':!.riela/workflows/smb-shift/evidence.py' ':!tests/check_modes/check.py'; then echo 'use the directory that raven home prints' >&2; exit 1; fi
```

`[.]raven/` does not match itself. It contains single quotes, so write it as a TOML basic string in double quotes, its own entry of `run`.

### 5.6 Other files

- `.gitignore`: the lines `.raven` and `_apalache-out` go.
- `deps.py`: sync with `vendor/raven/.agents/skills/odin-package-design/scripts/deps.py` and resolve the binary through `bin/raven` or `PATH`. Its `SKILL.md` takes Raven's two changed paragraphs.
- `.github/workflows/verify.yml`: before `mise run test`, the steps `mise run builds:prepare` and `mise exec -- bin/raven veil install`. No `RAVEN_VEIL_HOME`.
- `AGENTS.md`: output is in the directory of `raven home`; `bin/raven` for application checks; `raven quint verify` and `raven quint refute`, readiness with `raven veil install --check`; how an old link is removed (`raven builds unlink`); `mise run prepare:rt-model` after an edit of `odin/rt/core`; and

  ```text
  ## Fewer runs

  - While coding: `odin check` and the tests of the changed package.
  - Part finished: only its models and proofs, `raven verify PATH`.
  - Review: read the logs. Repeat only what is missing, failed or outdated.
  - Same inputs, options and Raven commit already passed: reuse the result.
  - Complete suite, `mise run test`: once, before the merge.
  ```

- `README.md`: section 3 as the setup; "Build output" without links; examples start with `out="$(raven home --create)"`; `raven quint verify specs/counter.qnt --invariant safe`; the package sections say that proofs and models run in `verify:formal`, or for one package `raven verify odin/fx`; no five-transition limit for the analyzer.
- Skills `raven-quint`, `raven-ir`, `homebrew-release` in `.claude` and `.codex`: Raven's present wording for Veil and `refute` instead of Apalache; `"$(raven home)/app"`. Keep the names of this project's tasks. The two copies stay equal.
- `docs/migration/ravenuse-music-things.md`: the table's `check` line and the paragraph on `raven builds prepare` and on RT fragments. `docs/handover.md`: one line that names `verify:formal`.
- Comments in `Delay.qnt:89`, `eq/control.qnt:61`, `tracker.qnt:16`: "TLC" becomes "the model checker".

Rule R2, prose: `git grep -nE '(^|[^a-z_])[.]raven' -- '*.md' ':!vendor' ':!docs/migration' ':!*review*.md'`. "under `.raven`" becomes "in the directory that `raven home` prints", `.raven/raven` becomes `bin/raven`, `.raven/X` becomes `$(raven home)/X`. The workflow prompts follow it, and each `test.md` and `review.md` prompt gets "Follow Fewer runs in AGENTS.md: reuse logs that are newer than their inputs." Review records, and the passages of `odin/pitch/implementation.md` and `odin/pitch/tests.md` that report a past run, are history and stay.

## 6. Package boundaries, ownership, failure

No Odin package, import or public procedure changes. The only new interface is `output()`. No Odin code gains an allocation, handle or thread; the safety check has nothing to judge but must still be run.

| Case | Result |
| --- | --- |
| Veil missing | `verify:formal` fails and names the install command |
| `bin/raven` missing | the drivers name `mise run build:cli`; a task stops at its first line |
| `decisions.odin` edited, extraction not renewed | both `extraction` parts fail and name the command |
| `.raven` is a real directory | Raven uses it until `builds:migrate` |
| Spaces in the output path | every use is quoted or an argument vector |
| Time limit or no verdict | the part fails; it is never counted as passed |

## 7. Lean and Quint

No new model and no new theorem: no state machine and no arithmetic is added. What changes is that `CoreBridge.lean` is proved in `test` for the first time, and that `scheduler.qnt` and `stream.qnt` are checked over all states.

## 8. Acceptance

| | Check | Expected, and from where |
| --- | --- | --- |
| A1 | `raven verify --list` | 118 parts, 3 skipped, 0 unresolved, no "needs Java"; every line of the base inventory (notes, `design/list-base-renamed.log`) is present except the two `skipped` lines |
| A2 | `mise run verify:formal` | 118 passed; the state count in each `check` log equals the TLC column of section 2, 81 for `stream`, 100,465 for `scheduler` |
| A3 | the ten `raven quint verify` calls with a `java` first on `PATH` that leaves a mark | no mark |
| A4 | `test:dsp`, `test:analyzer`, `test:fx`, `test:eq`, `test:delay-fx`, `test:pitch`, `test:smb`, `test:rt-native`, `verify:rt-core` | pass, with the test, trace and sample counts of the base; e.g. RT 69 tests, SMB 100 traces, `PITCH_VERIFIED fixtures=15 replay=ok controls=ok` |
| A5 | `test:itf`, `test:quint`, `python -B odin/rt/check.py` (none is in `test`) | pass |
| A6 | a fresh copy in a directory with a space, private `RAVEN_BUILD_ROOT`, no `bin/`: `builds:prepare`, `raven verify --list`, `test:rt-native`, `verify:rt-core` | pass, neither link exists, ignored files are those of section 3 |
| A7 | with `bin/raven` absent, import the changed files that do nothing at import (`scripts/raven_output.py`, `scripts/raven_workflow.py`, `scripts/test_smb.py`, `odin/dsp/formal_check.py`, `odin/pitch/check.py`, `odin/rt/check.py`, `.riela/workflows/smb-shift/verify.py`, `tests/_port_base_common.py`), and run `tests/test_smb_routing.py`, `test_verify.py` and `odin/dsp/test_formal_interrupt.py` | works; the real output directory gets no file. The other drivers (`gate.py`, `run.py`, `odin/dsp/check.py`, `odin/fx/check.py`, `odin/fx/replay/check.py`, the `routes.py`) do their work at module level: do not import them, A4 runs the drivers |
| A8 | `mise run test`, once, by the gate | passes |
| A9 | `mise run verify:check-modes`; `git diff --diff-filter=D --name-only ba709ed` | passes with 3 mise odin commands; no deleted file |

Mutation controls, in a scratch copy:

| | Change | Must happen |
| --- | --- | --- |
| M1 | `return sample < end` in `event_due` becomes `<=`, extraction not renewed | both `extraction` parts fail as stale (tried: exit 1, first difference at line 4) |
| M2 | the same, extraction renewed | `CoreBridge.lean` or `Bounds.lean` fails, and `raven quint refute odin/rt/spec/scheduler.qnt safe` finds a violation (tried: 2 states) |
| M3 | `slot < 16` in the invariant of `ring_bounds.qnt` becomes `slot < 15` | `raven quint refute ... invariant --step advance` finds a violation (tried: simulator) |
| M4 | a comment with `.raven/x` in an Odin file | `verify:check-modes` fails and names the line |
| M5 | `output()` called at import in `scripts/test_smb.py` | A7 fails |

## 9. Consumers

Read only search under the owner's projects: no `.gitmodules` names this repository. `vactr` takes the Rust crates by a fixed Cargo revision and is unaffected. Nobody has to change anything with the new pin.

## 10. Instructions

After each edit of an Odin or Python file run the type check of the workflow. Build only what is run. At most two searches at once, 180 s each; stop the whole process tree at the limit, because Quint and its checker outlive a killed `raven`.

1. `mise run build:raven`, then `bin/raven veil install --check`. It must say `ready`; otherwise stop and report.
2. Section 5.1, comment first, then extract. Section 5.2. A1, M1, M2, M3.
3. `scripts/raven_output.py`, then rule P in this order: `_port_base_common.py`, `odin/dsp`, `odin/fx`, `odin/pitch`, `odin/rt`, `scripts`, `.riela`. A7, M5.
4. Section 5.4 driver by driver. After each, run its task once. Last the docstring of `quint_server.py` and its test, with the search. Delete no tracked file.
5. `.gitignore`, `mise.toml`: R1, then the table, with the edit of `tests/check_modes/check.py`. Compare the parsed file with the base: no task and no dependency of `test` is lost. A9, M4.
6. `bin/raven builds unlink --project .` in this checkout.
7. `deps.py`, CI, skills, documents, prompts: section 5.6 and R2. Run the search and list what is left. Allowed: the two scanners of 5.3, `deps.py`, history, and the lines in README and AGENTS.md that say how an old link is removed.
8. A3 to A6, the safety check, then A2 once. A2 is part of A8; do not run `mise run test` besides the gate.
9. Notes: the table of section 2 with final durations, remaining Java (none), checks without a verdict, the table of 5.4 with the covering lines, runs saved, every exit status.

## 11. Runs saved

In `mise run test`: 11 starts of TLC (8 in drivers, 3 in the plan), 6 proofs, 6 type checks and 3 repeated Quint test runs in drivers, the repeated extraction and proof of `verify:rt-core`, and the second build of Raven.
Added: 12 Veil checks (cached per model text), 26 refutations, `CoreBridge.lean`. The refutations took 13 to 48 s each on a busy machine, so the first complete run gets longer, not shorter. They are kept because nothing in `test` showed before that the RT models reach the states their invariants speak about.

## 12. Open

- `clock.qnt`, `ring.qnt`, `transport.qnt` have no exhaustive verdict; 1,000 samples of 60 steps, directed runs and the Lean proofs cover them as before.
- Veil keeps at most 5 GB of compiled checkers for all projects of a machine. When it is full, checks compile again (30 to 100 s each).
- CI was not run. The install takes about 5 GB there and up to an hour; actions are still pinned by tag.
- `scripts/quint_server.py` has no caller but its test. The owner can delete both in a later change.
- `test:release` was not run. Linux and Windows were not tried.
- The workflow `rt-engine-loop` still locks a file outside the checkout for Apalache's port; harmless, not touched.

No defect of Raven was found.

## 13. Design review

Both blockers were right and are corrected: the deletion of `scripts/quint_server.py` (5.4, step 4) and the floor of `verify:check-modes` (5.3, 5.5, step 5). Both notes are taken over too, with one correction: `odin/fx/replay/check.py` has a main guard but makes its directory at import (lines 15 to 17), so A7 does not import it.

## 14. Implementation verification

| Check | Result |
| --- | --- |
| Formal inventory | 118 parts, three expected skips, zero unresolved. Both former Lean skips are now proofs. |
| `mise run --jobs 2 verify:formal` | Exit 0, 118 passed in 532.24 seconds. The 12 Veil checks matched the state counts in section 2, and all 26 refutations passed. The Java marker stayed absent. |
| Native and reference gates | DSP, analyzer, FX, EQ, delay, pitch, SMB, and RT passed. RT ran 69 native tests, SMB used 100 traces, and pitch checked 15 fixtures. The RT reference and native runners each matched 61,440 schedules in the checkout with spaces. |
| Standalone replay and controls | ITF and typed Quint passed. The RT driver reported 1,130 passes and zero failures. All five migration controls detected the injected fault. |
| Fresh checkout and placement | Bootstrap and RT checks passed with spaces in the checkout and output paths. Import-safe checks passed before building Raven. Neither legacy link was created. |
| Source and task checks | The prebuild check and safety scan passed. All 33 task names remain and `test` depends on `verify:formal`. No tracked file was deleted. |
| Complete suite | Pending the independent gate. |

## Gekko gaps

None. No user interface and no Metal or framework binding is touched. The Python harnesses `tests/negative.py`, `tests/stage2_itf.py`, `tests/stage3_quint_connect.py` and `deps.py` exist also in Emaki and Bukko, as the earlier step noted.
