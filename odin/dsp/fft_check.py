"""Compare the FFT consumer's complete streams with the pinned Rust oracle."""
import math
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile
from itertools import zip_longest

from formal_check import owned_run
sys.path.append(str(Path(__file__).resolve().parents[2] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402


MODES = check_modes.select(('debug', PLAIN), ('speed', ['-o:speed']))


def keys():
    for n in (2, 8, 512, 4096):
        for kind in range(12 if n == 512 else 4):
            for mode in range(3):
                for i in range(n):
                    for component in ('re', 'im'):
                        yield f'fft.{n}.{kind}.{mode}.{i}.{component}'
            for length in range(3):
                for i in range(n // 2):
                    yield f'fft.{n}.{kind}.mag.{length}.{i}'
                for i in range(8):
                    yield f'fft.{n}.{kind}.band.{length}.{i}'


def f32(x):
    return struct.unpack('f', struct.pack('f', x))[0]


def sample(kind, i, n, component):
    if kind == 0: return 0.0
    if kind == 1: return float(component == 're' and i == n // 3)
    if kind in (2, 3):
        if component == 're': return f32(((i * 37) % 101 - 50) / 50)
        return f32(((i * 53) % 97 - 48) / 48) if kind == 3 else 0.0
    if kind <= 8:
        if component == 'im': return 0.0
        angle = f32(f32(f32(f32(2 * math.pi) * ([1, 7, 8, 128, 255][kind - 4] * i)) / n) + f32(0.37))
        return f32(math.sin(angle))
    if kind == 9: return float(component == 're')
    if kind == 10: return (1.0 if i % 2 == 0 else -1.0) if component == 're' else 0.0
    if component == 're': return 0.5 if i in (7, n - 7) else 0.0
    return 0.25 if i == 7 else -0.25 if i == n - 7 else 0.0


def compare_rows(reference, actual, mode):
    counts = {'forward': 0, 'inverse': 0, 'roundtrip': 0, 'mag': 0, 'band': 0}
    worst = dict.fromkeys(counts, 0.0)
    recovery = 0.0
    with reference.open() as refs, actual.open() as values:
        for line, (key, ref, got) in enumerate(zip_longest(keys(), refs, values), 1):
            if key is None or ref is None or got is None:
                raise ValueError(f'{mode}: missing or extra row at {line}')
            r, g = ref.split(), got.split()
            if len(r) != 2 or len(g) != 2 or r[0] != key or g[0] != key:
                raise ValueError(f'{mode}: key/order mismatch at {line}: expected {key}, got {r!r}, {g!r}')
            rv, gv = float(r[1]), float(g[1])
            if not math.isfinite(rv) or not math.isfinite(gv):
                raise ValueError(f'{mode}: nonfinite value at {key}')
            parts = key.split('.')
            category = {'0': 'forward', '1': 'inverse', '2': 'roundtrip'}.get(parts[3], parts[3])
            error = abs(gv - rv)
            counts[category] += 1
            worst[category] = max(worst[category], error)
            if error > (5e-4 if category == 'forward' else 1e-5) + 2e-5 * abs(rv):
                raise ValueError(f'{mode}: {key} mismatch: {rv} vs {gv}')
            if category == 'roundtrip':
                target = sample(int(parts[2]), int(parts[4]), int(parts[1]), parts[5])
                recovery = max(recovery, abs(gv - target), abs(rv - target))
                if abs(gv - target) > 1e-5 or abs(rv - target) > 1e-5:
                    raise ValueError(f'{mode}: {key} roundtrip failed: target {target}, reference {rv}, actual {gv}')
    print(f'{mode}: counts={counts} max errors={worst} roundtrip recovery={recovery}', flush=True)


def compare_fft():
    work = Path(tempfile.mkdtemp(prefix='fft-', dir=Path(os.environ['RAVEN_RUN_DIR'])))
    log_path = work / 'fft.log'
    print(f'FFT comparison log: {log_path}', flush=True)
    with log_path.open('w') as log:
        def run(cmd, output=None):
            print('+', *map(str, cmd), file=log, flush=True)
            result = owned_run(cmd, log)
            if result.returncode:
                raise RuntimeError(f'FFT command failed ({result.returncode}); see {log_path}')
            if output is not None:
                output.write_text(result.stdout)
        run(['git', 'show', 'fd3d57a20411a9884e01310d8dfc867d1c63ee2f:crates/music-things-dsp/src/fft.rs'], work / 'fft.rs')
        shutil.copyfile('odin/dsp/oracle/fft_compare.rs', work / 'fft_compare.rs')
        reference = work / 'reference'
        run(['rustc', '--edition=2021', '-Awarnings', str(work / 'fft_compare.rs'), '-o', str(reference)])
        expected = work / 'reference.txt'
        run([str(reference)], expected)
        for mode, flags in MODES:
            binary = work / ('odin-' + mode)
            command = ['odin', 'build', 'odin/dsp/fft_compare', '-out:' + str(binary), *flags]
            run(command)
            actual = work / (mode + '.txt')
            run([str(binary)], actual)
            compare_rows(expected, actual, mode)
