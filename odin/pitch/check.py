#!/usr/bin/env python3
"""Strict verification driver for odin/pitch (streaming DYWA tracker).

Run from the repository root:

    mise exec -- python -B odin/pitch/check.py

Every step runs in the foreground with a hard timeout and a complete
log. Evidence (Quint ITF traces, replay protocols, harness binaries,
corrupted-trace controls) is generated fresh in a private temporary
directory under TMPDIR on every run; nothing is reused from earlier
runs. Logs go to .raven/pitch when writable, otherwise to the
temporary directory (recorded in the output). The script exits
nonzero on any failure, missing result, mismatch, stale evidence,
timeout, crash or unexpected failure, and prints the success marker
only after every step passes:

    PITCH_VERIFIED fixtures=15 replay=ok controls=ok
"""
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PKG = "odin/pitch"
PIN = "fd3d57a20411a9884e01310d8dfc867d1c63ee2f"
REF = ROOT / ".raven/port-reference/crates/pitch"
RAVEN = ".raven/raven"
BLOCKS = {0, 1, 255, 256, 300, 768, 1023, 1024, 1792}
ITF_VARS = ["cursor", "emitted", "filled", "n", "op", "remaining", "starts", "total"]
SRC = ROOT / PKG / "pitch.odin"
MUT_ANCHOR = "max(peak_max, -peak_min) * 0.75"
MUT_REPL = "max(peak_max, -peak_min) * 0.99"

results = []
TMP = None
LOGDIR = None
MX = ["mise", "exec", "--"]


def ok(name, note=""):
    results.append((name, "PASS", note))
    print(f"PASS {name}" + (f" {note}" if note else ""), flush=True)


def fail(name, why, log=None):
    results.append((name, "FAIL", why))
    print(f"FAIL {name}: {why}" + (f" (log: {log})" if log else ""), flush=True)


def run(name, cmd, timeout=600, env_extra=None, cwd=None):
    """Run cmd in the foreground, tee into a log, return (rc, text, log)."""
    log = LOGDIR / f"{name}.log"
    env = dict(os.environ)
    if TMP is not None:
        env["TMPDIR"] = str(TMP)
    if env_extra:
        env.update(env_extra)
    try:
        p = subprocess.run(cmd, cwd=cwd or ROOT, capture_output=True, text=True,
                           timeout=timeout, env=env)
        text = (p.stdout or "") + (p.stderr or "")
        rc = p.returncode
    except subprocess.TimeoutExpired as e:
        out = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
        err = e.stderr.decode() if isinstance(e.stderr, bytes) else (e.stderr or "")
        text = f"TIMEOUT after {timeout}s\n{out}{err}"
        rc = 124
    except FileNotFoundError as e:
        text = f"missing tool: {e}"
        rc = 127
    try:
        log.write_text("$ " + " ".join(cmd) + f"\nexit={rc}\n{text}")
    except OSError:
        pass
    return rc, text, log


def step(name, cmd, timeout=600, must_match=None, env_extra=None):
    rc, text, log = run(name, cmd, timeout, env_extra=env_extra)
    if rc != 0:
        fail(name, f"exit {rc}", log)
        return None
    if must_match and not re.search(must_match, text):
        fail(name, f"output lacks /{must_match}/", log)
        return None
    ok(name, f"(log: {log})")
    return text


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def rel(path):
    try:
        return str(Path(path).resolve().relative_to(ROOT))
    except ValueError:
        return str(path)


# ---------------------------------------------------------------- fixtures

def parse_expected_pitches():
    """Strict parse of the pinned pitches.txt: returns (rows, problems)."""
    problems = []
    path = REF / "tests/fixtures/dywa/pitches.txt"
    if not path.is_file():
        return None, [f"missing fixture pitches.txt at {rel(path)}"]
    rows = []
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip():
            problems.append(f"pitches.txt:{lineno} blank line")
            continue
        fields = line.split()
        if len(fields) != 3:
            problems.append(f"pitches.txt:{lineno} expected 3 fields")
            continue
        try:
            w, s, hz = int(fields[0]), int(fields[1]), float(fields[2])
        except ValueError:
            problems.append(f"pitches.txt:{lineno} unparseable row")
            continue
        if not math.isfinite(hz):
            problems.append(f"pitches.txt:{lineno} nonfinite pitch")
        rows.append((w, s, hz))
    if len(rows) != 15:
        problems.append(f"pitches.txt rows={len(rows)} expected 15")
    counts = {}
    for w, s, hz in rows:
        counts[w] = counts.get(w, 0) + 1
    if counts != {1024: 10, 2048: 5}:
        problems.append(f"pitches.txt window counts {counts} expected 10x1024 + 5x2048")
    for w in (1024, 2048):
        starts = [s for (ww, s, _) in rows if ww == w]
        if starts != [k * w for k in range(len(starts))]:
            problems.append(f"pitches.txt window {w} starts not k*W in order: {starts}")
    if len(set((w, s) for w, s, _ in rows)) != len(rows):
        problems.append("pitches.txt duplicate rows")
    return rows, problems


def parse_meta_pitch():
    path = REF / "tests/fixtures/dywa/meta.txt"
    if not path.is_file():
        return None, [f"missing fixture meta.txt at {rel(path)}"]
    lines = [ln for ln in path.read_text().splitlines() if ln.strip()]
    if len(lines) != 1:
        return None, [f"meta.txt lines={len(lines)} expected 1"]
    m = re.fullmatch(r"pitch=([0-9a-f]{16})", lines[0].strip())
    if not m:
        return None, [f"meta.txt malformed: {lines[0]!r}"]
    return int(m.group(1), 16), []


ROW_RE = re.compile(
    r"(\w+) window=(\d+) start=(\d+) hz=(\S+) confidence=(-?\d+)")


def verify_fixture_output(text, meta_hex, expected):
    """Compare harness fixture output against pinned expectations."""
    problems = []
    m = re.search(r"fnv=([0-9a-f]{16}) samples=(\d+)", text)
    if not m:
        problems.append("fixture output lacks fnv/samples line")
    else:
        if int(m.group(2)) != 11025:
            problems.append(f"stimulus samples={m.group(2)} expected 11025")
        if meta_hex is not None and int(m.group(1), 16) != meta_hex:
            problems.append(
                f"FNV mismatch harness={m.group(1)} meta={meta_hex:016x}")
    rows = {}
    for ln in text.splitlines():
        rm = ROW_RE.fullmatch(ln.strip())
        if rm:
            tag, w, s, hz, conf = rm.groups()
            rows.setdefault(tag, []).append(
                (int(w), int(s), float(hz), int(conf)))
    compute = rows.get("compute", [])
    if len(compute) != 15:
        problems.append(f"compute rows={len(compute)} expected 15")
    if expected is not None and len(compute) == len(expected):
        for (w, s, hz, _c), (ew, es, eh) in zip(compute, expected):
            if (w, s) != (ew, es):
                problems.append(f"frame offset window={w} start={s} expected {ew}/{es}")
            if not math.isfinite(hz):
                problems.append(f"window={w} start={s} nonfinite hz")
            elif (hz == 0.0) != (eh == 0.0):
                problems.append(
                    f"zero class window={w} start={s} hz={hz} expected pitch {eh}")
            elif eh != 0.0 and abs(hz - eh) / abs(eh) > 1e-9:
                problems.append(
                    f"relative error window={w} start={s} hz={hz} expected {eh}")
    for tag in ("whole", "chunk300", "single", "mixed"):
        part = rows.get(tag, [])
        # chunk300 rows for both windows are concatenated in one tag.
        if part != compute:
            problems.append(f"partition {tag} differs from compute rows")
    reset_rows = rows.get("resetcompute", [])
    firsts = [r for r in compute if r[1] == 0]
    if reset_rows != firsts:
        problems.append("resetcompute rows differ from first compute rows")
    for ln in text.splitlines():
        cm = re.fullmatch(r"wholecount window=(\d+) written=(\d+)", ln.strip())
        if cm:
            wnamed = int(cm.group(1))
            want = sum(1 for r in compute if r[0] == wnamed)
            if int(cm.group(2)) != want:
                problems.append(
                    f"wholecount window={wnamed} written={cm.group(2)} expected {want}")
    return problems


# ---------------------------------------------------------------- ITF traces

def bigint(value, where):
    if not (isinstance(value, dict) and set(value) == {"#bigint"}
            and isinstance(value["#bigint"], str)
            and re.fullmatch(r"-?\d+", value["#bigint"])):
        raise ValueError(f"{where}: not a #bigint: {value!r}")
    return int(value["#bigint"])


def validate_itf(path):
    """Strict ITF schema validation. Returns list of state dicts with
    plain-int fields (starts as list[int]). Raises ValueError."""
    try:
        doc = json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        raise ValueError(f"{path}: unreadable ITF: {e}")
    if not isinstance(doc, dict) or set(doc) != {"#meta", "vars", "states"}:
        raise ValueError(f"{path}: top-level keys {sorted(doc) if isinstance(doc, dict) else type(doc)}")
    if doc["vars"] != ITF_VARS:
        raise ValueError(f"{path}: vars {doc['vars']} expected {ITF_VARS}")
    meta = doc["#meta"]
    if not isinstance(meta, dict) or meta.get("format") != "ITF" or meta.get("status") != "ok":
        raise ValueError(f"{path}: bad #meta {meta!r}")
    if not str(meta.get("source", "")).endswith("tracker.qnt"):
        raise ValueError(f"{path}: #meta source {meta.get('source')!r}")
    raw_states = doc["states"]
    if not isinstance(raw_states, list) or not raw_states:
        raise ValueError(f"{path}: states empty")
    states = []
    for i, raw in enumerate(raw_states):
        where = f"{path} state {i}"
        if not isinstance(raw, dict):
            raise ValueError(f"{where}: not an object")
        idx_meta = raw.get("#meta") or {}
        if idx_meta.get("index") != i:
            raise ValueError(f"{where}: #meta.index {idx_meta.get('index')!r}")
        for var in ITF_VARS:
            if var not in raw:
                raise ValueError(f"{where}: missing var {var}")
        op = raw["op"]
        if op not in ("init", "push", "reset"):
            raise ValueError(f"{where}: bad op {op!r}")
        starts_raw = raw["starts"]
        if not isinstance(starts_raw, list):
            raise ValueError(f"{where}: starts not a list")
        st = {
            "op": op,
            "n": bigint(raw["n"], where + " n"),
            "total": bigint(raw["total"], where + " total"),
            "cursor": bigint(raw["cursor"], where + " cursor"),
            "filled": bigint(raw["filled"], where + " filled"),
            "remaining": bigint(raw["remaining"], where + " remaining"),
            "emitted": bigint(raw["emitted"], where + " emitted"),
            "starts": [bigint(v, where + " starts") for v in starts_raw],
        }
        states.append(st)
    first = states[0]
    if first != {"op": "init", "n": 0, "total": 0, "cursor": 0, "filled": 0,
                 "remaining": 1024, "emitted": 0, "starts": []}:
        raise ValueError(f"{path}: first state is not the zero init state: {first}")
    for i, st in enumerate(states[1:], 1):
        where = f"{path} state {i}"
        if st["op"] == "push":
            if st["n"] not in BLOCKS:
                raise ValueError(f"{where}: push n={st['n']} outside model blocks")
        else:
            if st["n"] != 0:
                raise ValueError(f"{where}: {st['op']} with n={st['n']}")
            if (st["total"], st["cursor"], st["filled"], st["remaining"],
                    st["emitted"], st["starts"]) != (0, 0, 0, 1024, 0, []):
                raise ValueError(f"{where}: {st['op']} post-state not zero state")
        if st["total"] < 0 or st["remaining"] <= 0 or st["cursor"] < 0 or st["cursor"] >= 1024:
            raise ValueError(f"{where}: implausible counters {st}")
    return states


def protocol_lines(states):
    lines = []
    for st in states[1:]:
        starts = ",".join(str(s) for s in st["starts"]) if st["starts"] else "-"
        lines.append(
            f"{st['op']} {st['n']} {st['total']} {st['cursor']} {st['filled']} "
            f"{st['remaining']} {st['emitted']} {starts}")
    return lines


def trace_stats(states):
    steps = states[1:]
    return {
        "steps": len(steps),
        "pushes": sum(1 for s in steps if s["op"] == "push"),
        "resets": sum(1 for s in steps if s["op"] == "reset"),
        "multi": sum(1 for s in steps if len(s["starts"]) > 1),
        "empty_pushes": sum(1 for s in steps if s["op"] == "push" and s["n"] == 0),
        "max_total": max((s["total"] for s in states), default=0),
        "wrap": any(s["op"] == "push" and s["filled"] == 1024 and s["cursor"] == 0
                    for s in steps),
    }


def replay_protocol(harness, lines, name):
    proto = TMP / f"proto-{name}.txt"
    proto.write_text("\n".join(lines) + "\n")
    return run(f"replay-{name}", [str(harness), "replay", str(proto)], 120)


# ---------------------------------------------------------------- main steps

def check_pin_archive():
    name = "pin-archive"
    if not REF.is_dir():
        fail(name, f"missing archived reference at {rel(REF)} (run: mise run port:reference)")
        return
    rc, text, log = run(name, ["git", "cat-file", "-e", PIN], 60)
    if rc != 0:
        fail(name, f"pinned commit {PIN} not present in this repository", log)
        return
    tar_path = TMP / "pin-source.tar"
    log = LOGDIR / f"{name}.log"
    try:
        p = subprocess.run(["git", "archive", f"--output={tar_path}", PIN, "crates/pitch"],
                           cwd=ROOT, capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        fail(name, "git archive of pin timed out", log)
        return
    log.write_text(f"$ git archive {PIN} crates/pitch\nexit={p.returncode}\n{p.stdout or ''}{p.stderr or ''}")
    if p.returncode != 0 or not tar_path.is_file():
        fail(name, f"git archive of pin failed: {(p.stderr or '')[:200]}", log)
        return
    dest = TMP / "pin-exact"
    dest.mkdir(exist_ok=True)
    with tarfile.open(tar_path) as tf:
        tf.extractall(dest, filter="data")
    pinned = dest / "crates/pitch"
    archived = {str(p.relative_to(REF)): p for p in REF.rglob("*") if p.is_file()}
    fresh = {str(p.relative_to(pinned)): p for p in pinned.rglob("*") if p.is_file()}
    if set(archived) != set(fresh):
        fail(name, f"archived file set differs from pin: "
                   f"only-archived={sorted(set(archived)-set(fresh))[:3]} "
                   f"only-pin={sorted(set(fresh)-set(archived))[:3]}", log)
        return
    for relpath in sorted(archived):
        if archived[relpath].read_bytes() != fresh[relpath].read_bytes():
            fail(name, f"archived bytes differ from pin: {relpath}", log)
            return
    # Fixture budget from tests/fixture_budget.rs (600_000 bytes ceiling).
    total = sum(p.stat().st_size for p in (REF / "tests/fixtures").rglob("*") if p.is_file())
    if total > 600_000:
        fail(name, f"fixture budget exceeded: {total} > 600000", log)
        return
    ok(name, f"files={len(archived)} fixture_bytes={total} (log: {log})")


def main():
    global TMP, LOGDIR
    if not shutil.which("mise"):
        print("missing tool: mise (run via: mise exec -- python -B odin/pitch/check.py)")
        return 2
    TMP = Path(tempfile.mkdtemp(prefix="pitch-check."))
    # Logs: prefer .raven/pitch (AGENTS.md) when writable in this
    # environment; otherwise keep them in the private temp directory.
    LOGDIR = TMP / "logs"
    LOGDIR.mkdir()
    log_note = "sandbox: .raven not writable, logs in temp dir"
    try:
        probe_dir = ROOT / ".raven" / "pitch"
        probe_dir.mkdir(exist_ok=True)
        probe = probe_dir / ".check-write-probe"
        probe.write_text("probe\n")
        probe.unlink()
        LOGDIR = probe_dir
        log_note = ".raven/pitch"
    except OSError:
        pass
    # Sandbox fallback: if mise's state/cache dirs are unwritable
    # (worker sandbox), redirect them under TMP for child mise
    # processes. Installed tools (data dir) are untouched.
    def _writable_dir(path):
        try:
            path.mkdir(parents=True, exist_ok=True)
            probe = path / ".pitch-probe"
            probe.write_text("x\n")
            probe.unlink()
            return True
        except OSError:
            return False

    if "MISE_STATE_DIR" not in os.environ:
        state_dir = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "mise"
        if not _writable_dir(state_dir):
            os.environ["MISE_STATE_DIR"] = str(TMP / "mise-state")
            print(f"pitch check: mise state dir unwritable, using {os.environ['MISE_STATE_DIR']}", flush=True)
    if "MISE_CACHE_DIR" not in os.environ:
        cache_dir = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "mise"
        if not _writable_dir(cache_dir):
            os.environ["MISE_CACHE_DIR"] = str(TMP / "mise-cache")
            print(f"pitch check: mise cache dir unwritable, using {os.environ['MISE_CACHE_DIR']}", flush=True)
    print(f"pitch check: tmp={TMP} logdir={log_note}", flush=True)

    step("odin-version", MX + ["odin", "version"], 60, r"dev-2026")
    step("quint-version", MX + ["quint", "--version"], 60, r"0\.35")
    if not (ROOT / RAVEN).exists():
        step("build-port-raven", ["mise", "run", "build:port-raven"], 1800)
    if not (ROOT / RAVEN).exists():
        fail("raven-binary", f"missing {RAVEN} (run: mise run build:port-raven)")
        print(f"PITCH_FAILED failures={sum(1 for r in results if r[1]=='FAIL')}")
        return 1

    check_pin_archive()

    # Pinned expectations.
    expected, problems = parse_expected_pitches()
    meta_hex, meta_problems = parse_meta_pitch()
    problems += meta_problems
    if problems:
        fail("fixture-expectations", "; ".join(problems))
    else:
        ok("fixture-expectations", "rows=15 meta=ok")

    # Production package must not import anything (headless, stdlib-free
    # beyond Odin builtins); the harness separately proves the public
    # API is importable from an external package.
    prod_imports = [ln.strip() for ln in SRC.read_text().splitlines()
                    if ln.strip().startswith("import ")]
    if prod_imports:
        fail("package-deps", f"production pitch.odin has imports: {prod_imports}")
    else:
        ok("package-deps", "pitch.odin imports=none harness=external consumer")

    # Internal helpers must not be exported: file-local helpers carry
    # @(private = "file"), test-visible package helpers carry
    # @(private = "package"). The harness (external consumer) build
    # below proves the designed public surface remains usable.
    src_lines = SRC.read_text().splitlines()
    vis_problems = []
    for helper, want in (
        ("is_finite_f64", "package"), ("is_finite_f32", "package"),
        ("saturate_i32", "package"), ("abs_trunc_f64", "package"),
        ("apply_dynamic", "package"),
        ("abs_f64", "file"), ("byte_range", "file"),
        ("ranges_overlap", "file"), ("slice_range_overlaps", "file"),
        ("tracker_range_overlaps", "file"), ("storage_overlaps", "file"),
        ("frames_at", "file"), ("input_overlaps_tracker", "file"),
        ("finish", "file"), ("wavelet", "file"),
    ):
        decl = [i for i, ln in enumerate(src_lines)
                if re.match(rf"^{re.escape(helper)} :: proc\b", ln)]
        if len(decl) != 1:
            vis_problems.append(f"{helper}: declarations={len(decl)}")
            continue
        prev = src_lines[decl[0] - 1] if decl[0] > 0 else ""
        if f'@(private = "{want}")' not in prev:
            vis_problems.append(f"{helper}: preceding line {prev.strip()!r}")
    if vis_problems:
        fail("package-visibility", "; ".join(vis_problems))
    else:
        ok("package-visibility", "helpers=15 private(file=10,package=5)")

    # External-consumer visibility probe (compiler-checked, not just
    # textual): a fresh probe package under TMP imports pitch via a
    # collection and must be rejected for a file-private helper while
    # the designed public surface still compiles. Both outcomes are
    # required; a probe that compiles the helper reference fails.
    probe_dir = TMP / "visprobe"
    probe_dir.mkdir(exist_ok=True)
    probe_src = probe_dir / "main.odin"
    probe_src.write_text(
        'package main\n'
        'import pitch "pitch:pitch"\n'
        'main :: proc() { _ = pitch.wavelet }\n')
    rc, text, log = run(
        "package-visibility-external-neg",
        MX + ["odin", "check", str(probe_dir),
              f"-collection:pitch={ROOT / 'odin'}", "-vet"], 300)
    if rc == 0 or "'wavelet' is not declared by 'pitch'" not in text:
        fail("package-visibility-external",
             f"external probe not rejected precisely (exit={rc})", log)
    else:
        probe_src.write_text(
            'package main\n'
            'import pitch "pitch:pitch"\n'
            'main :: proc() {\n'
            '\tc := pitch.Config{sample_rate = 44100, window = 1024, hop = 256}\n'
            '\tstorage: pitch.Storage\n'
            '\tstatus: pitch.Status\n'
            '\test: pitch.Estimate\n'
            '\tframe: pitch.Frame\n'
            '\tstate: pitch.State\n'
            '\ttracker: pitch.Tracker\n'
            '\t_ = c\n\t_ = storage\n\t_ = status\n\t_ = est\n'
            '\t_ = frame\n\t_ = state\n\t_ = tracker\n'
            '\t_ = pitch.init\n\t_ = pitch.deinit\n\t_ = pitch.reset\n'
            '\t_ = pitch.snapshot\n\t_ = pitch.required\n'
            '\t_ = pitch.push\n\t_ = pitch.compute\n'
            '}\n')
        rc, text, log = run(
            "package-visibility-external-pos",
            MX + ["odin", "check", str(probe_dir),
                  f"-collection:pitch={ROOT / 'odin'}", "-vet"], 300)
        if rc != 0:
            fail("package-visibility-external",
                 f"public-surface probe failed to compile (exit={rc})", log)
        else:
            ok("package-visibility-external",
               "wavelet rejected externally, public surface compiles")

    step("odin-check", MX + ["odin", "check", PKG, "-no-entry-point", "-vet"], 300)
    # The harness is an external consumer; vet it too so shadow/unused
    # declarations cannot hide behind non-vet builds.
    step("harness-check", MX + ["odin", "check", f"{PKG}/harness", "-vet"], 300)

    # Native Odin tests: debug (bad-memory trapping), none and speed,
    # all under -vet (mirrors the verify driver's -vet modes).
    test_count = None
    for label, extra in (("debug", ["-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]),
                         ("none", ["-vet", "-o:none", "-define:ODIN_TEST_TRACK_MEMORY=true",
                                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]),
                         ("speed", ["-vet", "-o:speed", "-define:ODIN_TEST_TRACK_MEMORY=true",
                                    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"])):
        name = f"odin-test-{label}"
        text = step(name, MX + ["odin", "test", PKG, f"-out:{TMP}/pitch-test-{label}"] + extra,
                    900, r"All tests were successful")
        if text:
            m = re.search(r"Finished (\d+) tests?", text)
            if not m or int(m.group(1)) < 16:
                fail(name, f"test count missing/too small: {m.group(1) if m else None}")
            elif test_count is None:
                test_count = int(m.group(1))
            elif int(m.group(1)) != test_count:
                fail(name, f"test count differs across modes: {m.group(1)} != {test_count}")

    # Lean proof with axiom audit.
    raven_env = {"RAVEN_LEAN_OLEAN": str(TMP / "olean"),
                   "RAVEN_LEAN_OUT": str(TMP / "raven-out")}
    (TMP / "olean").mkdir(exist_ok=True)
    (TMP / "raven-out").mkdir(exist_ok=True)
    lean_re = r"axiom audit ok: .*\(\d+ declarations, \d+ theorems, only"
    rc, lean_text, log = run("lean-prove",
                             [str(ROOT / RAVEN), "lean", "prove", f"{PKG}/Tracker.lean"],
                             900, env_extra=raven_env)
    if rc != 0 or not re.search(lean_re, lean_text):
        # Retry once in a staged tree with a real writable .raven
        # (worker-sandbox fallback; staged copies are byte-identical
        # to the repo files). The retry must pass the same strict
        # axiom-audit check below; a double failure stays a failure.
        stage = TMP / "lean-run"
        (stage / "odin" / "pitch").mkdir(parents=True, exist_ok=True)
        (stage / ".raven" / "audit").mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / PKG / "Tracker.lean", stage / "odin" / "pitch" / "Tracker.lean")
        shutil.copytree(ROOT / "lean-odin", stage / "lean-odin", dirs_exist_ok=True)
        stage_env = {"RAVEN_LEAN_OLEAN": str(stage / ".raven" / "olean"),
                     "RAVEN_LEAN_OUT": str(stage / ".raven")}
        rc, lean_text, log = run(
            "lean-prove-sandbox-retry",
            [str(ROOT / RAVEN), "lean", "prove", f"{PKG}/Tracker.lean"],
            900, env_extra=stage_env, cwd=stage)
        print("lean-prove: staged-tree retry (exit %d)" % rc, flush=True)
        if rc != 0 or not re.search(lean_re, lean_text):
            fail("lean-prove", f"exit {rc}", log)
            lean_text = None
        else:
            ok("lean-prove", f"(log: {log})")
    else:
        ok("lean-prove", f"(log: {log})")
    if lean_text:
        m = re.search(r"\((\d+) declarations, (\d+) theorems", lean_text)
        if m and (int(m.group(1)) < 40 or int(m.group(2)) < 25):
            fail("lean-prove", f"proof too small: declarations={m.group(1)} theorems={m.group(2)}")
        elif m:
            ok("lean-proof-size", f"declarations={m.group(1)} theorems={m.group(2)}")

    # Quint: check, directed tests with ITF export, seeded run, TLC.
    step("quint-check", [str(ROOT / RAVEN), "quint", "check", f"{PKG}/tracker.qnt"], 300)
    step("quint-test", MX + ["quint", "test", f"{PKG}/tracker.qnt", "--backend=rust",
                             "--seed=41", "--match=Test$",
                             f"--out-itf={TMP}/itf-{{test}}.json"],
         600, r"4 passing")
    step("quint-run", MX + ["quint", "run", f"{PKG}/tracker.qnt", "--backend=rust",
                            "--seed=41", "--max-samples=500", "--max-steps=60",
                            "--invariant=safe", f"--out-itf={TMP}/itf-seeded.json"],
         600, r"\[ok\] No violation found")
    rc, tlc_text, log = run(
        "quint-tlc",
        [str(ROOT / RAVEN), "quint", "verify", f"{PKG}/tracker.qnt",
         "--backend", "tlc", "--invariant", "safe"],
        900, env_extra=raven_env)
    if rc != 0 or "No violation found" not in tlc_text:
        # Retry once behind a GENERATED mktemp shim (in TMP, never
        # checked in) that rewrites bare/relative templates under a
        # private space-free temp root, from a staged workdir. This
        # covers macOS mktemp ignoring TMPDIR / unwritable confstr
        # temp dirs in sandboxes. The retry must pass the same
        # strict "No violation found" check below; no skip is taken
        # (a socket-bind denial still fails the step, as it must).
        real_mktemp = shutil.which("mktemp") or "/usr/bin/mktemp"
        # Apalache's launcher word-splits paths with spaces, so the
        # retry temp root must be space-free: prefer /tmp.
        tlc_base = Path("/tmp") if Path("/tmp").is_dir() else TMP
        tlc_root = Path(tempfile.mkdtemp(prefix="pitch-tlc.", dir=str(tlc_base)))
        shim_dir = tlc_root / "shimbin"
        shim_dir.mkdir(exist_ok=True)
        tlc_tmp = tlc_root / "tlc-temp"
        tlc_tmp.mkdir(exist_ok=True)
        shim = shim_dir / "mktemp"
        shim.write_text(
            "#!/bin/bash\n"
            f"REAL='{real_mktemp}'\n"
            f"DIR='{tlc_tmp}'\n"
            "args=()\n"
            "has_template=0\n"
            "take_next=0\n"
            'for a in "$@"; do\n'
            '  if [ "$take_next" = 1 ]; then\n'
            '    case "$a" in */*) args+=("$a") ;; *) args+=("$DIR/$a.XXXXXXXXXX") ;; esac\n'
            "    has_template=1; take_next=0; continue\n"
            "  fi\n"
            '  case "$a" in\n'
            "    -t) take_next=1 ;;\n"
            '    *XXX*) has_template=1; case "$a" in */*) args+=("$a") ;; *) args+=("$DIR/$a") ;; esac ;;\n'
            '    *) args+=("$a") ;;\n'
            "  esac\n"
            "done\n"
            'if [ "$has_template" = 0 ]; then args+=("$DIR/mktemp.XXXXXXXXXX"); fi\n'
            'exec "$REAL" "${args[@]}"\n')
        shim.chmod(0o755)
        shim_env = dict(raven_env)
        shim_env["PATH"] = f"{shim_dir}:{os.environ.get('PATH', '')}"
        # Apalache also writes ./_apalache-out under the cwd; run
        # the retry from a staged workdir with the absolute spec.
        stage2 = tlc_root / "work"
        (stage2 / "_apalache-out").mkdir(parents=True, exist_ok=True)
        rc, tlc_text, log = run(
            "quint-tlc-sandbox-retry",
            [str(ROOT / RAVEN), "quint", "verify", str(ROOT / PKG / "tracker.qnt"),
             "--backend", "tlc", "--invariant", "safe"],
            900, env_extra=shim_env, cwd=stage2)
        print("quint-tlc: sandbox mktemp-shim retry (exit %d)" % rc, flush=True)
        if rc != 0 or "No violation found" not in tlc_text:
            fail("quint-tlc", f"exit {rc}", log)
        else:
            ok("quint-tlc", f"(log: {log})")
    else:
        ok("quint-tlc", f"(log: {log})")

    # Build the external harness (debug-opt for fixture/replay, speed for bench).
    harness = TMP / "harness"
    rc, _text, log = run("harness-build",
                         MX + ["odin", "build", f"{PKG}/harness", f"-out:{harness}"], 600)
    if rc == 0 and harness.is_file():
        ok("harness-build", f"(log: {log})")
        harness_ok = harness
    else:
        fail("harness-build", f"exit {rc}", log)
        harness_ok = None
    return finish(harness_ok, expected, meta_hex, test_count)


def finish(harness, expected, meta_hex, test_count):
    TMP2 = TMP
    # Fixture parity against the pinned originals (collective 15 rows).
    fixture_text = None
    if harness is not None:
        rc, text, log = run("fixture", [str(harness), "fixture"], 300)
        if rc != 0:
            fail("fixtures", f"harness fixture exit {rc}", log)
        else:
            fixture_text = text
            problems = verify_fixture_output(text, meta_hex, expected)
            if problems:
                fail("fixtures", "; ".join(problems[:4]), log)
            else:
                ok("fixtures", "fixtures=15 fnv=ok partitions=ok (log: %s)" % rel(log))
    else:
        fail("fixtures", "harness build failed")

    # Allocator counts measured externally through a delegating counter.
    if harness is not None:
        rc, text, log = run("allocprobe", [str(harness), "allocprobe"], 300)
        m = re.search(r"allocprobe alloc=(\d+) alloc_non_zeroed=(\d+) resize=(\d+) free=(\d+) other=(\d+)", text)
        if rc != 0 or not m:
            fail("allocprobe", f"exit={rc} output unparseable", log)
        elif any(int(g) != 0 for g in m.groups()):
            fail("allocprobe", f"nonzero allocator counts {m.groups()}", log)
        else:
            ok("allocprobe", "alloc=0 resize=0 free=0 (log: %s)" % rel(log))

    # Release timings from the speed harness build.
    harness_speed = TMP / "harness-speed"
    rc, text, log = run("harness-build-speed",
                          MX + ["odin", "build", f"{PKG}/harness", f"-out:{harness_speed}", "-o:speed"], 600)
    timing_lines = []
    if rc != 0:
        fail("release-timings", f"speed harness build exit {rc}", log)
    else:
        rc, text, log = run("bench", [str(harness_speed), "bench"], 600)
        found = {}
        for ln in text.splitlines():
            m = re.fullmatch(r"timing name=(\w+) iterations=(\d+) elapsed_ms=(\S+) sink=(\S+)", ln.strip())
            if m:
                found[m.group(1)] = (int(m.group(2)), float(m.group(3)))
                timing_lines.append(ln.strip())
        want = {"compute_voiced": 2000, "compute_silence": 2000,
                "push_voiced": 50, "push_silence": 50}
        if rc != 0 or found.keys() != want.keys() or any(found[k][0] != v for k, v in want.items()) \
                or any(not math.isfinite(v[1]) or v[1] < 0 for v in found.values()):
            fail("release-timings", f"incomplete timing set: {sorted(found)}", log)
        else:
            ok("release-timings", "cases=4 " + " ".join(
                f"{k}={found[k][1]:.3f}ms" for k in sorted(found)) + f" (log: {rel(log)})")

    # Quint ITF replay against actual Odin, every step.
    traces = {}
    itf_files = {"wrapTest": TMP / "itf-wrapTest.json", "overlapTest": TMP / "itf-overlapTest.json",
                 "multiTest": TMP / "itf-multiTest.json", "resetTest": TMP / "itf-resetTest.json",
                 "seeded": TMP / "itf-seeded.json"}
    replay_ok = True
    for tname, path in itf_files.items():
        if not path.is_file() or path.stat().st_size == 0:
            fail(f"itf-{tname}", "missing/empty ITF evidence")
            replay_ok = False
            continue
        try:
            states = validate_itf(path)
        except ValueError as e:
            fail(f"itf-{tname}", str(e))
            replay_ok = False
            continue
        traces[tname] = states
    if harness is None:
        replay_ok = False
    coverage_problems = []
    if replay_ok:
        for tname, states in traces.items():
            stats = trace_stats(states)
            rc, text, log = replay_protocol(harness, protocol_lines(states), tname)
            m = re.search(r"REPLAY_OK steps=(\d+) pushes=(\d+) resets=(\d+) multi=(\d+) max_total=(\d+)", text)
            if rc != 0 or not m:
                fail(f"replay-{tname}", f"exit={rc} {(text.strip().splitlines() or [''])[-1][:160]}", log)
                replay_ok = False
                continue
            got = {"steps": int(m.group(1)), "pushes": int(m.group(2)),
                   "resets": int(m.group(3)), "multi": int(m.group(4)),
                   "max_total": int(m.group(5))}
            want = {k: stats[k] for k in ("steps", "pushes", "resets", "multi", "max_total")}
            if got != want:
                fail(f"replay-{tname}", f"harness counts {got} != ITF {want}", log)
                replay_ok = False
            else:
                ok(f"replay-{tname}", f"steps={got['steps']} pushes={got['pushes']} "
                                     f"resets={got['resets']} multi={got['multi']}")
        # Non-trivial directed + seeded coverage requirements.
        def any_state(pred):
            return any(pred(s) for states in traces.values() for s in states)
        checks = {
            "wrap": trace_stats(traces.get("seeded", []))["wrap"] if "seeded" in traces else False,
            "reset": any_state(lambda s: s["op"] == "reset"),
            "empty_push": any_state(lambda s: s["op"] == "push" and s["n"] == 0 and s in traces.get("multiTest", [])),
            "multi_output": any(len(s["starts"]) > 1 for s in traces.get("multiTest", [])),
            "overlap_remaining1": any(s["remaining"] == 1 for s in traces.get("overlapTest", [])),
        }
        seeded_stats = trace_stats(traces.get("seeded", [])) if "seeded" in traces else {}
        if seeded_stats.get("steps", 0) < 50 or seeded_stats.get("pushes", 0) < 20 \
                or seeded_stats.get("resets", 0) < 10 or seeded_stats.get("multi", 0) < 5 \
                or seeded_stats.get("max_total", 0) <= 3000:
            checks["seeded_coverage"] = False
        else:
            checks["seeded_coverage"] = True
        bad = [k for k, v in checks.items() if not v]
        if bad:
            coverage_problems = bad
            fail("replay-coverage", f"missing coverage: {bad}")
            replay_ok = False
        else:
            ok("replay-coverage", "wrap/overlap/multi/reset/empty/seeded all present")

    # Targeted corrupted-trace controls: each must be rejected precisely.
    controls_ok = True
    if harness is not None and traces:
        def control(name, lines, marker):
            nonlocal controls_ok
            rc, text, log = replay_protocol(harness, lines, name)
            if rc == 0 or marker not in text:
                fail(f"control-{name}", f"not rejected precisely (exit={rc}, marker {marker!r} missing)", log)
                controls_ok = False
            else:
                ok(f"control-{name}", f"rejected with {marker}")

        def find_line(tname, pred):
            lines = protocol_lines(traces[tname])
            for i, ln in enumerate(lines):
                if pred(ln.split()):
                    return lines, i
            return lines, -1

        # Wrong intermediate start in multiTest.
        lines, i = find_line("multiTest", lambda f: "," in f[7])
        if i >= 0:
            f = lines[i].split()
            starts = [int(x) for x in f[7].split(",")]
            starts[0] += 256
            f[7] = ",".join(str(x) for x in starts)
            bad_lines = lines[:i] + [" ".join(f)] + lines[i+1:]
            control("wrong-start", bad_lines, "field=start")
        # Wrong cursor in seeded trace.
        lines, i = find_line("seeded", lambda f: f[0] == "push")
        if i >= 0:
            f = lines[i].split()
            f[3] = str(int(f[3]) + 1)
            control("wrong-cursor", lines[:i] + [" ".join(f)] + lines[i+1:], "field=cursor")
        # Wrong reset post-state (remaining) in resetTest.
        lines, i = find_line("resetTest", lambda f: f[0] == "reset")
        if i >= 0:
            f = lines[i].split()
            f[5] = "255"
            control("wrong-reset-remaining", lines[:i] + [" ".join(f)] + lines[i+1:], "field=remaining")
        # Wrong input length n (post-state now mismatches on total).
        lines, i = find_line("seeded", lambda f: f[0] == "push" and int(f[1]) >= 256)
        if i >= 0:
            f = lines[i].split()
            f[1] = str(int(f[1]) + 1)
            control("wrong-n", lines[:i] + [" ".join(f)] + lines[i+1:], "field=total")
        # Unparseable integer token (fail-closed strict parsing) and
        # out-of-range n (bounds-checked before slicing zeros).
        lines, i = find_line("seeded", lambda f: f[0] == "push")
        if i >= 0:
            f = lines[i].split()
            f[2] = "notanint"
            control("unparseable-int", lines[:i] + [" ".join(f)] + lines[i+1:], "unparseable=")
        lines, i = find_line("seeded", lambda f: f[0] == "push")
        if i >= 0:
            f = lines[i].split()
            f[1] = "99999"
            control("n-out-of-range", lines[:i] + [" ".join(f)] + lines[i+1:], "field=n out of range")
        # Reordered steps.
        lines = protocol_lines(traces["seeded"])
        if len(lines) >= 3:
            reordered = [lines[0], lines[2], lines[1]] + lines[3:]
            control("reordered", reordered, "FAIL replay step=")
        # Truncated protocol: harness reports fewer steps than the ITF.
        lines = protocol_lines(traces["seeded"])
        rc, text, log = replay_protocol(harness, lines[:-1], "truncated")
        m = re.search(r"REPLAY_OK steps=(\d+)", text)
        if rc == 0 and m and int(m.group(1)) == len(lines) - 1 and int(m.group(1)) != len(lines):
            ok("control-truncated", f"step count {m.group(1)} != ITF {len(lines)} detected")
        else:
            fail("control-truncated", f"exit={rc} output={text.strip()[:160]}", log)
            controls_ok = False
        # Corrupted ITF schema must fail strict validation.
        schema_ok = True
        try:
            doc = json.loads(itf_files["seeded"].read_text())
            doc["vars"] = [v for v in doc["vars"] if v != "cursor"]
            bad_path = TMP / "itf-corrupt-vars.json"
            bad_path.write_text(json.dumps(doc))
            validate_itf(bad_path)
            schema_ok = False
        except ValueError:
            pass
        try:
            doc = json.loads(itf_files["seeded"].read_text())
            doc["states"][2]["#meta"]["index"] = 99
            bad_path = TMP / "itf-corrupt-index.json"
            bad_path.write_text(json.dumps(doc))
            validate_itf(bad_path)
            schema_ok = False
        except ValueError:
            pass
        if schema_ok:
            ok("control-corrupt-itf-schema", "vars/index corruption rejected")
        else:
            fail("control-corrupt-itf-schema", "corrupted ITF schema accepted")
            controls_ok = False
    else:
        controls_ok = False
        fail("controls", "harness/traces unavailable for corrupted-trace controls")

    # Source mutation control: pristine baseline passes, one-token
    # mutation fails fixture verification precisely, restored source
    # hash-identical and passing again.
    mutation_ok = True
    orig_bytes = SRC.read_bytes()
    orig_hash = hashlib.sha256(orig_bytes).hexdigest()
    mut_harness = TMP / "harness-mut"
    try:
        if orig_bytes.decode().count(MUT_ANCHOR) != 1:
            fail("mutation", f"anchor count != 1 for {MUT_ANCHOR!r}")
            mutation_ok = False
        else:
            SRC.write_text(orig_bytes.decode().replace(MUT_ANCHOR, MUT_REPL))
            rc, text, log = run("mutation-build",
                                  MX + ["odin", "build", f"{PKG}/harness", f"-out:{mut_harness}"], 600)
            if rc != 0:
                fail("mutation", f"mutated build exit {rc}", log)
                mutation_ok = False
            else:
                rc, text, log = run("mutation-fixture", [str(mut_harness), "fixture"], 300)
                problems = verify_fixture_output(text, meta_hex, expected) if rc == 0 else ["harness crash"]
                precise = rc == 0 and problems and any(
                    ("relative error" in p or "zero class" in p) for p in problems) and not any(
                    ("FNV mismatch" in p or "frame offset" in p) for p in problems)
                if precise:
                    ok("mutation", f"threshold 0.75->0.99 rejected: {len(problems)} fixture mismatches")
                else:
                    fail("mutation", f"mutation not precisely rejected rc={rc} problems={problems[:2]}", log)
                    mutation_ok = False
    finally:
        SRC.write_bytes(orig_bytes)
    restored_hash = sha256(SRC)
    if restored_hash != orig_hash:
        fail("mutation-restore", "source hash differs after restore")
        mutation_ok = False
        controls_ok = False
    else:
        rc, text, log = run("mutation-restored-build",
                              MX + ["odin", "build", f"{PKG}/harness", f"-out:{mut_harness}"], 600)
        if rc != 0:
            fail("mutation-restore", f"restored build exit {rc}", log)
            mutation_ok = False
        else:
            rc, text, log = run("mutation-restored-fixture", [str(mut_harness), "fixture"], 300)
            problems = verify_fixture_output(text, meta_hex, expected) if rc == 0 else ["crash"]
            if rc == 0 and not problems:
                ok("mutation-restore", "hash-identical source passes fixtures again")
            else:
                fail("mutation-restore", f"restored baseline fails: {problems[:2]}", log)
                mutation_ok = False

    failures = sum(1 for r in results if r[1] == "FAIL")
    print(f"diagnostics: tmp={TMP2} logdir={LOGDIR} tests={test_count} "
          f"timings={len(timing_lines)}", flush=True)
    for ln in timing_lines:
        print(f"diagnostic {ln}", flush=True)
    if failures == 0 and replay_ok and controls_ok and mutation_ok and fixture_text is not None:
        print("PITCH_VERIFIED fixtures=15 replay=ok controls=ok", flush=True)
        return 0
    print(f"PITCH_FAILED failures={failures} replay_ok={replay_ok} "
          f"controls_ok={controls_ok} mutation_ok={mutation_ok}", flush=True)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
