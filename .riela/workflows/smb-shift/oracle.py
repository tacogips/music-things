"""Independent input and sample comparator for the two pinned SMB renders."""
import math
import struct
import subprocess

REV = 'fd3d57a20411a9884e01310d8dfc867d1c63ee2f'
COUNT = 11025
BLOCKS = ('single', 'uniform', 'uneven', 'reset')


def prepare(directory):
    def wave(phase):
        x = 2 * phase - 1
        return 4 * x * (1 - abs(x))

    data = bytearray()
    phase, state = 0.0, 0x9e3779b9
    for i in range(COUNT):
        state ^= (state << 13) & 0xffffffff
        state ^= state >> 17
        state ^= (state << 5) & 0xffffffff
        noise = state / 4294967296 * 2 - 1
        sample = 0.3 * wave(phase) + 0.15 * wave(2 * phase % 1) + 0.05 * noise
        data.extend(struct.pack('<f', sample))
        phase = (phase + (220 + 110 * (i / COUNT)) / 44100) % 1
    digest = 0xcbf29ce484222325
    for byte in data:
        digest = ((digest ^ byte) * 0x100000001b3) & 0xffffffffffffffff
    if digest != 0x4ed50bb4be37bb1a:
        raise ValueError("wrong pitch stimulus")
    samples = [math.trunc(x * 32768) / 32768 for (x,) in struct.iter_unpack('<f', data)]
    (directory / 'input.f32').write_bytes(struct.pack(f'<{COUNT}f', *samples))


def error(data, expected):
    if len(data) != COUNT * 4 or len(expected) != COUNT * 2:
        raise ValueError("sample count")
    peak = 0
    for (x,), (reference,) in zip(struct.iter_unpack('<f', data), struct.iter_unpack('<h', expected)):
        scaled = x * 32768
        if not abs(scaled) < 32767:
            raise ValueError("invalid sample")
        peak = max(peak, abs(math.trunc(scaled) - reference))
    if peak > 3:
        raise ValueError(f"sample mismatch {peak} LSB")
    return peak


def compare(directory, log):
    for case in ('c1', 'c2'):
        expected = subprocess.check_output(
            ['git', 'show', f'{REV}:crates/pitch/tests/fixtures/smb/{case}.i16'])
        baseline = None
        for block in BLOCKS:
            path = directory / f'{case}-{block}.f32'
            if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1:
                raise ValueError(f"invalid output {path.name}")
            data = path.read_bytes()
            peak = error(data, expected)
            if baseline is not None and baseline != data:
                raise ValueError(f"chunk divergence {path.name}")
            baseline = data
            print(path.name, "peak LSB", peak, file=log, flush=True)
