"""Compare the public Odin consumer's audio and history with archived Rust."""
import math
import os
from pathlib import Path
import struct
import subprocess
import sys

sys.path.insert(0, 'odin/fx/oracle')
from rust_build import build_host
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
import raven_output  # noqa: E402
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402

root = Path(os.environ.get('RAVEN_RUN_DIR') or raven_output.output())
root.mkdir(parents=True, exist_ok=True)
binary = root / 'fx-compare'
mode = sys.argv[1] if len(sys.argv) > 1 else 'checked'
flags = dict(check_modes.select(('checked', [*PLAIN, '-custom-attribute:raven_checked,raven_wrap']),
                                ('optimized', ['-o:speed'])))[mode]
subprocess.run(['mise', 'exec', '--', 'odin', 'build', 'odin/fx/compare', '-out:' + str(binary), *flags], check=True)
lines = subprocess.check_output([str(binary)], text=True).splitlines()
commands = [line for line in lines if not line.startswith(('result ', 'expect-'))]
results = [line for line in lines if line.startswith('result ')]
output = subprocess.check_output([str(build_host())], input='\n'.join(commands)+'\n', text=True).splitlines()
assert len(output) == len(commands)
expected_responses = iter(line.split() for line in lines if line.startswith(('result ', 'expect-')))
result_kinds = []
kind = None
for command, response in zip(commands, output):
    if command.startswith('init '):
        kind = command.split()[1]
    elif command == 'meta':
        expected = next(expected_responses)
        actual = response.split()
        assert actual[0] == 'meta' and actual[1] == expected[1]
        for i in range(int(actual[1])):
            a, e = actual[2+i*5:7+i*5], expected[2+i*5:7+i*5]
            assert a[0] == e[0] and a[4] == e[4]
            for bits, value in zip(a[1:4], e[1:4]):
                assert struct.unpack('!f', bytes.fromhex(bits))[0] == float(value)
    elif command.startswith('named '):
        expected = next(expected_responses)
        actual = response.split()
        assert actual[:2] == ['ok', expected[1]] and len(actual) == len(expected)
        for bits, value in zip(actual[2:], expected[2:]):
            assert struct.unpack('!f', bytes.fromhex(bits))[0] == float(value)
    elif command.startswith('process '):
        assert next(expected_responses)[0] == 'result'
        result_kinds.append(kind)
blocks = [line.split() for line in output if line.startswith('block ')]
assert len(blocks) == len(results) and len(blocks) >= 128
count = 0
for expected, actual, kind in zip(blocks, results, result_kinds):
    actual = actual.split()
    assert expected[1] == actual[1]
    assert len(expected) == len(actual)
    for index, (bits, value) in enumerate(zip(expected[2:], actual[2:])):
        reference = struct.unpack('!f', bytes.fromhex(bits))[0]
        observed = float(value)
        assert math.isfinite(reference) and math.isfinite(observed)
        if kind in {'mute', 'polarity', 'channel-divider'} and index < 2 * int(expected[1]):
            assert struct.pack('!f', reference) == struct.pack('!f', observed), (kind, reference, observed)
        else:
            assert abs(reference - observed) <= 0.0002, (reference, observed)
        count += 1
assert count > 1280
print(f'Compared {len(blocks)} blocks and {count} audio/history cells')
