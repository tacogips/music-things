import io
import struct
import subprocess
import sys
import unittest
import tempfile
import os
from contextlib import contextmanager
from pathlib import Path

import oracle

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import scratch_run

@contextmanager
def oracle_scratch():
    if os.environ.get("SMB_ROUTINE"):
        yield tempfile.mkdtemp(prefix="smb-oracle.")
    else:
        with scratch_run() as name:
            yield name


class Reference(unittest.TestCase):
    def test_all_outputs(self):
        with oracle_scratch() as name:
            d = Path(name)
            oracle.prepare(d)
            self.assertEqual((d / 'input.f32').stat().st_size, oracle.COUNT * 4)
            for case in ('c1', 'c2'):
                data = subprocess.check_output(['git', 'show',
                    f'{oracle.REV}:crates/pitch/tests/fixtures/smb/{case}.i16'])
                obj = b''.join(struct.pack('<f', x / 32768) for (x,) in struct.iter_unpack('<h', data))
                for group in oracle.BLOCKS:
                    (d / f'{case}-{group}.f32').write_bytes(obj)
            oracle.compare(d, io.StringIO())
            path = d / 'c2-reset.f32'
            path.write_bytes(struct.pack('<f', 1 / 32768) + obj[4:])
            with self.assertRaisesRegex(ValueError, 'chunk divergence'):
                oracle.compare(d, io.StringIO())

    def test_sample_limits(self):
        expected = bytes(oracle.COUNT * 2)
        def block(x):
            return struct.pack('<f', x) + bytes((oracle.COUNT - 1) * 4)
        self.assertEqual(oracle.error(block(-3 / 32768), expected), 3)
        for bad in (block(4 / 32768), block(float('nan')), block(1), block(0)[:-1]):
            with self.assertRaises(ValueError):
                oracle.error(bad, expected)


if __name__ == '__main__':
    unittest.main()
