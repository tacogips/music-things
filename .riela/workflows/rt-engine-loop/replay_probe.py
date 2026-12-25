"""Independent replay probes for the two existing production models."""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
from odin_flags import PLAIN  # noqa: E402


def checked(args):
    subprocess.run(args, check=True, timeout=600)


def exercise(exe, trace, field):
    data = json.loads(trace.read_text())
    states = data["states"]
    if len(states) < 3:
        raise ValueError(f"too few states in {trace}")
    checked([exe, trace])
    for index, key in [(0, field), (len(states)-1, field), (1, "op")]:
        bad = trace.with_name(f"{trace.stem}-{index}-{key}.itf.json")
        state = states[index]
        original = state[key]
        if key == "op":
            state[key] = "unknown-action"
        else:
            state[key] = {"#bigint": str(int(original["#bigint"]) ^ 1)}
        bad.write_text(json.dumps(data))
        state[key] = original
        result = subprocess.run([exe, bad], capture_output=True, text=True, timeout=60)
        message = result.stdout + result.stderr
        if result.returncode <= 0 or not re.search(rf"(?i)(step|row|state|index)\D{{0,12}}{index}\b", message):
            raise RuntimeError(f"expected normal rejection at step {index} of {bad}, got {result.returncode} {message[:500]}")
        print(f"Rejected {key} at step {index} of {trace.name}", flush=True)


def main():
    # .raven can point at a different volume. Keep paths relative to its link.
    attempt = Path(tempfile.mkdtemp(prefix="rt-probe.", dir=".raven"))
    root = Path(".raven") / attempt.name
    print(f"Inspect the ITF fixtures in {root}", flush=True)
    probes = []
    for model, field in [("ring", "accepted"), ("scheduler", "cursor")]:
        path = root / f"{model}.itf.json"
        checked(["mise", "exec", "--", "quint", "run", f"odin/rt/spec/{model}.qnt",
                 "--main", model, "--backend", "rust", "--max-samples", "20",
                 "--max-steps", "24", "--seed", "42", "--verbosity=1", f"--out-itf={path}"])
        probes.append((path, field))
    if not list(Path("odin/rt/replay").glob("*.odin")):
        raise SystemExit("Missing odin/rt/replay. Implement the typed replay driver first. See fixtures above.")
    exe = root / "replay"
    checked(["mise", "exec", "--", "odin", "build", "odin/rt/replay",
             "-custom-attribute:raven_checked,raven_wrap", f"-out:{exe}", *PLAIN])
    for path, field in probes:
        exercise(exe, path, field)


if __name__ == "__main__":
    main()
