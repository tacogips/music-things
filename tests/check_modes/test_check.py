"""The helper's values and controls that the static check must reject.

Compiles nothing. Expected values come from the rule: unoptimized by default, both modes
with ODIN_CHECK_RELEASE=1, an error for anything else.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import types
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
sys.path.append(str(Path(__file__).resolve().parent))
import check  # noqa: E402
import check_modes  # noqa: E402

HELPER = ROOT / "scripts/check_modes.py"
INVALID = ("0", "2", "true", "yes", " 1", "1 ")


def environment(value):
    env = {k: v for k, v in os.environ.items() if k != check_modes.VARIABLE}
    return env if value is None else {**env, check_modes.VARIABLE: value}


def assert_table(helper):
    """The in-process values of a helper module in every setting."""
    for value, chosen in ((None, ("none",)), ("", ("none",)), ("1", ("none", "speed"))):
        env = environment(value)
        assert helper.release(env) is (value == "1"), value
        assert helper.modes(env) == chosen, value
        assert helper.select("a", "b", env) == (("a", "b") if value == "1" else ("a",)), value
    for value in INVALID:
        try:
            helper.modes(environment(value))
        except ValueError:
            continue
        raise AssertionError(f"{value!r} was accepted")


class Helper(unittest.TestCase):
    def run_script(self, args, value):
        return subprocess.run([sys.executable, "-B", *map(str, args)], env=environment(value),
                              capture_output=True, text=True)

    def test_values(self):
        assert_table(check_modes)

    def test_command_lines(self):
        for script, args, default, release in ((HELPER, ["modes"], "none", "none speed"),
                                               (ROOT / "scripts/odin_flags.py", [], "-o:none", "")):
            for value, line in ((None, default), ("", default), ("1", release)):
                done = self.run_script([script, *args], value)
                self.assertEqual((done.returncode, done.stdout), (0, line + "\n"), (script.name, value))
            for value in INVALID:
                done = self.run_script([script, *args], value)
                self.assertEqual((done.returncode, done.stdout), (2, ""), (script.name, value))
                self.assertIn(check_modes.VARIABLE, done.stderr)

    def test_default_of_both_modes_is_rejected(self):
        """M9: a helper whose default returns both modes fails the table."""
        source = HELPER.read_text()
        needle = "return (first, speed) if release(env) else (first,)"
        self.assertEqual(source.count(needle), 1)
        mutant = types.ModuleType("mutant")
        exec(compile(source.replace(needle, "release(env)\n    return (first, speed)"), "mutant", "exec"),
             mutant.__dict__)
        with self.assertRaises(AssertionError):
            assert_table(mutant)


class Controls(unittest.TestCase):
    """Each control edits one place in a passing copy and names the rule that must reject it."""

    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory(prefix="check-modes-")
        cls.addClassCleanup(temporary.cleanup)
        cls.tree = Path(temporary.name)
        for name in ["mise.toml", *check.files(ROOT)]:
            (cls.tree / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, cls.tree / name)

    def test_unchanged_copy_passes(self):
        self.assertEqual(check.check(self.tree)[0], [])

    def rejects(self, rule, name, old, new, after=""):
        """Replace the first `old` that follows `after` and require a failure of `rule`."""
        path = self.tree / name
        original = path.read_text()
        start = original.index(after)
        self.assertIn(old, original[start:], (name, old))
        path.write_text(original[:start] + original[start:].replace(old, new, 1))
        try:
            failures, _ = check.check(self.tree)
        finally:
            path.write_text(original)
        self.assertTrue(any(f.startswith(rule + " ") and name in f for f in failures), (rule, failures))

    def test_m1_modes_outside_select(self):
        self.rejects("R1", "odin/dsp/fft_check.py", "check_modes.select(('debug', PLAIN), ('speed', ['-o:speed']))",
                     "(('debug', PLAIN), ('speed', ['-o:speed']))")

    def test_m2_release_guard_removed(self):
        self.rejects("R1", "odin/rt/check.py", "if check_modes.release():", "if True:")

    def test_m3_replay_build_without_flag(self):
        self.rejects("R2", "odin/dsp/formal_check.py", ", *PLAIN])", "])")

    def test_m4_selected_list_without_flag(self):
        self.rejects("R3", "odin/fx/eq/gate.py", "('checked', PLAIN)", "('checked', [])")
        self.rejects("R3", "odin/fx/compare/run.py", "[*PLAIN, ", "[")

    def test_m5_unchecked_assignment(self):
        self.rejects("R4", "mise.toml", " || exit 2", "", '[tasks."test:rt-native"]')

    def test_m6_second_reader_of_the_variable(self):
        self.rejects("R5", "odin/rt/check.py", "import check_modes",
                     'import os\nos.environ.get("ODIN_CHECK_RELEASE")\nimport check_modes')

    def test_m7_release_task_and_dependency(self):
        self.rejects("R6", "mise.toml", 'env = { ODIN_CHECK_RELEASE = "1" }\n', "", '[tasks."test:release"]')
        self.rejects("R6", "mise.toml", ', "verify:check-modes"]', "]", "[tasks.test]")

    def test_m8_empty_scan(self):
        with tempfile.TemporaryDirectory() as temporary:
            (Path(temporary) / "mise.toml").write_text("[tasks.test]\n")
            failures, _ = check.check(Path(temporary))
        self.assertTrue(any(f.startswith("R7 ") for f in failures), failures)


if __name__ == "__main__":
    unittest.main()
