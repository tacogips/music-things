"""Check the Delay model and replay its generated traces against the DSP code."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile


class Terminated(Exception):
    pass


def owned_run(command, log, timeout=None, cwd=None):
    """Own a child group from before launch until its output and status are logged."""
    process = None
    cancelled = None
    def cancel(signum, frame):
        nonlocal cancelled
        if cancelled is None:
            cancelled = signum
        if process is not None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass

    previous = {sig: signal.signal(sig, cancel) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   text=True, cwd=cwd, process_group=0)
        if cancelled is not None:
            cancel(cancelled, None)
        timed_out = False
        try:
            output, _ = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            output, _ = process.communicate()
        print(output, file=log, end='', flush=True)
        print(('interrupted; ' if cancelled else 'timeout; ' if timed_out else '') +
              f'exit: {process.returncode}', file=log, flush=True)
        if cancelled:
            raise Terminated(f'signal {cancelled}')
        if timed_out:
            raise RuntimeError(f'Command timed out after {timeout}s')
        return subprocess.CompletedProcess(command, process.returncode, output)
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def verify_delay():
    base = Path('.raven/music-dsp')
    base.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix='delay-', dir=base))
    model = 'odin/dsp/Delay.qnt'
    log_path = work / 'formal.log'
    with log_path.open('w') as log:
        def run(command, expected=0, diagnostic=None, timeout=None, cwd=None):
            print('+', *map(str, command), file=log, flush=True)
            result = owned_run(command, log, timeout=timeout, cwd=cwd)
            if result.returncode != expected or (diagnostic and diagnostic not in result.stdout):
                raise RuntimeError(f'Unexpected result for {command}; see {log_path}')

        run(['.raven/raven', 'quint', 'check', model])
        traces = []
        for name in ('repeatedWraps', 'failedPrefixWrite', 'grantsAndExhaustion'):
            path = work / (name + '.json')
            run(['mise', 'exec', '--', 'quint', 'test', model, '--backend=rust',
                 '--match=^' + name + '$', '--out-itf=' + str(path)])
            if not path.is_file():
                raise RuntimeError(f'Missing directed trace {path}; see {log_path}')
            traces.append(path)
        random_path = work / 'random.json'
        run(['mise', 'exec', '--', 'quint', 'run', model, '--backend=rust',
             '--invariant=safe', '--max-samples=100', '--max-steps=40', '--seed=12345',
             '--out-itf=' + str(random_path)])
        if not random_path.is_file():
            raise RuntimeError(f'Missing seeded trace {random_path}; see {log_path}')
        traces.append(random_path)
        run(['quint', 'verify', str(Path(model).resolve()), '--backend=tlc',
             '--step=boundedStep', '--invariant=safe', '--max-steps=10'], timeout=240, cwd=work.resolve())
        binary = work / 'replay'
        run(['odin', 'build', 'odin/dsp/replay', '-out:' + str(binary)])
        run([str(binary), *map(str, traces)])
        original = traces[1]
        run([str(binary), '--corrupt', str(original)], expected=1,
            diagnostic='step 1: state mismatch (write)')
        run([str(binary), str(original)])
    print(f'Delay formal verification passed; log: {log_path}', flush=True)
