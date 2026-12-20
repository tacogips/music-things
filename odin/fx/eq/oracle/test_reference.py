"""Exercise pinned metadata, stereo audio, reset and persistent block history."""
import subprocess
from rust_build import build_host

host = build_host()
kinds = {'lpf': 2, 'hpf': 2, 'bpf': 2, 'notch': 2, 'narrow': 2,
         'peq': 10, 'geq': 8, 'tilt': 2, 'tone': 2, 'loudness-eq': 1}

def run(commands):
    return subprocess.run([str(host)], input='\n'.join(commands) + '\n',
                          text=True, capture_output=True, check=True).stdout.splitlines()

for kind, count in kinds.items():
    frames = ['3f800000 00000000', '00000000 bf000000'] + ['00000000 00000000'] * 30
    process = lambda block: 'process 48000 ' + str(len(block)) + ' ' + ' '.join(block)
    lines = run(['init ' + kind, 'meta', process(frames), 'reset',
                 process(frames[:1]), process(frames[1:])])
    assert len(lines) == 6 and lines[0] == lines[3] == 'ok 1'
    meta = lines[1].split()
    assert meta[:2] == ['meta', str(count)] and len(meta) == 2 + 5 * count
    whole, first, rest = (lines[i].split() for i in (2, 4, 5))
    assert whole[:2] == ['block', '32'] and first[:2] == ['block', '1'] and rest[:2] == ['block', '31']
    assert whole[2:66] == first[2:4] + rest[2:64]
    assert whole[66:] == rest[64:] and len(whole[66:]) == 32
print('reference checks passed for 10 kinds')
