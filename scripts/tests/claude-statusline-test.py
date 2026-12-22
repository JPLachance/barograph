#!/usr/bin/env python3
"""Tests for barograph's Claude Code status line (scripts/claude_statusline.py): one
per invariant of its design note.

Run: python3 -I scripts/tests/claude-statusline-test.py
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "claude_statusline.py")
sys.path.insert(0, os.path.join(HERE, ".."))
import claude_statusline as sl  # noqa: E402

NOW = 1767000000.0


def cold(**pc):
    d = {"warm": False, "caching_observed": True, "ttl": "1h", "recache_tokens_if_cold": 340000}
    d.update(pc)
    return {"context_window": {"total_input_tokens": 340000, "context_window_size": 1000000}, "prompt_cache": d}


class StatusLine(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.home)

    def test_warm_shows_the_context_and_the_minutes_left(self):
        d = {"context_window": {"total_input_tokens": 142000, "context_window_size": 1000000},
             "prompt_cache": {"warm": True, "ttl": "1h", "expires_at": NOW + 37 * 60 + 5}}
        self.assertEqual(sl.line(d, NOW), "context 142k of 1.0M · cache 1h: 37 min left")
        d["prompt_cache"]["expires_at"] = NOW - 5   # expired since the last update
        self.assertEqual(sl.line(d, NOW), "context 142k of 1.0M · cache 1h: 0 min left")

    def test_cold_shows_what_the_next_turn_re_writes(self):
        self.assertEqual(sl.line(cold(), NOW), "context 340k of 1.0M · cache cold: next turn re-writes 340k tokens")
        self.assertEqual(sl.line(cold(recache_tokens_if_cold=1500000), NOW).split("re-writes ")[1], "1.5M tokens")

    def test_an_unknown_rewrite_size_shows_no_figure(self):
        for v in (None, 0, "340000", True):
            self.assertEqual(sl.line(cold(recache_tokens_if_cold=v), NOW), "context 340k of 1.0M · cache cold")

    def test_true_is_not_a_number_and_1_is_not_true(self):
        d = {"context_window": {"total_input_tokens": True}, "prompt_cache": {"warm": 1, "expires_at": NOW + 600}}
        self.assertEqual(sl.line(d, NOW), "")
        self.assertEqual(sl.line(cold(caching_observed=1), NOW), "context 340k of 1.0M")
        self.assertEqual(sl.line(cold(warm=0), NOW), "context 340k of 1.0M")

    def test_no_cache_seen_yet_shows_no_cache_state(self):
        self.assertEqual(sl.line(cold(caching_observed=False), NOW), "context 340k of 1.0M")

    def run_main(self, stdin, *args):
        return subprocess.run([sys.executable, "-I", SCRIPT] + list(args), input=stdin, cwd=self.home,
                              env=dict(os.environ, HOME=self.home), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              universal_newlines=True, timeout=30)

    def test_it_never_fails_and_writes_nothing(self):
        repo = os.path.join(HERE, "..", "..")
        before = sorted(os.walk(self.home)) + sorted(os.walk(repo))
        for stdin in ("", "junk", "[]", '"x"', "{" * 100000, json.dumps({"context_window": "x", "prompt_cache": [1]}),
                      json.dumps({"context_window": {"total_input_tokens": 1e400}}), " " * (sl.MAX_INPUT + 10)):
            r = self.run_main(stdin)
            self.assertEqual((r.returncode, r.stderr), (0, ""))
            self.assertEqual(len(r.stdout.splitlines()), 1)
        self.assertEqual(sorted(os.walk(self.home)) + sorted(os.walk(repo)), before)

    def test_it_imports_nothing_of_barographs_and_no_network_code(self):
        code = ("import sys, io, runpy\nsys.argv = ['x']\nsys.stdin = io.StringIO('{}')\n"
                "try:\n    runpy.run_path(%r, run_name='__main__')\nexcept SystemExit:\n    pass\n"
                "bad = sorted(m for m in sys.modules if m.split('.')[0] in ('urllib', 'http', 'socket', 'subprocess', "
                "'netrc', 'claude_tune', 'claude_report', 'health_report'))\nsys.stderr.write(repr(bad))\n") % SCRIPT
        r = subprocess.run([sys.executable, "-I", "-c", code], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           universal_newlines=True)
        self.assertEqual(r.stderr, "[]")

    def test_print_setting_gives_a_quoted_command(self):
        r = self.run_main("", "--print-setting")
        self.assertEqual(r.returncode, 0)
        setting = json.loads(r.stdout[r.stdout.index("{"):])
        cmd = setting["statusLine"]["command"]
        self.assertEqual(setting["statusLine"]["type"], "command")
        self.assertTrue(cmd.startswith("/usr/bin/python3 -I "), cmd)
        self.assertTrue(cmd.rstrip("'").endswith("claude_statusline.py"), cmd)


if __name__ == "__main__":
    unittest.main()
