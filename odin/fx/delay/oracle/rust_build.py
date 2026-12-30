"""Build the pinned offline delay oracle and return its executable path."""
import io
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import sys

sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import raven_output  # noqa: E402

REVISION = 'fd3d57a20411a9884e01310d8dfc867d1c63ee2f'
MODULES = {
    'crates/music-things-fx/src/delay.rs': 'delay.rs',
    'crates/music-things-fx/src/param_set.rs': 'param_set.rs',
    'crates/music-things-fx/src/lib.rs': 'lib.rs',
    'crates/music-things-dsp/src/prim.rs': 'prim.rs',
}

def build_host():
    root = Path(os.environ.get('RAVEN_RUN_DIR') or raven_output.output())
    root.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix='delay-rust-', dir=root)).resolve()
    log_path = work / 'build.log'
    print(f'Rust host build log: {log_path}', flush=True)
    with log_path.open('w') as log:
        def run(args, **kwargs):
            print('+', *map(str, args), file=log, flush=True)
            result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kwargs)
            log.write(result.stderr.decode(errors='replace'))
            print('exit:', result.returncode, file=log, flush=True)
            if result.returncode:
                raise RuntimeError(f'command failed ({result.returncode}); see {log_path}')
            return result.stdout
        archive = run(['git', 'archive', '--format=tar', REVISION, *MODULES])
        with tarfile.open(fileobj=io.BytesIO(archive), mode='r:') as tar:
            for source, dest in MODULES.items():
                member = tar.getmember(source)
                if not member.isfile():
                    raise ValueError(source)
                with tar.extractfile(member) as stream:
                    (work / dest).write_bytes(stream.read())
        lib = (work / 'lib.rs').read_text()
        (work / 'param_def.rs').write_text(lib[lib.index('/// One named effect parameter.'):lib.index('/// The scalar state of one unit:')])
        shutil.copyfile('odin/fx/delay/oracle/host.rs', work / 'host.rs')
        binary = work / 'host'
        run(['rustc', '--edition=2021', '-Awarnings', str(work / 'host.rs'), '-o', str(binary)])
    return binary

if __name__ == '__main__':
    print(build_host())
