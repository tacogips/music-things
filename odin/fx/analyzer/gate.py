"""Foreground analyzer verification; each command has a durable log and exit code."""
import os
import json
from pathlib import Path
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402
from quint_server import tlc_endpoint  # noqa: E402

root = Path(__file__).resolve().parents[3]
os.chdir(root)
out = Path('.raven/analyzer-gate')
out.mkdir(parents=True, exist_ok=True)
work = Path(os.environ['RAVEN_RUN_DIR'])
failures = []


def run(name, args):
    log = out / (name + '.log')
    with log.open('w') as stream:
        stream.write('$ ' + ' '.join(args) + '\n')
        stream.flush()
        try:
            result = subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT, check=False)
            code = result.returncode
        except OSError as exc:
            stream.write(str(exc) + '\n')
            code = 127
        stream.write(f'\nexit: {code}\n')
    print(f'{name}: exit {code}, {log}', flush=True)
    if code:
        failures.append(name)
    return code


run('lean', ['mise', 'exec', '--', '.raven/raven', 'lean', 'prove', 'odin/fx/analyzer/proofs/Bounds.lean'])
run('oracle-comparison', [sys.executable, 'odin/fx/analyzer/oracle_compare.py'])
run('tlc', ['mise', 'exec', '--', 'quint', 'verify', 'odin/fx/analyzer/ring_bounds.qnt', '--backend', 'tlc', '--step', 'advance', '--invariant', 'invariant', '--max-steps', '5',
            '--server-endpoint=' + tlc_endpoint()])
# TLC explores five transitions; directed tests cover wrap and retry beyond that bound.
run('directed', ['mise', 'exec', '--', 'quint', 'test', 'odin/fx/analyzer/machine.qnt', '--backend', 'rust'])
simulations = {}
for seed in ('42', '8675309'):
    simulations[seed] = run('simulation-' + seed, ['mise', 'exec', '--', 'quint', 'run', 'odin/fx/analyzer/machine.qnt', '--backend', 'rust', '--step', 'advance', '--invariant', 'invariant', '--seed', seed, '--max-steps', '40', '--out-itf', str(out / ('seed-' + seed + '.itf.json'))])
replay_ready = False
BUILDS = [('replay', 'odin/fx/analyzer/replay', PLAIN),
          *[('consumer-' + label, 'odin/fx/analyzer/consumer', flags)
            for label, flags in check_modes.select(('debug', PLAIN), ('speed', ['-o:speed']))]]
for name, source, flags in BUILDS:
    binary = str(work / name)
    if run(name + '-build', ['odin', 'build', source, '-out:' + binary, *flags]) == 0:
        if name == 'replay':
            replay_ready = True
        else:
            run(name, [binary])


def replay_trace(name, path, minimum):
    try:
        trace = json.loads(path.read_text())
        if not isinstance(trace.get('states'), list) or len(trace['states']) < minimum:
            raise ValueError('trace too short')
    except (OSError, ValueError, TypeError) as exc:
        print(f'{name}: invalid trace: {exc}', flush=True)
        failures.append(name)
        return False
    return run(name, [sys.executable, 'odin/fx/analyzer/replay/itf.py', str(path),
                      str(out / (name + '.json')), str(work / 'replay')]) == 0


if replay_ready:
    for seed in ('42', '8675309'):
        if simulations[seed] == 0:
            replay_trace('seed-replay-' + seed, out / ('seed-' + seed + '.itf.json'), 2)
    directed = out / 'directed.itf.json'
    directed_result = run('directed-export', ['mise', 'exec', '--', 'quint', 'test', 'odin/fx/analyzer/machine.qnt', '--backend', 'rust', '--match', 'directedReplayTest', '--out-itf', str(directed)])
    if directed_result == 0 and replay_trace('directed-replay', directed, 23):
        rows = json.loads((out / 'directed-replay.json').read_text())
        if len(rows) != 23 or rows[1]['cursor'] != 0 or not rows[1]['cursor_written']:
            failures.append('cursor-control-fixture')
        else:
            rows[1]['cursor'] = 1
            mutated = out / 'cursor-control.json'
            mutated.write_text(json.dumps(rows))
            log = out / 'cursor-control.log'
            with log.open('w') as stream:
                result = subprocess.run([str(work / 'replay'), str(mutated)], stdout=stream, stderr=subprocess.STDOUT, check=False)
                stream.write(f'\nexit: {result.returncode}\n')
            output = log.read_text().splitlines()
            print(f'cursor-control: exit {result.returncode}, {log}', flush=True)
            if result.returncode != 1 or output != ['CURSOR_MISMATCH 1 0 1', '', 'exit: 1']:
                failures.append('cursor-control')
else:
    failures.append('production-replay-unavailable')
sys.exit(1 if failures else 0)
