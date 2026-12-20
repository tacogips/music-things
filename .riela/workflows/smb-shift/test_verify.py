"""Exercise proof admission without accepting or modifying production evidence."""
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import verify
from raven_workflow import scratch_run


class Admission(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.pkg = self.root / verify.PKG
        (self.pkg / 'proofs').mkdir(parents=True)
        for name in (*verify.DESIGN, 'implementation.md', 'tests.md', 'design-review.md'):
            (self.pkg / name).write_text(name)
        self.log = (self.root / 'checks.log').open('w')
        self.addCleanup(self.log.close)
        context = patch.multiple(verify, ROOT=self.root, INPUTS=(verify.PKG,))
        context.start()
        self.addCleanup(context.stop)

    def test_proof_must_be_current(self):
        with patch.object(verify, 'run') as run, patch.object(verify.oracle, 'compare'):
            with self.assertRaises(FileNotFoundError):
                verify.verify(self.root, self.log, False)
            verify.verify(self.root, self.log, True)
            self.assertEqual(run.call_count, 2)
            verify.verify(self.root, self.log, False)
            for name in verify.DESIGN:
                path = self.pkg / name
                path.write_text('changed')
                with self.assertRaisesRegex(ValueError, 'contract changed'):
                    verify.verify(self.root, self.log, False)
                path.write_text(name)
            run.side_effect = ValueError('proof failed')
            with self.assertRaisesRegex(ValueError, 'proof failed'):
                verify.verify(self.root, self.log, True)
            self.assertFalse((self.root / 'smb-shift-contract.json').exists())

    def test_proof_marker_names_exact_source(self):
        with patch.object(verify, 'run') as run:
            verify.verify(self.root, self.log, True)
        _, command, pattern = run.call_args_list[0].args
        expected = verify.PKG + '/' + verify.DESIGN[1]
        self.assertEqual(command[-1], expected)
        line = 'axiom audit ok: ' + expected + ' (21 declarations, 4 theorems, only standard axioms)'
        self.assertRegex(line, pattern)
        self.assertNotRegex(line.replace(expected, 'odin/space/proofs/Space.lean'), pattern)
        self.assertNotRegex(line.replace('4 theorems', '0 theorems'), pattern)

    def test_mid_run_change(self):
        with patch.object(verify, 'run', side_effect=lambda *_args: (self.pkg / 'file').touch()):
            with self.assertRaisesRegex(ValueError, 'inputs changed'):
                verify.verify(self.root, self.log, True)

    def test_original_snapshot_required_before_each_routine_phase(self):
        original = {'design': (1,)}
        changed = {'design': (2,)}
        with patch.object(verify, 'routine_snapshot', return_value=changed), \
             patch.object(verify, 'run') as run:
            for prove in (True, False):
                with self.subTest(prove=prove):
                    with self.assertRaisesRegex(ValueError, 'inputs changed'):
                        verify.verify(self.root, self.log, prove, routine=True,
                                      expected_snapshot=original)
            run.assert_not_called()

    def test_routine_proof_uses_private_checkout_without_precreating_output(self):
        with patch.object(verify, 'routine_snapshot', return_value={}), \
             patch.object(verify, 'run') as run:
            verify.verify(self.root, self.log, True, routine=True, expected_snapshot={})
        command = run.call_args_list[0].args[1]
        work = self.root / 'proof-work'
        self.assertEqual(command[:6], ['sh', '-e', '-c', 'cd "$1"; shift; exec "$@"', 'sh', str(work)])
        self.assertEqual(command[6:], [str(self.root / '.raven/raven'), 'lean', 'prove',
                                       verify.PKG + '/' + verify.DESIGN[1]])
        self.assertEqual(run.call_args_list[0].kwargs['RAVEN_BUILD_ROOT'], str(self.root))
        self.assertTrue((work / 'odin').is_symlink())
        self.assertTrue((work / 'lean-odin').is_symlink())
        self.assertFalse((work / '.raven').exists())

    def test_marker_and_status(self):
        for code, text in ((1, 'ok'), (0, ''), (0, 'not ok')):
            with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], code, text)):
                with self.assertRaises(ValueError):
                    verify.run(self.log, ['test'], '^ok$')


if __name__ == '__main__':
    unittest.main()
