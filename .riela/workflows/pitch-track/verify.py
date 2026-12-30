"""Verify this checkout with the original pitch fixtures and pinned Raven."""
from pathlib import Path
import hashlib
import json
import os
import sys
import subprocess
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
from raven_workflow import prepare_raven  # noqa: E402
import check_modes  # noqa: E402

root = Path(__file__).resolve().parents[3]
os.chdir(root)
reference = "fd3d57a20411a9884e01310d8dfc867d1c63ee2f"
base, bootstrap = prepare_raven()
commands = [
    ["exec", "--", "bin/raven", "lean", "prove", "odin/pitch/Tracker.lean"],
    ["exec", "--", "bin/raven", "quint", "check", "odin/pitch/tracker.qnt"],
    ["exec", "--", "quint", "test", "odin/pitch/tracker.qnt", "--backend=rust", "--seed=41", "--match=Test$"],
    ["exec", "--", "quint", "run", "odin/pitch/tracker.qnt", "--backend=rust", "--seed=41",
     "--max-samples=500", "--max-steps=60", "--invariant=safe", "--verbosity=1"],
    *[["exec", "--", "odin", "test", "odin/pitch", "-vet", "-o:" + mode,
       "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
       f"-out:{base}/pitch-{mode}"] for mode in check_modes.modes()],
    ["exec", "--", "python", "-B", "odin/pitch/check.py"],
    ["run", "test"],
]


def verify_files():
    names = subprocess.check_output(["git", "ls-tree", "-r", "--name-only", reference,
                                     "crates/pitch"], text=True).splitlines()
    if not names:
        raise ValueError("missing reference")
    for name in names:
        path = base / "port-reference" / name
        if path.is_symlink() or path.read_bytes() != subprocess.check_output(["git", "show", reference + ":" + name]):
            raise ValueError("modified reference " + name)
    return {str(p): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in Path("odin/pitch").rglob("*") if p.is_file()}


passed = False
log = base / "pitch-check.log"
with log.open("w") as out:
    print(bootstrap, file=out)
    try:
        before = verify_files()
        for args in commands:
            print("$ mise", *args, file=out, flush=True)
            result = subprocess.run(["mise", *args], env=dict(os.environ, MISE_JOBS="1"),
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=2400)
            print(result.stdout, file=out)
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
            if "odin/pitch/check.py" in args and result.stdout.splitlines().count(
                    "PITCH_VERIFIED fixtures=15 replay=ok controls=ok") != 1:
                raise ValueError("missing or duplicate pitch evidence")
        else:
            if not before or before != verify_files():
                raise ValueError("source drift")
            passed = True
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(exc, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
