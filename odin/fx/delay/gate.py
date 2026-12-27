"""Foreground delay acceptance checks with persistent command evidence."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402
from quint_server import tlc_endpoint  # noqa: E402

os.chdir(Path(__file__).resolve().parents[3])
work = Path(os.environ['RAVEN_RUN_DIR']).resolve(strict=True)
home = Path(subprocess.check_output(['.raven/raven', 'home'], text=True).strip()).resolve(strict=True)
if home != Path('.raven').resolve(strict=True) or work.parent != home:
    raise RuntimeError('Raven run directory is outside the managed home')
evidence = Path(tempfile.mkdtemp(prefix='delay-evidence.', dir=home))
failures = []

def run(name, args, expected=0):
    log = evidence / (name + '.log')
    with log.open('w') as out:
        print('$', *map(str, args), file=out, flush=True)
        try:
            status = subprocess.run(args, stdout=out, stderr=subprocess.STDOUT).returncode
        except OSError as exc:
            print(exc, file=out)
            status = 127
        print('exit:', status, file=out, flush=True)
    print(f'{name}: exit {status}, .raven/{evidence.name}/{log.name}', flush=True)
    if status != expected:
        failures.append(name)
    return status

def output(path, name):
    if not path.is_file() or path.stat().st_size == 0:
        failures.append(name + '-missing-output')
        return False
    return True

# Inspect transitive production imports, excluding tests and tooling.
allowed = {Path('odin/fx/delay').resolve(), Path('odin/fx').resolve(), Path('odin/dsp').resolve()}
seen = set()
pending = [Path('odin/fx/delay').resolve()]
with (evidence / 'dependency-closure.log').open('w') as log:
    while pending:
        package = pending.pop()
        if package in seen:
            continue
        seen.add(package)
        print(package.relative_to(Path.cwd()), file=log)
        if package not in allowed:
            failures.append('dependency-closure')
        for source in package.glob('*.odin'):
            if source.name.endswith('_test.odin'):
                continue
            for imported in re.findall(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', source.read_text(), re.M):
                if not imported.startswith('core:'):
                    pending.append((package / imported).resolve())
    print('exit:', int('dependency-closure' in failures), file=log)
print(f'dependency-closure: .raven/{evidence.name}/dependency-closure.log', flush=True)

proof = 'odin/fx/delay/proofs/Delay.lean'
run('lean-audit', ['.raven/raven', 'lean', 'prove', proof])
model = 'odin/fx/delay/control.qnt'
quint = ['mise', 'exec', '--', 'quint']
run('quint-typecheck', quint + ['typecheck', model])
run('quint-tlc', quint + ['verify', model, '--backend', 'tlc', '--invariant', 'safe', '--max-steps', '4', '--server-endpoint=' + tlc_endpoint()])
traces = []
for name in ('dispatch', 'seed-17', 'seed-41'):
    path = work / (name + '.itf.json')
    args = (['test', model, '--backend', 'rust', '--match', 'dispatch'] if name == 'dispatch' else
            ['run', model, '--backend', 'rust', '--step', 'step', '--invariant', 'safe', '--seed', name[5:], '--max-steps', '32'])
    status = run(name, quint + args + ['--out-itf', str(path)])
    if status == 0 and output(path, name):
        try:
            if len(json.loads(path.read_text())['states']) < 2:
                raise ValueError('trace has no transitions')
            traces.append((name, path))
        except (ValueError, KeyError, TypeError) as exc:
            print(f'{name}: invalid trace: {exc}', flush=True)
            failures.append(name + '-invalid')

binary = work / 'delay-replay'
if run('replay-build', ['odin', 'build', 'odin/fx/delay/replay', '-out:' + str(binary), *PLAIN]) == 0 and output(binary, 'replay-build'):
    for name, path in traces:
        run('replay-' + name, [str(binary), str(path)])
        if name == 'dispatch':
            run('semantic-mutation', [sys.executable, '-B', 'odin/fx/delay/replay/mutate.py', str(binary), str(path), str(work / 'mutated.itf.json')])
            output(work / 'mutated.itf.json', 'semantic-mutation')

for mode, flags in check_modes.select(('checked', [*PLAIN, '-custom-attribute:raven_checked,raven_wrap']), ('speed', ['-o:speed'])):
    for package in ('odin/fx/delay', 'odin/fx/delay/consumer'):
        name = mode + '-' + package.replace('/', '-')
        binary = work / name
        run(name, ['odin', 'test', package, *flags, '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:' + str(binary)])
    run('rustc-comparison-' + mode, [sys.executable, '-B', 'odin/fx/delay/compare/run.py', mode])
    for log in work.glob('delay-rust-*/build.log'):
        shutil.copyfile(log, evidence / (mode + '-' + log.parent.name + '.log'))

print('Delay gate:', 'failed: ' + ', '.join(failures) if failures else 'passed', flush=True)
sys.exit(bool(failures))
