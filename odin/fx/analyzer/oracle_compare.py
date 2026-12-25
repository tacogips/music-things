"""Strict stream comparison helpers for the fd3d57a analyzer archive oracle."""
import math
import sys
from pathlib import Path
from itertools import zip_longest
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402

REVISION = 'fd3d57a20411a9884e01310d8dfc867d1c63ee2f'
RATES = (44100, 48000)
BLOCKS = (1, 127, 512, 769)
STRIDES = (1, 3, 64)


def compare_rows(keys, reference, actual):
    """Compare ordered (key, value, comparison mode) records against two streams.

    Each input line contains exactly a key and a finite decimal value. Modes are
    exact, pitch, and numeric; the key sequence is supplied by the scenario driver.
    """
    seen = set()
    for line, (expected, ref, got) in enumerate(zip_longest(keys, reference, actual), 1):
        if expected is None or ref is None or got is None:
            raise ValueError(f'missing or extra result at line {line}')
        key, mode = expected
        if key in seen:
            raise ValueError(f'duplicate expected key: {key}')
        seen.add(key)
        r, g = ref.split(), got.split()
        if len(r) != 2 or len(g) != 2 or r[0] != key or g[0] != key:
            raise ValueError(f'malformed or reordered result at line {line}: expected {key}')
        try:
            rv, gv = float(r[1]), float(g[1])
        except ValueError as exc:
            raise ValueError(f'malformed numeric result at {key}') from exc
        if not math.isfinite(rv) or not math.isfinite(gv):
            raise ValueError(f'non-finite result at {key}')
        if mode == 'exact':
            ok = rv == gv
        elif mode == 'pitch':
            ok = abs(rv - gv) <= 0.1 + 0.0001 * abs(rv)
        elif mode == 'numeric':
            ok = abs(rv - gv) <= 0.0001 + 0.0001 * abs(rv)
        else:
            raise ValueError(f'unknown comparison mode: {mode}')
        if not ok:
            raise ValueError(f'{key}: reference {rv}, actual {gv}')


def scenarios():
    kinds = {'level': 2, 'spectrum': 32, 'spectrogram': 513,
             'note-spectrogram': 97, 'oscilloscope': 257, 'pitch': 2, 'stereo': 3}
    for rate in RATES:
        for kind, width in kinds.items():
            for stride in (STRIDES if kind == 'oscilloscope' else (1,)):
                phase = 0
                for call in range(36):
                    n = (0, 1, 127, 512, 769)[call % 5]
                    cap = (2, 3 + width // 2, 3 + width - 1, 3 + width)[call % 4]
                    samples = []
                    for i in range(n):
                        t = phase + i
                        shape = (call // 5) % 4
                        left = (0.0 if shape == 0 else (1.0 if t % 512 == 256 else 0.0) if shape == 1 else math.sin(2 * math.pi * (16 if shape == 2 else 16.25) * t / 512))
                        right = (left if call % 3 == 0 else -left if call % 3 == 1 else math.cos(2 * math.pi * 16.25 * t / 512))
                        samples.extend((format(left, '.9g'), format(right, '.9g')))
                    phase += n
                    yield kind, width, cap, (' '.join(map(str, (kind, int(call == 0), rate, n, stride, 0.3, 3, cap))) + ' ' + ' '.join(samples) + '\n').encode()


def verify(rows, reference, actual):
    import struct
    for index, (row, ref, got) in enumerate(zip_longest(rows, reference.splitlines(), actual.splitlines())):
        if row is None or ref is None or got is None:
            raise ValueError(f'missing or extra output at call {index}')
        kind, width, cap, _ = row
        r, g = ref.split(), got.split()
        if len(r) != cap + 1 or len(g) != cap + 1 or r[0] != g[0]:
            raise ValueError(f'count or clamp mismatch at call {index}')
        for cell, (a, b) in enumerate(zip(r[1:], g[1:])):
            discrete = cell < 3 or cell >= 3 + width or kind == 'oscilloscope' or (kind == 'spectrogram' and cell == 515) or (kind == 'note-spectrogram' and cell == 99)
            if discrete:
                if a != b:
                    raise ValueError(f'exact mismatch at call {index} cell {cell}: {a} {b}')
                continue
            try:
                x, y = (struct.unpack('!f', bytes.fromhex(v.decode()))[0] for v in (a, b))
            except (ValueError, struct.error) as exc:
                raise ValueError(f'bad float at call {index} cell {cell}') from exc
            tolerance = (0.1 if kind == 'pitch' and cell == 3 else 0.0001) + 0.0001 * abs(x)
            if not math.isfinite(x) or not math.isfinite(y) or abs(x-y) > tolerance:
                raise ValueError(f'mismatch at call {index} {kind} cell {cell}: {x} {y}')


def main():
    import subprocess
    from pathlib import Path
    from rust_build import build_host
    import os
    out = Path(os.environ['RAVEN_RUN_DIR']) / 'analyzer-comparison'
    out.mkdir(parents=True, exist_ok=True)
    host = build_host()
    binaries = []
    modes = check_modes.select(('debug', PLAIN), ('speed', ['-o:speed']))
    for name, flags in modes:
        binary = out / name
        subprocess.run(['odin', 'build', 'odin/fx/analyzer/compare', '-out:' + str(binary), *flags], check=True)
        binaries.append(binary)
    rows = list(scenarios())
    data = b''.join(row[3] for row in rows)
    def run(binary):
        return subprocess.run([str(binary)], input=data, stdout=subprocess.PIPE, check=True).stdout
    reference = run(host)
    for binary in binaries:
        verify(rows, reference, run(binary))
    damaged = reference.splitlines()
    damaged[0] = b'999 ' + b' '.join(damaged[0].split()[1:])
    try:
        verify(rows, reference, b'\n'.join(damaged))
    except ValueError:
        pass
    else:
        raise AssertionError('negative control passed')
    print(f'compared {len(rows)} calls in {", ".join(name for name, _ in modes)} builds; negative control rejected')


if __name__ == '__main__':
    main()
