#!/usr/bin/env python3
"""Tests for barograph claude tune trim (scripts/claude_tune_trim.py): one per
invariant of its design note. claude -p is never run: a fake stands in for it.

Run: python3 -I scripts/tests/claude-tune-trim-test.py
"""
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import threading
import time
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, os.path.join(HERE, "..", "..", "skills", "barograph-health", "scripts"))
import claude_tune as ct  # noqa: E402
import claude_tune_trim as tr  # noqa: E402

_spec = importlib.util.spec_from_file_location("tune_test", os.path.join(HERE, "claude-tune-test.py"))
tt = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(tt)
Session = tt.Session
RATES = tt.RATES
NOW = time.time()
DAY = 86400.0
LONG = "Use when " + "the person asks about deploying, releasing or rolling back the shop; " * 8


class FakeClaude(object):
    """Stands in for claude -p: answers each run from reply(argv, prompt), records
    argv, the prompt it was given on standard input, and whether it was stopped."""

    def __init__(self, reply):
        self.reply, self.runs = reply, []

    def __call__(self, argv, cwd=None, stdin=None, stdout=None, stderr=None, text=None, env=None):
        fake = self

        class Proc(object):
            def __init__(self):
                self.stdin = io.StringIO()
                self.killed, self.code, self.env = False, None, env
                self.gone = threading.Event()
                self.cwd_seen = os.listdir(os.path.join(cwd, ".claude", "skills")) \
                    if os.path.isdir(os.path.join(cwd, ".claude", "skills")) else []
                close = self.stdin.close

                def closed():
                    self.prompt = self.stdin.getvalue()
                    close()
                self.stdin.close = closed

            @property
            def stdout(self):
                blocks = fake.reply(argv, self.prompt)
                if blocks == "hang":   # prints nothing until it is killed
                    self.gone.wait(10)
                    return iter([])
                # One event per block, as Claude Code streams them, then the next message.
                lines = [json.dumps({"type": "system", "subtype": "init"})]
                lines += [json.dumps({"type": "assistant", "message": {"id": "m1", "content": [b]}}) for b in blocks]
                lines += [json.dumps({"type": "assistant", "message": {"id": "m2", "content": [skill_use("deploy-trial")[0]]}}),
                          json.dumps({"type": "result"})]
                return iter(l + "\n" for l in lines)

            def poll(self):
                return self.code

            def kill(self):
                self.killed, self.code = True, -9
                self.gone.set()

            def wait(self):
                return self.code
        p = Proc()
        self.runs.append({"argv": argv, "proc": p, "cwd": cwd})
        return p


def num(prompt):
    """n for "ship release n please", else None (the helper's own first prompt)."""
    words = prompt.split()
    return int(words[2]) if words[:2] == ["ship", "release"] else None


def skill_use(name):
    return [{"type": "tool_use", "id": "tu", "name": "Skill", "input": {"skill": name}}]


class Trim(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp())
        self.claude = os.path.join(self.home, "claude")
        os.makedirs(os.path.join(self.claude, "projects", "-shop"))
        self.write_skill("deploy", LONG)
        self.write_skill("notes", "Short.")
        self.n = 0

    def tearDown(self):
        shutil.rmtree(self.home, ignore_errors=True)

    def write_skill(self, name, desc):
        d = os.path.join(self.claude, "skills", name)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "SKILL.md"), "w") as f:
            f.write("---\nname: %s\ndescription: %s\n---\n\nBody.\n" % (name, json.dumps(desc)))

    def session(self, prompt, invokes=None, start=None, cost=200000):
        self.n += 1
        s = Session("s%03d" % self.n, start or NOW - 5 * DAY + self.n * 600).setup(skills=("deploy", "notes"))
        s.link({"type": "user", "message": {"role": "user", "content": prompt}})
        s.request("r%03d" % self.n, write=cost, w1h=cost,
                  content=skill_use(invokes) if invokes else None)
        s.link({"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "tu", "content": "loaded"}]}})
        path = os.path.join(self.claude, "projects", "-shop", s.sid + ".jsonl")
        with open(path, "w") as f:
            f.write(s.text())
        t = min(NOW - 3600, s.t)
        os.utime(path, (t, t))

    def busy(self, n=20):
        for i in range(n):
            self.session("ship release %d please" % i, invokes="deploy" if i % 2 == 0 else None)

    def test_descriptions_are_read_from_frontmatter(self):
        self.assertEqual(tr.description("---\nname: x\ndescription: plain words\n---\n"), "plain words")
        self.assertEqual(tr.description("---\ndescription: \"quoted: yes\"\n---\n"), "quoted: yes")
        self.assertEqual(tr.description("---\ndescription: >\n  folded\n  lines\nname: x\n---\n"), "folded lines")
        self.assertEqual(tr.description("---\ndescription: Use when\n  the person asks\n  to ship\nname: x\n---\n"),
                         "Use when the person asks to ship")
        self.assertEqual(tr.description("---\ndescription: \"Use when\n  quoted\"\n---\n"), "Use when quoted")
        self.assertIsNone(tr.description("no frontmatter\ndescription: x"))
        self.assertIsNone(tr.description("---\nname: x\n---\ndescription: after\n"))

    def test_skill_files_that_are_links_are_not_read(self):
        os.symlink(os.path.join(self.claude, "skills", "deploy"), os.path.join(self.claude, "skills", "linked"))
        self.assertEqual(sorted(tr.skills(self.claude)), ["deploy", "notes"])

    def test_only_skills_claude_invoked_are_candidates_and_worth_is_priced(self):
        self.busy()
        rep = tr.candidates(self.claude, 30, now=NOW, rates=RATES)
        self.assertEqual([s["skill"] for s in rep["skills"]], ["deploy"])
        s = rep["skills"][0]
        self.assertGreater(s["per_30_days"], 0)
        self.assertGreater(s["check_cost"], 0)
        self.assertEqual(s["worth_it"], s["saving_per_30_days"] >= tr.WORTH * s["check_cost"])

    def test_prompts_are_those_that_invoked_it_and_others_and_never_tool_output(self):
        self.busy(8)
        self.session("<command-name>/deploy</command-name>", invokes=None)
        hits, others = tr.prompts(self.claude, "deploy", NOW - 30 * DAY)
        self.assertTrue(hits and all(num(p) is not None and num(p) % 2 == 0 for p in hits))
        self.assertTrue(others and all(num(p) is None or num(p) % 2 == 1 for p in others))
        self.assertTrue(all("loaded" not in p and not p.startswith("<") for p in hits + others))
        self.assertLessEqual(max(len(hits), len(others)), tr.MAX_TRIALS)

    def test_without_yes_or_when_not_worth_it_claude_never_runs(self):
        self.busy()
        fake = FakeClaude(lambda argv, p: [])
        out = []
        rc = tr.trim(self.claude, "deploy", 30, False, now=NOW, rates=RATES, popen=fake, say=out.append)
        self.assertEqual(fake.runs, [])
        worth = tr.candidates(self.claude, 30, now=NOW, rates=RATES)["skills"][0]["worth_it"]
        self.assertEqual(rc, 0 if worth else 3, out)
        real = tr.WORTH
        tr.WORTH = 10 ** 9
        try:
            self.assertEqual(tr.trim(self.claude, "deploy", 30, True, now=NOW, rates=RATES, popen=fake,
                                     say=out.append), 3)
        finally:
            tr.WORTH = real
        self.assertEqual(fake.runs, [])
        self.assertEqual(tr.trim(self.claude, "notes", 30, True, now=NOW, rates=RATES, popen=fake, say=out.append), 3)

    def run_trim(self, reply):
        self.busy()
        real = tr.WORTH
        tr.WORTH = 0
        fake, out = FakeClaude(reply), []
        try:
            rc = tr.trim(self.claude, "deploy", 30, True, now=NOW, rates=RATES, popen=fake, say=out.append)
        finally:
            tr.WORTH = real
        return rc, "\n".join(out), fake

    def smart(self, argv, prompt):
        """Proposes a short description, then invokes the copy for even-numbered releases."""
        if "Skill" not in argv:
            return [{"type": "text", "text": "Use to deploy, release or roll back the shop."}]
        n = num(prompt)
        return skill_use("deploy-trial") if n is not None and n % 2 == 0 else [{"type": "text", "text": "ok"}]

    def test_a_proposal_that_keeps_triggering_passes_and_is_printed_not_written(self):
        path = os.path.join(self.claude, "skills", "deploy", "SKILL.md")
        with open(path) as f:
            before = f.read()
        rc, out, fake = self.run_trim(self.smart)
        self.assertEqual(rc, 0, out)
        self.assertIn('description: "Use to deploy, release or roll back the shop."', out)
        with open(path) as f:
            self.assertEqual(f.read(), before)
        replays = [r for r in fake.runs if "Skill" in r["argv"]]
        hits, others = tr.prompts(self.claude, "deploy", NOW - 30 * DAY)
        self.assertEqual(len(replays), len(hits) + len(others))
        self.assertEqual(len(hits), tr.MAX_TRIALS)
        for r in replays:
            self.assertIn("--no-session-persistence", r["argv"])
            self.assertEqual(json.loads(r["argv"][r["argv"].index("--settings") + 1])["skillOverrides"], {"deploy": "off"})
            self.assertTrue(r["proc"].killed)   # stopped at the first reply
            self.assertNotIn(r["proc"].prompt, " ".join(r["argv"]))   # the prompt went on standard input
            self.assertEqual(r["proc"].cwd_seen, ["deploy-trial"])
            self.assertFalse(os.path.exists(r["cwd"]))   # the trial folder is gone

    def test_a_proposal_that_stops_triggering_or_triggers_elsewhere_fails(self):
        rc, out, _ = self.run_trim(lambda argv, p: [{"type": "text", "text": "Short."}] if "Skill" not in argv
                                   else [{"type": "text", "text": "no skill"}])
        self.assertEqual(rc, 3)
        self.assertIn("failed the trigger check", out)
        rc, out, _ = self.run_trim(lambda argv, p: [{"type": "text", "text": "Short."}] if "Skill" not in argv
                                   else skill_use("deploy-trial"))
        self.assertEqual(rc, 3)
        self.assertIn("never invoked it: invoked", out)
        # The original firing (were it not switched off) does not count as a pass.
        rc, out, _ = self.run_trim(lambda argv, p: [{"type": "text", "text": "Short."}] if "Skill" not in argv
                                   else skill_use("deploy"))
        self.assertEqual(rc, 3)

    def test_a_reply_streamed_block_by_block_is_read_whole_and_only_the_first_message(self):
        thinking = {"type": "thinking", "thinking": "the deploy skill fits"}
        fake = FakeClaude(lambda argv, p: [thinking, {"type": "text", "text": "I'll use it."}] + skill_use("deploy-trial"))
        blocks = tr.first_reply(tr.claude_argv("deploy"), "ship", self.home, fake)
        self.assertEqual([b["type"] for b in blocks], ["thinking", "text", "tool_use"])
        fake = FakeClaude(lambda argv, p: [{"type": "text", "text": "no skill"}])
        self.assertEqual([b["type"] for b in tr.first_reply(tr.claude_argv("deploy"), "x", self.home, fake)], ["text"])
        self.assertEqual(fake.runs[0]["proc"].env["CLAUDE_CODE_ENABLE_TELEMETRY"], "0")
        argv = fake.runs[0]["argv"]
        self.assertNotIn("--setting-sources", argv)   # your skills, login and model still apply
        over = json.loads(argv[argv.index("--settings") + 1])
        self.assertEqual(over, {"disableAllHooks": True, "env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "0"},
                                "skillOverrides": {"deploy": "off"}})

    def test_a_claude_that_hangs_is_stopped(self):
        real = tr.TRIAL_TIMEOUT
        tr.TRIAL_TIMEOUT = 0.2
        try:
            fake = FakeClaude(lambda argv, p: "hang")
            t = time.time()
            self.assertEqual(tr.first_reply(tr.claude_argv("deploy"), "x", self.home, fake), [])
            self.assertLess(time.time() - t, 5)
            self.assertTrue(fake.runs[0]["proc"].killed)
        finally:
            tr.TRIAL_TIMEOUT = real

    def test_a_prompt_counts_only_when_the_first_reply_invoked_the_skill(self):
        self.n += 1
        s = Session("late", NOW - DAY).setup(skills=("deploy",))
        s.link({"type": "user", "message": {"role": "user", "content": "ship release 99 please"}})
        s.request("r-read", content=[{"type": "tool_use", "id": "t1", "name": "Read", "input": {}}])
        s.link({"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "t1", "content": "x"}]}})
        s.request("r-skill", content=skill_use("deploy"))
        with open(os.path.join(self.claude, "projects", "-shop", "late.jsonl"), "w") as f:
            f.write(s.text() + '{"type": "user", "half')   # and a line still being written
        hits, others = tr.prompts(self.claude, "deploy", NOW - 30 * DAY)
        self.assertNotIn("ship release 99 please", hits)

    def test_text_claude_code_put_in_a_user_line_is_never_a_prompt(self):
        for extra in ({"isMeta": True}, {"isCompactSummary": True}):
            self.assertIsNone(tr.prompt_text(dict({"type": "user", "message": {"content": "Base directory for this skill"}},
                                                  **extra)))
        self.assertEqual(tr.prompt_text({"type": "user", "message": {"content": "ship it"}}), "ship it")

    def test_the_saving_comes_from_what_claude_code_sends(self):
        self.busy()
        s = tr.candidates(self.claude, 30, now=NOW, rates=RATES)["skills"][0]
        self.assertGreater(s["listed_tokens"], 0)
        trimmed = (tr.TARGET + len("deploy") + 4) / tr.CHARS_PER_TOKEN
        self.assertAlmostEqual(s["saving_per_30_days"], s["per_30_days"] * max(0.0, s["listed_tokens"] - trimmed)
                               / s["listed_tokens"])

    def test_a_name_with_a_path_in_it_never_reaches_the_trial_folder(self):
        fake = FakeClaude(lambda argv, p: [])
        for bad in ("../x", "a/b", "..", "", "deploy\n"):
            self.assertRaises(tr.Refused, tr.check, bad, "d", ["p"], [], fake)
        self.assertEqual(fake.runs, [])

    def test_a_proposal_too_long_or_on_several_lines_is_refused(self):
        for text in ("x" * (tr.TARGET + 1), "two\nlines", "---"):
            with self.assertRaises(tr.Refused):
                self.run_trim(lambda argv, p, t=text: [{"type": "text", "text": t}])
            self.tearDown()
            self.setUp()


if __name__ == "__main__":
    unittest.main()
