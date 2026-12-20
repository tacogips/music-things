"""Cancellation owns processes even during launch and repeated signals."""
import io
import signal
import unittest
from unittest.mock import patch
import formal_check


class InterruptTest(unittest.TestCase):
    def test_startup_and_repeated_cancellation(self):
        for sig in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal=sig):
                class Process:
                    pid = 12345
                    returncode = -signal.SIGKILL
                    def communicate(self, timeout=None):
                        signal.raise_signal(sig)
                        return ('buffered output\n', None)
                def launch(*args, **kwargs):
                    signal.raise_signal(sig)
                    return Process()
                log = io.StringIO()
                with patch.object(formal_check.subprocess, 'Popen', side_effect=launch), \
                     patch.object(formal_check.os, 'killpg') as kill:
                    with self.assertRaises(formal_check.Terminated):
                        formal_check.owned_run(['test'], log)
                    self.assertGreaterEqual(kill.call_count, 1)
                self.assertIn('buffered output', log.getvalue())
                self.assertIn('interrupted; exit: -9', log.getvalue())


if __name__ == '__main__':
    unittest.main()
