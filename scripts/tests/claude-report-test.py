#!/usr/bin/env python3
"""Tests for the skill's Claude Code usage report: the arithmetic, the flags,
and that empty or partial data never crashes it.

Run: python3 -I scripts/tests/claude-report-test.py
"""
import contextlib
import io
import json
import os
import sys
import time
import unittest

sys.dont_write_bytecode = True   # leave no __pycache__ in the checkout
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "skills", "barograph-health", "scripts"))
import claude_report as cr  # noqa: E402

P = "barograph_claude_"
W = "24h"


REAL_VM = cr.VM


class FakeVM(REAL_VM):
    """health_report's client with the HTTP request replaced: exact queries are
    answered from a table, those in `failing` raise, every other one has no data."""
    answers, failing = {}, set()

    def __init__(self, port, netrc_path):
        self.auth = "Basic x"

    def _get(self, path, params):
        q = params["query"]
        if q in self.failing:
            raise TimeoutError("timed out")
        if path == "/api/v1/query_range":
            return []
        return [{"metric": labels, "value": [0, str(v)]} for labels, v in self.answers.get(q, [])]


def run(answers, hours=24, failing=()):
    FakeVM.answers, FakeVM.failing = answers, set(failing)
    cr.VM, cr.locate = FakeVM, lambda: {"port": "18428", "var": cr.Path("/nonexistent")}
    return cr.build(hours, 10)


def collector(source="otlp", age_s=60):
    now = time.time()
    return {"last_over_time(%scollector_info[%s])" % (P, W): [({"source": source, "version": "2.1.0"}, 1.0)],
            "max(tlast_over_time(%scollector_info[%s]))" % (P, W): [({}, now - age_s)],
            "min(tfirst_over_time(%scollector_info[%s]))" % (P, W): [({}, now - 30 * 3600)]}


def inc(metric, rows, by=()):
    grp = " by (%s)" % ", ".join(by) if by else ""
    return {"sum%s (increase(%s%s[%s]))" % (grp, P, metric, W): rows}


class Report(unittest.TestCase):
    def test_no_usage_recorded_says_how_to_turn_it_on(self):
        r = run({})
        self.assertIn("barograph claude status", r["error"])
        self.assertIn("**Error:**", cr.to_markdown(r))

    def test_an_unreachable_victoriametrics_is_not_reported_as_no_usage(self):
        r = run({}, failing={"last_over_time(%scollector_info[%s])" % (P, W)})
        self.assertIn("did not answer (TimeoutError)", r["error"])

    def test_a_failed_query_marks_the_report_incomplete_instead_of_zero(self):
        a = collector()
        cost = "sum (increase(%scost_usd_total[%s]))" % (P, W)
        r = run(a, failing={cost})
        self.assertIn("1 of the report's queries failed (TimeoutError)", r["incomplete"])
        self.assertTrue(any(f["severity"] == "high" and "queries failed" in f["finding"] for f in r["flags"]))
        self.assertIn("**Incomplete:**", cr.to_markdown(r))
        self.assertNotIn("incomplete", run(a))

    def test_collector_alone_renders_without_dividing_by_zero(self):
        r = run(collector())
        self.assertNotIn("error", r)
        self.assertEqual(r["totals"]["spend_usd"], 0)
        self.assertIsNone(r["totals"]["cache_hit_rate"])
        json.dumps(r)
        self.assertIn("## totals", cr.to_markdown(r))

    def test_cache_hit_rate_counts_everything_the_model_read(self):
        a = collector()
        a.update(inc("tokens_total", [({"type": "input"}, 1e5), ({"type": "cacheRead"}, 8e6),
                                     ({"type": "cacheCreation"}, 1.9e6), ({"type": "output"}, 5e4)], ("type",)))
        a.update(inc("cost_usd_total", [({}, 12.0)]))
        a.update(inc("api_requests_total", [({}, 100.0)]))
        r = run(a)
        t = r["totals"]
        self.assertEqual(t["cache_hit_rate"], 0.8)          # 8M / (0.1M + 8M + 1.9M)
        self.assertEqual(t["cache_write_share"], 0.19)
        self.assertEqual(t["context_tokens_per_request"], 100000)
        topics = [f["topic"] for f in r["flags"]]
        self.assertIn("cache", topics)

    def test_no_cache_reads_at_all_is_flagged(self):
        a = collector()
        a.update(inc("tokens_total", [({"type": "input"}, 2e6)], ("type",)))
        r = run(a)
        self.assertEqual(r["totals"]["cache_hit_rate"], 0)
        self.assertTrue(any(f["topic"] == "cache" for f in r["flags"]))

    def test_a_stale_collector_is_flagged(self):
        r = run(collector(age_s=3600))
        self.assertTrue(any(f["topic"] == "collector" and f["severity"] == "high" for f in r["flags"]))

    def test_session_files_split_sources_by_tokens(self):
        a = collector("sessions")
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        a.update(inc("cost_usd_total", [({"source": "main"}, 10.0)], ("source",)))
        a.update(inc("tokens_total", [({"source": "main", "type": "cacheRead"}, 6e6),
                                     ({"source": "subagent", "type": "cacheRead"}, 4e6)], ("source", "type")))
        r = run(a)
        sub = [x for x in r["by_source"] if x["source"] == "subagent"][0]
        self.assertEqual(sub["token_share"], 0.4)
        self.assertEqual(r["subagents"]["token_share"], 0.4)
        self.assertTrue(any(f["topic"] == "subagents" and "40% of all tokens" in f["finding"] for f in r["flags"]))

    def test_sessions_keep_their_project(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        a.update(inc("session_cost_usd_total", [({"session": "abcd1234", "project": "web"}, 6.0),
                                               ({"session": "ef015678", "project": "api"}, 4.0)], ("session", "project")))
        r = run(a)
        self.assertEqual(r["sessions"][0], {"session": "abcd1234", "project": "web", "spend_usd": 6.0, "share": 0.6,
                                            "tokens_total": 0, "cache_hit_rate": None})
        self.assertEqual([p["project"] for p in r["projects"]], ["web", "api"])
        self.assertTrue(any(f["topic"] == "sessions" for f in r["flags"]))
        self.assertFalse(any("Per-session spend" in f["finding"] for f in r["flags"]))

    def test_session_spend_above_the_total_is_called_out(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 1.0)]))
        a.update(inc("session_cost_usd_total", [({"session": "abcd1234", "project": "web"}, 1.6)], ("session", "project")))
        r = run(a)
        self.assertTrue(any("Per-session spend adds to $1.60 but the total is $1.00" in f["finding"] for f in r["flags"]))

    def test_noisy_tools_are_flagged(self):
        a = collector()
        a.update(inc("tool_calls_total", [({"tool": "Bash", "outcome": "ok"}, 20.0),
                                         ({"tool": "Bash", "outcome": "error"}, 20.0)], ("tool", "outcome")))
        a.update(inc("tool_result_bytes_total", [({"tool": "Bash"}, 40 * 30 * 1024.0)], ("tool",)))
        a["sum by (tool) (increase(%stool_decisions_total{decision=\"reject\"}[%s]))" % (P, W)] = [
            ({"tool": "WebFetch"}, 12.0)]
        r = run(a)
        self.assertEqual(r["tools"][0]["result_kb_per_call"], 30.0)
        self.assertEqual(r["tools"][0]["error_rate"], 0.5)
        topics = {f["topic"] for f in r["flags"]}
        self.assertTrue({"tool output", "tool errors"} <= topics)
        self.assertEqual([t["rejected"] for t in r["tools"]], [0, 12])
        self.assertTrue(any("WebFetch was refused 12 times" in f["finding"] for f in r["flags"]))

    def test_main_rejects_out_of_range_windows(self):
        for argv in (["--hours", "0"], ["--top", "1000"]):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                sys.argv = ["claude_report.py"] + argv
                cr.main()


if __name__ == "__main__":
    unittest.main(verbosity=1)
