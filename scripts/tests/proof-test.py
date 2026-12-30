#!/usr/bin/env python3
"""Tests proof.py with small made-up repositories.

Usage: python3 -I scripts/tests/proof-test.py
"""
import importlib.util
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("proof", Path(__file__).resolve().parent / "proof.py")
proof = importlib.util.module_from_spec(spec)
spec.loader.exec_module(proof)

BUGS, OTHER = "factory/bugs-0123456789ab", "factory/simplify-0123456789ab"
CHECK = "import runpy\nassert runpy.run_path('scripts/add.py')['add'](2, 2) == %d\n"


class Prove(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.git("init", "-q")
        self.base = self.commit({"scripts/add.py": "add = lambda a, b: a - b\n", "scripts/tests/add-test.py": CHECK % 0})

    def git(self, *arguments):
        who = ("-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false")
        return subprocess.run(("git", "-C", str(self.root)) + who + arguments, capture_output=True, check=True, text=True).stdout.strip()

    def commit(self, files):
        for name, text in files.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-qm", "x")
        return self.git("rev-parse", "HEAD")

    def well(self, branch):
        return proof.prove(self.root, self.base, branch)[1]

    def test_a_test_that_fails_without_the_fix_is_a_proof(self):
        self.commit({"scripts/add.py": "add = lambda a, b: a + b\n", "scripts/tests/add-test.py": CHECK % 4})
        self.assertEqual(proof.prove(self.root, self.base, BUGS), (["proof: scripts/tests/add-test.py fails on the old code", "proof: the tests notice this change"], True))

    def test_a_test_that_passes_on_both_stops_only_a_bug_fix(self):
        self.commit({"scripts/add.py": "add = lambda a, b: a + b\n", "scripts/tests/add-test.py": "pass\n"})
        self.assertEqual((self.well(BUGS), self.well(OTHER), self.well("")), (False, True, True))

    def test_a_test_that_fails_on_both_proves_nothing(self):
        self.commit({"scripts/add.py": "add = lambda a, b: a + b\n", "scripts/tests/add-test.py": "open('not-in-git')\n"})
        self.assertFalse(self.well(BUGS))

    def test_a_fix_without_a_test_is_stopped(self):
        self.commit({"scripts/add.py": "add = lambda a, b: a + b\n"})
        self.assertFalse(self.well(BUGS))

    def test_a_new_file_of_the_fix_is_not_in_the_old_code(self):
        self.commit({"scripts/new.py": "x = 1\n", "scripts/tests/new-test.py": "open('scripts/new.py')\n"})
        self.assertTrue(self.well(BUGS))

    def test_a_deleted_file_is_back_in_the_old_code(self):
        (self.root / "scripts/add.py").unlink()
        self.commit({"scripts/tests/add-test.py": "import os\nassert not os.path.exists('scripts/add.py')\n"})
        self.assertTrue(self.well(BUGS))

    def test_what_a_run_on_the_new_code_leaves_does_not_reach_the_old_code(self):
        test = "import os, sys\nif os.path.exists('left'):\n    sys.exit()\nopen('left', 'w').close()\n" + CHECK % 4
        self.commit({"scripts/add.py": "add = lambda a, b: a + b\n", "scripts/tests/add-test.py": test})
        self.assertTrue(self.well(BUGS))

    def test_a_file_that_became_a_folder_does_not_stop_a_change(self):
        self.base = self.commit({"data": "x"})
        (self.root / "data").unlink()
        self.commit({"data/sub": "x", "scripts/add.py": "add = lambda a, b: a + b\n"})
        self.assertTrue(self.well(OTHER))

    def test_a_folder_of_the_tests_that_became_a_file_does_not_stop_a_change(self):
        self.base = self.commit({"scripts/tests/data/row": "x", "scripts/tests/[a]": "x"})
        shutil.rmtree(self.root / "scripts/tests/data")
        self.commit({"scripts/tests/data": "x", "scripts/tests/[a]": "y", "scripts/add.py": "add = lambda a, b: a + b\n"})
        self.assertTrue(self.well(OTHER))

    def test_a_deleted_test_is_not_in_the_old_code_either(self):
        self.base = self.commit({"scripts/tests/old.py": "x = 1\n"})
        (self.root / "scripts/tests/old.py").unlink()
        self.commit({"scripts/add.py": "add = lambda a, b: a + b\n", "scripts/tests/add-test.py": "import os\nassert not os.path.exists('scripts/tests/old.py')\n"})
        self.assertFalse(self.well(BUGS))

    def test_a_change_without_python_code_is_not_judged(self):
        self.commit({"docs/page.md": "text\n"})
        self.assertTrue(self.well(BUGS))


if __name__ == "__main__":
    unittest.main()
