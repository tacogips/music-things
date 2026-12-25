"""Compare the public Odin consumer with the archived Rust reference."""
import math
import os
from pathlib import Path
import shutil
import struct
import sys
import subprocess
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[2] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402


MODES = check_modes.select(('debug', PLAIN), ('speed', ['-o:speed']))


def compare_primitives():
    run_dir = Path(os.environ['RAVEN_RUN_DIR'])
    work = Path(tempfile.mkdtemp(prefix='primitives-', dir=run_dir))
    print(f'Primitive comparison artifacts: {work}', flush=True)

    def run(cmd, output=None):
        print('+', *map(str, cmd), flush=True)
        if output is None:
            result = subprocess.run(cmd, check=False)
        else:
            with output.open('w') as stream:
                result = subprocess.run(cmd, stdout=stream, check=False)
        print(f'exit: {result.returncode}', flush=True)
        if result.returncode:
            raise RuntimeError(f'Command failed ({result.returncode}): {cmd}')

    source = work / 'prim.rs'
    run(['git', 'show', 'fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/music-things-dsp/src/prim.rs'], source)
    shutil.copyfile('odin/dsp/oracle/primitives.rs', work / 'primitives.rs')
    reference = work / 'reference'
    run(['rustc', '--edition=2021', '-Awarnings', str(work / 'primitives.rs'), '-o', str(reference)])
    expected = work / 'reference.txt'
    run([str(reference)], expected)
    for mode, flags in MODES:
        binary = work / ('odin-' + mode)
        command = ['odin', 'build', 'odin/dsp/primitives_compare', '-out:' + str(binary), *flags]
        run(command)
        actual = work / (mode + '.txt')
        run([str(binary)], actual)
        compare_rows(expected, actual, mode)


def compare_rows(expected, actual, mode):
    from itertools import zip_longest
    with expected.open() as refs, actual.open() as values:
        for line, (ref, got) in enumerate(zip_longest(refs, values), 1):
            if ref is None or got is None:
                raise ValueError(f'{mode} row count mismatch at line {line}: reference={ref!r}, actual={got!r}')
            r, g = ref.split(), got.split()
            if len(r) != 2 or len(g) != 2 or r[0] != g[0]:
                raise ValueError(f'{mode} row {line} key/order mismatch: reference={ref.strip()!r}, actual={got.strip()!r}')
            rv, gv = float(r[1]), float(g[1])
            if not math.isfinite(rv) or not math.isfinite(gv):
                raise ValueError(f'{mode} {r[0]} nonfinite: reference={r[1]}, actual={g[1]}')
            if r[0].startswith('rng.'):
                if '.raw.' in r[0] or '.state.' in r[0] or r[0].endswith('.initial'):
                    equal = int(r[1]) == int(g[1])
                else:
                    equal = struct.pack('f', rv) == struct.pack('f', gv)
            else:
                equal = abs(gv - rv) <= 0.0001 + 0.0001 * abs(rv)
            if not equal:
                raise ValueError(f'{mode} {r[0]} mismatch at line {line}: reference={r[1]}, actual={g[1]}')
    print(f'{mode} primitive stream comparison passed', flush=True)
