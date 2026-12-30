"""Cancellation owns processes even during launch and repeated signals."""
import io
import signal
import unittest
from unittest.mock import patch
import formal_check
import quint_server


class InterruptTest(unittest.TestCase):
    def test_tlc_endpoint_uses_ephemeral_local_port(self):
        with patch.object(quint_server.socket, 'socket') as factory:
            listener = factory.return_value.__enter__.return_value
            listener.getsockname.return_value = ('127.0.0.1', 43127)
            self.assertEqual(quint_server.tlc_endpoint(), 'localhost:43127')
            listener.bind.assert_called_once_with(('127.0.0.1', 0))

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
