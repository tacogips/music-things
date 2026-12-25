"""Check the Delay model and replay its generated traces against the DSP code."""
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / 'scripts'))
from odin_flags import PLAIN  # noqa: E402


class LogTee:
    def __init__(self, file):
        self.file = file

    def write(self, text):
        self.file.write(text)
        sys.stdout.write(text)

    def flush(self):
        self.file.flush()
        sys.stdout.flush()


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


def tlc_endpoint():
    """Choose a local ephemeral port to avoid the shared Quint default server."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        return "localhost:" + str(listener.getsockname()[1])


def verify_delay():
    base = Path(os.environ['RAVEN_RUN_DIR'])
    base.mkdir(parents=True, exist_ok=True)
    os.environ["TMPDIR"] = str(base.resolve())
    work = Path(tempfile.mkdtemp(prefix='delay-', dir=base))
    model = 'odin/dsp/Delay.qnt'
    log_path = work / 'formal.log'
    with log_path.open('w') as log_file:
        log = LogTee(log_file)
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
             '--step=boundedStep', '--invariant=safe', '--max-steps=10',
             '--server-endpoint=' + tlc_endpoint()], timeout=240, cwd=work.resolve())
        binary = work / 'replay'
        run(['odin', 'build', 'odin/dsp/replay', '-out:' + str(binary), *PLAIN])
        run([str(binary), *map(str, traces)])
        original = traces[1]
        run([str(binary), '--corrupt', str(original)], expected=1,
            diagnostic='step 1: state mismatch (write)')
        run([str(binary), str(original)])
    print(f'Delay formal verification passed; log: {log_path}', flush=True)


def verify_follower():
    base = Path(os.environ['RAVEN_RUN_DIR'])
    os.environ['TMPDIR'] = str(base.resolve())
    work = Path(tempfile.mkdtemp(prefix='follower-', dir=base))
    model = 'odin/dsp/Follower.qnt'
    log_path = work / 'formal.log'
    with log_path.open('w') as log_file:
        log = LogTee(log_file)

        def run(command, expected=0, diagnostic=None, timeout=None, cwd=None):
            print('+', *map(str, command), file=log, flush=True)
            result = owned_run(command, log, timeout=timeout, cwd=cwd)
            if result.returncode != expected or (diagnostic and diagnostic not in result.stdout):
                raise RuntimeError(f'Unexpected result for {command}; see {log_path}')

        run(['.raven/raven', 'lean', 'prove', 'odin/dsp/proofs/Follower.lean'])
        run(['.raven/raven', 'quint', 'check', model])
        traces = []
        for name in ('rise', 'fall', 'resetTrace'):
            path = work / (name + '.json')
            run(['mise', 'exec', '--', 'quint', 'test', model, '--backend=rust',
                 '--match=^' + name + '$', '--out-itf=' + str(path)])
            if not path.is_file():
                raise RuntimeError(f'Missing directed trace {path}; see {log_path}')
            traces.append(path)
        run(['quint', 'verify', str(Path(model).resolve()), '--backend=tlc',
             '--step=boundedStep', '--invariant=safe', '--max-steps=4',
             '--server-endpoint=' + tlc_endpoint()],
            timeout=240, cwd=work.resolve())
        binary = work / 'follower_replay'
        run(['odin', 'build', 'odin/dsp/follower_replay', '-out:' + str(binary), *PLAIN])
        run([str(binary), *map(str, traces)])
        data = json.loads(traces[0].read_text())
        data['states'][1]['result'] = 1
        corrupt = work / 'corrupt.json'
        corrupt.write_text(json.dumps(data))
        run([str(binary), str(corrupt)], expected=1,
            diagnostic='step 1: level or result mismatch (update)')
    print(f'Follower formal verification passed; log: {log_path}', flush=True)


def verify_fft():
    base = Path(os.environ['RAVEN_RUN_DIR'])
    os.environ['TMPDIR'] = str(base.resolve())
    work = Path(tempfile.mkdtemp(prefix='fft-formal-', dir=base))
    model = 'odin/dsp/FFT.qnt'
    log_path = work / 'formal.log'
    with log_path.open('w') as log_file:
        log = LogTee(log_file)

        def run(command, expected=0, diagnostic=None, timeout=None, cwd=None):
            print('+', *map(str, command), file=log, flush=True)
            result = owned_run(command, log, timeout=timeout, cwd=cwd)
            if result.returncode != expected or (diagnostic and diagnostic not in result.stdout):
                raise RuntimeError(f'Unexpected result for {command}; see {log_path}')

        run(['.raven/raven', 'quint', 'check', model])
        traces = []
        for name in ('reuse', 'refusal', 'layouts'):
            path = work / (name + '.json')
            run(['mise', 'exec', '--', 'quint', 'test', model, '--backend=rust',
                 '--match=^' + name + '$', '--out-itf=' + str(path)])
            if not path.is_file():
                raise RuntimeError(f'Missing directed trace {path}; see {log_path}')
            traces.append(path)
        random_path = work / 'seeded.json'
        run(['mise', 'exec', '--', 'quint', 'run', model, '--backend=rust',
             '--invariant=safe', '--max-samples=100', '--max-steps=4', '--seed=12345',
             '--out-itf=' + str(random_path)])
        if not random_path.is_file():
            raise RuntimeError(f'Missing seeded trace {random_path}; see {log_path}')
        traces.append(random_path)
        states = [state for path in traces for state in json.loads(path.read_text())['states']]
        required = [('prepare', -1, 0), ('prepare', 2, 0), ('prepare', 8, 0),
                    ('forward', 0, 0), ('forward', 0, 1), ('inverse', 0, 2)]
        observed = {(s['op'], int(s['request']['#bigint']), int(s['mode']['#bigint']))
                    for s in states}
        if not set(required) <= observed:
            raise RuntimeError(f'FFT trace coverage missing {set(required) - observed}; see {log_path}')
        run(['quint', 'verify', str(Path(model).resolve()), '--backend=tlc',
             '--step=boundedStep', '--invariant=safe', '--max-steps=4',
             '--server-endpoint=' + tlc_endpoint()],
            timeout=240, cwd=work.resolve())
        binary = work / 'fft_replay'
        run(['odin', 'build', 'odin/dsp/fft_replay', '-out:' + str(binary), *PLAIN])
        run([str(binary), *map(str, traces)])
        data = json.loads(traces[0].read_text())
        step = next(i for i, state in enumerate(data['states'])
                    if state['op'] == 'forward' and state['success'])
        data['states'][step]['preserved'] = True
        corrupt_preservation = work / 'corrupt-preservation.json'
        corrupt_preservation.write_text(json.dumps(data))
        run([str(binary), str(corrupt_preservation)], expected=1,
            diagnostic=f'step {step}: FFT state mismatch (forward)')
        data = json.loads(traces[0].read_text())
        data['states'][1]['success'] = not data['states'][1]['success']
        corrupt = work / 'corrupt.json'
        corrupt.write_text(json.dumps(data))
        run([str(binary), str(corrupt)], expected=1,
            diagnostic='step 1: FFT state mismatch (prepare)')
    print(f'FFT formal verification passed; log: {log_path}', flush=True)
