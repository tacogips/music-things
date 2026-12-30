"""Focused checks for routine phase admission and evidence identity."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('routine', Path(__file__).resolve().parents[1] / 'scripts/test_smb.py')
routine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(routine)

class Routing(unittest.TestCase):
    def test_routing_check_failure_stops_before_proof(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / 'out').mkdir()
            private = root / 'run'
            private.mkdir()
            original = Path.cwd()
            try:
                with patch.object(routine.raven_output, 'output', return_value=root / 'out'), \
                     patch.object(routine, 'ROOT', root), patch.dict(os.environ, {'RAVEN_RUN_DIR': str(private)}), \
                     patch.object(routine.verify, 'run', side_effect=ValueError('routing failed')), \
                     patch.object(routine.verify, 'verify') as phases:
                    self.assertEqual(routine.main(), 1)
                    phases.assert_not_called()
                self.assertTrue(next((root / 'out').glob('*.log')).read_text().endswith('FAIL exit 1\n'))
            finally:
                os.chdir(original)
                tempfile.tempdir = None

    def exercise_phases(self, results, snapshots):
        with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as directory:
            root = Path(directory).resolve()
            (root / 'out').mkdir()
            private = root / 'run'
            private.mkdir()
            original = Path.cwd()
            try:
                with patch.object(routine.raven_output, 'output', return_value=root / 'out'), \
                     patch.object(routine, 'ROOT', root), patch.dict(os.environ, {'RAVEN_RUN_DIR': str(private)}), \
                     patch.object(routine.verify, 'run'), patch.object(routine.verify, 'contract', return_value={}), \
                     patch.object(routine.verify, 'routine_snapshot', side_effect=snapshots), \
                     patch.object(routine.verify, 'verify', side_effect=results) as phases:
                    status = routine.main()
                    return status, [call.args[2] for call in phases.call_args_list]
            finally:
                os.chdir(original)
                tempfile.tempdir = None

    def test_phase_order_and_rejections(self):
        self.assertEqual(self.exercise_phases([None, None], [{}, {}, {}]), (0, [True, False]))
        self.assertEqual(self.exercise_phases([{'passed': False}], [{}, {}]), (1, [True]))
        self.assertEqual(self.exercise_phases([False], [{}]), (1, [True]))
        self.assertEqual(self.exercise_phases([ValueError('failed')], [{}]), (1, [True]))
        self.assertEqual(self.exercise_phases([None], [{'x': 1}, {'x': 2}]), (1, [True]))
        self.assertEqual(self.exercise_phases([None, {'passed': False}], [{}, {}, {}]), (1, [True, False]))
        self.assertEqual(self.exercise_phases([None, False], [{}, {}]), (1, [True, False]))
        self.assertEqual(self.exercise_phases([None, ValueError('failed')], [{}, {}]), (1, [True, False]))
        self.assertEqual(self.exercise_phases([None, None], [{'design': 1}, {'design': 1}, {'design': 2}]), (1, [True, False]))

    def test_design_is_snapshotted(self):
        self.assertIn('impl-plans/music-smb-live/design.md', routine.verify.ROUTINE_INPUTS)

    def test_emitted_digest_and_private_routing(self):
        import hashlib
        import json
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / 'out').mkdir()
            private = root / 'run'
            private.mkdir()
            snapshot = {'impl-plans/music-smb-live/design.md': 'changed'}
            original = Path.cwd()
            def phase(base, log, prove, **kwargs):
                self.assertEqual(base, private)
                self.assertEqual(Path(log.name), private / 'commands.log')
                self.assertEqual(Path(os.environ['TMPDIR']), private / 'tmp')
                self.assertEqual(Path(os.environ['RAVEN_LEAN_OLEAN']), private / 'olean')
            try:
                with patch.object(routine.raven_output, 'output', return_value=root / 'out'), \
                     patch.object(routine, 'ROOT', root), patch.dict(os.environ, {'RAVEN_RUN_DIR': str(private)}), \
                     patch.object(routine.verify, 'run'), patch.object(routine.verify, 'contract', return_value={}), \
                     patch.object(routine.verify, 'routine_snapshot', return_value=snapshot), \
                     patch.object(routine.verify, 'verify', side_effect=phase):
                    self.assertEqual(routine.main(), 0)
                logs = list((root / 'out').glob('smb-routine.*.log'))
                self.assertEqual(len(logs), 1)
                digest = hashlib.sha256(json.dumps(snapshot, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
                self.assertIn('snapshot sha256 ' + digest, logs[0].read_text())
            finally:
                os.chdir(original)
                tempfile.tempdir = None

    def test_real_snapshot_changes_emitted_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / 'out').mkdir()
            design = root / 'impl-plans/music-smb-live/design.md'
            design.parent.mkdir(parents=True)
            original = Path.cwd()
            digests = []
            try:
                with patch.object(routine.raven_output, 'output', return_value=root / 'out'), \
                     patch.object(routine, 'ROOT', root), patch.object(routine.verify, 'ROOT', root), \
                     patch.object(routine.verify, 'ROUTINE_INPUTS', ('impl-plans/music-smb-live/design.md',)), \
                     patch.object(routine.verify, 'run'), patch.object(routine.verify, 'contract', return_value={}), \
                     patch.object(routine.verify, 'verify', return_value=None):
                    for i in range(2):
                        design.write_text(str(i))
                        private = root / f'run{i}'
                        private.mkdir()
                        with patch.dict(os.environ, {'RAVEN_RUN_DIR': str(private)}):
                            self.assertEqual(routine.main(), 0)
                        logs = sorted((root / 'out').glob('smb-routine.*.log'), key=lambda p: p.stat().st_mtime_ns)
                        digests.append(next(line for line in logs[-1].read_text().splitlines() if line.startswith('snapshot sha256 ')))
                self.assertNotEqual(*digests)
            finally:
                os.chdir(original)
                tempfile.tempdir = None

    def test_transcript_close_failure_records_verdict(self):
        original_open = Path.open
        class BrokenClose:
            def __init__(self, stream):
                self.stream = stream
            def __getattr__(self, name):
                return getattr(self.stream, name)
            def close(self):
                self.stream.close()
                raise OSError('close failed')
        def open_file(path, *args, **kwargs):
            stream = original_open(path, *args, **kwargs)
            return BrokenClose(stream) if path.name == 'commands.log' else stream
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / 'out').mkdir()
            private = root / 'run'
            private.mkdir()
            original = Path.cwd()
            try:
                with patch.object(routine.raven_output, 'output', return_value=root / 'out'), \
                     patch.object(routine, 'ROOT', root), patch.dict(os.environ, {'RAVEN_RUN_DIR': str(private)}), \
                     patch.object(Path, 'open', open_file), patch.object(routine.verify, 'run'), \
                     patch.object(routine.verify, 'contract', return_value={}), \
                     patch.object(routine.verify, 'routine_snapshot', return_value={}), patch.object(routine.verify, 'verify', return_value=None):
                    self.assertEqual(routine.main(), 1)
                self.assertTrue(next((root / 'out').glob('*.log')).read_text().endswith('FAIL exit 1\n'))
            finally:
                os.chdir(original)
                tempfile.tempdir = None

    def test_changed_inputs_rejected(self):
        with self.assertRaises(ValueError):
            routine.verify.unchanged({'design': (1,)}, {'design': (2,)})

    def test_evidence_failure_fails_routine(self):
        with patch.object(routine, 'check_log', side_effect=ValueError('replaced')):
            self.assertEqual(self.exercise_phases([None, None], [{}, {}, {}])[0], 1)

    def test_design_changes_digest(self):
        import hashlib
        import json
        def digest(value):
            return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
        self.assertNotEqual(digest({'design': 'a'}), digest({'design': 'b'}))
        self.assertEqual(self.exercise_phases([None], [{'design': 'a'}, {'design': 'b'}]), (1, [True]))
        self.assertEqual(self.exercise_phases([None, None], [{'design': 'a'}, {'design': 'a'}, {'design': 'b'}]), (1, [True, False]))

    def test_log_identity_and_terminal(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'log'
            path.write_text('PASS exit 0\n')
            info = path.stat()
            identity = (info.st_dev, info.st_ino)
            routine.check_log(path, identity, 'PASS exit 0\n')
            real_stat = os.stat
            def truncate_before_stat(*args, **kwargs):
                path.write_text('PASS')
                return real_stat(*args, **kwargs)
            with patch.object(routine.os, 'stat', side_effect=truncate_before_stat):
                with self.assertRaises(ValueError):
                    routine.check_log(path, identity, 'PASS exit 0\n')
            path.write_text('PASS exit 0\n')
            replacement = Path(directory) / 'racing-replacement'
            replacement.write_text('PASS exit 0\n')
            real_open = os.open
            def replace_before_open(*args, **kwargs):
                replacement.replace(path)
                return real_open(*args, **kwargs)
            with patch.object(routine.os, 'open', side_effect=replace_before_open):
                with self.assertRaises(ValueError):
                    routine.check_log(path, identity, 'PASS exit 0\n')
            info = path.stat()
            identity = (info.st_dev, info.st_ino)
            replacement.write_text('PASS exit 0\n')
            def replace_after_open(*args, **kwargs):
                fd = real_open(*args, **kwargs)
                replacement.replace(path)
                return fd
            with patch.object(routine.os, 'open', side_effect=replace_after_open):
                with self.assertRaises(ValueError):
                    routine.check_log(path, identity, 'PASS exit 0\n')
            info = path.stat()
            identity = (info.st_dev, info.st_ino)
            path.unlink()
            os.mkfifo(path)
            with self.assertRaises(ValueError):
                routine.check_log(path, identity, 'PASS exit 0\n')
            path.unlink()
            path.write_text('PASS exit 0\n')
            info = path.stat()
            identity = (info.st_dev, info.st_ino)
            path.write_text('WRONG PASS exit 0\n')
            with self.assertRaises(ValueError):
                routine.check_log(path, identity, 'PASS exit 0\n')
            path.write_text('PASS')
            with self.assertRaises(ValueError):
                routine.check_log(path, identity, 'PASS exit 0\n')
            path.unlink()
            with self.assertRaises(OSError):
                routine.check_log(path, identity, 'PASS exit 0\n')
            replacement = Path(directory) / 'replacement'
            replacement.write_text('PASS exit 0\n')
            replacement.replace(path)
            with self.assertRaises(ValueError):
                routine.check_log(path, identity, 'PASS exit 0\n')
            path.unlink()
            path.symlink_to(Path(directory) / 'other')
            (Path(directory) / 'other').write_text('PASS exit 0\n')
            with self.assertRaises(OSError):
                routine.check_log(path, identity, 'PASS exit 0\n')

if __name__ == '__main__':
    unittest.main()
