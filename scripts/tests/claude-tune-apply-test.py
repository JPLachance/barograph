#!/usr/bin/env python3
"""Tests for barograph claude tune apply, revert and pin (scripts/claude_tune_apply.py):
one per invariant of its design note, with a failure injected at each write.

Run: python3 -I scripts/tests/claude-tune-apply-test.py
"""
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, os.path.join(HERE, "..", "..", "skills", "barograph-health", "scripts"))
import claude_settings as cs  # noqa: E402
import claude_tune as ct  # noqa: E402
import claude_tune_apply as ap  # noqa: E402

_spec = importlib.util.spec_from_file_location("tune_test", os.path.join(HERE, "claude-tune-test.py"))
tt = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(tt)
Session = tt.Session
RATES = tt.RATES
NOW = time.time()
DAY = 86400.0


class Env(object):
    """A home folder with a Claude folder, barograph's var folder and one project."""

    def __init__(self):
        self.home = os.path.realpath(tempfile.mkdtemp())
        self.claude = os.path.join(self.home, ".claude")
        self.var = os.path.join(self.home, "var")
        self.cwd = os.path.join(self.home, "shop")
        for d in (self.claude, os.path.join(self.claude, "projects"), os.path.join(self.claude, "skills", "notes"),
                  self.var, self.cwd):
            os.makedirs(d)
        os.chmod(self.var, 0o700)
        self.folder = ct.folder_name(self.cwd)
        self.n = 0

    def sessions(self, count=10, days=20, cwd=None, start=None, content=None, servers=("docs", "claude.ai Gmail"),
                 skills=("notes", "kit:lint", "simplify")):
        cwd = cwd or self.cwd
        start = NOW - days * DAY if start is None else start
        for i in range(count):
            self.n += 1
            s = Session("s%03d" % self.n, start + i * (days * DAY - 7200) / max(1, count - 1), cwd=cwd)
            s.setup(servers=servers, skills=skills)
            s.request("r%03d" % self.n, content=content if i == 0 else None)
            path = os.path.join(self.claude, "projects", ct.folder_name(cwd), s.sid + ".jsonl")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write(s.text())
            t = min(NOW - 3600, s.t)
            os.utime(path, (t, t))

    @property
    def local(self):
        return os.path.join(self.cwd, ".claude", "settings.local.json")

    def read(self, path):
        with open(path) as f:
            return json.load(f)

    def put(self, path, data):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            json.dump(data, f)

    def record(self):
        p = os.path.join(self.var, "tune", "changes.json")
        return self.read(p) if os.path.exists(p) else None

    def apply(self, yes=True, projects=None, everywhere=False, now=NOW, expected=None):
        out = []
        rc = ap.apply(self.claude, self.home, self.var, 30, projects, everywhere, yes, now=now, rates=RATES, say=out.append,
                      expected=expected)
        return rc, "\n".join(out)

    def revert(self, which=None, yes=True):
        out = []
        rc = ap.revert(self.claude, self.var, which, yes, say=out.append)
        return rc, "\n".join(out)

    def report(self, now=NOW):
        return ct.build(30, now=now, claude_dir=self.claude, home=self.home, rates=RATES,
                        state=ct.read_json(ct.state_path(self.var)))


def snapshot(root):
    out = {}
    for d, dirs, files in os.walk(root):
        for n in dirs + files:
            st = os.lstat(os.path.join(d, n))
            out[os.path.join(d, n)] = (st.st_size, st.st_mtime_ns, st.st_mode)
    return out


class Apply(unittest.TestCase):
    def setUp(self):
        self.e = Env()
        self.e.sessions()
        self.home_env = os.environ.get("HOME")
        os.environ["HOME"] = self.e.home   # claude_settings.claude_folder: inside your home folder

    def tearDown(self):
        os.environ["HOME"] = self.home_env
        shutil.rmtree(self.e.home, ignore_errors=True)

    def test_without_yes_nothing_is_written(self):
        before = snapshot(self.e.home)
        rc, out = self.e.apply(yes=False)
        self.assertEqual(rc, 0)
        self.assertIn("would change", out)
        self.assertIn('deniedMcpServers += {"serverName": "docs"}', out)
        self.assertIn("Nothing was changed", out)
        self.assertEqual(snapshot(self.e.home), before)

    def test_a_plan_code_writes_only_what_its_preview_showed(self):
        def code(out):
            return out.rsplit("--plan ", 1)[1].split()[0].rstrip(".")
        shown = code(self.e.apply(yes=False)[1])
        self.e.put(self.e.local, {"deniedMcpServers": [{"serverName": "docs"}]})   # changed since: another set of edits
        before = self.e.read(self.e.local)
        rc, out = self.e.apply(expected=shown)
        self.assertEqual(rc, 3)
        self.assertIn("not what preview %s showed" % shown, out)
        self.assertEqual(self.e.read(self.e.local), before)
        self.assertFalse((self.e.record() or {"changes": []})["changes"])
        rc, out = self.e.apply(expected=code(out))   # the edits it showed this time
        self.assertEqual(rc, 0, out)
        self.assertIs(self.e.read(self.e.local)["disableClaudeAiConnectors"], True)

    def test_a_plan_code_does_not_depend_on_the_reports_order(self):
        a, b = {"key": "k", "add": 1}, {"key": "k", "add": 2}

        def ready(*targets):
            return list(targets)
        self.assertEqual(ap.plan_code(ready(("x", [a, b]), ("y", [a]))), ap.plan_code(ready(("y", [a]), ("x", [b, a]))))
        self.assertNotEqual(ap.plan_code(ready(("x", [a]))), ap.plan_code(ready(("x", [b]))))

    def test_apply_writes_the_advice_records_it_and_is_idempotent(self):
        self.e.put(self.e.local, {"permissions": {"allow": ["Bash(ls)"]}, "deniedMcpServers": [{"serverName": "old"}]})
        rc, out = self.e.apply()
        self.assertEqual(rc, 0, out)
        data = self.e.read(self.e.local)
        self.assertEqual(data["permissions"], {"allow": ["Bash(ls)"]})
        self.assertEqual(data["deniedMcpServers"], [{"serverName": "old"}, {"serverName": "docs"}])
        self.assertIs(data["disableClaudeAiConnectors"], True)
        self.assertEqual(data["skillOverrides"], {"notes": "off"})
        rec = self.e.record()
        self.assertEqual([c["id"] for c in rec["changes"]], ["c1"])
        self.assertEqual(rec["changes"][0]["project"], "shop")
        self.assertEqual(oct(os.stat(self.e.local).st_mode & 0o777), "0o600")
        self.assertEqual(oct(os.stat(os.path.join(self.e.var, "tune")).st_mode & 0o777), "0o700")
        rc, out = self.e.apply()
        self.assertEqual((rc, out), (0, "Nothing to apply."))
        self.assertEqual(len(self.e.record()["changes"]), 1)

    def test_revert_restores_the_file_and_keeps_what_others_changed_since(self):
        original = {"permissions": {"allow": ["Bash(ls)"]}, "skillOverrides": {"other": "off"}}
        self.e.put(self.e.local, original)
        self.e.apply()
        rc, out = self.e.revert("c1")
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.e.read(self.e.local), original)
        self.assertIsNotNone(self.e.record()["changes"][0]["reverted"])
        self.assertEqual(self.e.revert("c1")[0], 0)   # reverted already: nothing to do
        self.assertEqual(self.e.revert("c9"), (3, "c9: no change by that id"))
        # Changed since: notes set to name-only by hand, and another server denied.
        self.e.apply()
        data = self.e.read(self.e.local)
        data["skillOverrides"]["notes"] = "name-only"
        data["deniedMcpServers"].append({"serverName": "mine"})
        self.e.put(self.e.local, data)
        rc, out = self.e.revert("c2")
        self.assertIn("left as it is (changed since): skillOverrides.notes", out)
        data = self.e.read(self.e.local)
        self.assertEqual(data["skillOverrides"], {"other": "off", "notes": "name-only"})
        self.assertEqual(data["deniedMcpServers"], [{"serverName": "mine"}])
        self.assertNotIn("disableClaudeAiConnectors", data)

    def test_a_crash_between_the_record_and_the_settings_is_harmless(self):
        real = cs.write_json
        calls = []

        def crash(path, data, expect):
            calls.append(path)
            if path.endswith("settings.local.json"):
                raise KeyboardInterrupt   # killed between the two writes
            real(path, data, expect)
        cs.write_json = crash
        try:
            with self.assertRaises(KeyboardInterrupt):
                self.e.apply()
        finally:
            cs.write_json = real
        self.assertFalse(os.path.exists(self.e.local))
        self.assertEqual(len(self.e.record()["changes"]), 1)   # recorded, never written
        c = self.e.report()["changes"][0]
        self.assertEqual((c["in_effect"], c["verdict"][:14]), ("no", "not in effect:"))
        rc, out = self.e.revert("c1")
        self.assertEqual(rc, 0, out)
        self.assertFalse(os.path.exists(self.e.local))   # nothing to undo, nothing written
        self.assertEqual(self.e.apply()[0], 0)   # and apply works again
        self.assertTrue(self.e.read(self.e.local)["disableClaudeAiConnectors"])

    def test_a_failed_settings_write_takes_the_change_out_of_the_record(self):
        real = cs.load_object

        def concurrent(path, must_exist=False):
            data = real(path, must_exist)
            if path.endswith("settings.local.json"):
                self.e.put(path, {"model": "theirs"})   # Claude Code writes while apply checks
            return data
        self.e.put(self.e.local, {})
        cs.load_object = concurrent
        try:
            rc, out = self.e.apply()
        finally:
            cs.load_object = real
        self.assertEqual(rc, 3)
        self.assertIn("changed while barograph was updating it", out)
        self.assertEqual(self.e.read(self.e.local), {"model": "theirs"})
        self.assertEqual(self.e.record()["changes"], [])

    def test_a_crash_after_revert_wrote_the_settings_is_redone_harmlessly(self):
        self.e.apply()
        real = ap.Record.save
        ap.Record.save = lambda rec: (_ for _ in ()).throw(KeyboardInterrupt())
        try:
            with self.assertRaises(KeyboardInterrupt):
                self.e.revert("c1")
        finally:
            ap.Record.save = real
        self.assertEqual(self.e.read(self.e.local), {})
        self.assertIsNone(self.e.record()["changes"][0]["reverted"])
        rc, out = self.e.revert("c1")
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.e.read(self.e.local), {})
        self.assertIsNotNone(self.e.record()["changes"][0]["reverted"])

    def test_links_and_other_files_are_refused(self):
        elsewhere = os.path.join(self.e.home, "dotfiles.json")
        self.e.put(elsewhere, {})
        os.makedirs(os.path.join(self.e.cwd, ".claude"))
        os.symlink(elsewhere, self.e.local)
        rc, out = self.e.apply()
        self.assertEqual(rc, 3)
        self.assertIn("is a link", out)
        self.assertEqual(self.e.read(elsewhere), {})
        os.remove(self.e.local)
        os.rmdir(os.path.join(self.e.cwd, ".claude"))
        os.symlink(self.e.home, os.path.join(self.e.cwd, ".claude"))
        rc, out = self.e.apply()
        self.assertIn("is a link or not a folder", out)
        with self.assertRaises(ap.Refused):
            ap.write(os.path.join(self.e.home, ".claude.json"), {}, None)

    def test_a_project_git_would_commit_the_file_in_is_refused(self):
        def git(*args):
            subprocess.run(["git", "-C", self.e.cwd] + list(args), check=True, capture_output=True)
        git("init", "-q")
        ran = os.path.join(self.e.home, "fsmonitor-ran")
        hook = os.path.join(self.e.home, "monitor.sh")
        with open(hook, "w") as f:
            f.write("#!/bin/sh\ntouch %s\n" % ran)
        os.chmod(hook, 0o700)
        git("config", "core.fsmonitor", hook)
        rc, out = self.e.apply()
        self.assertEqual(rc, 3)
        self.assertIn("git does not ignore", out)
        self.assertFalse(os.path.exists(self.e.local))
        self.assertFalse(os.path.exists(ran))   # the repository's own config ran nothing
        with open(os.path.join(self.e.cwd, ".gitignore"), "w") as f:
            f.write(".claude/settings.local.json\n")
        self.assertEqual(self.e.apply()[0], 0)
        self.assertTrue(os.path.exists(self.e.local))

    def test_a_running_session_blocks_its_project_and_everywhere(self):
        reg = os.path.join(self.e.claude, "sessions")
        os.makedirs(reg)
        self.e.put(os.path.join(reg, "1.json"), {"pid": os.getpid(), "cwd": self.e.cwd})
        rc, out = self.e.apply()
        self.assertEqual(rc, 3)
        self.assertIn("is running here", out)
        self.assertFalse(os.path.exists(self.e.local))
        self.e.put(os.path.join(reg, "1.json"), {"pid": 2 ** 22 + 12345, "cwd": self.e.cwd})   # ended
        self.e.put(os.path.join(reg, "2.json"), {"pid": True, "cwd": self.e.cwd})   # true is not a pid
        self.assertIsNone(ap.running_here(self.e.claude, self.e.folder, self.e.cwd, NOW))
        # Another project's session: not here, but "off everywhere" waits for it.
        self.e.put(os.path.join(reg, "3.json"), {"pid": os.getpid(), "cwd": self.e.home})
        self.assertIsNone(ap.running_here(self.e.claude, self.e.folder, self.e.cwd, NOW))
        self.assertIn("is running", ap.running_here(self.e.claude, None, None, NOW))
        os.remove(os.path.join(reg, "3.json"))
        # A session file written a minute ago counts, whatever the list says.
        path = os.path.join(self.e.claude, "projects", self.e.folder, "s001.jsonl")
        os.utime(path, (NOW - 60, NOW - 60))
        self.assertIn("last 5 minutes", ap.running_here(self.e.claude, self.e.folder, self.e.cwd, NOW))

    def test_a_project_outside_home_or_named_by_another_folder_is_refused(self):
        rep = self.e.report()
        entry = dict([p for p in ct.build(30, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES,
                                           paths=True)["projects"] if p["project"] == "shop"][0])
        self.assertEqual(rep["projects"][0]["project"], "shop")
        self.assertNotIn("cwd", rep["projects"][0])   # the report itself shows labels only
        outside = os.path.realpath(tempfile.mkdtemp())
        try:
            with self.assertRaises(ap.Refused) as e:
                ap.project_file(dict(entry, cwd=outside, folder=ct.folder_name(outside)), self.e.home, False)
            self.assertIn("not inside your home folder", str(e.exception))
        finally:
            shutil.rmtree(outside)
        with self.assertRaises(ap.Refused) as e:
            ap.project_file(dict(entry, cwd=self.e.home + "/other"), self.e.home, False)
        self.assertIn("another folder", str(e.exception))

    def test_another_run_holding_the_lock_is_refused(self):
        os.makedirs(os.path.join(self.e.var, "tune"), mode=0o700)
        fd = os.open(os.path.join(self.e.var, "tune", "lock"), os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            with self.assertRaises(ap.Refused) as e:
                self.e.apply()
            self.assertIn("is running", str(e.exception))
        finally:
            os.close(fd)
        self.assertFalse(os.path.exists(self.e.local))

    def test_a_record_it_does_not_understand_is_never_overwritten(self):
        os.makedirs(os.path.join(self.e.var, "tune"), mode=0o700)
        path = os.path.join(self.e.var, "tune", "changes.json")
        for text in ("{not json", '{"version": 2, "changes": [], "pins": []}', '[]'):
            with open(path, "w") as f:
                f.write(text)
            with self.assertRaises(cs.Refused):
                self.e.apply()
            with open(path) as f:
                self.assertEqual(f.read(), text)
        self.assertFalse(os.path.exists(self.e.local))

    def test_a_pinned_item_is_kept_and_never_applied(self):
        out = []
        ap.pin(self.e.var, "docs", True, say=out.append)
        rows = [x for x in self.e.report()["projects"][0]["items"] if x["item"] == "docs"]
        self.assertEqual(rows[0]["switch"], ct.PINNED)
        self.e.apply()
        self.assertNotIn("deniedMcpServers", self.e.read(self.e.local))
        ap.pin(self.e.var, "docs", False, say=out.append)
        self.assertEqual(self.e.record()["pins"], [])
        self.e.apply()
        self.assertEqual(self.e.read(self.e.local)["deniedMcpServers"], [{"serverName": "docs"}])

    def test_true_and_one_are_not_the_same_setting(self):
        self.e.put(self.e.local, {"disableClaudeAiConnectors": 1})
        self.e.apply()
        self.assertIs(self.e.read(self.e.local)["disableClaudeAiConnectors"], True)
        self.e.revert("c1")
        self.assertEqual(self.e.read(self.e.local)["disableClaudeAiConnectors"], 1)
        self.assertFalse(ct.in_effect({"k": 1}, {"key": "k", "after": True}))
        self.assertFalse(ct.in_effect({"k": [1]}, {"key": "k", "add": True}))

    def advice(self, local=None, user=None, days=30):
        """(everywhere, shop): what the report still advises to switch off, by item."""
        self.e.put(self.e.local, local or {})
        self.e.put(os.path.join(self.e.claude, "settings.json"), user or {})
        rep = self.e.report()

        def names(items):
            return sorted(x["item"] for x in items or [] if x.get("applies"))
        return names(rep["everywhere"].get("items")), names(rep["projects"][0]["items"])

    def test_what_a_settings_file_switches_off_is_not_advised(self):
        def deny(*names):
            return {"deniedMcpServers": [{"serverName": n} for n in names]}
        mail, every = "claude_ai_Gmail", ["claude_ai_Gmail", "docs", "notes"]
        self.assertEqual(self.advice(), ([], every))
        self.assertEqual(self.advice(local=deny("docs", "claude.ai Gmail"))[1], ["notes"])   # by name, not the one switch
        self.assertEqual(self.advice(user=deny("docs"))[1], [mail, "notes"])
        self.assertEqual(self.advice(user={"disableClaudeAiConnectors": True})[1], ["docs", "notes"])
        self.assertEqual(self.advice(user={"skillOverrides": {"notes": "user-invocable-only"}})[1], [mail, "docs"])
        # A project that switches the skill back on wins over your user settings.
        self.assertEqual(self.advice({"skillOverrides": {"notes": "on"}}, {"skillOverrides": {"notes": "off"}})[1], every)

    def test_everywhere_does_not_count_what_projects_already_switch_off(self):
        self.e.sessions(count=2, days=1, start=NOW - 30 * DAY + 60)
        self.assertEqual(self.advice({"deniedMcpServers": [{"serverName": "docs"}]}), (["claude_ai_Gmail", "notes"], []))

    def test_a_session_that_starts_during_the_checks_is_refused(self):
        real, calls = ap.running_here, []

        def later(*a):
            calls.append(a)
            return real(*a) if len(calls) == 1 else "a Claude Code session is running here"
        ap.running_here = later
        try:
            rc, out = self.e.apply()
        finally:
            ap.running_here = real
        self.assertEqual((rc, len(calls)), (3, 2), out)
        self.assertFalse(os.path.exists(self.e.local))
        self.assertFalse((self.e.record() or {"changes": []})["changes"])

    def test_an_everywhere_skill_a_project_switches_back_on_is_advised_there(self):
        self.e.sessions(count=2, days=1, start=NOW - 30 * DAY + 60)
        self.assertEqual(self.advice(), (["claude_ai_Gmail", "docs", "notes"], []))
        off = {"skillOverrides": {"notes": "off"}}
        self.assertEqual(self.advice(user=off), (["claude_ai_Gmail", "docs"], []))
        self.assertEqual(self.advice({"skillOverrides": {"notes": "on"}}, off), (["claude_ai_Gmail", "docs"], ["notes"]))

    def test_everywhere_goes_to_user_settings_and_keeps_its_other_keys(self):
        self.e.sessions(count=10, days=20, cwd=self.e.home + "/blog", start=NOW - 30 * DAY + 60)
        os.makedirs(self.e.home + "/blog")
        user = os.path.join(self.e.claude, "settings.json")
        self.e.put(user, {"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1"}})
        rc, out = self.e.apply(projects=[], everywhere=True)
        self.assertEqual(rc, 0, out)
        data = self.e.read(user)
        self.assertEqual(data["env"], {"CLAUDE_CODE_ENABLE_TELEMETRY": "1"})
        self.assertIn({"serverName": "docs"}, data["deniedMcpServers"])
        self.assertFalse(os.path.exists(self.e.local))
        self.assertEqual(self.e.record()["changes"][0]["scope"], "everywhere")
        self.e.revert(None)
        self.assertEqual(self.e.read(user), {"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "1"}})

    def test_a_change_never_written_holds_nothing_a_later_change_writes(self):
        real = cs.write_json

        def crash(path, data, expect):
            if path.endswith("settings.local.json"):
                raise KeyboardInterrupt
            real(path, data, expect)
        cs.write_json = crash
        try:
            with self.assertRaises(KeyboardInterrupt):
                self.e.apply()   # c1: recorded, never written
        finally:
            cs.write_json = real
        self.e.apply()   # c2 writes the same settings; c1, never written, is closed first
        c1 = self.e.record()["changes"][0]
        self.assertIsNotNone(c1["reverted"])
        self.assertEqual(c1["ops"], [])
        self.assertIn('deniedMcpServers += {"serverName": "docs"}', c1["gone"])
        self.assertEqual(self.e.revert("c1"), (0, "Nothing to revert: c1 is reverted, or no longer in its file."))
        self.assertEqual([c["id"] for c in self.e.report()["changes"]], ["c2"])
        rc, out = self.e.revert("c2")
        self.assertEqual(rc, 0, out)
        self.assertFalse(os.path.exists(self.e.local) and self.e.read(self.e.local))
        # A change partly undone by hand keeps only what is still in its file.
        self.e.apply()
        data = self.e.read(self.e.local)
        del data["skillOverrides"]
        self.e.put(self.e.local, data)
        self.e.apply()   # c4 sets notes again; c3 no longer holds it
        c3, c4 = self.e.record()["changes"][2:]
        self.assertEqual([op["key"] for op in c4["ops"]], ["skillOverrides"])
        self.assertNotIn("skillOverrides", [op["key"] for op in c3["ops"]])
        self.e.revert("c3")
        self.assertEqual(self.e.read(self.e.local), {"skillOverrides": {"notes": "off"}})

    def test_revert_waits_for_a_running_session(self):
        self.e.apply()
        reg = os.path.join(self.e.claude, "sessions")
        os.makedirs(reg)
        self.e.put(os.path.join(reg, "1.json"), {"pid": os.getpid(), "cwd": self.e.cwd})
        rc, out = self.e.revert("c1")
        self.assertEqual(rc, 3)
        self.assertIn("is running here: run revert again", out)
        self.assertIn("disableClaudeAiConnectors", self.e.read(self.e.local))

    def test_a_second_apply_records_only_what_it_switches_off(self):
        self.e.put(self.e.local, {"deniedMcpServers": [{"serverName": "docs"}]})   # off by hand already
        self.e.apply()
        c = self.e.record()["changes"][0]
        self.assertNotIn("docs", [x["item"] for x in c["items"]])
        self.assertEqual(sorted(x["item"] for x in c["items"]), ["claude_ai_Gmail", "notes"])
        rows = dict((x["item"], x) for x in ct.build(30, now=NOW, claude_dir=self.e.claude, home=self.e.home,
                                                     rates=RATES)["projects"][0]["items"])
        self.assertAlmostEqual(c["predicted_per_30_days"], rows["claude_ai_Gmail"]["per_30_days"] + rows["notes"]["per_30_days"])

    def test_measured_counts_only_the_time_the_window_covers(self):
        self.earlier()
        self.e.sessions(count=3, days=5, start=NOW - 8 * DAY, servers=(), skills=("simplify",))
        rep = ct.build(5, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES,
                       state=ct.read_json(ct.state_path(self.e.var)))
        whole = self.e.report()["changes"][0]
        window = rep["changes"][0]
        # 5 days read, applied 9 days ago: one of the three newer sessions, over 5 days, not 9.
        self.assertEqual((whole["new_session_requests"], window["new_session_requests"]), (3, 1))
        per_request_30 = whole["measured_per_30_days"] / 3 * 9   # over the 9 days since the change
        self.assertAlmostEqual(window["measured_per_30_days"], per_request_30 * 1 / 5, places=9)

    def test_an_unknown_project_label_is_reported(self):
        rc, out = self.e.apply(projects=["nope"])
        self.assertEqual(rc, 3)
        self.assertIn("nope: no project by that name", out)

    def earlier(self):
        """The project's sessions 28 to 10 days ago, and its advice applied 9 days ago."""
        shutil.rmtree(os.path.join(self.e.claude, "projects", self.e.folder))
        self.e.sessions(count=12, days=18, start=NOW - 28 * DAY)
        self.assertEqual(self.e.apply(now=NOW - 9 * DAY)[0], 0)

    def test_the_report_checks_each_change_against_newer_sessions(self):
        self.earlier()
        c = self.e.report()["changes"][0]
        self.assertEqual((c["in_effect"], c["new_session_requests"]), ("yes", 0))
        # Sessions started since, without the items: removed as predicted.
        self.e.sessions(count=3, days=5, start=NOW - 8 * DAY, servers=(), skills=("simplify",))
        c = self.e.report()["changes"][0]
        self.assertEqual((c["new_session_requests"], c["still_carrying"]), (3, 0))
        self.assertEqual(c["verdict"], "keep: removed as predicted")
        self.assertGreater(c["measured_per_30_days"], 0)
        # A newer session still carrying docs: the switch did not take.
        self.e.sessions(count=1, days=1, start=NOW - 2 * DAY, servers=("docs",), skills=("simplify",))
        c = self.e.report()["changes"][0]
        self.assertTrue(c["verdict"].startswith("propose revert: it still rode along in 1"))
        md = ct.to_markdown(self.e.report())
        self.assertIn("## Changes barograph claude tune apply made", md)
        self.assertIn("barograph claude tune revert", md)
        # Reverted by hand: not in effect.
        self.e.put(self.e.local, {})
        self.assertEqual(self.e.report()["changes"][0]["in_effect"], "no")
        # Reverted with revert: gone from the report.
        self.e.revert("c1")
        self.assertEqual(self.e.report()["changes"], [])

    def test_a_use_since_the_change_proposes_a_revert(self):
        self.earlier()
        self.e.sessions(count=2, days=3, start=NOW - 5 * DAY, servers=(), skills=("simplify",),
                        content=[{"type": "tool_use", "id": "t", "name": "Skill", "input": {"skill": "notes"}}])
        self.assertEqual(self.e.report()["changes"][0]["verdict"], "propose revert: used since (notes)")

    def test_main_parses_and_refuses_bad_input(self):
        argv = sys.argv
        err = io.StringIO()
        try:
            for args in (["revert"], ["revert", "c1", "--all"], ["apply", "--days", "0"]):
                sys.argv = ["claude_tune_apply.py"] + args
                with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as e:
                    ap.main()
                self.assertEqual(e.exception.code, 2)
        finally:
            sys.argv = argv


class Experiment(unittest.TestCase):
    """barograph claude tune experiment: start, the SessionEnd flip, stop, and the analysis."""

    def setUp(self):
        self.e = Env()
        self.home_env = os.environ.get("HOME")
        os.environ["HOME"] = self.e.home
        self.arm_sessions(12, "medium", start=NOW - 20 * DAY)

    def tearDown(self):
        os.environ["HOME"] = self.home_env
        shutil.rmtree(self.e.home, ignore_errors=True)

    def arm_sessions(self, count, effort, start, out=20, errors=0, model="claude-opus-5-5"):
        for i in range(count):
            self.e.n += 1
            s = Session("s%03d" % self.e.n, start + i * 3600.0, cwd=self.e.cwd).setup()
            s.request("r%03d" % self.e.n, out=out, effort=effort, requestedModel=model)
            for j in range(errors):
                s.link({"type": "user", "message": {"role": "user", "content": [
                    {"type": "tool_result", "tool_use_id": "t%d" % j, "is_error": True, "content": "failed"}]}})
            path = os.path.join(self.e.claude, "projects", self.e.folder, s.sid + ".jsonl")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write(s.text())
            t = min(NOW - 3600, s.t)
            os.utime(path, (t, t))

    def start(self, setting="effortLevel=low", yes=True, now=NOW, expected=None):
        out = []
        key, _, value = setting.partition("=")
        rc = ap.experiment_start(self.e.claude, self.e.home, self.e.var, "shop", key, value, yes, now=now,
                                 rates=RATES, say=out.append, expected=expected)
        return rc, "\n".join(out)

    def flip(self, raw=None):
        out = []
        raw = json.dumps({"session_id": "ending", "cwd": self.e.cwd}) if raw is None else raw
        self.assertEqual(ap.flip(self.e.claude, self.e.var, raw, say=out.append), 0)
        return "\n".join(out)

    def stop(self, which="c1", keep=None):
        out = []
        rc = ap.revert(self.e.claude, self.e.var, which, True, say=out.append, keep=keep)
        return rc, "\n".join(out)

    def test_start_shows_first_then_writes_the_value_and_the_hook(self):
        before = snapshot(self.e.home)
        rc, out = self.start(yes=False)
        self.assertEqual(rc, 0, out)
        self.assertIn("between medium and low", out)
        self.assertEqual(snapshot(self.e.home), before)
        rc, out = self.start()
        self.assertEqual(rc, 0, out)
        data = self.e.read(self.e.local)
        self.assertEqual(data["effortLevel"], "low")
        cmd = data["hooks"]["SessionEnd"][0]["hooks"][0]["command"]
        self.assertEqual(shlex.split(cmd), ["/usr/bin/python3", "-I", os.path.abspath(ap.__file__), "flip"])
        c = self.e.record()["changes"][0]
        self.assertEqual(c["experiment"], {"key": "effortLevel", "a": "medium", "b": "low", "command": cmd})

    def test_the_hook_command_quotes_its_paths(self):
        real = ap.__file__
        ap.__file__ = "/tmp/a b/$(touch x)/claude_tune_apply.py"
        try:
            cmd = ap.hook_entry()["hooks"][0]["command"]
        finally:
            ap.__file__ = real
        self.assertEqual(shlex.split(cmd)[2], "/tmp/a b/$(touch x)/claude_tune_apply.py")

    def test_start_refuses_what_it_cannot_undo_cleanly(self):
        self.e.put(self.e.local, {"effortLevel": "high"})
        self.assertIn("is set in", self.start()[1])
        self.e.put(self.e.local, {"hooks": {"SessionEnd": {"x": 1}}})
        self.assertIn("not what Claude Code reads", self.start()[1])
        self.e.put(self.e.local, {})
        self.assertIn("already run with medium", self.start("effortLevel=medium")[1])
        with self.assertRaises(cs.Refused):
            self.start("effortLevel=max")
        with self.assertRaises(cs.Refused):
            self.start("model=bad model")
        with self.assertRaises(cs.Refused):
            self.start("permissions=x")
        self.assertEqual(self.start()[0], 0)
        self.assertIn("already runs here", self.start("model=sonnet")[1])
        self.assertIsNone(self.e.record()["changes"][-1].get("reverted"))
        self.assertEqual(len(self.e.record()["changes"]), 1)

    def test_start_waits_for_a_running_session(self):
        sessions = os.path.join(self.e.claude, "sessions")
        os.makedirs(sessions)
        self.e.put(os.path.join(sessions, "1.json"), {"pid": os.getpid(), "cwd": self.e.cwd, "sessionId": "other"})
        rc, out = self.start()
        self.assertEqual(rc, 3)
        self.assertIn("is running here", out)
        self.assertFalse(os.path.exists(self.e.local))

    def test_each_session_end_switches_to_the_other_value(self):
        self.start()
        self.flip()
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "medium")
        self.flip()
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "low")
        # Other sessions running here keep the value they started with: the flip goes on.
        sessions = os.path.join(self.e.claude, "sessions")
        os.makedirs(sessions)
        self.e.put(os.path.join(sessions, "1.json"), {"pid": os.getpid(), "cwd": self.e.cwd, "sessionId": "other"})
        self.flip()
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "medium")

    def test_an_experiment_in_a_deleted_project_can_be_stopped(self):
        self.start()
        shutil.rmtree(self.e.cwd)
        rc, out = self.stop()
        self.assertEqual(rc, 0, out)
        self.assertIsNotNone(self.e.record()["changes"][0]["reverted"])
        self.assertFalse(os.path.exists(self.e.cwd))

    def test_the_flip_never_writes_through_a_linked_claude_folder(self):
        self.start()
        claude, moved = os.path.dirname(self.e.local), os.path.join(self.e.home, "moved")
        os.rename(claude, moved)
        os.symlink(moved, claude)
        self.flip()
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "low")

    def test_a_write_of_claude_codes_own_meanwhile_skips_the_flip(self):
        self.start()
        real = cs.load_object

        def meanwhile(path, *a, **k):
            data = real(path, *a, **k)
            if path == self.e.local:
                with open(path, "w") as f:   # Claude Code saves a permission between the read and the write
                    json.dump(dict(data, permissions={"allow": ["Bash(ls)"]}), f)
            return data
        cs.load_object = meanwhile
        try:
            self.assertIn("changed", self.flip())
        finally:
            cs.load_object = real
        data = self.e.read(self.e.local)
        self.assertEqual((data["effortLevel"], data["permissions"]), ("low", {"allow": ["Bash(ls)"]}))

    def test_other_session_end_hooks_are_kept_and_stop_removes_only_its_own(self):
        mine = {"matcher": "", "hooks": [{"type": "command", "command": "say bye"}]}
        self.e.put(self.e.local, {"hooks": {"SessionEnd": [mine], "Stop": [mine]}})
        self.assertEqual(self.start()[0], 0)
        data = self.e.read(self.e.local)
        self.assertEqual(len(data["hooks"]["SessionEnd"]), 2)
        data["hooks"]["SessionEnd"][1]["matcher"] = ""   # rewritten by /hooks: still found
        self.e.put(self.e.local, data)
        self.flip()
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "medium")
        self.assertEqual(self.stop()[0], 0)
        self.assertEqual(self.e.read(self.e.local), {"hooks": {"SessionEnd": [mine], "Stop": [mine]}})

    def test_the_other_arm_is_checked_like_the_one_given(self):
        self.arm_sessions(30, "max", start=NOW - 15 * DAY)   # /effort max: not a value an experiment writes
        rc, out = self.start()
        self.assertEqual(rc, 3)
        self.assertIn('ran with no effortLevel an experiment can set ("max")', out)

    def test_a_resumed_session_does_not_count_its_signals_twice(self):
        s = Session("orig", NOW - 3 * DAY, cwd=self.e.cwd).setup()
        s.request("r-orig", effort="medium")
        s.link({"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "t", "is_error": True, "content": "failed"}]}})
        copy = Session("a-resumed", NOW - 2 * DAY, cwd=self.e.cwd)   # its name sorts first
        copy.lines = [dict(l, sessionId="a-resumed") for l in s.lines]   # Claude Code copies the lines, uuids and all
        copy.last = s.last
        copy.request("r-new", effort="low")
        for x, t in ((s, NOW - 3 * DAY + 60), (copy, NOW - 2 * DAY + 60)):
            path = os.path.join(self.e.claude, "projects", self.e.folder, x.sid + ".jsonl")
            with open(path, "w") as f:
                f.write(x.text())
            os.utime(path, (t, t))
        scan = ct.Scan(self.e.claude, NOW, 30).run()
        st = {k[1]: v for k, v in scan.session_stats.items() if k[1] in ("orig", "a-resumed")}
        self.assertEqual((st["orig"]["tool_errors"], st["a-resumed"]["tool_errors"]), (1, 0))
        self.assertEqual((st["orig"]["effort"], st["a-resumed"]["effort"]), ({"medium": 1}, {"low": 1}))
        self.assertGreater(st["a-resumed"]["start"], NOW - 2 * DAY)   # from its own request, not the copied one

    def test_a_resumed_session_counts_from_its_own_start(self):
        first = Session("orig", NOW - 6 * DAY, cwd=self.e.cwd).setup()
        first.request("r-orig", effort="medium")
        self.arm_sessions(3, "medium", start=NOW - 5 * DAY)
        files = [(first, NOW - 6 * DAY + 60)]
        for i in range(3):   # three later sessions that resumed the first, and ran at low
            copy = Session("fork%d" % i, NOW - (3 - i) * DAY, cwd=self.e.cwd)
            copy.lines = [dict(l, sessionId=copy.sid) for l in first.lines]
            copy.last = first.last
            copy.request("r-fork%d" % i, effort="low")
            files.append((copy, NOW - (3 - i) * DAY + 60))
        for x, t in files:
            path = os.path.join(self.e.claude, "projects", self.e.folder, x.sid + ".jsonl")
            with open(path, "w") as f:
                f.write(x.text())
            os.utime(path, (t, t))
        rep = ct.build(30, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES, paths=True)
        self.assertEqual([p["ran_with"]["effortLevel"] for p in rep["projects"] if p.get("ran_with")], ["low"])

    def test_a_session_ending_in_a_subfolder_flips(self):
        self.start()
        sub = os.path.join(self.e.cwd, "web")
        os.makedirs(sub)
        self.flip(json.dumps({"cwd": sub}))
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "medium")
        self.flip(json.dumps({"cwd": self.e.cwd + "-other"}))   # a sibling folder is another project
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "medium")

    def test_a_model_experiment_needs_each_models_price(self):
        rc, out = self.start("model=sonnet", now=NOW - 10 * DAY)
        self.assertEqual(rc, 0, out)
        self.arm_sessions(12, "medium", start=NOW - 9 * DAY, model="claude-opus-5-5")
        self.arm_sessions(12, "medium", start=NOW - 8 * DAY, model="claude-sonnet-5-6")
        x = self.e.report()["experiments"][0]
        self.assertEqual(x["sessions"], {"a": 12, "b": 12})
        self.assertIn("no cost verdict", x["verdict"])

    def test_stop_keeps_only_a_value_an_experiment_can_set(self):
        self.start()
        rec_path = os.path.join(self.e.var, "tune", "changes.json")
        rec = self.e.read(rec_path)
        rec["changes"][0]["experiment"]["a"] = {"evil": True}
        self.e.put(rec_path, rec)
        rc, out = self.stop(keep="a")
        self.assertEqual(rc, 3)
        self.assertIn("no effortLevel value an experiment can set for arm a", out)
        self.assertEqual(self.e.read(self.e.local)["effortLevel"], "low")

    def test_the_flip_writes_only_its_key_and_only_to_an_arm(self):
        self.start()
        data = self.e.read(self.e.local)
        data["effortLevel"] = "high"   # set by hand since
        data["permissions"] = {"allow": ["Bash(ls)"]}
        self.e.put(self.e.local, data)
        self.flip()
        self.assertEqual(self.e.read(self.e.local), data)
        data["effortLevel"] = "low"
        del data["hooks"]   # hook removed by hand: no flip, and the report says so
        self.e.put(self.e.local, data)
        self.flip()
        self.assertEqual(self.e.read(self.e.local), data)
        self.assertIn("its hook is gone", ct.to_markdown(self.e.report()))

    def test_the_flip_never_fails_a_session_end(self):
        self.start()
        before = self.e.read(self.e.local)
        for raw in ("", "not json", "[1]", json.dumps({"session_id": 5, "cwd": ["x"]}), "x" * (ap.MAX_HOOK_INPUT + 10),
                    json.dumps({"session_id": "s", "cwd": os.path.join(self.e.home, "elsewhere")})):
            self.flip(raw)
        self.assertEqual(self.e.read(self.e.local), before)   # no cwd matched this project
        lock = os.path.join(self.e.var, "tune", "lock")
        fd = os.open(lock, os.O_RDWR)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            self.assertIn("another barograph claude tune", self.flip())
        finally:
            os.close(fd)
        self.assertEqual(self.e.read(self.e.local), before)

    def test_stop_unsets_the_key_or_keeps_an_arm_and_leaves_hand_changes(self):
        self.e.put(self.e.local, {"permissions": {"allow": ["Bash(ls)"]}})
        self.start()
        self.flip()
        rc, out = self.stop()
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.e.read(self.e.local), {"permissions": {"allow": ["Bash(ls)"]}})
        self.start()
        self.assertEqual(self.stop("c2", keep="b")[0], 0)
        self.assertEqual(self.e.read(self.e.local), {"permissions": {"allow": ["Bash(ls)"]}, "effortLevel": "low"})

    def test_a_hook_removed_by_hand_still_lets_stop_restore_the_key(self):
        self.start()
        data = self.e.read(self.e.local)
        del data["hooks"]
        self.e.put(self.e.local, data)
        with ap.Record(self.e.var, True):   # a writing run reconciles: it must not close an experiment
            pass
        self.assertIsNone(self.e.record()["changes"][0]["reverted"])
        rc, out = self.stop()
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.e.read(self.e.local), {})

    def test_the_report_compares_the_arms_from_what_sessions_ran_with(self):
        self.start(now=NOW - 10 * DAY)
        rep = self.e.report()
        x = rep["experiments"][0]
        self.assertEqual(x["sessions"], {"a": 0, "b": 0})
        self.assertIn("measuring", x["verdict"])
        # Twelve sessions each since: low writes far less output.
        self.arm_sessions(12, "medium", start=NOW - 9 * DAY, out=4000)
        self.arm_sessions(12, "low", start=NOW - 8 * DAY, out=500)
        x = self.e.report()["experiments"][0]
        self.assertEqual(x["sessions"], {"a": 12, "b": 12})
        self.assertEqual(x.get("keep"), "b", x)
        self.assertLess(x["signals"]["cost"]["high"], 0)
        self.assertIn("## Experiments", ct.to_markdown(self.e.report()))

    def test_a_plan_code_starts_only_what_its_preview_showed(self):
        def code(out):
            return out.rsplit("--plan ", 1)[1].split()[0].rstrip(".")
        shown = code(self.start(yes=False)[1])
        self.arm_sessions(3, "high", start=NOW - 5 * DAY)   # since: another usual level to compare with
        rc, out = self.start(expected=shown)
        self.assertEqual(rc, 3)
        self.assertIn("not what preview %s showed" % shown, out)
        self.assertFalse(os.path.exists(self.e.local))
        self.assertFalse((self.e.record() or {"changes": []})["changes"])
        self.assertEqual(self.start(expected=code(out))[0], 0)
        self.assertEqual(self.e.record()["changes"][0]["experiment"]["a"], "high")

    def test_no_experiment_where_a_variable_wins(self):
        for path in (os.path.join(self.e.cwd, ".claude", "settings.json"), os.path.join(self.e.claude, "settings.json")):
            self.e.put(path, {"env": {"CLAUDE_CODE_EFFORT_LEVEL": "medium"}})
            rc, out = self.start()
            self.assertEqual(rc, 3)
            self.assertIn("env.CLAUDE_CODE_EFFORT_LEVEL", out)
            os.remove(path)
        self.assertEqual(self.start()[0], 0)

    def test_one_odd_session_after_an_experiment_decides_nothing(self):
        self.start(now=NOW - 10 * DAY)
        self.arm_sessions(4, "low", start=NOW - 9 * DAY)
        self.stop()
        rec = self.e.record()
        rec["changes"][0]["reverted"] = NOW - 8 * DAY
        self.arm_sessions(1, "max", start=NOW - 5 * DAY)
        rep = ct.build(9.5, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES, state=rec, paths=True)
        self.assertEqual([p["ran_with"]["effortLevel"] for p in rep["projects"] if p.get("ran_with")], ["medium"])

    def test_an_experiments_sessions_take_no_vote(self):
        self.start(now=NOW - 10 * DAY)
        self.arm_sessions(4, "medium", start=NOW - 9 * DAY)   # the experiment's own
        self.stop()
        rec = self.e.record()
        rec["changes"][0]["reverted"] = NOW - 8 * DAY
        self.arm_sessions(2, "low", start=NOW - 5 * DAY)      # after it: two of the three latest ordinary ones
        rep = ct.build(30, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES, state=rec, paths=True)
        self.assertEqual([p["ran_with"]["effortLevel"] for p in rep["projects"] if p.get("ran_with")], ["low"])

    def test_an_experiments_sessions_do_not_become_the_usual_level(self):
        self.arm_sessions(3, "medium", start=NOW - 12 * DAY)
        self.start(now=NOW - 10 * DAY)
        self.arm_sessions(4, "low", start=NOW - 9 * DAY)
        rep = ct.build(30, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES, state=self.e.record(), paths=True)
        self.assertEqual([p["ran_with"]["effortLevel"] for p in rep["projects"] if p.get("ran_with")], ["medium"])
        # Later, only the experiment's own sessions are left in the window: still its usual level.
        rep = ct.build(9, now=NOW, claude_dir=self.e.claude, home=self.e.home, rates=RATES, state=self.e.record(), paths=True)
        self.assertEqual([p["ran_with"]["effortLevel"] for p in rep["projects"] if p.get("ran_with")], ["medium"])

    def test_two_folders_with_one_name_are_refused(self):
        with self.assertRaises(ap.Refused):
            ap.project_file({"cwd": self.e.cwd, "folder": self.e.folder, "ambiguous": True}, self.e.home, False)

    def test_a_cheaper_arm_that_is_worse_on_quality_is_not_kept(self):
        self.start(now=NOW - 10 * DAY)
        self.arm_sessions(12, "medium", start=NOW - 9 * DAY, out=4000)
        self.arm_sessions(12, "low", start=NOW - 8 * DAY, out=500, errors=3)
        x = self.e.report()["experiments"][0]
        self.assertEqual(x.get("keep"), "a", x)
        self.assertIn("worse on tool error rate", x["verdict"])

    def test_arms_match_a_model_alias_but_not_part_of_a_word(self):
        s = {"effort": {}, "model": {"claude-sonnet-5-6": 3, "claude-opus-5-5": 1}}
        self.assertEqual(ct.arm_of(s, "model", "claude-opus-5-5", "sonnet"), "b")
        self.assertIsNone(ct.arm_of(s, "model", "opus", "son"))
        self.assertEqual(ct.arm_of({"effort": {"low": 2, "medium": 1}, "model": {}}, "effortLevel", "medium", "low"), "b")
        self.assertIsNone(ct.arm_of({"effort": {}, "model": {}}, "effortLevel", "medium", "low"))

    def test_welch_interval(self):
        d, h = ct.welch([1.0, 2.0, 3.0], [1.0, 2.0, 3.0])
        self.assertEqual((d, round(h, 2)), (0.0, round(2.78 * (2 / 3.0) ** 0.5, 2)))
        self.assertEqual(ct.welch([5.0] * 4, [3.0] * 4), (-2.0, 0.0))



class Review(unittest.TestCase):
    """Cases from review: true against 1, equal entries added again, folders other
    accounts can write, a record naming another file, sessions older than the window."""

    def setUp(self):
        self.e = Env()
        self.e.sessions()
        self.home_env = os.environ.get("HOME")
        os.environ["HOME"] = self.e.home

    def tearDown(self):
        os.environ["HOME"] = self.home_env
        shutil.rmtree(self.e.home, ignore_errors=True)

    def test_revert_restores_one_where_apply_wrote_true(self):
        self.e.put(self.e.local, {"disableClaudeAiConnectors": 1})
        self.assertEqual(self.e.apply()[0], 0)
        self.assertIs(self.e.read(self.e.local)["disableClaudeAiConnectors"], True)
        self.assertEqual(self.e.revert("c1")[0], 0)
        v = self.e.read(self.e.local)["disableClaudeAiConnectors"]
        self.assertEqual((v, type(v)), (1, int))

    def test_revert_removes_one_entry_and_keeps_an_equal_one_added_since(self):
        self.e.apply()
        data = self.e.read(self.e.local)
        data["deniedMcpServers"].append({"serverName": "docs"})   # added again by hand
        self.e.put(self.e.local, data)
        self.e.revert("c1")
        self.assertEqual(self.e.read(self.e.local)["deniedMcpServers"], [{"serverName": "docs"}])

    def test_a_folder_other_accounts_can_write_is_refused(self):
        # The folders' modes are never changed: lstat reports them writable by the group.
        writable = set()
        real_lstat = os.lstat

        def lstat(path):
            st = real_lstat(path)
            if os.path.abspath(path) in writable:
                return os.stat_result((st.st_mode | 0o020,) + tuple(st)[1:])
            return st
        with mock.patch.object(ap.os, "lstat", lstat):
            writable.add(os.path.abspath(self.e.cwd))
            rc, out = self.e.apply()
            self.assertEqual(rc, 3)
            self.assertIn("can be written by other accounts", out)
            writable.clear()
            writable.add(os.path.abspath(self.e.home))   # home itself is not checked; a folder below it is
            inner = os.path.join(self.e.home, "group")
            os.makedirs(inner)
            writable.add(os.path.abspath(inner))
            self.assertRaises(ap.Refused, ap.own_dir, inner, False, 0o755)
            writable.discard(os.path.abspath(inner))
            self.assertEqual(self.e.apply()[0], 0)

    def test_revert_refuses_a_record_naming_a_file_apply_does_not_write(self):
        self.e.apply()
        rec_path = os.path.join(self.e.var, "tune", "changes.json")
        other = os.path.join(self.e.home, "elsewhere", "settings.local.json")
        self.e.put(other, dict(self.e.read(self.e.local), keep=True))   # holds the change: only the path is wrong
        kept = self.e.read(other)
        fake_user = os.path.join(self.e.home, "settings.json")
        self.e.put(fake_user, self.e.read(self.e.local))
        original = self.e.read(rec_path)
        for path, scope in ((other, "project"), (fake_user, "everywhere")):
            rec = json.loads(json.dumps(original))
            rec["changes"][0].update(file=path, scope=scope)
            self.e.put(rec_path, rec)
            rc, out = self.e.revert("c1")
            self.assertEqual(rc, 3, out)
            self.assertIn("the record names", out)
        self.assertEqual(self.e.read(other), kept)

    def test_revert_refuses_a_linked_claude_folder(self):
        self.e.apply()
        claude, moved = os.path.dirname(self.e.local), os.path.join(self.e.home, "moved")
        os.rename(claude, moved)
        os.symlink(moved, claude)
        before = self.e.read(self.e.local)
        rc, out = self.e.revert("c1")
        self.assertEqual(rc, 3, out)
        self.assertIn("is a link or not a folder", out)
        self.assertEqual(self.e.read(self.e.local), before)
        self.assertIsNone(self.e.record()["changes"][0]["reverted"])
        os.remove(claude)
        os.rename(moved, claude)
        self.assertEqual(self.e.revert("c1")[0], 0)

    def test_revert_refuses_a_folder_other_accounts_can_write(self):
        self.e.apply()
        real_lstat = os.lstat

        def lstat(path):
            st = real_lstat(path)
            if os.path.abspath(path) == self.e.cwd:
                return os.stat_result((st.st_mode | 0o020,) + tuple(st)[1:])
            return st
        with mock.patch.object(ap.os, "lstat", lstat):
            rc, out = self.e.revert("c1")
        self.assertEqual(rc, 3, out)
        self.assertIn("can be written by other accounts", out)

    def test_a_session_started_before_the_window_is_not_newer_than_a_change(self):
        shutil.rmtree(os.path.join(self.e.claude, "projects", self.e.folder))
        self.e.sessions(count=12, days=18, start=NOW - 28 * DAY)
        s = Session("old-long", NOW - 45 * DAY, cwd=self.e.cwd).setup()
        s.request("r-old")
        s.t = NOW - 3 * DAY
        s.request("r-late")
        path = os.path.join(self.e.claude, "projects", self.e.folder, s.sid + ".jsonl")
        with open(path, "w") as f:
            f.write(s.text())
        os.utime(path, (NOW - 10 * DAY, NOW - 10 * DAY))   # not running when the change lands
        self.assertEqual(self.e.apply(now=NOW - 9 * DAY)[0], 0)
        os.utime(path, (NOW - 3 * DAY, NOW - 3 * DAY))
        row = self.e.report()["changes"][0]
        self.assertEqual(row["new_session_requests"], 0, row)


if __name__ == "__main__":
    unittest.main()
