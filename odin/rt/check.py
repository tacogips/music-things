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
LEAN = ["RingBuffer", "RingExtra", "Scheduler", "SchedulerExtra",
        "Transport", "TransportExtra"]
# (spec file, main module, invariant)
QUINT = [("ring", "ring", "safe"), ("scheduler", "scheduler", "safe")]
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


def main():
    for tool in ("mise",):
        if not shutil.which(tool):
            print(f"missing tool: {tool}")
            return 2
    for need in ("bin/raven", f"{PKG}/core", f"{PKG}/spec", f"{PKG}/proofs"):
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
    step("build-cli", ["mise", "run", "build:cli"], 900)

    # Native Odin tests, with exact pass counts required (coverage > 0).
    for pkg, out in (("core", "core-tests"), ("", "tests")):
        target = f"{PKG}/{pkg}".rstrip("/")
        name = "odin-test-" + (pkg or "rt")
        text = step(name, mx + ["odin", "test", target,
                    f"-out:{OUT}/{out}", ATTR], 900,
                    r"Finished \d+ tests?.*successful")
        if text:
            m = re.search(r"Finished (\d+) tests?", text)
            if not m or int(m.group(1)) == 0 or "failed" in text.lower().split("finished")[-1]:
                fail(name, "zero tests or failures reported", f"{OUT}/{name}.log")
    step("odin-check", mx + ["odin", "check", PKG, "-no-entry-point", ATTR], 300)

    # Lean proofs through Raven.
    for f in LEAN:
        step(f"lean-{f}", ["bin/raven", "lean", "prove",
                           f"{PKG}/proofs/{f}.lean"], 900)

    # Raven IR over production Odin.
    step("ir-check", ["bin/raven", "ir", "check", f"{PKG}/core"], 600)
    step("ir-obligations", ["bin/raven", "ir", "obligations", f"{PKG}/core"], 600)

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
                                      "--max-samples", "500", "--max-steps", "32",
                                      "--seed", "42", f"--out-itf={artifact}"], 600)
            if rc != 1 or "[violation]" not in text or w not in text or not artifact.is_file():
                fail(f"quint-witness-{spec}-{w}", "no confirmed counterexample", log)
            else:
                traces.append((spec, artifact))
                ok(f"quint-witness-{spec}-{w}", log)
        if not witnesses(path):
            fail(f"quint-witness-{spec}", "no reachability witnesses (zero coverage)")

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
    for spec, path in traces:
        data = json.loads(path.read_text())
        last = len(data["states"]) - 1
        if last < 1:
            fail(path.name, "no transitions")
            continue
        field = {"ring": "accepted", "scheduler": "cursor"}[spec]
        value = data["states"][last][field]
        value["#bigint"] = str(int(value["#bigint"]) ^ 1)
        tampered = work / ("corrupt-" + path.name)
        tampered.write_text(json.dumps(data))
        name = "itf-tamper-" + path.name
        rc, output, log = run(name, [exe, str(tampered)], 60)
        if (rc != 1 or f"step {last} " not in output or "kind STATE_MISMATCH" not in output
                or f"field {field}:" not in output):
            fail(name, f"expected {field} mismatch at step {last}, got exit {rc}", log)
        else:
            ok(name, log)


if __name__ == "__main__":
    sys.exit(main())
