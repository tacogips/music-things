"""Negative controls for the cross-language stream comparison."""
import tempfile
import unittest
from pathlib import Path

from primitives_check import compare_rows


class ComparisonTest(unittest.TestCase):
    def compare(self, reference, actual):
        with tempfile.TemporaryDirectory(dir=__import__('os').environ['RAVEN_RUN_DIR']) as directory:
            ref = Path(directory) / 'reference'
            got = Path(directory) / 'actual'
            ref.write_text(reference)
            got.write_text(actual)
            compare_rows(ref, got, 'test')

    def test_rejects_missing_reordered_and_nonfinite_rows(self):
        for actual in ('a 1\n', 'b 2\na 1\n', 'a nan\nb 2\n'):
            with self.subTest(actual=actual), self.assertRaises(ValueError):
                self.compare('a 1\nb 2\n', actual)

    def test_rng_integer_and_float_comparisons_are_exact(self):
        for reference, actual in (('rng.raw.0 270369\n', 'rng.raw.0 270370\n'),
                                  ('rng.unit.0 0.5\n', 'rng.unit.0 0.5000001192092896\n')):
            with self.subTest(actual=actual), self.assertRaises(ValueError):
                self.compare(reference, actual)


if __name__ == '__main__':
    unittest.main()
