"""Compare production delay output with the pinned persistent Rust host."""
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

root = Path(os.environ.get('RAVEN_RUN_DIR') or raven_output.output())
binary = root / 'delay-compare'
mode = sys.argv[1] if len(sys.argv) > 1 else 'checked'
flags = dict(check_modes.select(('checked', PLAIN), ('speed', ['-o:speed'])))[mode]
subprocess.run(['odin', 'build', 'odin/fx/delay/compare', '-out:' + str(binary), *flags], check=True)
host = build_host()
output = subprocess.run([str(binary)], capture_output=True, text=True, check=True).stdout.splitlines()

def u(x): return struct.pack('<I', x)
def f(x): return struct.pack('<f', float(x))
def read_u(data, pos):
    assert pos + 4 <= len(data), 'truncated response'
    return struct.unpack_from('<I', data, pos)[0], pos + 4

def read_string(data, pos):
    n, pos = read_u(data, pos)
    assert pos + n <= len(data), 'truncated string'
    return data[pos:pos+n].decode(), pos+n

requests = bytearray()
checks = []
meta = []
bypassed = False
counts = {'bypass': 0, 'reset': 0, 'bypassed_samples': 0}
for line in output:
    fields = line.split()
    assert fields
    op = fields[0]
    if op == 'init':
        _, kind, rate, size, count = fields
        requests += u(0) + u(int(kind)) + f(rate) + u(1)
        checks.append(('init', int(size), int(count)))
        meta = []; bypassed = False
    elif op == 'meta':
        meta.append(fields[1:]); checks[-1] = (*checks[-1][:3], meta)
    elif op == 'set':
        requests += u(2) + u(int(fields[1])) + f(fields[2])
        checks.append(('set', int(count)))
    elif op == 'bypass':
        bypassed = fields[1] == '1'; assert fields[1] in ('0', '1')
        checks.append(('bypass', bypassed)); counts['bypass'] += 1
    elif op == 'reset':
        requests += u(4)
        checks.append(('reset',)); counts['reset'] += 1
    elif op == 'process':
        n = int(fields[1]); assert n > 0 and len(fields) == 2+2*n
        dry = [float(x) for x in fields[2:]]
        assert all(math.isfinite(x) for x in dry)
        # Bypassed audio never reaches the reference: its state stays frozen.
        if not bypassed: requests += u(3) + u(n) + b''.join(f(x) for x in dry)
        checks.append(('process', n, dry, bypassed))
    elif op == 'result':
        n = int(fields[1]); assert checks[-1][0] == 'process' and n == checks[-1][1] and len(fields) == 2+2*n
        checks[-1] = (*checks[-1], [float(x) for x in fields[2:]])
    else: raise AssertionError(op)

response = subprocess.run([str(host)], input=requests, capture_output=True, check=True).stdout
pos = 0
values = []
worst = [0.0, 0.0]
samples = 0
for item in checks:
    if item[0] == 'bypass' or (item[0] == 'process' and item[3]):
        if item[0] == 'process':
            # Bypass must return the dry block exactly and never touch reference state.
            assert len(item) == 5 and len(item[2]) == len(item[4])
            assert item[2] == item[4], 'bypass altered audio'
            counts['bypassed_samples'] += item[1]; samples += len(item[2])
        continue
    status, pos = read_u(response, pos); assert status == 1
    if item[0] == 'reset':
        continue
    if item[0] == 'init':
        status, pos = read_u(response, pos); assert status == 1
        size, pos = read_u(response, pos); count, pos = read_u(response, pos)
        assert size == item[1] and count == item[2] and len(item[3]) == count
        values = []
        for expected in item[3]:
            name, pos = read_string(response, pos)
            vals = []
            for _ in range(3):
                v, pos = read_u(response, pos); vals.append(v)
            unit, pos = read_string(response, pos)
            assert name == expected[0] and unit == ('' if expected[4] == '-' else expected[4])
            assert vals == [struct.unpack('<I', f(x))[0] for x in expected[1:4]]
            values.append(float(expected[1]))
        kind_mix = 3 if count == 4 else 9 if count == 10 else None
    elif item[0] == 'set':
        for i in range(item[1]):
            v, pos = read_u(response, pos); values[i] = struct.unpack('<f', u(v))[0]
    else:
        assert len(item) == 5
        n, pos = read_u(response, pos); assert n == item[1] and n > 0
        for j, (dry, actual) in enumerate(zip(item[2], item[4])):
            v, pos = read_u(response, pos); wet = struct.unpack('<f', u(v))[0]
            mix = values[kind_mix] if kind_mix is not None else 1.0
            reference = dry * (1-mix) + wet * mix
            assert math.isfinite(reference) and math.isfinite(actual)
            error = abs(reference-actual); worst[j%2] = max(worst[j%2], error)
            assert error <= 2e-5 + 2e-5*abs(reference), (samples, j, reference, actual)
            samples += 1
assert pos == len(response), 'trailing reference output'
assert samples > 0
# Live scenarios must have exercised bypass transitions, reset and bypassed audio.
assert counts['bypass'] >= 16 and counts['reset'] >= 8 and counts['bypassed_samples'] > 0, counts
print(f'Compared {samples} samples (bypass transitions {counts["bypass"]}, resets {counts["reset"]}, bypassed samples {counts["bypassed_samples"]}); worst errors L={worst[0]:.9g} R={worst[1]:.9g}')
