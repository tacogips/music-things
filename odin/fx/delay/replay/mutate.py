"""Run the required pristine, head-only mutation, pristine replay check.

Every replay's complete output and exit status is printed, so the wrapper log
alone shows both bracketing positive results and the negative diagnostic.
"""
import json
from pathlib import Path
import subprocess
import sys

binary, source, target = sys.argv[1:]
trace = json.loads(Path(source).read_text())
states = trace['states']
if len(states) < 2:
    raise ValueError('trace has no transitions')
index = next(i for i, state in enumerate(states) if i and state.get('op') == 'render' and state.get('success') is True and state.get('headLeft') == {'#bigint': '3'})

def replay(label, path):
    result = subprocess.run([binary, path], capture_output=True, text=True)
    print(f'{label}: exit {result.returncode}', flush=True)
    print(result.stdout, end='', flush=True)
    print(result.stderr, end='', flush=True)
    return result

before = replay('positive replay before mutation', source)
if before.returncode != 0:
    raise RuntimeError('pristine replay failed before mutation')
states[index]['headLeft'] = {'#bigint': '4'}
Path(target).write_text(json.dumps(trace))
print(f'negative replay expected: exit 1, step {index}: headLeft mismatch', flush=True)
negative = replay('negative replay actual', target)
if negative.returncode != 1 or f'step {index}: headLeft mismatch' not in negative.stderr:
    raise RuntimeError(f'mutation was not detected at step {index}: {negative.stderr}')
after = replay('positive replay after mutation', source)
if after.returncode != 0:
    raise RuntimeError('pristine replay failed after mutation')
