"""Exercise the dispatch model against native replay and a compiled write mutant."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
from odin_flags import PLAIN  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]
os.chdir(ROOT)
OUT = ROOT / '.raven' / 'fx-replay-check-runs'
OUT.mkdir(parents=True, exist_ok=True)
work = Path(tempfile.mkdtemp(prefix='run-', dir=OUT))


def run(name, args):
    log = work / (name + '.log')
    try:
        result = subprocess.run([str(x) for x in args], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
        code, output = result.returncode, result.stdout
    except OSError as exc:
        code, output = 127, str(exc) + '\n'
    log.write_text(output + f'\nexit: {code}\n')
    print(f'{name}: exit {code}, {log}', flush=True)
    return code, output


def require(name, args):
    code, output = run(name, args)
    if code != 0:
        raise RuntimeError(f'{name} failed')
    return output


def main():
    model = ROOT / 'odin/fx/dispatch.qnt'
    require('quint-suite', ['mise', 'exec', '--', 'quint', 'test', model, '--backend', 'rust', '--match', '^(namedChange|directed)$'])
    traces = {}
    for test in ('namedChange', 'directed'):
        trace = work / (test + '.itf.json')
        require('export-' + test, ['mise', 'exec', '--', 'quint', 'test', model,
                                   '--backend', 'rust', '--match', test, '--out-itf', trace])
        data = json.loads(trace.read_text())
        if data.get('vars') != ['s'] or len(data.get('states', [])) < 3:
            raise RuntimeError(f'{test}: missing or incomplete trace')
        traces[test] = trace
    for seed in ('42', '2024', '8675309'):
        trace = work / ('seed-' + seed + '.itf.json')
        require('generate-seed-' + seed, ['mise', 'exec', '--', 'quint', 'run', model,
                '--backend', 'rust', '--seed', seed, '--max-steps', '100',
                '--invariant', 'invariant', '--out-itf', trace])
        data = json.loads(trace.read_text())
        if data.get('vars') != ['s'] or len(data.get('states', [])) < 3:
            raise RuntimeError(f'seed {seed}: missing or incomplete trace')
        traces['seed-' + seed] = trace
    states = json.loads(traces['namedChange'].read_text())['states']
    if (states[2]['s']['op'] != 'named' or states[2]['s']['name'] != 'gain'
            or int(states[2]['s']['a']['#bigint']) != 12):
        raise RuntimeError('named write control fixture changed')

    # Keep both the source and compiled mutant separate from the working tree.
    shutil.copytree(ROOT / 'odin/fx', work / 'odin/fx')
    shutil.copytree(ROOT / 'odin/dsp', work / 'odin/dsp')
    source = work / 'odin/fx/parameters.odin'
    pristine = source.read_text()
    needle = 'if d.params[i].name == name { return set(effect, i, value) }'
    if pristine.count(needle) != 1:
        raise RuntimeError('named write mutation site is ambiguous or missing')
    binary = work / 'replay-bin'
    driver = work / 'odin/fx/replay'
    adapter = ROOT / 'odin/fx/replay/itf.py'

    def build(label):
        require(label, ['mise', 'exec', '--', 'odin', 'build', driver, '-out:' + str(binary), *PLAIN])

    def replay(label, trace):
        return run(label, [sys.executable, adapter, trace, work / (label + '.json'), binary])

    build('pristine-build')
    for name, trace in traces.items():
        if replay('pristine-' + name, trace)[0] != 0:
            raise RuntimeError('pristine replay failed')
    source.write_text(pristine.replace(needle, 'if d.params[i].name == name { return true }'))
    build('mutant-build')
    code, output = replay('mutant-namedChange', traces['namedChange'])
    if code != 1 or not re.search(r'\bmismatch step\s+2\s+a\s+0\s+12(?:\s|$)', output):
        raise RuntimeError('mutant did not produce the expected step 2 a mismatch')
    source.write_text(pristine)
    build('restored-build')
    for name, trace in traces.items():
        if replay('restored-' + name, trace)[0] != 0:
            raise RuntimeError('restored replay failed')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, RuntimeError) as exc:
        print(f'fx replay check failed: {exc}', file=sys.stderr)
        sys.exit(1)
