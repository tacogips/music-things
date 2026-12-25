#!/usr/bin/env python3
"""Run the DSP formal, native, privacy, and oracle checks."""
import os
import sys
import tempfile
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402
from formal_check import verify_delay, verify_follower, verify_fft, Terminated, owned_run
from primitives_check import compare_primitives
from fft_check import compare_fft

out = Path(os.environ['RAVEN_RUN_DIR'])
out.mkdir(parents=True, exist_ok=True)
work = Path(tempfile.mkdtemp(prefix='check-', dir=out))
print(f'Check artifacts: {work}', flush=True)
checks = [
    [sys.executable, '-B', 'odin/dsp/test_formal_interrupt.py'],
    [sys.executable, '-B', 'odin/dsp/test_primitives_compare.py'],
    ['.raven/raven', 'lean', 'prove', 'odin/dsp/proofs/Bounds.lean'],
    ['.raven/raven', 'lean', 'prove', 'odin/dsp/proofs/FFT.lean'],
    *[['odin', 'test', 'odin/dsp', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', *flags, '-out:' + str(work / name)]
      for name, flags in check_modes.select(('test-debug', PLAIN), ('test-optimized', ['-o:speed']))],
    ['odin', 'run', 'odin/dsp/oracle_compare', '-out:' + str(work / 'oracle-compare'), *PLAIN],
    ['odin', 'run', 'odin/dsp/consumer', '-out:' + str(work / 'consumer'), *PLAIN],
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
# A false strict twiddle bound at the excluded endpoint must be rejected.
negative = work / 'FFT-negative.lean'
negative.write_text(Path('odin/dsp/proofs/FFT.lean').read_text() +
                    '\nexample : (2 : Nat) * (8 / 4) < 8 / 2 := by decide\n')
cmd = ['.raven/raven', 'lean', 'prove', str(negative)]
print('+', ' '.join(cmd), '(expected failure)', flush=True)
try:
    result = owned_run(cmd, sys.stdout)
    if result.returncode == 0 or 'error' not in result.stdout.lower():
        print('FFT negative control did not fail as expected', flush=True)
        failed = True
except OSError as error:
    print('Could not run FFT negative control:', error, flush=True)
    failed = True
for fixture in ('backing', 'layout', 'fft'):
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
    compare_fft()
except (OSError, RuntimeError, ValueError, KeyError, Terminated) as error:
    print('FFT comparison failed:', error, flush=True)
    failed = True
try:
    verify_follower()
except (OSError, RuntimeError, ValueError, KeyError, StopIteration, Terminated) as error:
    print('Follower formal verification failed:', error, flush=True)
    failed = True
try:
    verify_fft()
except (OSError, RuntimeError, ValueError, KeyError, StopIteration, Terminated) as error:
    print('FFT formal verification failed:', error, flush=True)
    failed = True
sys.exit(1 if failed else 0)
