"""Run the reviewed SMB phases within Raven's private foreground run."""
import hashlib
import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import traceback

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / '.riela/workflows/smb-shift'))
import verify
import check_modes
import raven_output


def check_log(path, identity, terminal):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or (info.st_dev, info.st_ino) != identity:
            raise ValueError('evidence log replaced')
        lines = stream.read().splitlines(keepends=True)
        if not lines or lines[-1] != terminal.encode():
            raise ValueError('incomplete evidence log')
        current = os.stat(path, follow_symlinks=False)
        if not stat.S_ISREG(current.st_mode) or (current.st_dev, current.st_ino) != identity:
            raise ValueError('evidence log replaced')
        if (current.st_size, current.st_mtime_ns, current.st_ctime_ns) != (info.st_size, info.st_mtime_ns, info.st_ctime_ns):
            raise ValueError('evidence log changed during validation')


def main():
    os.chdir(ROOT)
    private = Path(os.environ['RAVEN_RUN_DIR']).resolve(strict=True)
    scratch = private / 'tmp'
    scratch.mkdir()
    os.environ['TMPDIR'] = str(scratch)
    os.environ['RAVEN_LEAN_OLEAN'] = str(private / 'olean')
    tempfile.tempdir = str(scratch)
    fd, name = tempfile.mkstemp(dir=raven_output.output(), prefix='smb-routine.', suffix='.log')
    path = Path(name)
    print('SMB evidence:', path, flush=True)
    identity = os.fstat(fd)
    status = 1
    try:
        with os.fdopen(fd, 'w') as log:
            try:
                transcript = (private / 'commands.log').open('w')
                verify.run(transcript, ['python', '-B', 'tests/test_smb_routing.py'])
                before = verify.routine_snapshot()
                digest = hashlib.sha256(json.dumps(before, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
                print('snapshot sha256', digest, file=log, flush=True)
                print('contract', json.dumps(verify.contract(), sort_keys=True), file=log, flush=True)
                for phase in ('prove', 'verify'):
                    print('phase', phase, file=log, flush=True)
                    result = verify.verify(private, transcript, phase == 'prove', proof_already_checked=phase == 'verify', routine=True, expected_snapshot=before)
                    if result is not None and (not isinstance(result, dict) or result.get('passed') is not True):
                        raise ValueError('phase failed')
                    verify.unchanged(before, verify.routine_snapshot())
                transcript.close()
                print(f'evidence: {check_modes.describe()}, 2 fixtures, 100 traces, controls and oracle passed', file=log, flush=True)
                status = 0
            except Exception:
                traceback.print_exc(file=log)
                if 'transcript' in locals():
                    try:
                        traceback.print_exc(file=transcript)
                        transcript.close()
                    except Exception:
                        pass
            terminal = f"{'PASS' if status == 0 else 'FAIL'} exit {status}\n"
            log.write(terminal)
            log.flush()
            check_log(path, (identity.st_dev, identity.st_ino), terminal)
        check_log(path, (identity.st_dev, identity.st_ino), terminal)
    except Exception:
        traceback.print_exc()
        return 1
    return status


if __name__ == '__main__':
    sys.exit(main())
