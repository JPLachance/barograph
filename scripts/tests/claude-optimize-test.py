#!/usr/bin/env python3
"""Tests for barograph-optimize: which changes it calls ready, to test, ruled out or
waiting, that it prints no private value, and how scripts/skills.sh links skills.

Run: python3 -I scripts/tests/claude-optimize-test.py
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.realpath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "skills", "barograph-optimize", "scripts"))
import optimize as op  # noqa: E402


HERE_NOW = "/fixture/shop"   # a project folder that counts as usable, wherever this checkout is
real_unusable = op.unusable


def deny(*servers):
    return {"deniedMcpServers": [{"serverName": s} for s in servers]}


def project(name="shop", cwd=HERE_NOW, sessions=20, days=20.0, per30=100.0, saving=0.0, effort="medium", **more):
    p = {"project": name, "cwd": cwd, "sessions": sessions, "days": days, "spend": per30 * days / 30,
         "spend_per_30_days": per30, "saving_per_30_days": saving, "ran_with": {"effortLevel": effort},
         "items": [{"item": "docs", "kind": "MCP server", "per_30_days": saving, "applies": True, "setting": deny("docs")}]}
    p.update(more)
    return p


def tune(*projects, **more):
    t = {"unit": "usd", "projects": list(projects), "experiments": [], "coverage": {"days_of_session_files": 20.0},
         "cache_lifetime": {"paid": 100.0, "5m": 130.0, "1h": 99.0}, "compaction": {"paid_per_30_days": 100.0}}
    t.update(more)
    return t


def report(levers=(), agents=(), covered=100.0):
    return {"levers": [{"change": c, "at_stake_usd": v, "share": v / covered, "why": "w"} for c, v in levers],
            "context": {"spend_covered_usd": covered}, "subagents": {"by_agent_and_model": list(agents)}}


def names(rows):
    return [x["change"] for x in rows]


class SortOut(unittest.TestCase):
    def setUp(self):
        p = mock.patch.object(op, "unusable", lambda cwd, folder=None: None if cwd == HERE_NOW else real_unusable(cwd, folder))
        p.start()
        self.addCleanup(p.stop)

    def out(self, t, r=None, settings=None, user=None):
        return op.sort_out(t, r or report(), dict({"statusLine": False}, **(settings or {})), user)

    def test_an_exact_saving_is_ready_only_when_worth_a_decision(self):
        self.assertEqual(names(self.out(tune(project(saving=8.0)))["ready"]), ["Switch off what shop never uses"])
        small = self.out(tune(project(saving=0.5)))
        self.assertEqual(small["ready"], [])
        self.assertIn("Switching tools off in shop", names(small["ruled_out"]))

    def test_a_deleted_or_temporary_project_gets_no_advice(self):
        gone = self.out(tune(project(cwd="/nonexistent/shop", saving=50.0)))
        self.assertEqual((gone["ready"], gone["test"]), ([], []))
        self.assertIn("no longer exists", gone["ruled_out"][0]["why"])
        with mock.patch.object(op.os.path, "isdir", return_value=True):
            self.assertEqual(real_unusable("/tmp/shop"), "a temporary folder")
            self.assertIn("outside your home", real_unusable("/Volumes/Work/shop"))
            with mock.patch.dict(os.environ, {"HOME": "/Users/me"}):
                self.assertIsNone(real_unusable("/Users/me/shop", "-Users-me-shop"))
                self.assertIn("another folder", real_unusable("/Users/me/shop", "-elsewhere"))

    def test_too_little_data_is_waiting_not_advice(self):
        r = self.out(tune(project(saving=50.0, not_enough_data="3 sessions")))
        self.assertEqual(r["ready"], [])
        self.assertEqual(r["waiting"][0]["why"], "3 sessions")

    def test_a_replayed_saving_must_clear_five_percent(self):
        r = self.out(tune(project(), cache_lifetime={"paid": 100.0, "5m": 130.0, "1h": 96.0}))
        self.assertEqual(r["ready"], [])
        r = self.out(tune(project(), cache_lifetime={"paid": 100.0, "5m": 130.0, "1h": 90.0}))
        self.assertEqual(r["ready"][0]["do"], '"promptCacheTtl": "1h" in user settings')
        self.assertEqual(r["ready"][0]["undo"], "remove the key")
        r = self.out(tune(project(), cache_lifetime={"paid": 100.0, "5m": 130.0, "1h": 90.0}), settings={"promptCacheTtl": "5m"})
        self.assertEqual(r["ready"][0]["undo"], 'set it back to "5m"')
        r = self.out(tune(project(), compaction={"paid_per_30_days": 100.0, "saving_per_30_days": 4.0, "best": 300000}))
        self.assertIn("A smaller auto-compact window", names(r["ruled_out"]))

    def test_one_effort_test_one_level_lower_where_the_money_is(self):
        r = self.out(tune(project("big", effort="high"), project("next")))
        self.assertEqual(names(r["test"]), ["Effort medium instead of high in big"])
        self.assertEqual(self.out(tune(project(effort="low")))["test"], [])
        self.assertEqual(self.out(tune(project(), experiments=[{"open": True}]))["test"], [])
        slow = self.out(tune(project(sessions=2, days=20.0)))
        self.assertEqual(slow["test"], [])
        self.assertIn("200 days", slow["waiting"][0]["why"])

    def test_what_no_project_uses_is_ready_with_its_own_command(self):
        item = {"item": "docs", "kind": "MCP server", "per_30_days": 40.0, "applies": True, "setting": deny("docs")}
        r = self.out(tune(project(), everywhere={"items": [item, {"item": "kept", "per_30_days": 9.0}]}))
        self.assertEqual(r["ready"][0]["usd_per_30_days"], 40.0)
        self.assertIn("barograph claude tune apply --everywhere", r["ready"][0]["do"])
        self.assertNotIn("kept", r["ready"][0]["change"])

    def test_one_busy_day_does_not_hide_a_real_saving(self):
        new = [project("new%d" % i, days=1.0, sessions=1, per30=600.0, not_enough_data="new") for i in range(4)]
        r = self.out(tune(project(saving=20.0), *new))
        self.assertEqual(names(r["ready"]), ["Switch off what shop never uses"])

    def test_no_effort_test_that_barograph_would_refuse_or_that_was_decided(self):
        lost = {"id": "c3", "open": False, "project": "shop", "key": "effortLevel", "a": "medium", "b": "low", "keep": "a",
                "verdict": "keep medium: low costs more"}
        r = self.out(tune(project(), project("next"), experiments=[lost]))
        self.assertEqual(names(r["test"]), ["Effort low instead of medium in next"])   # the next project gets its turn
        self.assertIn("low costs more", [x for x in r["ruled_out"] if "Effort" in x["change"]][0]["why"])
        aged = dict(lost, keep=None, verdict="measuring", started="2026-10-01")   # its sessions left the window
        r = self.out(tune(project(), experiments=[aged]))
        self.assertEqual(r["test"], [])
        self.assertIn("already tested from 2026-10-01", [x for x in r["ruled_out"] if "Effort" in x["change"]][0]["why"])
        r = self.out(tune(project()), settings={"env.CLAUDE_CODE_EFFORT_LEVEL": "medium"})
        self.assertEqual(r["test"], [])
        self.assertIn("remove that key", r["waiting"][0]["why"])
        with mock.patch.object(op.ct, "read_json", return_value={"effortLevel": "medium"}):
            self.assertEqual(self.out(tune(project()))["test"], [])
        top = self.out(tune(project(effort="max")))["test"]
        self.assertNotIn("experiment start", top[0]["do"])

    def test_commands_rebuild_the_report_they_came_from(self):
        r = self.out(tune(project(saving=20.0), window_days=90))
        self.assertTrue(r["ready"][0]["do"].endswith("--project=shop --days=90"))
        self.assertTrue(r["test"][0]["do"].endswith("effortLevel=low --days=90"))

    def test_what_is_already_applied_is_not_proposed_again(self):
        def ready(user=None, local=None, **item):
            t = tune(project(saving=20.0))
            t["projects"][0]["items"][0].update(item)
            with mock.patch.object(op.ct, "read_json", lambda path: local if path.endswith("settings.local.json") else None):
                return self.out(t, user=user)["ready"]
        self.assertEqual(len(ready()), 1)
        self.assertEqual(ready(local=deny("docs", "notes")), [])
        self.assertEqual(ready(user=deny("docs")), [])
        self.assertEqual(len(ready(local=deny("notes"))), 1)   # docs switched back on by hand: advice again
        gmail = {"item": "claude_ai_Gmail", "kind": "connector", "setting": {"disableClaudeAiConnectors": True}}
        self.assertEqual(ready(local=deny("claude.ai Gmail"), **gmail), [])   # by name, before all were unused
        self.assertEqual(ready(user={"disableClaudeAiConnectors": True}, **gmail), [])
        for v in ("off", "user-invocable-only"):
            self.assertEqual(ready(user={"skillOverrides": {"notes": v}}, item="notes", kind="skill"), [])
        # A project that switches the skill back on wins over your user settings.
        self.assertEqual(len(ready(user={"skillOverrides": {"notes": "off"}}, local={"skillOverrides": {"notes": "on"}},
                                   item="notes", kind="skill")), 1)

    def test_the_compact_test_leaves_the_window_in_effect_to_the_command(self):
        best = {"paid_per_30_days": 100.0, "saving_per_30_days": 20.0, "best": 300000}
        for have in ({}, {"autoCompactWindow": 300000}, {"autoCompactWindow(claude-sonnet-5-6)": 300000}):
            row = [x for x in self.out(tune(project(), compaction=best), settings=have)["test"] if "Compact" in x["change"]][0]
            self.assertIn("note it", row["do"])
            self.assertIn("the window you noted", row["undo"])

    def test_a_variable_that_wins_over_the_change_is_said_first(self):
        t = tune(project(effort="max"), compaction={"paid_per_30_days": 100.0, "saving_per_30_days": 20.0, "best": 300000},
                 cache_lifetime={"paid": 100.0, "5m": 130.0, "1h": 60.0},
                 cache_lifetime_subagents={"paid": 100.0, "5m": 130.0, "1h": 60.0})
        r = report(agents=[{"agent": "general-purpose", "model": "claude-opus-5-6", "spend_usd": 50.0}])
        both = ["Use the 1h cache for main conversations", "Use the 1h cache for subagents"]
        for name, value, changes in (("FORCE_PROMPT_CACHING_5M", "1", both), ("CLAUDE_CODE_PROMPT_CACHE_TTL", "5m", both[:1]),
                                     ("CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL", "5m", both[1:]),
                                     ("CLAUDE_CODE_AUTO_COMPACT_WINDOW", "800000", ["Compact at 300K"]),
                                     ("CLAUDE_CODE_EFFORT_LEVEL", "max", ["Effort high instead of max in shop"]),
                                     ("CLAUDE_CODE_SUBAGENT_MODEL_FORCE", "1", ["A cheaper model for some subagents"])):
            self.assertIn(name, op.ENV)
            free, got = self.out(t, r), self.out(t, r, settings={"env." + name: value})
            self.assertEqual(names(got["waiting"]), changes, name)
            self.assertIn(name, got["waiting"][0]["why"])
            for change in changes:
                self.assertIn(change, names(free["ready"] + free["test"]))
                self.assertNotIn(change, names(got["ready"] + got["test"]))
        self.assertEqual(self.out(t, r, settings={"env.CLAUDE_CODE_SUBAGENT_MODEL_FORCE": "0"})["waiting"], [])

    def test_a_test_that_cannot_fill_the_window_is_not_offered(self):
        r = self.out(tune(project(sessions=10, days=20.0)))   # 40 days to 20 sessions; 30 days of files
        self.assertEqual(r["test"], [])
        self.assertIn("only the last 30 days count", r["waiting"][0]["why"])

    def test_two_folders_with_one_name_get_no_advice(self):
        r = self.out(tune(project(ambiguous=True, not_enough_data="two project folders")))
        self.assertEqual((r["ready"], r["test"]), ([], []))

    def test_subagents_without_costs_are_said_to_be_unknown(self):
        rep = dict(report(), subagents={"by_agent_and_model": [], "token_share": 0.4})
        self.assertIn("Which model subagents should use", names(self.out(tune(project()), rep)["waiting"]))

    def test_a_label_that_starts_with_a_dash_stays_an_argument(self):
        r = self.out(tune(project("-Work-shop", saving=20.0)))
        self.assertIn("--project=-Work-shop", r["ready"][0]["do"])
        self.assertIn("--project=-Work-shop", r["test"][0]["do"])

    def test_tool_search_is_called_off_only_when_it_is(self):
        key = "env.CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS"
        for v in ("0", "false", 0):
            self.assertEqual(self.out(tune(project()), settings={key: v})["ready"], [])
        self.assertIn("gateway", self.out(tune(project()), settings={key: "1"})["ready"][0]["do"])

    def test_without_prices_nothing_is_called_a_saving(self):
        r = self.out(tune(project(per30=3e7, saving=1e6), unit="priced_tokens"))
        self.assertEqual(r["ready"], [])
        self.assertEqual(len(r["test"]), 1)
        self.assertNotIn("$", json.dumps(r))   # priced tokens are never printed as dollars

    def test_habits_are_never_savings(self):
        r = self.out(tune(project()), report([("Start fresh between tasks", 50.0), ("Avoid cache re-writes", 1.0)]))
        self.assertEqual(names(r["habits"]), ["Start fresh between tasks"])
        r.update(recorded={"spend_usd": 1, "days": 1, "sessions": 1, "requests": 1, "projects": 1, "cache_hit_rate": 1,
                           "usd_per_prompt": 1, "tokens_before_any_conversation": 1}, generated="now", window_days=30,
                 models=[], settings={}, applied=[], experiments=[])
        self.assertIn("not a saving", op.to_markdown(r))

    def test_expensive_subagents_are_named_and_haiku_ones_are_not(self):
        r = self.out(tune(project()), report(agents=[{"agent": "none", "model": "claude-opus-5-6", "spend_usd": 20.0},
                                                     {"agent": "Explore", "model": "claude-haiku-5-5", "spend_usd": 20.0}]))
        why = [x for x in r["test"] if "subagents" in x["change"]][0]["why"]
        self.assertIn("$20.00", why)
        self.assertNotIn("Explore", why)


class Settings(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_only_the_listed_settings_are_shown_and_never_free_text(self):
        with open(os.path.join(self.dir, "settings.json"), "w") as f:
            json.dump({"model": "opus", "apiKeyHelper": "SECRET-1", "effortLevel": "a b; SECRET-2",
                       "env": {"ANTHROPIC_API_KEY": "SECRET-3", "ANTHROPIC_MODEL": "claude-opus-5-6",
                               "OTEL_EXPORTER_OTLP_HEADERS": "SECRET-4"},
                       "modelSettings": {"claude-opus-5-6": {"effortLevel": "medium", "note": "SECRET-5"}}}, f)
        s = op.current_settings(self.dir)
        self.assertEqual(s, {"model": "opus", "effortLevel": "(set)", "env.ANTHROPIC_MODEL": "claude-opus-5-6",
                             "effortLevel(claude-opus-5-6)": "medium", "statusLine": False})
        self.assertNotIn("SECRET", json.dumps(s))

    def test_every_models_own_settings_are_read(self):
        # The model in use may sort last: missing its window would print the wrong undo.
        models = dict(("claude-a-%02d" % i, {"effortLevel": "low"}) for i in range(20))
        models["claude-opus-5-6"] = {"autoCompactWindow": 400000}
        with open(os.path.join(self.dir, "settings.json"), "w") as f:
            json.dump({"modelSettings": models}, f)
        self.assertEqual(op.current_settings(self.dir)["autoCompactWindow(claude-opus-5-6)"], 400000)

    def test_no_settings_file_is_no_settings(self):
        self.assertEqual(op.current_settings(self.dir), {"statusLine": False})


@unittest.skipIf(os.geteuid() == 0, "skills.sh refuses root")
class Links(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp())
        self.skills = os.path.join(self.home, ".claude", "skills")

    def tearDown(self):
        shutil.rmtree(self.home)

    def run_it(self, *what):
        env = {"HOME": self.home, "PATH": os.environ["PATH"]}
        return subprocess.run([os.path.join(ROOT, "scripts", "skills.sh")] + list(what), env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT)

    def test_add_links_both_and_remove_takes_only_its_own(self):
        self.assertEqual(self.run_it("add").returncode, 0)
        self.assertEqual(self.run_it("add").returncode, 0)   # again: nothing to do
        for n in ("barograph-health", "barograph-optimize"):
            self.assertEqual(os.readlink(os.path.join(self.skills, n)), os.path.join(ROOT, "skills", n))
        os.symlink("/etc", os.path.join(self.skills, "mine"))
        self.assertEqual(self.run_it("remove", "barograph-optimize").returncode, 0)   # barograph claude disable
        self.assertEqual(sorted(os.listdir(self.skills)), ["barograph-health", "mine"])
        self.assertEqual(self.run_it("remove").returncode, 0)
        self.assertEqual(os.listdir(self.skills), ["mine"])

    def test_a_skill_of_yours_with_the_same_name_is_left_alone(self):
        mine = os.path.join(self.skills, "barograph-optimize")
        os.makedirs(mine)
        os.symlink("/elsewhere", os.path.join(self.skills, "barograph-health"))
        r = self.run_it("add")
        self.assertEqual(r.returncode, 0)
        self.assertIn(b"already exists", r.stdout)
        self.run_it("remove")
        self.assertTrue(os.path.isdir(mine) and not os.path.islink(mine))
        self.assertEqual(os.readlink(os.path.join(self.skills, "barograph-health")), "/elsewhere")


if __name__ == "__main__":
    unittest.main()
