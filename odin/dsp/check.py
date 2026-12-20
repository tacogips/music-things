#!/usr/bin/env python3
"""Run the DSP formal, native, privacy, and oracle checks."""
import os
import sys
import tempfile
from pathlib import Path
from formal_check import verify_delay, verify_follower, Terminated, owned_run
from primitives_check import compare_primitives

out = Path(os.environ['RAVEN_RUN_DIR'])
out.mkdir(parents=True, exist_ok=True)
work = Path(tempfile.mkdtemp(prefix='check-', dir=out))
print(f'Check artifacts: {work}', flush=True)
checks = [
    [sys.executable, '-B', 'odin/dsp/test_formal_interrupt.py'],
    [sys.executable, '-B', 'odin/dsp/test_primitives_compare.py'],
    ['.raven/raven', 'lean', 'prove', 'odin/dsp/proofs/Bounds.lean'],
    ['odin', 'test', 'odin/dsp', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:' + str(work / 'test-debug')],
    ['odin', 'test', 'odin/dsp', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-o:speed', '-out:' + str(work / 'test-optimized')],
    ['odin', 'run', 'odin/dsp/oracle_compare', '-out:' + str(work / 'oracle-compare')],
    ['odin', 'run', 'odin/dsp/consumer', '-out:' + str(work / 'consumer')],
]
failed = False
for cmd in checks:
    print('+', ' '.join(cmd), flush=True)
    try:
        result = owned_run(cmd, sys.stdout)
    except OSError as error:
        print('Could not run check:', error, flush=True)
        failed = True
        continue
    failed |= result.returncode != 0
for fixture in ('backing', 'layout'):
    cmd = ['odin', 'check', f'odin/dsp/privacy/{fixture}.odin', '-file']
    print('+', ' '.join(cmd), '(expected failure)', flush=True)
    try:
        result = owned_run(cmd, sys.stdout)
    except OSError as error:
        print('Could not run privacy check:', error, flush=True)
        failed = True
        continue
    if result.returncode == 0 or 'has no field' not in result.stdout:
        print('Privacy compile check did not fail for the expected reason', flush=True)
        failed = True
try:
    verify_delay()
except (OSError, RuntimeError, ValueError, KeyError, StopIteration, Terminated) as error:
    print('Delay formal verification failed:', error, flush=True)
    failed = True
try:
    compare_primitives()
except (OSError, RuntimeError, ValueError, KeyError) as error:
    print('Primitive comparison failed:', error, flush=True)
    failed = True
try:
    verify_follower()
except (OSError, RuntimeError, ValueError, KeyError, StopIteration, Terminated) as error:
    print('Follower formal verification failed:', error, flush=True)
    failed = True
sys.exit(1 if failed else 0)
