"""Mandatory, foreground EQ verification with durable command logs."""
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402
from quint_server import tlc_endpoint  # noqa: E402

os.chdir(Path(__file__).resolve().parents[3])
work = Path(os.environ['RAVEN_RUN_DIR'])
home_output = subprocess.check_output(['.raven/raven', 'home'], text=True).strip()
if not home_output:
    raise RuntimeError('Raven home is empty')
home = Path(home_output).resolve(strict=True)
if not home.is_dir() or home != Path('.raven').resolve(strict=True) or work.resolve(strict=True).parent != home:
    raise RuntimeError('Raven home does not match the managed run parent')
evidence = Path(tempfile.mkdtemp(prefix='eq-evidence.', dir=home))
failures = []

def run(name, args, expected=0, diagnostic=None):
    log = evidence / (name + '.log')
    with log.open('w') as stream:
        print('$', *args, file=stream, flush=True)
        try:
            result = subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT)
            code = result.returncode
        except OSError as exc:
            print(exc, file=stream)
            code = 127
        print('\nexit:', code, file=stream)
    text = log.read_text()
    print(f'{name}: exit {code}, .raven/{evidence.name}/{log.name}', flush=True)
    if code != expected or (diagnostic and diagnostic not in text):
        failures.append(name)
    return code

model = 'odin/fx/eq/control.qnt'
quint = ['mise', 'exec', '--', 'quint']
run('proof', ['.raven/raven', 'lean', 'prove', 'odin/fx/eq/proofs/Slots.lean'])
run('quint-check', quint + ['typecheck', model])
run('tlc', quint + ['verify', model, '--backend', 'tlc', '--invariant', 'safe', '--max-steps', '4', '--server-endpoint=' + tlc_endpoint()])
traces = []
for name in ('dispatch', 'allKinds'):
    path = work / (name + '.itf.json')
    run(name, quint + ['test', model, '--backend', 'rust', '--match', name, '--out-itf', str(path)])
    traces.append(path)
for seed in ('17', '41'):
    path = work / ('seed-' + seed + '.itf.json')
    run('seed-' + seed, quint + ['run', model, '--backend', 'rust', '--step', 'step', '--invariant', 'safe', '--seed', seed, '--max-steps', '32', '--out-itf', str(path)])
    traces.append(path)
binary = str(work / 'eq-replay')
if run('replay-build', ['odin', 'build', 'odin/fx/eq/replay', '-out:' + binary, *PLAIN]) == 0:
    for path in traces:
        try:
            states = json.loads(path.read_text())['states']
            if len(states) < 2:
                raise ValueError('empty trace')
            run('replay-' + path.stem, [binary, str(path)])
        except (OSError, ValueError, KeyError, TypeError) as exc:
            print(f'invalid trace {path}: {exc}', flush=True)
            failures.append(str(path))
    try:
        path = traces[0]
        original = json.loads(path.read_text())
        states = original['states']
        for label, predicate, field, replacement in (
            ('denial', lambda s: s.get('success') is False, 'success', True),
            ('value', lambda s: s.get('op') == 'update' and s.get('success') is True, 'value', {'#bigint': '0'}),
            ('reset', lambda s: s.get('op') == 'reset' and s.get('success') is True, 'history', True),
        ):
            index = next(i for i, s in enumerate(states) if predicate(s) and s[field] != replacement)
            mutated = json.loads(json.dumps(original))
            mutated['states'][index][field] = replacement
            target = work / (label + '-mutation.itf.json')
            target.write_text(json.dumps(mutated))
            run(label + '-mutation', [binary, str(target)], 1, f'step {index}: {field} mismatch')
        run('pristine-recheck', [binary, str(path)])
    except (OSError, ValueError, KeyError, StopIteration, TypeError) as exc:
        print(f'mutation fixture error: {exc}', flush=True)
        failures.append('mutation-fixture')
else:
    failures.append('replay-unavailable')
for mode, flags in check_modes.select(('checked', PLAIN), ('speed', ['-o:speed'])):
    for package in ('odin/fx/eq', 'odin/fx/eq/consumer'):
        run(mode + '-' + package.replace('/', '-'), ['odin', 'test', package, '-out:' + str(work / (mode + '-' + package.replace('/', '-'))), *flags])
    env_mode = mode
    run('audio-' + mode, [sys.executable, 'odin/fx/eq/compare/run.py', mode])
run('audio-mutation', [sys.executable, 'odin/fx/eq/compare/run.py', 'checked', 'mutate'], 1, 'audio mismatch: command')
mutation_log = (evidence / 'audio-mutation.log').read_text()
injected = re.search(r'audio mutation: (command \d+, frame \d+, channel \d+)', mutation_log)
if not injected or 'audio mismatch: ' + injected.group(1) not in mutation_log:
    failures.append('audio-mutation-location')
print('EQ gate:', 'failed: ' + ', '.join(failures) if failures else 'passed', flush=True)
sys.exit(bool(failures))
