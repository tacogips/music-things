#!/usr/bin/env python3
"""Verification driver for odin/rt.

Run from the repository root:  mise exec -- python -B odin/rt/check.py

Every step runs in the foreground with a hard timeout. Complete logs go to
.raven/rt/*.log and nothing is generated outside .raven. The script exits
nonzero on any failure, missing tool, missing artifact or zero coverage.
It never invokes `mise run test` (no recursion).
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = os.getcwd()
PKG = "odin/rt"
OUT = ".raven/rt"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
BAD_MEMORY = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
RAVEN = ".raven/raven"
LEAN = ["RingBuffer", "RingExtra", "Scheduler", "SchedulerExtra",
        "Transport", "TransportExtra"]
# (spec file, main module, invariant)
QUINT = [("ring", "ring", "safe"), ("scheduler", "scheduler", "safe"),
         ("clock", "clock", "safe"), ("transport", "transport", "safe")]
SEEDS = [1, 42, 20261215]
results = []


def fail(name, why, log=None):
    results.append((name, "FAIL", why, log))
    print(f"FAIL {name}: {why}" + (f" (log: {log})" if log else ""), flush=True)


def ok(name, log=None):
    results.append((name, "PASS", "", log))
    print(f"PASS {name}" + (f" (log: {log})" if log else ""), flush=True)


def run(name, cmd, timeout=600, expect_nonzero=False):
    """Run cmd in the foreground, tee into a log, return (rc, text, log)."""
    log = f"{OUT}/{name}.log"
    try:
        p = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True,
                           timeout=timeout)
        text = (p.stdout or "") + (p.stderr or "")
        rc = p.returncode
    except subprocess.TimeoutExpired as e:
        text = f"TIMEOUT after {timeout}s\n{e.stdout or ''}{e.stderr or ''}"
        rc = 124
    except FileNotFoundError as e:
        text = f"missing tool: {e}"
        rc = 127
    with open(os.path.join(ROOT, log), "w") as f:
        f.write(f"$ {' '.join(cmd)}\nexit={rc}\n{text}")
    return rc, text, log


def step(name, cmd, timeout=600, must_match=None):
    rc, text, log = run(name, cmd, timeout)
    if rc != 0:
        fail(name, f"exit {rc}", log)
        return None
    if must_match and not re.search(must_match, text):
        fail(name, f"output lacks /{must_match}/", log)
        return None
    ok(name, log)
    return text


def complete_timing(text):
    cases = re.findall(r"scenario=(\w+) frames=(\d+) iterations=256 .*overruns=\d+", text)
    expected = {(scenario, size) for scenario in ("Empty", "Dense", "Wrap", "Seek", "Full_Drain")
                for size in ("64", "128", "512")}
    return len(cases) == len(expected) and set(cases) == expected


def check_timing(mx):
    text = step("odin-bench-speed", mx + ["odin", "test", PKG, f"-out:{OUT}/tests-speed",
                ATTR, BAD_MEMORY, "-o:speed", "-define:ODIN_TEST_LOG_LEVEL=info",
                "-define:ODIN_TEST_NAMES=rt.transport_timing_report"], 900, r"Finished 1 test in .*successful")
    if text is not None and not complete_timing(text):
        fail("odin-bench-speed", "expected each scenario and block size once", f"{OUT}/odin-bench-speed.log")


def main():
    for tool in ("mise",):
        if not shutil.which(tool):
            print(f"missing tool: {tool}")
            return 2
    for need in (f"{PKG}/core", f"{PKG}/spec", f"{PKG}/proofs"):
        if not os.path.exists(os.path.join(ROOT, need)):
            print(f"missing path: {need}")
            return 2
    os.makedirs(os.path.join(ROOT, OUT), exist_ok=True)

    # Earlier failures first (retry guidance).
    pc = os.path.join(ROOT, ".raven/port-check.log")
    if os.path.exists(pc):
        print("previous port-check.log tail:")
        print("".join(open(pc, errors="replace").readlines()[-40:]))

    mx = ["mise", "exec", "--"]
    # Tool presence: odin, quint (standalone Rust-backend CLI), lean via raven.
    step("odin-version", mx + ["odin", "version"], 60, r"dev-2026")
    step("quint-version", mx + ["quint", "--version"], 60, r"^0\.35")
    # Pinned vendor/raven, staged at .raven/raven (AGENTS.md).
    step("build-port-raven", ["mise", "run", "build:port-raven"], 1800)
    if not os.path.exists(os.path.join(ROOT, RAVEN)):
        print(f"missing path: {RAVEN}")
        return 2

    # Native Odin tests, with exact pass counts required (coverage > 0).
    for pkg, out in (("core", "core-tests"), ("", "tests")):
        target = f"{PKG}/{pkg}".rstrip("/")
        name = "odin-test-" + (pkg or "rt")
        text = step(name, mx + ["odin", "test", target,
                    f"-out:{OUT}/{out}", ATTR, BAD_MEMORY], 900,
                    r"Finished \d+ tests?.*successful")
        if text:
            m = re.search(r"Finished (\d+) tests?", text)
            if not m or int(m.group(1)) == 0 or "failed" in text.lower().split("finished")[-1]:
                fail(name, "zero tests or failures reported", f"{OUT}/{name}.log")
    for fixture in ("audit", "passprobe", "tieprobe"):
        for opt in ("none", "speed"):
            name = f"boundary-{fixture}-{opt}"
            step(name, mx + ["odin", "run", f"tests/rt_boundary/{fixture}",
                             f"-out:{OUT}/{name}", f"-o:{opt}", ATTR], 900)
    check_timing(mx)
    step("odin-check",mx + ["odin", "check", PKG, "-no-entry-point", ATTR], 300)

    # Lean proofs through Raven.
    for f in LEAN:
        step(f"lean-{f}", [RAVEN, "lean", "prove",
                           f"{PKG}/proofs/{f}.lean"], 900)

    # Raven IR over production Odin.
    step("ir-check", [RAVEN, "ir", "check", f"{PKG}/core"], 600)
    step("ir-obligations", [RAVEN, "ir", "obligations", f"{PKG}/core"], 600)

    core_bridge()
    codegen_stage()

    # Never consume stale ITF left by a failed or interrupted generation.
    traces = []
    work = Path(tempfile.mkdtemp(prefix="itf.", dir=OUT))
    # Quint: typecheck, invariant under Rust backend, seeded sims.
    for spec, main_mod, inv in QUINT:
        path = f"{PKG}/spec/{spec}.qnt"
        step(f"quint-tc-{spec}", mx + ["quint", "typecheck", path], 300)
        for seed in SEEDS:
            step(f"quint-run-{spec}-{seed}",
                 mx + ["quint", "run", path, "--main", main_mod,
                       "--invariant", inv, "--backend", "rust",
                       "--max-samples", "500", "--max-steps", "32",
                       "--seed", str(seed)], 600, r"No violation found|ok")
        # Reachability witnesses must be violated (coverage is nonzero).
        for w in witnesses(path):
            artifact = work / f"{spec}-{w}.itf.json"
            rc, text, log = run(f"quint-witness-{spec}-{w}",
                                mx + ["quint", "run", path, "--main", main_mod,
                                      "--invariant", w, "--backend", "rust",
                                      *(["--step", "replay_step"] if spec == "transport" else []),
                                      "--max-samples", "500", "--max-steps", "32",
                                      "--seed", "42", f"--out-itf={artifact}"], 600)
            if rc != 1 or "[violation]" not in text or w not in text or not artifact.is_file():
                fail(f"quint-witness-{spec}-{w}", "no confirmed counterexample", log)
            else:
                traces.append((spec, artifact))
                ok(f"quint-witness-{spec}-{w}", log)
        if not witnesses(path):
            fail(f"quint-witness-{spec}", "no reachability witnesses (zero coverage)")
        # Concrete directed traces: fixed action sequences from `run` definitions.
        runs = re.findall(r"^\s*run\s+(directed_\w+)", open(os.path.join(ROOT, path)).read(), re.M)
        if not runs:
            fail(f"quint-directed-{spec}", "no directed runs defined (zero coverage)")
        for d in runs:
            artifact = work / f"directed-{spec}-{d}.itf.json"
            rc, text, log = run(f"quint-directed-{spec}-{d}",
                                mx + ["quint", "test", path, "--main", main_mod,
                                      "--match", f"^{d}$", "--backend", "rust",
                                      f"--out-itf={artifact}"], 600)
            if not artifact.is_file():
                # Some quint versions expand `{test}`/`{seq}` or add a suffix; accept
                # exactly one fresh file carrying the run's name.
                found = sorted(work.glob(f"*{d}*.itf.json"))
                if len(found) == 1:
                    found[0].rename(artifact)
            if rc != 0 or not artifact.is_file():
                fail(f"quint-directed-{spec}-{d}", f"directed run failed (exit {rc})", log)
            else:
                ok(f"quint-directed-{spec}-{d}", log)
                traces.append((spec, artifact))

    # This unrestricted model control intentionally stays outside native replay.
    artifact = work / "review_random_domain.itf.json"
    rc, _, log = run("quint-review-random-domain",
                     mx + ["quint", "test", f"{PKG}/spec/transport.qnt", "--main", "transport",
                           "--match", "^review_random_domain$", "--backend", "rust",
                           f"--out-itf={artifact}"], 600)
    try:
        row = json.loads(artifact.read_text())["states"][-1]
        integer = lambda key: int(row[key]["#bigint"])
        integers = lambda key: [int(x["#bigint"]) for x in row[key]]
        valid = (rc == 0 and integer("m100") == 5000 and integer("pass") == 1
                 and row["pending"] and integers("releases") == [60]
                 and integers("release_offs") == [25] and integers("dispatched") == [1]
                 and integers("offsets") == [25])
    except (OSError, ValueError, KeyError, IndexError, TypeError):
        valid = False
    if valid:
        ok("quint-review-random-domain", log)
    else:
        fail("quint-review-random-domain", "unexpected final model state", log)

    # ITF replay against production Odin plus tamper rejection.
    replay(work, traces)

    bad = [r for r in results if r[1] != "PASS"]
    print(f"\n{len(results) - len(bad)} passed, {len(bad)} failed")
    return 1 if bad else 0


def witnesses(path):
    """Witness invariants are named `witness_*` in the spec."""
    try:
        txt = open(os.path.join(ROOT, path)).read()
    except OSError:
        return []
    return re.findall(r"\bval\s+(witness_\w+)", txt)


def replay(work, traces):
    """Replay real reachability witnesses and random traces, then corrupt their outputs."""
    exe = str(work / "replay")
    if step("replay-build", ["mise", "exec", "--", "odin", "build", f"{PKG}/replay",
                             f"-out:{exe}", ATTR], 600) is None:
        return
    for spec, main_mod, inv in QUINT:
        for seed in SEEDS:
            pattern = f"{spec}-{seed}-{{seq}}.itf.json"
            name = f"itf-gen-{spec}-{seed}"
            if step(name, ["mise", "exec", "--", "quint", "run", f"{PKG}/spec/{spec}.qnt",
                          "--main", main_mod, "--invariant", inv, "--backend", "rust",
                          *(["--step", "replay_step"] if spec == "transport" else []),
                          "--max-samples", "30", "--max-steps", "24", "--seed", str(seed),
                          "--n-traces=12", "--verbosity=1", f"--out-itf={work / pattern}"]) is None:
                continue
            paths = sorted(work.glob(f"{spec}-{seed}-*.itf.json"))
            if len(paths) != 12:
                fail(name, f"expected 12 fresh traces, got {len(paths)}")
            traces.extend((spec, path) for path in paths)
    if not traces:
        fail("itf-replay", "no input traces")
        return
    if step("itf-replay", [exe, *(str(path) for _, path in traces)], 300,
            rf"Replayed {len(traces)} traces \(rt\) leaks=0 bad_frees=0") is None:
        return
    # The staged boundary mutant must diverge from the clean scheduler traces.
    if mutant_exe[0]:
        ties = work / "directed-scheduler-directed_ties.itf.json"
        rc, output, log = run("mutant-replay", [mutant_exe[0], str(ties)], 60)
        if rc == 1 and "STATE_MISMATCH" in output:
            ok("mutant-replay", log)
        else:
            fail("mutant-replay", f"mutant did not diverge on directed_ties (exit {rc})", log)
    else:
        fail("mutant-replay", "no mutant replay binary was built")
    fraction = work / "directed-transport-directed_fraction.itf.json"
    if fraction.is_file():
        data = json.loads(fraction.read_text())
        idx = next((i for i, state in enumerate(data["states"]) if i and state.get("pending")), None)
        if idx is None:
            fail("itf-tamper-pending", "no deferred wrap in directed fraction")
        else:
            data["states"][idx]["pending"] = False
            expect_mismatch(exe, work, fraction, data, "pending", idx, "pending")
    else:
        fail("itf-tamper-pending", "directed fraction trace missing")
    covered = {}
    covered_input = {}
    for spec, path in traces:
        data = json.loads(path.read_text())
        last = len(data["states"]) - 1
        if last < 1:
            fail(path.name, "no transitions")
            continue
        field = SCALAR_FIELDS[spec]
        # Corrupt the scalar in the initial state (step 0) and the final state.
        for idx, label in ((0, "first"), (last, "last")):
            fresh = json.loads(path.read_text())
            value = fresh["states"][idx][field]
            value["#bigint"] = str(int(value["#bigint"]) ^ 1)
            expect_mismatch(exe, work, path, fresh, f"{label}-{field}", idx, field)
        # Corrupt expected list/event-order fields at the first state that has them.
        for lf in LIST_FIELDS[spec]:
            fresh = json.loads(path.read_text())
            idx = next((i for i, s in enumerate(fresh["states"]) if i >= 1 and s[lf]), None)
            if idx is None:
                continue
            value = fresh["states"][idx][lf][0]
            value["#bigint"] = str(int(value["#bigint"]) ^ 1)
            covered[(spec, lf)] = covered.get((spec, lf), 0) + 1
            expect_mismatch(exe, work, path, fresh, f"list-{lf}", idx, lf)
        # Corrupt the action itself (op string) at step 1: replay must refuse it.
        fresh = json.loads(path.read_text())
        fresh["states"][1]["op"] = "tampered_op"
        expect_mismatch(exe, work, path, fresh, "op", 1, None)
        # Corrupt an action input argument at a step whose op consumes it:
        # replay must diverge at exactly that step.  For the ring the bulk
        # count is clamped (min(n, free/available)), so flipping n_in only
        # diverges where the flipped count changes the outcome or the
        # rejected-push flag; a clamped flip (e.g. drain 5 on an empty
        # ring) is indistinguishable in the recorded state by construction.
        ifield, iops = INPUT_FIELDS[spec]
        fresh = json.loads(path.read_text())
        idx = next((i for i, st in enumerate(fresh["states"])
                    if i >= 1 and st.get("op") in iops
                    and input_flip_changes(spec, fresh["states"], i)), None)
        if idx is not None:
            value = fresh["states"][idx][ifield]
            value["#bigint"] = str(int(value["#bigint"]) ^ 1)
            covered_input[spec] = covered_input.get(spec, 0) + 1
            expect_mismatch(exe, work, path, fresh, f"input-{ifield}", idx, None)
    for spec, fields in LIST_FIELDS.items():
        for lf in fields:
            if not covered.get((spec, lf)):
                fail(f"itf-tamper-list-{spec}-{lf}", "no trace exercised this list field (zero coverage)")
    for spec in INPUT_FIELDS:
        if not covered_input.get(spec):
            fail(f"itf-tamper-input-{spec}", "no trace exercised the input field (zero coverage)")


LIST_FIELDS = {"ring": ["out", "model"], "scheduler": ["dispatched", "offsets"],
               "clock": [],
               "transport": ["dispatched", "offsets", "releases", "notes", "queue"]}
SCALAR_FIELDS = {"ring": "accepted", "scheduler": "cursor",
                 "clock": "sample_out", "transport": "m100"}
# (recorded input field, ops that consume it) for input-argument tamper.
INPUT_FIELDS = {
    "ring": ("n_in", {"push_bulk", "pop_bulk", "drain"}),
    "scheduler": ("frames_in", {"process"}),
    "clock": ("tick_in", {"tick_to_sample"}),
    "transport": ("frames_in", {"process"}),
}


def input_flip_changes(spec, states, idx):
    """Would flipping the input argument at step idx change the outcome?

    Only the ring clamps its bulk argument; the other models record the
    argument's effect unclamped, so any consuming step qualifies there.
    """
    if spec != "ring":
        return True
    n = int(states[idx]["n_in"]["#bigint"])
    n2 = n ^ 1
    if n2 < 0 or n2 > 6:
        return True
    prev_len = len(states[idx - 1].get("model") or [])
    if states[idx].get("op") == "push_bulk":
        free = 4 - prev_len
        return min(n, free) != min(n2, free) or (min(n, free) < n) != (min(n2, free) < n2)
    return min(n, prev_len) != min(n2, prev_len)


def expect_mismatch(exe, work, path, data, label, idx, field):
    """Write a corrupted trace; replay must exit 1 at the exact step (and field)."""
    tampered = work / (f"corrupt-{label}-" + path.name)
    tampered.write_text(json.dumps(data))
    name = f"itf-tamper-{label}-" + path.name
    rc, output, log = run(name, [exe, str(tampered)], 60)
    good = rc == 1 and f"step {idx} " in output
    if field is not None:
        good = good and "kind STATE_MISMATCH" in output and f"field {field}:" in output
    if good:
        ok(name, log)
    else:
        fail(name, f"expected rejection at step {idx}" + (f" field {field}" if field else "")
             + f", got exit {rc}", log)


def codegen_stage():
    """Verify the typed Quint adapters committed under odin/rt/replay are fresh.

    Read-only: only `check-codegen` runs here.  Regeneration (`quint codegen`)
    happens explicitly at authoring time whenever a `.qnt` schema changes,
    never inside verification, so drift or hand-edits are detected and no
    generated file is written outside `.raven` during a check run.
    """
    step("quint-check-codegen-clock", [RAVEN, "quint", "check-codegen",
                                       f"{PKG}/replay/raven.model.json"], 600)
    step("quint-check-codegen-transport", [RAVEN, "quint", "check-codegen",
                                           f"{PKG}/replay/transport_adapter/raven.model.json"], 600)
    step("quint-check-codegen-ring", [RAVEN, "quint", "check-codegen",
                                      f"{PKG}/replay/ring_adapter/raven.model.json"], 600)
    step("quint-check-codegen-scheduler", [RAVEN, "quint", "check-codegen",
                                           f"{PKG}/replay/scheduler_adapter/raven.model.json"], 600)


def core_bridge():
    """Extract the production core to Lean/Quint, prove the bridge, and stage a mutant."""
    p = f"{PKG}/core"
    lean, qnt = f"{OUT}/Core.lean", f"{OUT}/core.qnt"
    step("core-extract-lean", [RAVEN, "ir", "extract-lean", p, "-o", lean], 600)
    step("core-check-lean", [RAVEN, "ir", "check-lean", p, lean], 600)
    step("core-olean", [RAVEN, "lean", "olean", lean], 900)
    step("core-extract-quint", [RAVEN, "ir", "extract-quint", p, "-o", qnt], 600)
    step("core-check-quint", [RAVEN, "ir", "check-quint", p, qnt], 600)
    step("core-quint-check", [RAVEN, "quint", "check", qnt], 600)
    checked = f"{OUT}/CoreChecked.lean"
    parts = [lean, "tests/rt_schedule/Bounds.lean", f"{PKG}/proofs/CoreBridge.lean", f"{PKG}/proofs/Boundaries.lean"]
    write_concat(checked, parts)
    step("core-bridge-prove", [RAVEN, "lean", "prove", checked], 900)
    mutant_stage(parts[1:])


def write_concat(dest, parts):
    with open(os.path.join(ROOT, dest), "w") as out:
        for part in parts:
            with open(os.path.join(ROOT, part)) as f:
                out.write(f.read() + "\n")


MUTATION = ("return sample < end", "return sample <= end")


def mutant_stage(proof_parts):
    """Mutate event_due in a staged copy under .raven/rt and demand every layer notice.

    Lean: the unchanged proofs must fail on the re-extracted mutant, naming
    `right_boundary_pending` / `event_due_at_end_false`. Replay: a mutant build of the
    production package must diverge from the clean scheduler traces. Quint: the
    scheduler spec staged against the re-extracted mutant core.qnt must violate
    `safe` under the standalone Rust simulator.
    """
    stage = Path(ROOT, OUT, "mutant")
    shutil.rmtree(stage, ignore_errors=True)
    shutil.copytree(Path(ROOT, PKG), stage / "odin" / "rt",
                    ignore=shutil.ignore_patterns("*.log"))
    link = stage / "vendor"
    link.symlink_to(Path(ROOT, "vendor"))
    link2 = stage / "quint-odin"
    link2.symlink_to(Path(ROOT, "quint-odin"))
    src = stage / "odin" / "rt" / "core" / "decisions.odin"
    text = src.read_text()
    if text.count(MUTATION[0]) != 1:
        fail("mutant-apply", "mutation site not found exactly once")
        return
    src.write_text(text.replace(*MUTATION))
    mcore = f"{OUT}/mutant/odin/rt/core"
    mlean = f"{OUT}/mutant/Core.lean"
    if step("mutant-extract-lean", [RAVEN, "ir", "extract-lean", mcore, "-o", mlean], 600) is None:
        return
    mchecked = f"{OUT}/mutant/CoreChecked.lean"
    write_concat(mchecked, [mlean, *proof_parts])
    rc, text, log = run("mutant-lean-prove", [RAVEN, "lean", "prove", mchecked], 900)
    named = failing_theorems(text, Path(ROOT, mchecked))
    expected = {"event_due_at_end_false", "right_boundary_pending", "event_due_iff"}
    if rc == 0 or not (named & expected):
        fail("mutant-lean-prove",
             f"proofs did not fail by name on the mutant (exit {rc}, failing theorems {sorted(named)})", log)
    else:
        ok("mutant-lean-prove", log)
    exe = f"{OUT}/mutant/replay"
    if step("mutant-replay-build", ["mise", "exec", "--", "odin", "build",
                                    f"{OUT}/mutant/odin/rt/replay", f"-out:{exe}", ATTR], 600) is None:
        return
    mutant_exe[0] = exe
    # Quint leg: re-extract the mutated core to Quint, stage the scheduler
    # spec against it, and require an invariant counterexample.  The mutant
    # event_due (`<=`) dispatches the boundary event one block early, which
    # the independent complete_ok interval filter in scheduler.qnt rejects.
    mquint = f"{OUT}/mutant/core.qnt"
    if step("mutant-extract-quint", [RAVEN, "ir", "extract-quint", mcore, "-o", mquint], 600) is None:
        return
    harness = Path(ROOT, OUT, "mutant", "harness")
    harness.mkdir(parents=True, exist_ok=True)
    spec_text = Path(ROOT, PKG, "spec", "scheduler.qnt").read_text()
    spec_text = spec_text.replace('from "../../../.raven/rt/core"', 'from "../core"')
    (harness / "scheduler.qnt").write_text(spec_text)
    rc, text, log = run("mutant-quint-run",
                        ["mise", "exec", "--", "quint", "run", f"{OUT}/mutant/harness/scheduler.qnt",
                         "--main", "scheduler", "--invariant", "safe", "--backend", "rust",
                         "--max-samples", "500", "--max-steps", "32", "--seed", "42"], 600)
    if rc == 1 and "[violation]" in text and ("safe" in text or "complete_ok" in text):
        ok("mutant-quint-run", log)
    else:
        fail("mutant-quint-run", f"no Quint invariant counterexample on the mutant (exit {rc})", log)


def failing_theorems(text, source):
    """Names of the theorems that own the lines Lean reported as errors.

    Lean error messages carry `file:line:col: error`, not the theorem name, so map the
    line back to the nearest preceding `theorem NAME` in the concatenated source. A name
    printed verbatim in the output also counts.
    """
    lines = source.read_text().splitlines()
    names = set(re.findall(r"\btheorem\s+([\w.']+)", "\n".join(lines)))
    found = {n for n in names if re.search(rf"\b{re.escape(n)}\b", text)}
    for m in re.finditer(r":(\d+):\d+:?\s*error", text):
        for i in range(min(int(m.group(1)), len(lines)) - 1, -1, -1):
            t = re.match(r"\s*theorem\s+([\w.']+)", lines[i])
            if t:
                found.add(t.group(1))
                break
    return found


mutant_exe = [None]


if __name__ == "__main__":
    sys.exit(main())
