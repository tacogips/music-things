"""Compare the migration baseline, Odin and an independent interval model."""
from itertools import product
from pathlib import Path
import subprocess
import sys

directory = Path(sys.argv[1])
maximum = 2**64 - 1
inputs = []
answers = []
for start, frames in product([0, maximum - 2, maximum], [0, 1, 2, 3, 128]):
    for values in product(range(8), repeat=4):
        events = sorted((min(maximum, start + v // 2), v % 2, i)
                        for i, v in enumerate(values))
        stop = min(maximum, start + frames)
        due = [(ts - start, i) for ts, _, i in events if ts < stop]
        boundaries = sorted({0, frames} | {t for t, _ in due})
        journal = []
        for p, q in zip(boundaries, boundaries[1:]):
            journal.extend(f"e{i}" for t, i in due if t == p)
            journal.append(f"r{p},{q-p}")
        answers.append(f"{stop} {len(events) - len(due)} " + ";".join(journal))
        inputs.append(" ".join(map(str, [start, frames, *values])))

for name in ("reference", "native"):
    data = "\n".join(inputs) + "\n" if name == "reference" else ""
    output = subprocess.check_output([directory / name], input=data, text=True)
    lines = output.splitlines()
    if len(lines) != len(answers):
        raise SystemExit(f"{name} returned {len(lines)} of {len(answers)} schedules")
    for i, (expected, actual) in enumerate(zip(answers, lines)):
        if expected != actual:
            raise SystemExit(f"{name} input {inputs[i]} expected {expected!r}, got {actual!r}")
    print(f"{name} matched {len(lines)} schedules")
