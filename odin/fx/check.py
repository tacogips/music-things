"""Run the utility effects acceptance gate with durable foreground logs."""
import os
from pathlib import Path
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402
from quint_server import tlc_endpoint  # noqa: E402

root = Path(__file__).resolve().parents[2]
os.chdir(root)
out = root / '.raven/fx-gate'
out.mkdir(parents=True, exist_ok=True)
work = Path(os.environ['RAVEN_RUN_DIR'])
failures = []
MODES = check_modes.select(('checked', [*PLAIN, '-custom-attribute:raven_checked,raven_wrap']),
                           ('optimized', ['-o:speed']))


def run(name, command, env=None):
    log = out / (name + '.log')
    with log.open('w') as stream:
        print('$', *map(str, command), file=stream, flush=True)
        try:
            result = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT,
                                    env=env, check=False)
            status = result.returncode
        except OSError as exc:
            print(exc, file=stream)
            status = 127
        print('\nexit:', status, file=stream)
    print(f'{name}: exit {status}, {log}', flush=True)
    if name == 'quint-control':
        print(log.read_text(), flush=True)
    if status:
        failures.append(name)
    return status


for name, package in [('public', 'odin/fx'), ('consumer', 'odin/fx/consumer')]:
    for mode, flags in MODES:
        run(f'{name}-{mode}', ['odin', 'test', package, *flags,
                               '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                               '-out:' + str(work / (name + '-' + mode))])
for mode, _ in MODES:
    run('rust-' + mode, [sys.executable, '-B', 'odin/fx/compare/run.py', mode])

proof = Path('odin/fx/proofs/ParameterWrite.lean')
audit = work / 'ParameterWriteAudit.lean'
audit.write_text(proof.read_text() + '\n' + '\n'.join(
    '#print axioms FxParameterWrite.' + theorem for theorem in (
        'accepted_write_active', 'accepted_write_stores_bounded', 'bounded_in_range',
        'accepted_write_preserves_other', 'rejected_write_preserves')) + '\n')
run('lean-audit', ['.raven/raven', 'lean', 'prove', str(audit)])
run('projectionTest', ['quint', 'test', 'odin/fx/dispatch.qnt', '--match', 'projectionTest'])
run('quint-control', ['quint', 'verify', 'odin/fx/dispatch.qnt', '--backend', 'tlc',
                      '--step', 'controlStep', '--invariant', 'invariant',
                      '--server-endpoint=' + tlc_endpoint()])
run('quint-replay-controls', [sys.executable, '-B', 'odin/fx/replay/check.py'])
if failures:
    print('Failed: ' + ', '.join(failures), file=sys.stderr)
sys.exit(bool(failures))
