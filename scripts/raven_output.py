"""Resolve this checkout's Raven output independently of the caller's project."""
from pathlib import Path
import subprocess


def output() -> Path:
    root = Path(__file__).resolve().parents[1]
    raven = root / "bin/raven"
    if not raven.is_file():
        raise SystemExit("bin/raven is missing; run mise run build:cli")
    result = subprocess.run(
        [str(raven), "home", "--create", "--project", str(root)],
        stdout=subprocess.PIPE, text=True,
    )
    if result.returncode:
        raise SystemExit(result.returncode)
    lines = result.stdout.splitlines()
    if len(lines) != 1 or not Path(lines[0]).is_absolute():
        raise SystemExit("raven home did not print one absolute output path")
    return Path(lines[0])
