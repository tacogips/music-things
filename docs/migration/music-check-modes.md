# music-check-modes: optimized builds only in the release check

Base commit: ef92442. The rule comes from the user (2026-12-25).

- `ODIN_CHECK_RELEASE` unset or empty: every check compiles with `-o:none` only.
- `ODIN_CHECK_RELEASE=1`: every check runs the Odin commands it runs today.
- Any other value is an error.

## Points for the reviewer

1. **No production Odin change.** The brief forbids one, but `gate.py:39` rejects a slice without one unless its spec sets `maintenance`. The gate owner must set that. Do not add a token edit.
2. **Commands without a mode flag also change.** Odin then uses `-o:minimal`, not `-o:none` (`odin build -help`). The brief asks for `-o:none` or `-debug`, so the default run adds `-o:none`. The release run leaves the flag out, as today.
3. **CI changes.** `.github/workflows/verify.yml:13` runs `mise run test`, so CI no longer compiles optimized code. This slice does not add a CI job.

## Current gap

- Both modes, always: `odin/dsp/check.py:20-21`, `odin/dsp/fft_check.py:94`, `odin/dsp/primitives_check.py:34`, `odin/fx/check.py:36-41`, `odin/fx/analyzer/gate.py:43`, `odin/fx/analyzer/oracle_compare.py:100`, `odin/fx/eq/gate.py:84`, `odin/fx/delay/gate.py:91`, `odin/pitch/check.py:499-504`, `odin/smb/controls.py:377-380`, `.riela/workflows/smb-shift/verify.py:101`, `.riela/workflows/pitch-track/verify.py:18-20`.
- Optimized timing steps: `odin/pitch/check.py:599`, `odin/smb/controls.py:382-398`, `odin/rt/check.py:83`.
- `odin/fx/compare/run.py:15` reads a private variable, `FX_OPTIMIZED`. The `eq` and `delay` versions take the mode as an argument, but silently build unoptimized for an unknown one.
- No mode flag: the replay, consumer and mutant builds in the same scripts, `tests/negative.py:21`, `tests/stage2_itf.py:22,25`, `tests/stage3_quint_connect.py:38,78-81`, `mise.toml` tasks `test:rt-native` and `test:rt-reference`.
- Text that assumes two modes: `scripts/test_smb.py:61`, `odin/fx/analyzer/oracle_compare.py:119`. No code indexes a result by `"speed"` or compares two outputs with each other. `odin/pitch/check.py:515` compares test counts between modes and works with one.

## User journey

- `mise run test` or one task, for example `mise run test:fx`: `-o:none` only.
- Before a release: `mise run test:release`. One check: `ODIN_CHECK_RELEASE=1 mise run test:fx`.
- `ODIN_CHECK_RELEASE=yes mise run test:fx` fails before any package of that check is compiled.

## Invariants

- I1. Only `scripts/check_modes.py` reads the variable.
- I2. A mode list is never empty. The unoptimized mode comes first.
- I3. In the release run each script issues the Odin commands of the base commit, in the same order.
- I4. Replays, seeds, memory tracking, mutation controls and assertions stay in the default run. Only the second builds and pure timing steps leave it.
- I5. Code after a loop handles the modes that ran. A skipped step says so and never prints PASS.
- I6. A test that passes in one mode only is reported. No limit is raised and nothing is skipped to hide it.

No Lean or Quint: the state is one variable with two valid values, and the tests cover every class of input.

## Files and API

No Odin package, import, ownership or product file changes. Gekko gaps: none.

`scripts/check_modes.py` is a byte-for-byte copy of the Gekko file (sha256 `4a1e2e5c...`). It provides `release`, `select`, `modes`, `binary_mode`, `describe`.

`scripts/odin_flags.py` is new, because the helper must stay unchanged and has no value for "no flag in release":

```python
"""The mode flag of a check's unoptimized build: -o:none, or none at all in the release check."""
import sys
import check_modes

if __name__ == "__main__":
    try:
        check_modes.release()
    except ValueError as error:
        print(error, file=sys.stderr)
        sys.exit(2)
PLAIN = [] if check_modes.release() else ["-o:none"]
if __name__ == "__main__":
    print(" ".join(PLAIN))
```

## Tasks

"minimal" means no mode flag. Scripts are named where the task does not show them.

| Task or script | Default | `ODIN_CHECK_RELEASE=1` |
|---|---|---|
| `test:dsp` | none | minimal, speed |
| `test:fx` | none | minimal, speed |
| `test:analyzer` | none | minimal, speed |
| `test:eq` | none | minimal, speed |
| `test:delay-fx` | none | minimal, speed |
| `test:pitch` | none; no timing | minimal, none, speed; timing speed |
| `test:smb` | none; no bench | none, minimal (replay), speed; bench speed |
| `test:rt-native`, `test:rt-reference` | none | minimal |
| `test` (`tests/negative.py`), `test:itf`, `test:quint` | none | minimal |
| `odin/rt/check.py` (no task) | none; no timing report | minimal; timing report speed |
| `pitch-track/verify.py` (Riela) | none | none, speed |
| `rt-engine-loop/replay_probe.py` (Riela) | none | minimal |
| `build:cli`, `build:port-raven`, `build:ir`, `odin`, `build`, `run` | unchanged | unchanged |

The last row builds the Raven tools or what a user asks for. Raven also picks its own flags for packages it compiles itself (`bin/raven verify`, `replay`). Tasks not listed compile no Odin package directly.

### Timing and real-time limits

| Step | Default | Reason |
|---|---|---|
| `odin/rt`, `transport_timing_report` inside the package tests | runs at none | It asserts dispatch counts and median block time below the audio budget. Measured at `-o:none` on this loaded machine: worst median 46 us against 10.7 ms, and 11.6 us against 1.33 ms |
| `odin/rt/check.py`, `odin-bench-speed` | release only | It repeats that test at speed and checks that 15 report lines exist. The limits already run above |
| `odin/smb/controls.py`, bench | release only | It checks only that three timing lines exist. It has no limit |
| `odin/pitch/check.py`, `release-timings` | release only | Same: four timing lines, no limit |

`odin/smb` has no real-time limit in any test, so nothing there needs optimized code.

## Static check `verify:check-modes`

`tests/check_modes/check.py [--root DIR]` compiles nothing. It reads `mise.toml` and all tracked or new `.py` and `.sh` files outside `vendor/`, `.agents/` and `tests/check_modes/`, skips symlinks, and parses Python with `ast`. Each failure prints rule, file and line.

- R1. In Python, a string that equals `speed` or contains `-o:speed`, `-o:size` or `-o:aggressive` is allowed only inside the arguments of `check_modes.select(...)` or in the body of `if check_modes.release():`. Docstrings are ignored. Comparisons are not: `mode == "speed"` is how a check gets skipped silently. In `mise.toml` and shell files those flags are never allowed.
- R2. A Python list with `"odin"` followed by `"build"`, `"test"` or `"run"` must contain `*PLAIN`, `*flags` or a string with `-o:` in that same list, unless it is in the body of `if check_modes.release():`. An `odin build|test|run` in `mise.toml` or a shell file must contain `$flag` or `-o:none`. Exempt: `build:cli` and `build:port-raven`.
- R3. Every Python list inside `check_modes.select(...)` must contain `*PLAIN` or a string with `-o:`. An empty list, or one with only `-custom-attribute`, means `-o:minimal`. A bare `PLAIN` is fine.
- R4. In `mise.toml` and shell files a call of `check_modes.py` or `odin_flags.py` has the form `name=$(...) || exit 2`.
- R5. The variable name appears only in the helper, `tests/check_modes/` and the `env` of `test:release`.
- R6. `test:release` is exactly the task below, and `test` depends on `verify:check-modes`.
- R7. The scan must see at least 25 tasks, 40 Python Odin commands, 4 Odin commands in `mise.toml` and 15 files that import a helper. Otherwise it fails.

It finds literal text only. A flag built from pieces, or a `flags` variable with a wrong value from outside `select`, needs review; A3 covers the current scripts.

```toml
[tasks."verify:check-modes"]
description = "Check that only the release setting compiles optimized checks, with rejected controls"
run = [
  "python3 -B tests/check_modes/test_check.py",
  "python3 -B tests/check_modes/check.py",
]

[tasks."test:release"]
description = "Run the whole suite as the release check, with optimized builds"
env = { ODIN_CHECK_RELEASE = "1" }
run = "mise run test"
```

`test:release` must use `run`. With `depends` mise does not pass the variable on (tried here).

## Acceptance tests

- A1. `test_check.py`, helper table, derived from the user's rule: unset and empty give `none`; `1` gives `none speed`; `0`, `2`, `true`, `yes`, `" 1"` and `"1 "` exit 2 with empty stdout. `odin_flags.py` gives `-o:none`, `-o:none`, an empty line, and exit 2.
- A2. `test_check.py`, mutation controls. Each edits one place in a temporary copy that passes, and names the rule that must fail:
  - M1 (R1): `MODES` in `odin/dsp/fft_check.py` becomes `(("debug", PLAIN), ("speed", ["-o:speed"]))`.
  - M2 (R1): `if check_modes.release():` in `odin/rt/check.py` becomes `if True:`.
  - M3 (R2): `*PLAIN` is removed from one replay build in `odin/dsp/formal_check.py`.
  - M4 (R3): `PLAIN` in the `select` of `odin/fx/eq/gate.py` becomes `[]`; separately, `*PLAIN` is removed from the `select` list in `odin/fx/compare/run.py`.
  - M5 (R4): `|| exit 2` is removed from `test:rt-native`.
  - M6 (R5): a Python file reads the variable itself.
  - M7 (R6): `test:release` loses its `env`; separately, `test` loses the dependency.
  - M8 (R7): a tree with an empty `[tasks.test]` fails.
  - M9 (A1): a helper whose default returns both modes fails the table.
- A3. Command lists. A script in the notes directory replaces `subprocess` with a recorder and lists each changed script's `odin build|test|run` commands three ways (run the three `compare/run.py` scripts directly, once per mode, because their callers start them as subprocesses): base commit (`git archive` into `$TMPDIR`), default, release. Release equals base apart from scratch paths. Every default command has `-o:none` and no other mode. Where a script stops early under the recorder, say which commands were compared by reading instead.
- A4. Switch proof with one small package: call `compare_primitives()` from `odin/dsp/primitives_check.py`. Default: one build, one comparison line. With `1`: two of each. With `yes`: an error and no build.
- A5. `mise run test:dsp`, `test:fx`, `test:analyzer` and `verify:check-modes` pass in the default setting, one after the other.

Already run for this design, all passing at `-o:none`: `odin/rt` (69 tests), `odin/dsp` (33), `odin/fx` (4), `odin/fx/consumer` (7), `odin/fx/eq` (3), `odin/fx/eq/consumer` (4), `odin/fx/delay` (2), `odin/fx/delay/consumer` (4). No test that passes in one mode only is known. Optimized builds were not run.

## Instructions

Keep the position of each flag in its command, the labels and the log names. Every Python script below gets this, with `ROOT` or the file's own depth, before use. Use `append`, so that `scripts/` cannot shadow a local module:

```python
sys.path.append(str(Path(__file__).resolve().parents[N] / "scripts"))
import check_modes  # noqa: E402        (only if used)
from odin_flags import PLAIN  # noqa: E402
```

1. Copy the helper with `cp` and confirm with `cmp`. Add `scripts/odin_flags.py`.
2. `odin/dsp/check.py`: replace the two `odin test` lines with a spliced comprehension over `check_modes.select(("test-debug", PLAIN), ("test-optimized", ["-o:speed"]))`, with `*flags` between the define and `-out:`. Add `*PLAIN` to `oracle_compare` and `consumer`.
3. `odin/dsp/fft_check.py`, `primitives_check.py`: `MODES = check_modes.select(("debug", PLAIN), ("speed", ["-o:speed"]))`, loop `for mode, flags in MODES`, end the command with `*flags`, delete the `if mode == 'speed'` lines. `formal_check.py`: `*PLAIN` in the three replay builds.
4. `odin/fx/check.py`: `MODES = check_modes.select(("checked", [*PLAIN, "-custom-attribute:raven_checked,raven_wrap"]), ("optimized", ["-o:speed"]))` for both loops. Pass the mode to `compare/run.py` as an argument and remove `FX_OPTIMIZED`.
5. `odin/fx/compare/run.py`, `odin/fx/eq/compare/run.py`, `odin/fx/delay/compare/run.py`: `flags = dict(check_modes.select(...))[mode]`, where `mode` is the first argument or `checked`. Labels: `optimized` for fx, `speed` for the other two. The checked flags are `[*PLAIN, "-custom-attribute:raven_checked,raven_wrap"]` for fx, as in instruction 4, and `PLAIN` for the other two. Put `*flags` last inside the command list; eq and delay now append with `+ (...)`, which R2 rejects. A mode that is not planned then raises `KeyError`. Keep `mutate` as the second argument of eq.
6. `odin/fx/eq/gate.py`, `odin/fx/delay/gate.py`: the mode table through `select` (delay keeps its attribute after `*PLAIN`), `*flags` inside the list, `*PLAIN` in the replay build. The eq audio mutation stays on `checked`.
7. `odin/fx/analyzer/gate.py`: the loop runs over `("replay", ..., PLAIN)` followed by one `consumer-<label>` per entry of `select(("debug", PLAIN), ("speed", ["-o:speed"]))`. Replace `+ flags` after the build command (line 45) with `*flags` inside the list, for R2. `oracle_compare.py`: same table, `*flags`; the last line prints the labels that ran instead of "both builds".
8. `odin/fx/replay/check.py`: `*PLAIN` in `build`.
9. `odin/pitch/check.py`: the default suite list is the `none` entry only. It has every define of `debug`. Under `if check_modes.release():` the list is today's three. Rename the loop variable to `flags` and splice it. Add `*PLAIN` to the three other harness builds. Put the whole `release-timings` step under `if check_modes.release():`; otherwise print `SKIP release-timings: runs only with ODIN_CHECK_RELEASE=1` without calling `ok`. `timing_lines = []` stays outside. To satisfy R5, build that text from `check_modes.VARIABLE`.
10. `odin/rt/check.py`: `*PLAIN` in the package tests, the replay build and the mutant build. Wrap the body of `check_timing` in `if check_modes.release():` and print the same SKIP line in the `else`. The guard must be inside the function, because R1 looks at the enclosing body and not at callers. Keep `complete_timing`.
11. `odin/smb/controls.py`: loop over `check_modes.modes()` for the clean baseline, with the names `clean` and `clean-<mode>`, and call `require_vec_match` for each. Put the bench under `if check_modes.release():` with a SKIP line. `*PLAIN` in the replay build. Update the docstring.
12. `.riela/workflows/smb-shift/verify.py`: loop over `check_modes.modes()`, `*PLAIN` in the replay build. `pitch-track/verify.py`: `check_modes.modes()`. `rt-engine-loop/replay_probe.py`: `*PLAIN`. `scripts/test_smb.py`: print `check_modes.describe()` instead of `2 modes`.
13. `tests/_port_base_common.py`: append `scripts` to `sys.path` and import `PLAIN`. Import it from there in `negative.py`, `stage2_itf.py` and `stage3_quint_connect.py`, and add `*PLAIN` to their eight Odin commands.
14. `mise.toml`: in `test:rt-native` and `test:rt-reference` put `flag=$(python3 -B scripts/odin_flags.py) || exit 2` before the Odin command and add an unquoted `$flag` to it. Add the two tasks above and add `verify:check-modes` to the `depends` of `test`.
15. Add `tests/check_modes/check.py` and `test_check.py`. Start from the Gekko files, but keep only R1 to R7 and the listed controls: no benchmark table, no `ALLOWED` list, no `--list`. Aim for under 200 lines each.
16. `AGENTS.md`, two lines: "Checks compile with `-o:none`. Only `ODIN_CHECK_RELEASE=1` adds optimized builds, and only `scripts/check_modes.py` reads it." and "Run `mise run test:release` before a release; product builds and benchmarks keep `-o:speed`." Correct the mode statements in `README.md:189`, `odin/pitch/tests.md:6` and `odin/smb/tests.md:87`.
17. Search again for `speed`, `optimi`, `both`, `2 modes`, `== 2` and `len(` in every changed file and its tests. Run A1 to A5, at most two jobs at a time, and write the results to the notes directory. Do not run the whole suite or `test:release`.

## Left open

- `test:release` as a whole is not run in this slice.
- `odin/rt/check.py` is not a mise task, so neither suite runs it. Its caller sets the variable.
- `odin/fx/eq/gate.py:86` runs its tests without `ODIN_TEST_FAIL_ON_BAD_MEMORY`. That gap exists today, and fixing it would change the release commands.
- `.agents/skills/odin-package-design/scripts/deps.py` builds an object without a mode flag to read its import list. It is a shared skill and runs nothing.
- Older reports such as `odin/pitch/review.md` keep the modes they recorded.
