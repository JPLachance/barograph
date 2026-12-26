#!/usr/bin/env python3
"""Tests scorecard.py: what counts as a wait, a flaky job, a failure on main, and a missed target.

Usage: python3 -I scripts/tests/scorecard-test.py
"""
import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("scorecard", Path(__file__).resolve().parent / "scorecard.py")
scorecard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scorecard)

GOT, FLAKY, MAIN = "macOS jobs that got a Mac", "Jobs that failed, then passed unchanged", "Workflows that fail on main"


def run(name="CI", conclusion="success", took=3, event="push", status="completed"):
    return {"name": name, "conclusion": conclusion, "status": status, "event": event, "path": name,
            "run_started_at": "2026-01-01T10:00:00Z", "updated_at": "2026-01-01T10:%02d:00Z" % took}


def job(run_id=1, conclusion="success", took=3, runner="Mac 1", workflow="macOS"):
    return {"run_id": run_id, "name": "Exporter", "conclusion": conclusion, "runner_name": runner, "workflow": workflow,
            "started_at": "2026-01-01T10:00:00Z", "completed_at": "2026-01-01T10:%02d:00Z" % took}


class Scorecard(unittest.TestCase):
    def test_percentile(self):
        self.assertEqual(scorecard.percentile(range(1, 11), 0.9), 9)
        self.assertEqual(scorecard.percentile([7], 0.9), 7)
        self.assertIsNone(scorecard.percentile([], 0.9))

    def test_a_job_that_waited_in_vain_had_no_mac(self):
        jobs = [job(1), job(2, "cancelled", 15, ""), job(3, "cancelled", 2, "")]   # 3: a newer push stopped it
        self.assertEqual(scorecard.ci_values([], jobs, [])[GOT], 50)

    def test_waiting_is_not_flaky_but_failing_then_passing_is(self):
        self.assertEqual(scorecard.ci_values([], [job(1, "cancelled", 15, None), job(1)], [])[FLAKY], 0)
        self.assertEqual(scorecard.ci_values([], [job(1, "failure"), job(1), job(2, "failure")], [])[FLAKY], 1)

    def test_only_the_latest_result_on_main_counts(self):
        runs = [run(), run(conclusion="failure"), run("Scorecard", "failure", event="schedule"),
                run("Release", "failure", event="pull_request"), run("macOS", "cancelled"), run("macOS")]
        self.assertEqual(scorecard.ci_values([], [], runs)[MAIN], 1)

    def test_only_completed_successes_give_the_time(self):
        runs = [run(took=4), run(took=30, conclusion="failure"), run(took=30, status="in_progress"), run("macOS", took=30)]
        self.assertEqual(scorecard.ci_values(runs, [], [])["CI, 90th percentile"], 4)

    def test_a_target_without_a_value_is_missed(self):
        targets = {"a": ("max", 5, "m"), "b": ("min", 90, "%"), "c": ("max", 1, "x")}
        rows = scorecard.score(targets, {"a": 5, "b": 89.9})
        self.assertEqual([row["reached"] for row in rows], [True, False, False])

    def test_the_cost_on_a_mac_is_the_total_of_the_programs(self):
        rows = [{"name": "grafana", "value": 1.5}, {"name": "telegraf", "value": 0.5}]
        values = scorecard.mac_values({"cpu_pct_of_one_core_by_app": rows, "memory_mb_avg_by_app": rows,
                                       "wakeups_per_s_by_app": [], "disk_write_kb_per_s": 30})
        self.assertEqual((values["CPU"], values["Wakeups"], values["Disk writes"]), (2.0, None, 30))
        self.assertEqual(set(values), set(scorecard.MAC_TARGETS))


if __name__ == "__main__":
    unittest.main()
