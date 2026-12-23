#!/usr/bin/env python3
"""Tests for barograph claude tune: one per invariant of its design note
(read-only, private, each request once, bounded, honest accounting, inputs that
look alike, works without VictoriaMetrics), with tiny caps and a failure
injected at each read.

Run: python3 -I scripts/tests/claude-tune-test.py
"""
import contextlib
import io
import json
import os
import shutil
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True   # leave no __pycache__ in the checkout
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "skills", "barograph-health", "scripts"))
import claude_tune as ct  # noqa: E402
import claude_report as cr  # noqa: E402

FIXTURE = os.path.join(HERE, "fixtures", "tune-context.jsonl")
NOW = 1797800000.0      # 2026-12-20T14:13:20Z, after every fixture line
HOME = "/Users/x"
READ = 0.05   # a cache read on Opus 5.5, the fixtures' model, relative to uncached input
RATES = ({"claude-opus-5-5": 1e-6}, 1e-6, None)   # a dollar per million priced tokens
DOWN = ({}, 0.0, "VictoriaMetrics did not answer (URLError)")
CAPS = dict((k, getattr(ct, k)) for k in ("MAX_FILES", "MAX_LINE_BYTES", "MAX_NODES_PER_FILE", "MAX_PROJECTS",
                                          "MAX_ITEMS", "MAX_REQUEST_KEYS"))


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(t))


class Session(object):
    """Session-file lines for one conversation, linked by uuid and parentUuid."""

    def __init__(self, sid, start, cwd=HOME + "/shop"):
        self.sid, self.t, self.cwd, self.lines, self.last, self.n = sid, start, cwd, [], None, 0

    def link(self, line, dt=1.0):
        self.n += 1
        self.t += dt
        uid = "%s-uuid-%d" % (self.sid, self.n)
        line = dict(line, uuid=uid, parentUuid=self.last, sessionId=self.sid, cwd=self.cwd, timestamp=iso(self.t))
        self.lines.append(line)
        self.last = uid
        return self

    def raw(self, line):
        self.lines.append(line)
        return self

    def setup(self, servers=("docs", "claude.ai Gmail"), skills=("notes", "kit:lint", "simplify"), mcp_loaded=False):
        tools = [{"name": "Bash", "description": "b" * 800, "input_schema": {"type": "object"}}]
        if mcp_loaded:
            tools.append({"name": "mcp__shop__query", "description": "q" * 400, "input_schema": {"type": "object"},
                          "defer_loading": mcp_loaded})
        self.raw({"type": "api-request-shape", "shapeHash": "h-" + self.sid,
                  "shape": {"system": [{"type": "text", "text": "s" * 2000}], "tools": tools}})
        self.link({"type": "user", "message": {"role": "user", "content": "deploy the shop with AKIAEXAMPLESECRET"}})
        names = ["mcp__%s__search" % ct.prefix_form(s) for s in servers]
        lines = ["d" * 300 for _ in names]
        self.link({"type": "attachment", "rendered": [{"content": "\n".join(lines)}],
                   "attachment": {"type": "deferred_tools_delta", "addedNames": names, "addedLines": lines}})
        blocks = ["i" * 900 for _ in servers]
        self.link({"type": "attachment", "rendered": [{"content": "\n".join(blocks)}],
                   "attachment": {"type": "mcp_instructions_delta", "addedNames": list(servers), "addedBlocks": blocks}})
        content = "".join("- %s: %s\n" % (s, "x" * 200) for s in skills)
        self.link({"type": "attachment", "rendered": [{"content": content}],
                   "attachment": {"type": "skill_listing", "names": list(skills), "content": content,
                                  "skillCount": len(skills), "isInitial": True}})
        return self

    def request(self, rid, read=0, write=2000, w1h=2000, inp=10, out=20, content=None, dt=1.0, **extra):
        self.raw({"type": "api-request", "id": rid, "shapeHash": "h-" + self.sid})
        usage = {"input_tokens": inp, "output_tokens": out, "cache_read_input_tokens": read,
                 "cache_creation_input_tokens": write,
                 "cache_creation": {"ephemeral_1h_input_tokens": w1h, "ephemeral_5m_input_tokens": write - w1h}}
        msg = {"id": "msg_" + rid, "model": "claude-opus-5-5", "role": "assistant",
               "content": content or [{"type": "text", "text": "Done. The password is hunter2."}], "usage": usage}
        msg.update(extra.pop("message", {}))
        line = {"type": "assistant", "requestRef": rid, "message": msg}
        line.update(extra)
        return self.link(line, dt)

    def typed(self, name):
        return self.link({"type": "user", "message": {"role": "user", "content":
                                                       "<command-name>/%s</command-name>\n<command-args></command-args>" % name}})

    def text(self):
        return "".join(json.dumps(l) + "\n" for l in self.lines)


class Folder(object):
    """A Claude folder in a temporary directory."""

    def __init__(self):
        self.dir = tempfile.mkdtemp()
        self.claude = os.path.join(self.dir, "claude")
        os.makedirs(os.path.join(self.claude, "projects"))

    def write(self, rel, text, mode="w"):
        path = os.path.join(self.claude, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, mode) as f:
            f.write(text)
        return path

    def session(self, s, project="-Users-x-shop", sub=None):
        rel = os.path.join("projects", project, s.sid + ".jsonl") if sub is None else \
            os.path.join("projects", project, s.sid, "subagents", sub + ".jsonl")
        return self.write(rel, s.text())

    def build(self, days=30, rates=RATES, now=NOW):
        return ct.build(days, now=now, claude_dir=self.claude, home=HOME, rates=rates)

    def busy_project(self, sessions=10, days=20, project="-Users-x-shop", uses=(), typed=(), **setup):
        """sessions spread over days, each with one request."""
        for i in range(sessions):
            s = Session("s%02d-%s" % (i, project[-4:]), NOW - days * 86400 + i * (days * 86400 - 3600) / max(1, sessions - 1))
            s.setup(**setup)
            content = [{"type": "tool_use", "id": "tu_%d" % i, "name": name, "input": inp} for name, inp in uses] if i == 0 else None
            s.request("r%02d-%s" % (i, project[-4:]), content=content)
            if i == 0:
                for name in typed:
                    s.typed(name)
            self.session(s, project)


def project(rep, label="shop"):
    return [p for p in rep["projects"] if p["project"] == label][0]


def item(p, name):
    return [x for x in p["items"] if x["item"] == name][0]


class Tune(unittest.TestCase):
    def setUp(self):
        self.f = Folder()
        self.f.write("skills/notes/SKILL.md", "---\nname: notes\n---\n")
        self.f.write("settings.json", json.dumps({"enabledPlugins": {"kit@market": True}}))

    def tearDown(self):
        shutil.rmtree(self.f.dir, ignore_errors=True)
        for k, v in CAPS.items():
            setattr(ct, k, v)

    # --- Pinned to ContextTracker -------------------------------------------------------
    def test_tune_and_context_tracker_price_the_shared_fixture_alike(self):
        # The same numbers as SharedWithTune in exporter/Tests/barograph-usageTests/ContextTrackerTests.swift.
        with open(FIXTURE) as src:
            self.f.write("projects/-Users-x-shop/s1-aaaaaaaa.jsonl", src.read())
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        priced = {}
        for r in scan.requests.values():
            for k, (tok, p) in r["items"].items():
                priced[k] = priced.get(k, 0.0) + p
        self.assertAlmostEqual(priced[("server", "docs")], 1531.1616, places=3)
        self.assertAlmostEqual(priced[("server", "shop")], 644.3940, places=3)
        self.assertEqual([r["coverage"] for r in scan.requests.values()], ["full"] * 3)

    # --- Honest accounting ---------------------------------------------------------------
    def test_a_project_under_the_data_threshold_gets_no_advice(self):
        self.f.busy_project(sessions=9, days=20)
        p = project(self.f.build())
        self.assertIn("9 sessions", p["not_enough_data"])
        self.assertNotIn("items", p)
        self.f.busy_project(sessions=10, days=13, project="-Users-x-young")
        self.assertIn("13.", project(self.f.build(), "young")["not_enough_data"])

    def test_unused_items_get_the_switch_phase_0_measured(self):
        self.f.busy_project()
        p = project(self.f.build())
        self.assertEqual(item(p, "docs")["switch"], 'deniedMcpServers "docs"')
        self.assertEqual(item(p, "claude_ai_Gmail")["kind"], "connector")
        self.assertEqual(item(p, "notes")["switch"], 'skillOverrides "off"')
        self.assertEqual(item(p, "kit")["kind"], "plugin")
        self.assertIn("/plugin", item(p, "kit")["switch"])
        self.assertIn("not a personal skill", item(p, "simplify")["switch"])
        # Every connector that rode along is unused: one switch for all of them.
        self.assertEqual(p["settings_not_applied"], {"deniedMcpServers": [{"serverName": "docs"}],
                                                      "disableClaudeAiConnectors": True,
                                                      "skillOverrides": {"notes": "off"}})
        self.assertIn("Not applied", ct.to_markdown(self.f.build()))

    def test_a_use_before_the_window_still_keeps_the_item(self):
        # A conversation still going on carries its old use of docs and /notes into the window.
        self.f.busy_project()
        s = Session("long", NOW - 40 * 86400).setup()
        s.request("rold", content=[{"type": "tool_use", "id": "tu_old", "name": "mcp__docs__search", "input": {}},
                                   {"type": "tool_use", "id": "tu_sk", "name": "Skill", "input": {"skill": "notes"}}])
        s.request("rnew", dt=39 * 86400)
        self.f.session(s)
        p = project(self.f.build())
        self.assertEqual(item(p, "docs")["switch"], ct.KEEP)
        self.assertEqual(item(p, "notes")["switch"], ct.KEEP)

    def test_a_project_with_lines_it_could_not_read_gets_no_advice(self):
        self.f.busy_project()
        self.f.busy_project(project="-Users-x-blog")
        self.f.write("projects/-Users-x-shop/bad.jsonl", "{not json\n")
        rep = self.f.build()
        self.assertIn("could not be read", project(rep)["not_enough_data"])
        self.assertNotIn("settings_not_applied", project(rep))
        self.assertIn("settings_not_applied", project(rep, "blog"))   # the other project is whole
        md = ct.to_markdown(rep)
        self.assertIn("## No advice yet", md)
        self.assertIn("could not be read", md)
        # A last line still being written is read next time: it blocks nothing.
        os.remove(os.path.join(self.f.claude, "projects/-Users-x-shop/bad.jsonl"))
        self.f.write("projects/-Users-x-shop/s00-shop.jsonl", '{"type": "user", "uuid": "half', mode="a")
        self.assertIn("settings_not_applied", project(self.f.build()))
        # Uses past the cap drop only that project's advice.
        self.f.busy_project(project="-Users-x-wiki", uses=[("mcp__a__x", {}), ("mcp__b__x", {}), ("mcp__c__x", {})])
        ct.MAX_ITEMS = 2
        rep = self.f.build()
        self.assertIn("could not be read", project(rep, "wiki")["not_enough_data"])
        self.assertIn("settings_not_applied", project(rep, "blog"))

    def test_claude_json_is_read_where_claude_code_keeps_it(self):
        self.assertEqual(ct.claude_json_path(HOME + "/.claude", HOME), HOME + "/.claude.json")
        self.assertEqual(ct.claude_json_path(HOME + "/./.claude/", HOME), HOME + "/.claude.json")
        self.assertEqual(ct.claude_json_path("/elsewhere/claude", HOME), "/elsewhere/claude/.claude.json")
        # A link to ~/.claude set as CLAUDE_CONFIG_DIR: Claude Code reads .claude.json inside it.
        link = os.path.join(self.f.dir, "link")
        os.symlink(self.f.claude, link)
        self.assertEqual(ct.claude_json_path(link, self.f.dir), os.path.join(link, ".claude.json"))
        # Resolved, that link is ~/.claude; told it is not the default, tune reads inside it.
        self.assertEqual(ct.claude_json_path(self.f.claude, self.f.dir, default=False),
                         os.path.join(self.f.claude, ".claude.json"))
        self.assertFalse(ct.is_default_folder(link, self.f.dir))

    def test_claude_folder_must_be_inside_home(self):
        env = dict(os.environ)
        try:
            os.environ["BAROGRAPH_CLAUDE_DIR"] = "/tmp/../etc"
            with self.assertRaises(ValueError):
                cr.claude_dir()
            os.environ["BAROGRAPH_CLAUDE_DIR"] = "~/.claude"
            self.assertEqual(cr.claude_dir(), os.path.realpath(os.path.expanduser("~/.claude")))
            self.assertEqual(cr.claude_dir_as_set(), os.path.expanduser("~/.claude"))
        finally:
            os.environ.clear()
            os.environ.update(env)

    def test_an_item_used_once_is_kept(self):
        self.f.busy_project(uses=[("mcp__docs__search", {"q": "x"}), ("Skill", {"skill": "kit:lint"})])
        p = project(self.f.build())
        self.assertEqual(item(p, "docs")["switch"], ct.KEEP)
        self.assertEqual(item(p, "docs")["uses"], 1)
        self.assertEqual(item(p, "kit")["switch"], ct.KEEP)
        self.assertNotIn("deniedMcpServers", p["settings_not_applied"])

    def test_a_personal_skill_only_ever_typed_becomes_user_invocable_only(self):
        self.f.busy_project(typed=["notes", "simplify"])
        p = project(self.f.build())
        self.assertEqual(item(p, "notes")["uses"], 1)
        self.assertIn("user-invocable-only", item(p, "notes")["switch"])
        self.assertEqual(p["settings_not_applied"]["skillOverrides"], {"notes": "user-invocable-only"})
        self.assertEqual(item(p, "simplify")["switch"], ct.KEEP)   # typed, and no tested switch keeps /simplify
        # Started by Claude even once: kept.
        self.f.busy_project(typed=["notes"], uses=[("Skill", {"skill": "notes"})], project="-Users-x-more")
        self.assertEqual(item(project(self.f.build(), "more"), "notes")["switch"], ct.KEEP)
        # Everywhere, with 30 days: the same rule in user settings.
        self.f.busy_project(days=31, typed=["notes"], project="-Users-x-old")
        e = self.f.build(days=40)["everywhere"]
        self.assertNotIn("notes", [x["item"] for x in e["items"]])   # Claude started it in one project
        shutil.rmtree(os.path.join(self.f.claude, "projects", "-Users-x-more"))
        e = self.f.build(days=40)["everywhere"]
        self.assertEqual(e["settings_not_applied"]["skillOverrides"], {"notes": "user-invocable-only"})

    def test_off_everywhere_needs_thirty_days_and_no_use_anywhere(self):
        self.f.busy_project(days=20)
        self.assertIn("off everywhere needs 30", self.f.build()["everywhere"]["not_enough_data"])
        self.f.busy_project(days=31, project="-Users-x-old", uses=[("mcp__docs__search", {})])
        e = self.f.build(days=40)["everywhere"]
        names = [x["item"] for x in e["items"]]
        self.assertIn("claude_ai_Gmail", names)
        self.assertNotIn("docs", names)   # used in one project: kept everywhere
        self.assertEqual(e["settings_not_applied"]["deniedMcpServers"], [{"serverName": "claude.ai Gmail"}])

    def test_a_saving_never_exceeds_the_spend_of_the_requests_it_acts_on(self):
        self.f.busy_project()
        real = ct.Tracker.split

        def inflated(self_, *a):
            items, coverage = real(self_, *a)
            return {k: (t * 1000, p * 1000) for k, (t, p) in items.items()}, coverage
        ct.Tracker.split = inflated
        try:
            p = project(self.f.build())
        finally:
            ct.Tracker.split = real
        self.assertLessEqual(sum(x["per_30_days"] for x in p["items"]), p["spend_per_30_days"] + 1e-9)
        self.assertLessEqual(p["saving_per_30_days"], p["spend_per_30_days"] + 1e-9)

    def test_coverage_is_printed(self):
        self.f.busy_project()
        rep = self.f.build()
        c = rep["coverage"]
        self.assertEqual((c["sessions"], c["requests"], c["projects"]), (10, 10, 1))
        self.assertAlmostEqual(c["days_of_session_files"], 20, places=0)
        self.assertIn("**Coverage:** 20.0 days of session files", ct.to_markdown(rep))

    # --- Each request counted once --------------------------------------------------------
    def test_each_request_is_counted_once(self):
        s = Session("s1", NOW - 3600).setup().request("r1").request("r2", read=2000, write=10, w1h=10)
        # The same response written as two lines (its output grows), and a resumed session
        # that starts with a copy of the first.
        s.request("r2", read=2000, write=10, w1h=10, out=99)
        self.f.session(s)
        copy = Session("s2", NOW - 1800)
        copy.lines = list(s.lines)
        copy.last = s.last
        copy.request("r3", read=2010, write=5, w1h=5)
        self.f.session(copy)
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        self.assertEqual(sorted(scan.requests), ["r1", "r2", "r3"])
        self.assertEqual(scan.requests["r2"]["output"], 99)

    # --- Bounded, and a failure injected at each read -----------------------------------------
    def test_malformed_oversized_and_half_written_lines_are_skipped_and_counted(self):
        ct.MAX_LINE_BYTES = 8192
        s = Session("s1", NOW - 3600).setup().request("r1")
        text = s.text() + "{not json\n" + "[1, 2]\n" + json.dumps({"type": "user", "pad": "z" * 20000}) + "\n"
        s2 = Session("s1", s.t)
        s2.last = s.last
        s2.request("r2", read=2000, write=10, w1h=10)
        text += s2.text() + '{"type": "assistant", "half'
        self.f.write("projects/-Users-x-shop/s1.jsonl", text)
        rep = self.f.build()
        self.assertEqual(rep["coverage"]["requests"], 2)
        self.assertEqual(rep["coverage"]["skipped"], {"lines_half_written": 1, "lines_malformed": 2, "lines_over_cap": 1})
        self.assertIn("lines over cap 1", ct.to_markdown(rep))

    def test_a_file_deleted_mid_scan_is_counted_and_the_rest_read(self):
        self.f.session(Session("s1", NOW - 3600).setup().request("r1"))
        gone = self.f.session(Session("s2", NOW - 3600).setup().request("r2"))
        real = ct.session_files

        def listing(root, stats, since=None, over=None):
            files = real(root, stats, since, over)
            os.remove(gone)   # between listing and reading
            return files
        ct.session_files = listing
        try:
            rep = self.f.build()
        finally:
            ct.session_files = real
        self.assertEqual(rep["coverage"]["requests"], 1)
        self.assertEqual(rep["coverage"]["skipped"]["files_unreadable"], 1)

    def test_a_file_that_shrinks_while_read_stops_at_the_cut(self):
        s = Session("s1", NOW - 3600).setup().request("r1")
        path = self.f.session(s)
        stats = dict((k, 0) for k in ("lines_cut_short", "lines_over_cap", "lines_half_written", "lines_malformed"))
        fh, size, _ = ct.open_owned(path)
        with open(path, "rb") as src:
            first = src.readline()
        os.truncate(path, len(first))   # cut after the first line once its size was taken
        with fh:
            got = list(ct.lines(fh, size, stats))
        self.assertEqual(len(got), 1)
        self.assertEqual(stats["lines_cut_short"], 1)

    def test_links_out_of_the_projects_folder_are_not_followed(self):
        outside = tempfile.mkdtemp()
        try:
            with open(os.path.join(outside, "s9.jsonl"), "w") as fh:
                fh.write(Session("s9", NOW - 3600).setup().request("r9").text())
            os.symlink(outside, os.path.join(self.f.claude, "projects", "-Users-x-linked"))
            os.makedirs(os.path.join(self.f.claude, "projects", "-Users-x-shop"))
            os.symlink(os.path.join(outside, "s9.jsonl"), os.path.join(self.f.claude, "projects", "-Users-x-shop", "s8.jsonl"))
            rep = self.f.build()
            self.assertEqual(rep["coverage"]["requests"], 0)
            self.assertEqual(rep["coverage"]["skipped"]["files_unreadable"], 1)
        finally:
            shutil.rmtree(outside)

    def test_old_files_do_not_crowd_the_window_out_of_the_file_cap(self):
        ct.MAX_FILES = 2
        for i in range(3):
            path = self.f.session(Session("old%d" % i, NOW - 50 * 86400).setup().request("ro%d" % i))
            os.utime(path, (NOW - 50 * 86400, NOW - 50 * 86400))
        for i in range(2):
            self.f.session(Session("new%d" % i, NOW - 3600).setup().request("rn%d" % i), project="-Users-x-zzz")
        rep = self.f.build()
        self.assertEqual(rep["coverage"]["requests"], 2)
        self.assertNotIn("files_over_cap", rep["coverage"]["skipped"])
        # One more file in the window: over the cap, so the project it belongs to gets no advice.
        self.f.session(Session("new2", NOW - 3600).setup().request("rn2"), project="-Users-x-zzz")
        unread = {}
        ct.session_files(os.path.join(self.f.claude, "projects"), {"files_over_cap": 0}, NOW - 30 * 86400, unread)
        self.assertEqual(unread, {"-Users-x-zzz": 1})

    def test_caps_hold_with_tiny_limits(self):
        ct.MAX_FILES, ct.MAX_PROJECTS, ct.MAX_ITEMS, ct.MAX_REQUEST_KEYS = 3, 1, 2, 1
        for i in range(2):
            self.f.session(Session("a%d" % i, NOW - 3600).setup().request("ra%d" % i).request("rb%d" % i, read=2000))
        self.f.session(Session("b0", NOW - 3600).setup().request("rc0"), project="-Users-x-other")
        self.f.session(Session("b1", NOW - 3600).setup().request("rc1"), project="-Users-x-other")
        rep = self.f.build()
        c = rep["coverage"]
        self.assertEqual((c["requests"], c["projects"]), (1, 1))
        for cap in ("files_over_cap", "projects_over_cap", "requests_over_cap", "items_over_cap"):
            self.assertGreaterEqual(c["skipped"].get(cap, 0), 1, cap)

    def test_a_long_conversation_past_the_node_cap_is_partial_not_wrong(self):
        ct.MAX_NODES_PER_FILE = 4
        s = Session("s1", NOW - 3600).setup().request("r1")
        for i in range(6):
            s.link({"type": "user", "message": {"role": "user", "content": "more"}})
        s.request("r2", read=2000, write=10, w1h=10)
        self.f.session(s)
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        self.assertEqual(scan.requests["r2"]["coverage"], "partial")
        # Part of its context went unseen: a use there could be missed, so no advice.
        self.assertEqual(scan.unread_by_folder, {"-Users-x-shop": 1})

    # --- Inputs that look alike --------------------------------------------------------------
    def test_defer_loading_one_is_not_true_and_boolean_usage_is_not_a_number(self):
        s = Session("s1", NOW - 3600).setup(mcp_loaded=1).request("r1", read=True, inp=True)
        s.request("r2", message={"model": "<synthetic>"}).request("r3", isApiErrorMessage=True)
        self.f.session(s)
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        self.assertEqual(sorted(scan.requests), ["r1"])
        r = scan.requests["r1"]
        self.assertGreater(r["items"][("server", "shop")][0], 0)   # defer_loading 1: the definition was sent
        self.assertEqual(r["input_priced"], 2000 * 2.0)            # True is not 1 token
        self.assertEqual(ct.number(True), None)
        self.assertEqual(ct.number(float("nan")), None)

    def test_skill_listing_entries_split_at_their_names(self):
        content = "- a: one\n- kit:lint (kit:kit-lint): two\nlines\n- b\n"
        self.assertEqual(ct.skill_entries(content, ["a", "kit:lint", "b", "gone", 7]),
                         [("a", 9.0), ("kit:lint", 37.0), ("b", 4.0)])

    # --- Works without VictoriaMetrics ---------------------------------------------------------
    def test_without_victoriametrics_figures_are_priced_tokens(self):
        self.f.busy_project()
        rep = self.f.build(rates=DOWN)
        self.assertEqual(rep["unit"], "priced_tokens")
        self.assertIn("did not answer", rep["prices"])
        md = ct.to_markdown(rep)
        self.assertIn("priced tokens", md)
        self.assertNotIn("$", md.replace("$ in the window", ""))

    def test_prices_say_why_when_victoriametrics_fails(self):
        class Down(cr.VM):
            def __init__(self, port, netrc):
                self.auth = "Basic x"

            def _get(self, path, params):
                raise TimeoutError("timed out")
        real_vm, real_locate = ct.claude_report.VM, ct.claude_report.locate
        ct.claude_report.VM, ct.claude_report.locate = Down, lambda: {"port": "18428", "var": cr.Path("/nonexistent")}
        try:
            self.assertEqual(ct.prices(30), ({}, 0.0, "4 VictoriaMetrics queries failed (TimeoutError)"))
        finally:
            ct.claude_report.VM, ct.claude_report.locate = real_vm, real_locate

    def test_a_partial_victoriametrics_failure_is_not_read_as_free(self):
        failing = {"sum by (model) (increase(barograph_claude_cost_usd_total[720h]))"}

        class Partial(cr.VM):
            def __init__(self, port, netrc):
                self.auth = "Basic x"

            def _get(self, path, params):
                if params["query"] in failing:
                    raise TimeoutError("timed out")
                if "priced_tokens_total" in params["query"]:
                    return [{"metric": {"category": "c", "model": "opus", "size": "s", "source": "main"}, "value": [0, "1000"]}]
                return []
        real_vm, real_locate = ct.claude_report.VM, ct.claude_report.locate
        ct.claude_report.VM, ct.claude_report.locate = Partial, lambda: {"port": "18428", "var": cr.Path("/nonexistent")}
        try:
            self.assertEqual(ct.prices(30), ({}, 0.0, "1 VictoriaMetrics queries failed (TimeoutError)"))
            failing.clear()   # every query answers, but no cost was recorded: unknown, not free
            self.assertEqual(ct.prices(30)[0], {})
        finally:
            ct.claude_report.VM, ct.claude_report.locate = real_vm, real_locate

    def test_dollars_use_each_models_rate(self):
        self.f.session(Session("s1", NOW - 3600).setup().request("r1", write=1000, w1h=1000, inp=0, out=0))
        rep = self.f.build(rates=({"claude-opus-5-5": 0.5}, 0.1, None))
        self.assertAlmostEqual(rep["coverage"]["spend_covered"], 1000 * 2.0 * 0.5)

    # --- Cache lifetime replay -------------------------------------------------------------------
    def test_a_model_switch_starts_the_replayed_cache_over(self):
        floor = 100.0
        same = {"c": [(0.0, floor, 0, 0, 0, "m"), (60.0, 5000.0, 0, 0, 0, "m")]}
        switch = {"c": [(0.0, floor, 0, 0, 0, "m"), (60.0, 0.0, 0, 5000.0, 0, "n")]}
        self.assertEqual(ct.replay(same)["m"]["5m"], ct.replay(same)["m"]["paid"])
        n = ct.replay(switch)["n"]
        # A minute later, but on another model: written again (bar the shared floor), as paid.
        self.assertAlmostEqual(n["5m"], 5000 * ct.WEIGHTS["cache_write_5m"])
        self.assertAlmostEqual(n["5m"], n["paid"])
        # Back to the first model within its lifetime: its cache is still warm.
        back = {"c": [(0.0, floor, 0, 0, 0, "m"), (60.0, 5000.0, 0, 0, 0, "m"),
                      (90.0, 0.0, 0, 3000.0, 0, "n"), (120.0, 5000.0, 0, 0, 0, "m")]}
        m = ct.replay(back)["m"]
        self.assertAlmostEqual(m["5m"], m["paid"])
        self.assertEqual(m["gaps_over_5m"], 0)

    def test_two_projects_sharing_a_folder_name_get_no_advice(self):
        self.f.busy_project(sessions=12, days=20)
        s = Session("other", NOW - 3600, cwd="/Users/x-shop").setup()   # ".../x/shop" and ".../x-shop" share it
        s.request("r-other")
        self.f.session(s)
        rep = self.f.build()
        p = [x for x in rep["projects"] if x["sessions"] == 13][0]
        self.assertIn("two project folders share", p["not_enough_data"])
        self.assertNotIn("settings_not_applied", p)

    def test_a_subfolder_cwd_first_does_not_hide_the_projects_own(self):
        s = Session("sub", NOW - 3600, cwd=HOME + "/shop/web").setup()
        s.lines = [dict(l, cwd=HOME + "/shop/web") if i < 2 else l for i, l in enumerate(s.lines)]
        s.request("r-sub")
        self.f.session(s)
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        p = scan.projects["-Users-x-shop"]
        self.assertFalse(p["ambiguous"])

    def test_a_session_starts_at_its_earliest_line_even_before_the_window(self):
        s = Session("long", NOW - 40 * 86400).setup()
        s.request("r-old")
        s.t = NOW - 3600
        s.request("r-new")
        self.f.session(s)
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        self.assertLess(scan.session_first[("-Users-x-shop", "long")], NOW - 39 * 86400)

    # --- Auto-compact window (modeled) --------------------------------------------------------
    def growing(self, step=20000.0, n=40, start=10000.0):
        """One conversation growing by step a request, a minute apart: (time, read, w1h, w5m, input, model)."""
        reqs, size = [], start
        for i in range(n):
            reqs.append((i * 60.0, size - step if i else 0.0, 0.0, step if i else size, 10.0, "m"))
            size += step
        return {("p", "s"): reqs}

    def test_without_a_window_the_replay_is_what_was_paid(self):
        conv = self.growing()
        cost, counts = ct.replay_window(conv, {}, None, 40000)
        self.assertAlmostEqual(cost["m"], ct.replay(conv)["m"]["paid"])
        self.assertEqual(counts, [(0, False)])

    def test_a_smaller_window_compacts_and_reads_less(self):
        conv = self.growing()   # reaches 790K
        paid = ct.replay_window(conv, {}, None, 40000)[0]["m"]
        cost, counts = ct.replay_window(conv, {}, 200000, 40000)
        self.assertGreater(counts[0][0], 1)
        self.assertTrue(counts[0][1])
        self.assertLess(cost["m"], paid)
        self.assertAlmostEqual(ct.replay_window(conv, {}, 1000000, 40000)[0]["m"], paid)
        # Left with almost the whole window after each compaction, compacting costs more than it saves.
        self.assertGreater(ct.replay_window(conv, {}, 100000, 90000)[0]["m"], paid)

    def test_the_size_after_a_compaction_is_measured_and_real_ones_are_not_counted(self):
        conv = self.growing(n=10)
        reqs = conv[("p", "s")]
        reqs[5:] = [(300.0 + i * 60, 30000.0 + i * 20000 - (20000 if i else 30000), 0.0, 20000.0 if i else 30000.0,
                     10.0, "m") for i in range(5)]
        bounds = {("p", "s"): [290.0], ("p", "other"): [5.0]}
        self.assertEqual(ct.after_size(conv, bounds), 30010.0)
        self.assertIsNone(ct.after_size(conv, {}))
        self.assertEqual(ct.replay_window(conv, bounds, None, 0)[1], [(0, False)])

    def test_barographs_own_skills_are_never_advised_off(self):
        inv = {"skills": {"barograph-optimize", "mine"}, "plugins": {}, "servers": set()}
        self.assertEqual(ct.decide({}, "barograph-optimize", "skill", inv, set()), (None, ct.KEEP))
        self.assertEqual(ct.decide({}, "mine", "skill", inv, set())[0], {"skillOverrides": {"mine": "off"}})

    def test_a_conversation_already_deep_when_the_window_opens_compacts_once(self):
        conv = {("p", "old"): [(i * 60.0, 150000.0 + i * 1000, 0.0, 1000.0, 10.0, "m") for i in range(5)]}
        self.assertEqual(ct.replay_window(conv, {}, 100000, 40000)[1], [(1, True)])

    def test_a_real_compaction_after_a_modeled_one_adds_none(self):
        # Really compacted at 180K, down to 30K: at a 150K window the model compacts once, at 137.6K.
        reqs = [(i * 60.0, 20000.0 * i, 0.0, 20000.0, 0.0, "m") for i in range(9)]           # to 180K
        reqs += [(600.0 + i * 60, 30000.0 + 20000 * i, 0.0, 20000.0, 0.0, "m") for i in range(3)]
        counts = ct.replay_window({("p", "s"): reqs}, {("p", "s"): [590.0]}, 150000, 40000)[1]
        self.assertEqual(counts, [(1, True)])

    def test_a_model_switch_keeps_the_compacted_size(self):
        big = [(i * 60.0, 20000.0 * i, 0.0, 20000.0, 0.0, "opus") for i in range(15)]   # to 300K
        alone = ct.replay_window({("p", "s"): big}, {}, 200000, 40000)
        switched = big[:10] + [(r[0], r[1], r[2], r[3], r[4], "sonnet") for r in big[10:]]
        both = ct.replay_window({("p", "s"): switched}, {}, 200000, 40000)
        self.assertEqual(both[1], alone[1])
        self.assertAlmostEqual(sum(both[0].values()), sum(alone[0].values()))
        # A small request in between (a helper model) is priced as paid and loses nothing.
        mixed = sorted(big + [(i * 60.0 + 30, 0.0, 0.0, 5000.0, 0.0, "haiku") for i in range(15)], key=lambda r: r[0])
        m = ct.replay_window({("p", "s"): mixed}, {}, 200000, 40000)
        self.assertEqual(m[1], alone[1])
        self.assertAlmostEqual(m[0]["opus"], alone[0]["opus"])
        self.assertAlmostEqual(m[0]["haiku"], 15 * 5000 * ct.WEIGHTS["cache_write_5m"])

    def test_after_a_compaction_the_rewrite_costs_the_conversations_own_write_rate(self):
        reqs = [(0.0, 0.0, 300000.0, 0.0, 0.0, "m"), (60.0, 300000.0, 0.0, 0.0, 0.0, "m")]
        cost = ct.replay_window({("p", "s"): reqs}, {}, 200000, 40000)[0]["m"]
        compaction = 300000 * 0.1 + 40000 * ct.OUTPUT_WEIGHT   # floor 0: all 40K written
        second = 40000 * ct.WEIGHTS["cache_write_1h"]
        self.assertAlmostEqual(cost, 300000 * ct.WEIGHTS["cache_write_1h"] + compaction + second)

    def test_the_cap_counts_only_conversations_that_reach_the_window(self):
        conv = {("p", "short%d" % i): [(0.0, 0.0, 0.0, 20000.0, 10.0, "m")] for i in range(25)}
        for i in range(5):
            conv[("p", "long%d" % i)] = self.growing()[("p", "s")]   # to 790K
        a = ct.compaction_advice(conv, {}, lambda model, v: v, 1.0)
        w100 = [w for w in a["windows"] if w["window"] == 100000][0]
        self.assertEqual(w100["conversations_reaching_it"], 5)
        self.assertGreater(w100["median_per_conversation"], 1)
        self.assertNotEqual(a.get("best"), 100000)

    def test_the_advice_keeps_the_median_conversation_at_one_compaction(self):
        conv = self.growing()
        unit = lambda model, v: v   # noqa: E731
        a = ct.compaction_advice(conv, {}, unit, 1.0)
        self.assertEqual(a["after_from"], "assumed (no compaction in the window; the docs give no rule)")
        self.assertEqual(a["after_tokens"], ct.ASSUMED_AFTER)
        best = [w for w in a["windows"] if w["window"] == a["best"]][0]
        self.assertLessEqual(best["median_per_conversation"], 1)
        self.assertTrue(all(w["median_per_conversation"] > 1 or w["per_30_days"] >= best["per_30_days"]
                            for w in a["windows"]))
        self.assertEqual(a["settings_not_applied"], {"autoCompactWindow": a["best"]})
        self.assertAlmostEqual(a["saving_per_30_days"], a["paid_per_30_days"] - best["per_30_days"])
        self.assertNotIn("best", ct.compaction_advice(self.growing(n=3), {}, unit, 1.0))

    def test_each_subagent_is_its_own_conversation_and_compactions_are_found(self):
        s = Session("s1", NOW - 3600).setup().request("r1")
        s.link({"type": "system", "subtype": "compact_boundary"})
        s.request("r2")
        self.f.session(s)
        for n in ("agent-a", "agent-b"):
            self.f.session(Session("x" + n, NOW - 1800).setup().request("r" + n), sub=n)
        scan = ct.Scan(self.f.claude, NOW, 30).run()
        self.assertEqual(len(scan.subagents), 2)
        self.assertEqual(list(scan.conversations), [("-Users-x-shop", "s1")])
        self.assertEqual(len(scan.boundaries[("-Users-x-shop", "s1")]), 1)
        rep = self.f.build()
        self.assertGreater(rep["cache_lifetime_subagents"]["paid"], 0)
        md = ct.to_markdown(rep)
        self.assertIn("## Auto-compact window (modeled, not exact)", md)
        self.assertIn("subagentPromptCacheTtl", md)

    def test_the_cache_lifetime_replay(self):
        s = Session("s1", NOW - 7200).setup()
        s.request("r1", read=100, write=1000, w1h=1000, inp=0)
        s.request("r2", read=1100, write=100, w1h=100, inp=0, dt=600)    # 10 minutes later
        s.request("r3", read=100, write=1100, w1h=1100, inp=0, dt=4000)  # past an hour: written again
        self.f.session(s)
        k = self.f.build(rates=DOWN)["cache_lifetime"]
        self.assertAlmostEqual(k["paid"], (5 + 2000) + (55 + 200) + (5 + 2200))
        # 5 minutes: r2 writes all but the shared prefix again; r3 too.
        self.assertAlmostEqual(k["5m"], (5 + 1250) + (5 + 1100 * 1.25) + (5 + 1100 * 1.25))
        self.assertAlmostEqual(k["1h"], (5 + 2000) + (55 + 200) + (5 + 2200))
        self.assertEqual((k["gaps_over_5m"], k["gaps_over_1h"]), (2, 1))
        self.assertIn("plan usage, not a bill", ct.to_markdown(self.f.build(rates=DOWN)))

    # --- Private ------------------------------------------------------------------------------
    def test_nothing_but_names_and_sizes_reaches_the_output(self):
        with open(FIXTURE) as src:
            self.f.write("projects/-Users-x-shop/s1-aaaaaaaa.jsonl", src.read())
        self.f.busy_project(uses=[("Bash", {"command": "cat /Users/x/secret.txt"})])
        rep = self.f.build()
        body = json.dumps(rep) + ct.to_markdown(rep)
        for secret in ("hunter2", "AKIAEXAMPLESECRET", "deploy the shop", "cat .env", "/Users/x", "secret.txt",
                       "uuid-", "s1-aaaaaaaa", "r01-shop", "msg_", "s00-shop"):
            self.assertNotIn(secret, body)
        self.assertEqual(project(rep)["project"], "shop")

    # --- Read-only --------------------------------------------------------------------------
    def test_nothing_is_written(self):
        self.f.busy_project()

        def snapshot(root):
            out = {}
            for d, dirs, files in os.walk(root):
                for n in dirs + files:
                    st = os.lstat(os.path.join(d, n))
                    out[os.path.join(d, n)] = (st.st_size, st.st_mtime_ns, st.st_mode)
            return out
        scripts = os.path.join(HERE, "..", "..", "skills", "barograph-health", "scripts")
        before, scripts_before = snapshot(self.f.dir), sorted(os.listdir(scripts))
        out = io.StringIO()
        argv = sys.argv
        sys.argv = ["claude_tune.py", "--days", "30", "--json"]
        real_build = ct.build
        ct.build = lambda days, state=None: real_build(days, now=NOW, claude_dir=self.f.claude, home=HOME, rates=DOWN,
                                                       state=state)
        try:
            with contextlib.redirect_stdout(out):
                self.assertEqual(ct.main(), 0)
        finally:
            sys.argv, ct.build = argv, real_build
        self.assertEqual(json.loads(out.getvalue())["coverage"]["requests"], 10)
        self.assertEqual(snapshot(self.f.dir), before)
        self.assertEqual(sorted(os.listdir(scripts)), scripts_before)

    def test_everything_missing_or_malformed_is_tolerated(self):
        self.f.write("settings.json", "{not json")
        shutil.rmtree(os.path.join(self.f.claude, "projects"))
        rep = self.f.build(rates=DOWN)
        self.assertEqual(rep["coverage"]["requests"], 0)
        self.assertIn("No main-conversation requests", ct.to_markdown(rep))
        self.assertEqual(ct.inventory("/nonexistent", "/nonexistent", ["/nonexistent"]),
                         {"skills": set(), "plugins": {}, "servers": set()})


if __name__ == "__main__":
    unittest.main(verbosity=1)
