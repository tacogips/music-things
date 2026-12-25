"""Run independent command checks and only admit evidence for unchanged inputs."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[3] / 'scripts'))
import check_modes  # noqa: E402
from odin_flags import PLAIN  # noqa: E402

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from raven_workflow import prepare_raven
sys.path.insert(0, str(HERE))
import oracle
from evidence import snapshot, unchanged

PKG = 'odin/smb'
DESIGN = ('design.md', 'proofs/Shifter.lean', 'stream.qnt')
INPUTS = ('odin', 'cli', '.gitmodules', 'vendor/raven', 'scripts', 'mise.toml',
          '.agents/skills/odin-package-design', '.riela/workflows/smb-shift')


def contract():
    return {name: hashlib.sha256((ROOT / PKG / name).read_bytes()).hexdigest()
            for name in DESIGN}


def run(log, command, required=None, **extra):
    print('$', *command, file=log, flush=True)
    try:
        result = subprocess.run(['mise', 'exec', '--', *command], text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                env={**os.environ, **extra, 'MISE_JOBS':'1'}, timeout=5400)
    except subprocess.TimeoutExpired as error:
        output = error.output or ''
        if isinstance(output, bytes):
            output = output.decode('utf-8', errors='replace')
        print(output, file=log)
        print('exit timeout', file=log, flush=True)
        raise
    print(result.stdout, file=log)
    print('exit', result.returncode, file=log, flush=True)
    if re.search(r'(?i)failed assertion|command buffer error|metal validation error', result.stdout):
        raise ValueError('Metal validation diagnostic')
    if result.returncode or (required and len(re.findall(required, result.stdout, re.M)) != 1):
        raise ValueError(f'failed command or missing evidence: {command}, {required}')


ROUTINE_INPUTS = INPUTS + ('lean-odin', 'quint-odin', 'tests/test_smb_routing.py',
                           'impl-plans/music-smb-live/design.md')

def routine_snapshot():
    return snapshot(ROOT, ROUTINE_INPUTS, excluded=('cli/raven-boot', 'odin/pitch/pitch.odin'))

def full_snapshot():
    return snapshot(ROOT, INPUTS)


def verify(base, log, prove, proof_already_checked=False, routine=False, expected_snapshot=None):
    stamp = base / 'smb-shift-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    take_snapshot = routine_snapshot if routine else full_snapshot
    before = take_snapshot()
    if expected_snapshot is not None:
        unchanged(expected_snapshot, before)
    inputs = contract()
    if not prove and (stamp.is_symlink() or
                      json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='smb-shift.'))
    print('Evidence', out, file=log, flush=True)
    raven = '.raven/raven'
    source = PKG + '/' + DESIGN[1]
    if not proof_already_checked:
        proof_command = [raven, 'lean', 'prove', source]
        if routine:
            work = base / 'proof-work'
            work.mkdir()
            for name in ('odin', 'lean-odin'):
                (work / name).symlink_to(ROOT / name, target_is_directory=True)
            proof_command = ['sh', '-e', '-c', 'cd "$1"; shift; exec "$@"', 'sh', str(work), str(ROOT / raven), 'lean', 'prove', source]
        run(log, proof_command,
            r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b',
            **({'RAVEN_BUILD_ROOT': str(base)} if routine else {}))
        run(log, [raven, 'quint', 'check', PKG+'/stream.qnt'])
    if prove:
        unchanged(before, take_snapshot())
        tmp = out / 'contract.json'
        tmp.write_text(json.dumps(inputs))
        tmp.replace(stamp)
        return
    for name in ('implementation.md', 'tests.md', 'design-review.md'):
        if not (ROOT / PKG / name).read_text().strip():
            raise ValueError('missing ' + name)
    run(log, ['python', '-B', '.agents/skills/odin-package-design/scripts/deps.py',
              PKG+'/consumer', '--require', PKG,
              '--forbid', 'vendor/raven'])
    for mode in check_modes.modes():
        flags = ['-vet', '-o:'+mode]
        run(log, ['odin', 'test', PKG, *flags, '-define:ODIN_TEST_RANDOM_SEED=12345',
                  '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:'+str(out / ('unit-'+mode))],
            r'^Finished [1-9]\d* tests? in .*All tests were successful\.')
        fixtures = out / ('fixtures-' + mode)
        fixtures.mkdir()
        oracle.prepare(fixtures)
        run(log, ['odin', 'run', PKG+'/consumer', *flags, '-out:'+str(out / ('consumer-'+mode)), '--', str(fixtures)],
            r'^SMB_CONSUMER_OK samples=11025 fixtures=2 allocations=0$')
        try:
            oracle.compare(fixtures, log)
        except ValueError as error:
            print("FAIL", error, file=log)
            raise
    if routine:
        traces = out / 'traces'
        traces.mkdir()
        run(log, ['quint', 'run', PKG+'/stream.qnt', '--backend', 'rust', '--invariant', 'safe',
                  '--max-samples', '100', '--n-traces', '100', '--max-steps', '60', '--seed', '12345',
                  '--out-itf', str(traces / '{seq}.itf.json'), '--verbosity', '1'])
        files = sorted(traces.glob('*.itf.json'))
        if len(files) != 100 or any(p.is_symlink() or not p.is_file() for p in files):
            raise ValueError('incomplete trace set')
        runner = out / 'replay-bin'
        run(log, ['odin', 'build', PKG+'/replay', '-out:'+str(runner), *PLAIN])
        run(log, [str(runner), *(str(p) for p in files)], r'^Replayed 100 traces$')
    else:
        run(log, [raven, 'quint', 'test', PKG+'/stream.qnt', 'safe', '100', '60', '12345'],
            r'^Replayed 100 traces$', RAVEN_RUNNER=PKG+'/replay')
    controls = out / 'controls'
    controls.mkdir()
    run(log, ['python', '-B', PKG+'/controls.py', str(controls)], r'^SMB_CONTROLS_OK$')
    run(log, ['python', '-B', str(HERE/'test_oracle.py')], **({'SMB_ROUTINE': '1'} if routine else {}))
    unchanged(expected_snapshot if expected_snapshot is not None else before, take_snapshot())

def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile('.raven'):
            raise ValueError('Raven home mismatch')
        path = base / ('smb-shift-prove.log' if prove else 'smb-shift-verify.log')
        result['log'] = str(path)
        with path.open('w') as log:
            print(build, file=log)
            try:
                verify(base, log, prove)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                print('FAIL', exc, file=log)
                raise
        result['passed'] = True
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        result['error'] = str(exc)
    print(json.dumps(result))


if __name__ == '__main__':
    main('--prove' in sys.argv)
