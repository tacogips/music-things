"""Compare the production consumer against the pinned Rust implementation."""
import math
import os
from pathlib import Path
import struct
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'oracle'))
from rust_build import build_host
sys.path.append(str(Path(__file__).resolve().parents[4] / 'scripts'))
import raven_output  # noqa: E402
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402


def bits(value):
    return struct.pack('>f', float(value)).hex()


def number(value):
    return struct.unpack('>f', bytes.fromhex(value))[0]


root = Path(os.environ.get('RAVEN_RUN_DIR') or raven_output.output())
root.mkdir(parents=True, exist_ok=True)
binary = root / 'eq-compare'
mode = sys.argv[1] if len(sys.argv) > 1 else 'checked'
flags = dict(check_modes.select(('checked', PLAIN), ('speed', ['-o:speed'])))[mode]
subprocess.run(['odin', 'build', 'odin/fx/eq/compare', '-out:' + str(binary), *flags], check=True)
host = build_host()
lines = subprocess.run([str(binary)], capture_output=True, text=True, check=True).stdout.splitlines()
commands, expected = [], []
cases, current = [], None
blocks, current_blocks = [], None
for line in lines:
    fields = line.split()
    if fields[0] == 'init':
        if current is not None and current:
            cases.append(current)
            blocks.append(current_blocks)
        current = []
        current_blocks = []
    if fields[0] == 'result' and current is not None:
        assert len(fields) == 2 + 2 * int(fields[1])
        current_blocks.append(int(fields[1]))
        current.extend(fields[2:])
    if fields[0] == 'expect-meta' or fields[0] == 'result':
        expected.append(fields)
    else:
        if fields[0] == 'process':
            fields = fields[:3] + [bits(x) for x in fields[3:]]
        commands.append(' '.join(fields))
        if fields[0] in ('meta', 'process'):
            expected.append(None)
        else:
            expected.append(['ok'])
if current:
    cases.append(current)
    blocks.append(current_blocks)
assert len(cases) == 10 * 2 * 3 * 2 * 5
for i in range(0, len(cases), 5):
    # Five partitionings for each kind, rate, control schedule and signal.
    mode = (i // 5 // 2) % 3
    for offset, split in enumerate((0, 1, 37, 256, 1025)):
        boundaries = {0, 4096}
        if split:
            boundaries.add(split)
        if mode == 2:
            boundaries.add(37)
        points = sorted(boundaries)
        assert blocks[i + offset] == [b - a for a, b in zip(points, points[1:])]
    assert len(cases[i]) == 4096 * 2
    for case in cases[i+1:i+5]:
        assert case == cases[i], ('split continuity', i)
# Expectations follow their command; attach them to the preceding response.
responses_expected = []
for item in expected:
    if item is not None and item[0] in ('expect-meta', 'result'):
        assert responses_expected and responses_expected[-1] is None
        responses_expected[-1] = item
    else:
        responses_expected.append(item)
assert len(commands) == len(responses_expected) and commands
responses = subprocess.run([str(host)], input='\n'.join(commands)+'\n', text=True, capture_output=True, check=True).stdout.splitlines()
assert len(responses) == len(commands)
mutate = 'mutate' in sys.argv[1:]
mutated = False
worst = (0.0, '')
rows = 0
for index, (command, expectation, response) in enumerate(zip(commands, responses_expected, responses)):
    actual = response.split()
    assert expectation is not None and actual
    if expectation[0] == 'ok':
        assert actual[:2] == ['ok', '1'], (index, response)
    elif expectation[0] == 'expect-meta':
        assert actual[:2] == ['meta', expectation[1]] and len(actual) == len(expectation)
        for i in range(int(expectation[1])):
            a, e = actual[2+5*i:7+5*i], expectation[2+5*i:7+5*i]
            assert a[0] == e[0] and a[4] == e[4] and a[1:4] == [bits(x) for x in e[1:4]], (index, a, e)
    else:
        n = int(expectation[1]); assert actual[:2] == ['block', str(n)]
        assert len(expectation) == 2+2*n and len(actual) == 2+2*n+32
        for j, (a, e) in enumerate(zip(actual[2:2+2*n], expectation[2:])):
            a, e = number(a), float(e)
            if mutate and not mutated:
                a = e + 0.01
                mutated = True
                print(f'audio mutation: command {index}, frame {j//2}, channel {j%2}', flush=True)
            assert math.isfinite(a) and math.isfinite(e)
            error = abs(a-e)
            if error > worst[0]: worst = (error, f'command {index}, frame {j//2}, channel {j%2}')
            assert error <= 0.001, f'audio mismatch: command {index}, frame {j//2}, channel {j%2}'
            rows += 1
assert rows > 0
print(f'Compared {rows} samples; worst error {worst[0]} at {worst[1]}')
