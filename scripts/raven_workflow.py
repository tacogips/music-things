"""Prepare verification storage before any Riela command opens its first log."""
import os
from pathlib import Path
import subprocess

import raven_output


def prepare_raven(timeout=6500):
    env = dict(os.environ, MISE_JOBS="1")
    build = ["mise", "run", "build:cli"]
    result = subprocess.run(build, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=timeout)
    if result.returncode:
        raise ValueError(result.stdout or "Raven build failed")
    return raven_output.output(), result.stdout or ""


def scratch_run():
    """Private mock data for route and evidence tests, without a Raven build."""
    from tempfile import TemporaryDirectory
    from odin_paths import build_dir
    return TemporaryDirectory(dir=build_dir(Path(__file__).resolve().parents[1]), prefix="run.")
