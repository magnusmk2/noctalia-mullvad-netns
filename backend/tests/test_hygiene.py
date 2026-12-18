import os
import shutil
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.dirname(HERE)
ROOT = os.path.dirname(BACKEND)


class HygieneTests(unittest.TestCase):
    """N6: running the tests must not leave bytecode that breaks check_project."""

    def test_tests_do_not_write_bytecode(self):
        import test_relays  # noqa: F401  (loads the helper through importlib)
        self.assertTrue(sys.dont_write_bytecode)
        self.assertFalse(os.path.isdir(os.path.join(BACKEND, "__pycache__")))

    def test_runner_disables_bytecode(self):
        with open(os.path.join(HERE, "run-unit.sh")) as fh:
            text = fh.read()
        self.assertIn("PYTHONDONTWRITEBYTECODE=1", text)
        self.assertIn("-B", text)

    def test_check_project_ignores_pycache(self):
        cache = os.path.join(BACKEND, "__pycache__")
        if os.path.exists(cache):
            self.skipTest("a __pycache__ already exists; not touching it")
        os.mkdir(cache)
        try:
            with open(os.path.join(cache, "x.cpython-314.pyc"), "wb") as fh:
                fh.write(b"\x00\xff\xfe binary")
            proc = subprocess.run(
                [sys.executable, "-I", "-B", os.path.join(ROOT, "scripts", "check_project.py")],
                capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        finally:
            shutil.rmtree(cache, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
