#!/usr/bin/env python3
"""Tests proof.py with small made-up repositories.

Usage: python3 -I scripts/tests/proof-test.py
"""
import importlib.util
import itertools
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("proof", Path(__file__).resolve().parent / "proof.py")
proof = importlib.util.module_from_spec(spec)
spec.loader.exec_module(proof)

BUGS, BUILD, OTHER = "factory/bugs-0123456789ab", "factory/build-0123456789ab", "factory/simplify-0123456789ab"
CHECK = "import runpy\nassert runpy.run_path('scripts/add.py')['add'](2, 2) == %d\n"


class Repository(unittest.TestCase):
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


class Prove(Repository):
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


# A stand-in for VictoriaMetrics that calculates the answer by itself, and one that reads the query.
GROWTH = 'def ask(vm):\n    return vm("(sum by (app) (%s) - "\n              "sum by (app) (%s offset 22h))" % ("x", "x"))\n'
ASK = "import runpy\nask = runpy.run_path('scripts/growth.py')['ask']\n"
BLIND = ASK + "assert ask(lambda query: 5 - 3) == 2\n"
READS = ASK + "assert ask(lambda query: {'(sum by (app) (x) - sum by (app) (x offset 22h))': 5 - 3}[query]) == 2\n"


class Notice(Repository):
    def notice(self, branch, code, test, name="growth"):
        self.commit({"scripts/%s.py" % name: code, "scripts/tests/%s-test.py" % name: test})
        return proof.notice(self.root, self.base, branch)

    def test_a_stand_in_that_does_not_read_the_query_is_stopped(self):
        said, well = self.notice(BUILD, GROWTH, BLIND)
        self.assertIn("proof: no test notices + in place of -: scripts/growth.py:2", said)
        self.assertFalse(well)

    def test_a_stand_in_that_reads_the_query_is_enough(self):
        self.assertEqual(self.notice(BUILD, GROWTH, READS), (["proof: the tests notice 2 mistakes made on purpose in scripts/growth.py"], True))

    def test_a_stand_in_that_ignores_query_arithmetic_is_stopped(self):
        for operator, replacement in (("/", "*"), ("%", "*")):
            with self.subTest(operator=operator):
                code = 'def ask(vm):\n    return vm("sum(barograph_x) %s 5 > 0")\n' % operator
                test = ASK + "assert ask(lambda query: '>' in query)\n"
                said, well = self.notice(BUILD, code, test)
                self.assertIn("proof: no test notices %s in place of %s: scripts/growth.py:2" % (replacement, operator), said)
                self.assertFalse(well)

    def test_loading_a_membership_function_does_not_notice_a_wrong_result(self):
        said, well = self.notice(BUILD, "def ask(value, allowed):\n    return value in allowed\n", ASK)
        self.assertIn("proof: no test notices not in in place of in: scripts/growth.py:2", said)
        self.assertFalse(well)

    def test_only_bugs_and_build_are_stopped(self):
        self.assertFalse(self.notice(BUGS, GROWTH, BLIND)[1])
        for branch in (OTHER, "", "my-branch"):
            self.assertTrue(proof.notice(self.root, self.base, branch)[1], branch)

    def test_a_number_is_only_information(self):
        self.assertEqual(self.notice(BUILD, "limit = 5\n", ASK.split("\n")[0] + "\nrunpy.run_path('scripts/growth.py')\n"),
                         (["proof: no test notices 15 in place of 5: scripts/growth.py:1 (a number)",
                           "proof: the tests notice 0 mistakes made on purpose in scripts/growth.py"], True))

    def test_code_that_no_test_uses_is_said(self):
        self.commit({"scripts/growth.py": GROWTH})
        self.assertEqual(proof.notice(self.root, self.base, BUILD), (["proof: no Python test uses scripts/growth.py, so nothing notices a mistake in it"], True))

    def test_only_the_lines_of_the_change_count(self):
        self.base = self.commit({"scripts/growth.py": "a = 1 + 1\nb = 1\n"})
        said, well = self.notice(BUILD, "a = 1 + 1\nb = 2 - 1\n", "import runpy\nassert runpy.run_path('scripts/growth.py')['b'] == 1\n")
        self.assertEqual((said, well), (["proof: the tests notice 3 mistakes made on purpose in scripts/growth.py"], True))

    def test_the_time_has_a_limit(self):
        with mock.patch.object(proof, "MISTAKE_SECONDS", -1):
            said, well = self.notice(BUILD, GROWTH, READS)
        self.assertIn("proof: could not try 2 of the 2 mistakes in scripts/growth.py", said)
        self.assertFalse(well, "a mistake that was not tried is not noticed")

    def test_no_more_runs_or_resets_after_the_baseline_uses_the_budget(self):
        after_baseline = None
        with mock.patch.object(proof.time, "monotonic", return_value=0) as clock, \
             mock.patch.object(proof, "git", wraps=proof.git) as git, \
             mock.patch.object(proof, "fails") as fails:
            def run(*args):
                nonlocal after_baseline
                if fails.call_count == 1:
                    return True  # the test loads the file
                if fails.call_count == 2:
                    after_baseline = git.call_count
                    clock.side_effect = itertools.chain([0], itertools.repeat(proof.MISTAKE_SECONDS))
                return False

            fails.side_effect = run
            said, well = self.notice(BUILD, GROWTH, READS)
        self.assertEqual(fails.call_count, 2)
        self.assertEqual(git.call_count, after_baseline)
        self.assertIn("proof: could not try 2 of the 2 mistakes in scripts/growth.py", said)
        self.assertFalse(well)

    def test_a_test_that_only_names_the_file_does_not_count(self):
        said, well = self.notice(BUILD, GROWTH, "paths = ['scripts/growth.py']\n")
        self.assertEqual((said, well), (["proof: no Python test uses scripts/growth.py, so nothing notices a mistake in it"], True))

    def test_an_untouched_test_that_imports_the_file_counts(self):
        self.base = self.commit({"scripts/growth.py": "x = 1\n", "scripts/tests/other-test.py": "import sys\nsys.path.insert(0, 'scripts')\nfrom growth import x\n"})
        self.commit({"scripts/growth.py": "x = 3 - 1\n"})
        said, well = proof.notice(self.root, self.base, BUILD)
        self.assertIn("proof: no test notices + in place of -: scripts/growth.py:1", said)
        self.assertFalse(well)

    def test_a_test_that_fails_already_is_said_and_proves_nothing(self):
        said, well = self.notice(BUILD, GROWTH, ASK + "open('not-in-git')\n")
        self.assertIn("proof: scripts/tests/growth-test.py fails, or has no time, before a mistake is made in scripts/growth.py", said)
        self.assertFalse(well)

    def test_what_a_test_started_stops_with_it(self):
        test = "import subprocess, sys, time\nsubprocess.Popen([sys.executable, '-c', \"import time\\nwhile True: open('alive', 'a').write('x'); time.sleep(.05)\"])\ntime.sleep(60)\n"
        self.commit({"scripts/tests/slow-test.py": test})
        self.assertTrue(proof.fails(self.root, "scripts/tests/slow-test.py", 2))
        size = (self.root / "alive").stat().st_size
        time.sleep(0.5)
        self.assertEqual((self.root / "alive").stat().st_size, size)

    def test_what_an_earlier_run_left_does_not_notice_a_mistake(self):
        for left in ("'left'", "os.path.expanduser('~/left')"):
            said, well = self.notice(BUILD, "x = 3 - 1\n", "import os, runpy\nrunpy.run_path('scripts/growth.py')\nopen(%s, 'x').close()\n" % left)
            self.assertIn("proof: no test notices + in place of -: scripts/growth.py:1", said)
            self.assertFalse(well)

    def test_a_test_that_loads_the_file_through_another_counts(self):
        self.commit({"scripts/growth.py": "x = 3 - 1\n", "scripts/entry.py": "import runpy\nx = runpy.run_path('scripts/growth.py')['x']\n"})
        for check, enough in (("", False), ("['x'] == 2", True)):
            self.commit({"scripts/tests/behavior-test.py": "import runpy\nassert runpy.run_path('scripts/entry.py')%s\n" % check})
            self.assertEqual(proof.notice(self.root, self.base, BUILD)[1], enough)

    def test_a_file_that_became_a_folder_has_no_lines_to_try(self):
        self.base = self.commit({"scripts/growth.py": "x = 1\n"})
        (self.root / "scripts/growth.py").unlink()
        self.commit({"scripts/growth.py/child": "x"})
        self.assertEqual(proof.notice(self.root, self.base, BUILD), ([], True))

    def test_an_f_string_that_calculates_is_tried_or_said(self):
        text = 'x = f"{3 - 1}"\ny = f"{x} - {x:>5}"\n'
        tried, said = [old for old, _ in self.swaps(text)], proof.not_visible(text, {1})
        self.assertEqual(("-" in tried, said), (True, []) if sys.version_info >= (3, 12) else (False, [1]))
        self.assertEqual(proof.not_visible('y = f"{x} - 1"\n', {1}), [])

    def swaps(self, text):
        return [(old, new) for _, old, new, _ in proof.mistakes(text, set(range(1, 99)))]

    def test_operators_with_one_side_and_other_text_are_left_alone(self):
        self.assertEqual(self.swaps("def f(a, *b, **c):\n    return -a, f(*b)\n"), [])
        self.assertEqual(self.swaps('"""barograph_x - y"""\nx = "one - two"   # a - b\ny = "barograph_x{app=\'a-b\'}"\n'), [])

    def test_each_kind_of_operator_becomes_another(self):
        self.assertEqual(self.swaps("x += a\nx /= b\n"), [("+=", "-="), ("/=", "*=")])
        self.assertEqual(self.swaps("x = a // b % c ** d\nx //= a\n"), [("//", "*"), ("%", "*"), ("**", "*"), ("//=", "*=")])
        self.assertEqual(self.swaps("x = 'a %s' % b\n"), [])
        self.assertEqual(self.swaps('x = "rate(barograph_x[2h]) > 1e+6"\n'), [(">", "<="), ("2", "12"), ("1e+6", "11e+6")])
        self.assertEqual(self.swaps("x = a < b and c == d or None\n"), [("<", ">="), ("and", "or"), ("==", "!="), ("or", "and")])
        self.assertEqual(self.swaps('x = "rate(barograph_x[2h:1m]) / 5 > 2e8"\n'), [("/", "*"), (">", "<="), ("2", "12"), ("1", "11"), ("5", "15"), ("2e8", "12e8")])

    def test_a_query_needs_no_spaces(self):
        self.assertEqual(self.swaps('x = "sum(barograph_x)/sum(barograph_y)>5"\n'), [("/", "*"), (">", "<="), ("5", "15")])
        self.assertEqual(self.swaps('x = ("sum by (app) (barograph_x) "\n     "- sum by (app) (barograph_y)")\n'), [("-", "+")])
        self.assertEqual(self.swaps('x = f"rate(barograph_x[{w}]) - rate(barograph_y[{w}]) > 5"\n'), [("-", "+"), (">", "<="), ("5", "15")])
        for operator in ("default", "if", "ifnot"):
            with self.subTest(operator=operator):
                self.assertEqual(self.swaps('x = "barograph_x %s barograph_y>5"\n' % operator),
                                 [(">", "<="), ("5", "15")])
                self.assertEqual(self.swaps('x = "sum(barograph_x)/sum(barograph_y) %s barograph_z"\n' % operator),
                                 [("/", "*")])

    def test_membership_comparisons_swap_in_but_loops_do_not(self):
        self.assertEqual(self.swaps("x = a not  in b\ny = [a for a in b if a in c]\n"),
                         [("not in", "in"), ("in", "not in")])

    def test_prefixed_numbers_change_value_and_keep_their_base(self):
        for literal, replacement in (("0x10", "0x110"), ("0B_10", "0B1_10"), ("0o10", "0o110")):
            with self.subTest(literal=literal):
                self.assertEqual(self.swaps("x = " + literal + "\n"), [(literal, replacement)])

    def test_a_message_that_names_a_metric_is_no_query(self):
        for text in ("no barograph_ metrics yet - install it and wait", "barograph_cpu_percent is missing - run doctor or wait"):
            self.assertEqual(self.swaps('print("%s")\n' % text), [], text)


if __name__ == "__main__":
    unittest.main()
