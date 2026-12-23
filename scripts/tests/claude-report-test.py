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
    return {"tlast_over_time(%scollector_info[%s])" % (P, W): [({"source": source, "version": "2.1.0"}, now - age_s)],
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
        r = run({}, failing={"tlast_over_time(%scollector_info[%s])" % (P, W)})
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

    def test_a_cache_read_is_priced_by_model(self):
        # The same table as cacheReadsArePricedByModel in ContextTrackerTests.swift.
        for model, weight in (
                ("claude-opus-5-6", 0.05),
                ("claude-opus-5-5", 0.05),
                ("claude-opus-5-5[1m]", 0.05),
                ("anthropic/claude-opus-5.6", 0.05),
                ("claude-opus-4.8", 0.1),
                ("global.anthropic.claude-opus-5-6", 0.05),
                ("claude-sonnet-5-6", 0.05),
                ("claude-sonnet-5-5", 0.05),
                ("claude-opus-6", 0.05),
                ("claude-opus-5", 0.1),
                ("claude-opus-4-8", 0.1),
                ("claude-sonnet-4-20250514", 0.1),
                ("claude-sonnet-4-5@20250929", 0.1),
                ("claude-3-5-sonnet-20241022", 0.1),
                ("claude-fable-5-2", 0.025),
                ("claude-mythos-5-1", 0.025),
                ("claude-fable-5", 0.1),
                ("claude-haiku-5-5", 0.1),
                ("unknown", 0.1),
                ("", 0.1)):
            self.assertEqual(cr.cache_read_weight(model), weight, model)

    def test_data_recorded_at_a_tenth_and_at_the_models_own_price_give_the_same_dollars(self):
        # One request kind mix: 1M tokens read from the cache, 100k priced tokens of output, $3.
        def report(read_weight):
            a = collector()
            a.update(inc("cost_usd_total", [({}, 3.0)]))
            a.update(inc("cost_usd_total", [({"model": "claude-opus-5-6"}, 3.0)], ("model",)))
            a.update(inc("priced_tokens_total", [
                ({"category": "tool_results", "model": "claude-opus-5-6", "size": "over_200k", "source": "main"}, 1e6 * read_weight),
                ({"category": "output_claude_thinking", "model": "claude-opus-5-6", "size": "over_200k", "source": "main"}, 100e3)],
                ("category", "model", "size", "source")))
            a.update(inc("priced_tokens_by_kind_total", [
                ({"kind": "cache_read", "model": "claude-opus-5-6"}, 1e6 * read_weight),
                ({"kind": "output", "model": "claude-opus-5-6"}, 100e3)], ("kind", "model")))
            a.update(inc("tool_priced_tokens_total", [
                ({"tool": "Bash", "server": "builtin", "part": "result"}, 1e6 * read_weight)], ("tool", "server", "part")))
            reads = 'request_tokens_total{kind="cache_read"}'
            for by in (("model",), ("category", "model", "source")):
                a["sum by (%s) (increase(%s%s[%s]))" % (", ".join(by), P, reads, W)] = [
                    ({"category": "tool_results", "model": "claude-opus-5-6", "source": "main"}, 1e6)]
            a["sum by (model, source) (increase(%spriced_tokens_by_kind_total{kind=\"cache_read\"}[%s]))" % (P, W)] = [
                ({"model": "claude-opus-5-6", "source": "main"}, 1e6 * read_weight)]
            r = run(a)
            return ({x["part"]: x["spend_usd"] for x in r["context"]["spend_by_part"]},
                    {x["kind"]: x["spend_usd"] for x in r["context"]["spend_by_billing"]},
                    [x["results_usd"] for x in r["tool_costs"]])
        old, new = report(0.1), report(0.05)
        self.assertEqual(old, new)
        # 50k priced tokens read, 100k of output: a third and two thirds of $3.
        self.assertEqual(old, ({"tool_results": 1.0, "output_claude_thinking": 2.0}, {"cache_read": 1.0, "output": 2.0}, [1.0]))

    def test_sources_recorded_at_different_weights_are_corrected_apart(self):
        m = "claude-opus-5-6"

        class Q:
            def inc(self, metric, by=(), where=""):
                if metric == cr.REQUEST_TOKENS:
                    return {("tool_results", m, "main"): 1e6, ("tool_results", m, "subagent"): 1e6}
                return {(m, "main"): 100e3, (m, "subagent"): 50e3}   # before and after the update
        priced = {("tool_results", m, "over_200k", "main"): 100e3, ("tool_results", m, "over_200k", "subagent"): 50e3}
        self.assertEqual([round(v) for v in cr.repriced(Q(), priced)[0].values()], [50000, 50000])

    def test_a_category_cut_at_zero_keeps_the_models_total(self):
        m = "claude-fable-5-2"

        class Q:
            def inc(self, metric, by=(), where=""):
                if metric == cr.REQUEST_TOKENS:
                    return {("a", m, "main"): 3e6, ("b", m, "main"): 1e6}
                return {(m, "main"): 325e3}   # a before the update, b after it
        out, _ = cr.repriced(Q(), {("a", m, "z", "main"): 300e3, ("b", m, "z", "main"): 25e3})
        self.assertAlmostEqual(sum(out.values()), 100e3)

    def test_a_failed_repricing_query_marks_the_report_incomplete(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 3.0)]))
        a.update(inc("priced_tokens_total", [
            ({"category": "tool_results", "model": "claude-opus-5-6", "size": "over_200k", "source": "main"}, 1e5)],
            ("category", "model", "size", "source")))
        q = 'sum by (category, model, source) (increase(%srequest_tokens_total{kind="cache_read"}[%s]))' % (P, W)
        self.assertNotIn("incomplete", run(a))
        self.assertIn("incomplete", run(a, failing={q}))

    def test_request_makeup_becomes_dollars_and_levers(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        a.update(inc("cost_usd_total", [({"model": "opus"}, 9.0), ({"model": "haiku"}, 1.0)], ("model",)))
        # opus: 900k priced tokens for $9 ($0.00001 each); haiku: 500k for $1.
        a.update(inc("priced_tokens_total", [
            ({"category": "tool_results", "model": "opus", "size": "over_200k", "source": "main"}, 450e3),
            ({"category": "tool_definitions", "model": "opus", "size": "over_200k", "source": "main"}, 150e3),
            ({"category": "output_claude_thinking", "model": "opus", "size": "under_50k", "source": "main"}, 300e3),
            ({"category": "tool_results", "model": "haiku", "size": "under_50k", "source": "subagent"}, 500e3)],
            ("category", "model", "size", "source")))
        a.update(inc("priced_tokens_by_kind_total", [({"kind": "cache_rewrite", "model": "opus"}, 90e3)], ("kind", "model")))
        a.update(inc("context_requests_total", [({"coverage": "full"}, 100.0)], ("coverage",)))
        a.update(inc("request_tokens_total", [({"model": "opus"}, 9.5e6)], ("model",)))
        a.update(inc("tokens_total", [({"model": "opus"}, 10e6)], ("model",)))
        a["sum by (category) (increase(%srequest_tokens_total{kind!=\"output\"}[%s]))" % (P, W)] = [
            ({"category": "tool_definitions"}, 3e6), ({"category": "tool_results"}, 7e6)]
        a.update(inc("tool_priced_tokens_total", [
            ({"tool": "Bash", "server": "builtin", "part": "definition"}, 100e3),
            ({"tool": "Bash", "server": "builtin", "part": "result"}, 200e3),
            ({"tool": "Monitor", "server": "builtin", "part": "definition"}, 50e3),
            ({"tool": "_server_instructions", "server": "shop", "part": "instructions"}, 40e3),
            ({"tool": "mcp__shop__orders", "server": "shop", "part": "listing"}, 10e3),
            # Called before the window: its call is still in the conversation.
            ({"tool": "WebFetch", "server": "builtin", "part": "definition"}, 20e3),
            ({"tool": "WebFetch", "server": "builtin", "part": "call"}, 1e3),
            # Never called, but Claude Code needs it: never suggested.
            ({"tool": "Read", "server": "builtin", "part": "definition"}, 30e3),
            # The desktop app's own server: never suggested either.
            ({"tool": "mcp__ccd_session__list", "server": "ccd_session", "part": "definition"}, 60e3),
            ({"tool": "_server_instructions", "server": "ccd_session", "part": "instructions"}, 5e3)],
            ("tool", "server", "part")))
        a.update(inc("tool_uses_total", [({"tool": "Bash", "server": "builtin"}, 30.0)], ("tool", "server")))
        r = run(a)
        ctx = r["context"]
        self.assertEqual(ctx["spend_covered_usd"], 10.0)
        self.assertEqual(ctx["requests_seen_whole"], 1.0)
        self.assertEqual(ctx["avg_tokens_sent_with_every_request"], 30000)
        parts = {x["part"]: x["spend_usd"] for x in ctx["spend_by_part"]}
        self.assertEqual(parts, {"tool_results": 5.5, "output_claude_thinking": 3.0, "tool_definitions": 1.5})
        by = {x["change"]: x for x in r["levers"]}
        self.assertEqual(by["Start fresh between tasks"]["at_stake_usd"], 4.5)   # opus tool results past 200k
        self.assertEqual(by["Pick the model for subagents"]["at_stake_usd"], 1.0)
        self.assertEqual(by["Avoid cache re-writes"]["at_stake_usd"], 0.9)
        self.assertEqual(r["levers"][0]["change"], "Keep big tool output out of the conversation")
        # Tools at the window's average price: $10 / 1.4M priced tokens.
        # A server none of whose tools was called is one deniedMcpServers entry (a deny
        # rule would leave its instructions); a tool, one deny rule.
        self.assertEqual([(x["name"], x["always_on_usd"]) for x in r["unused_tools"]],
                         [("mcp__shop", round(50e3 * 10 / 1.4e6, 4)), ("Monitor", round(50e3 * 10 / 1.4e6, 4))])
        self.assertEqual([x["switch"] for x in r["unused_tools"]],
                         ['deniedMcpServers: [{"serverName": "<shop, as /mcp lists it>"}]', 'permissions.deny: "Monitor"'])
        self.assertIn("/plugin", cr.server_switch("plugin_kit_srv"))
        self.assertEqual(r["unused_tools"][0]["what"], "MCP server, 1 tool (orders), none called")
        bash = [x for x in r["tool_costs"] if x["tool"] == "Bash"][0]
        self.assertEqual((bash["uses"], bash["total_usd"], bash["called"]), (30, round(300e3 * 10 / 1.4e6, 4), True))
        webfetch = [x for x in r["tool_costs"] if x["tool"] == "WebFetch"][0]
        self.assertEqual((webfetch["uses"], webfetch["called"]), (0, True))
        self.assertEqual(r["servers"][0]["server"], "builtin")
        findings = " ".join(f["finding"] for f in r["flags"])
        self.assertIn("re-reading conversations past 100k tokens", findings)
        self.assertIn("1 MCP servers and 1 tools cost something and were never called (mcp__shop, Monitor)", findings)
        self.assertNotIn("covers only", findings)
        md = cr.to_markdown(r)
        self.assertIn("## levers", md)
        self.assertIn("## unused_tools", md)

    def test_requests_not_seen_whole_hold_back_deny_rules(self):
        a = collector()
        a.update(inc("cost_usd_total", [({"model": "opus"}, 10.0)], ("model",)))
        a.update(inc("priced_tokens_total", [
            ({"category": "mcp_tool_definitions", "model": "opus", "size": "under_50k", "source": "main"}, 1e6)],
            ("category", "model", "size", "source")))
        # One request seen in part: a tool it called could look never called.
        a.update(inc("context_requests_total", [({"coverage": "full"}, 99.0), ({"coverage": "partial"}, 1.0)], ("coverage",)))
        a.update(inc("tool_priced_tokens_total", [
            ({"tool": "mcp__shop__orders", "server": "shop", "part": "definition"}, 100e3)], ("tool", "server", "part")))
        r = run(a)
        self.assertEqual(r["unused_tools"], [])
        lever = {x["change"]: x for x in r["levers"]}["Remove tools and MCP servers never called"]
        self.assertEqual(lever["at_stake_usd"], 0)
        self.assertIn("1 requests were not seen whole", lever["why"])

    def test_cost_without_a_model_is_shared_over_every_part(self):
        a = collector()
        # Claude Code gave no per-model breakdown for part of the spend.
        a.update(inc("cost_usd_total", [({"model": "opus"}, 6.0), ({"model": "unknown"}, 4.0)], ("model",)))
        a.update(inc("priced_tokens_total", [
            ({"category": "tool_results", "model": "opus", "size": "under_50k", "source": "main"}, 1e6)],
            ("category", "model", "size", "source")))
        ctx = run(a)["context"]
        self.assertEqual(ctx["spend_covered_usd"], 10.0)
        self.assertEqual({x["part"]: x["spend_usd"] for x in ctx["spend_by_part"]}, {"tool_results": 10.0})
        self.assertEqual(ctx["cost_without_model_usd"], 4.0)

    def test_a_known_model_with_no_split_is_not_spread_over_the_others(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        # haiku's requests were not seen: its cost stays out of the split.
        a.update(inc("cost_usd_total", [({"model": "opus"}, 6.0), ({"model": "haiku"}, 4.0)], ("model",)))
        a.update(inc("priced_tokens_total", [
            ({"category": "tool_results", "model": "opus", "size": "under_50k", "source": "main"}, 1e6)],
            ("category", "model", "size", "source")))
        a.update(inc("tool_priced_tokens_total", [({"tool": "Bash", "server": "builtin", "part": "result"}, 1e6)],
                     ("tool", "server", "part")))
        r = run(a)
        self.assertEqual(r["context"]["spend_covered_usd"], 6.0)
        self.assertNotIn("cost_without_model_usd", r["context"])
        self.assertEqual(r["tool_costs"][0]["total_usd"], 6.0)

    def test_a_split_series_that_did_not_grow_is_no_evidence(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        a.update(inc("cost_usd_total", [({"model": "opus"}, 6.0), ({"model": "haiku"}, 4.0)], ("model",)))
        # haiku's series exists but did not grow in the window.
        a.update(inc("priced_tokens_total", [
            ({"category": "tool_results", "model": "opus", "size": "under_50k", "source": "main"}, 1e6),
            ({"category": "tool_results", "model": "haiku", "size": "under_50k", "source": "main"}, 0.0)],
            ("category", "model", "size", "source")))
        a.update(inc("tool_priced_tokens_total", [({"tool": "Bash", "server": "builtin", "part": "result"}, 1e6)],
                     ("tool", "server", "part")))
        r = run(a)
        self.assertEqual(r["context"]["spend_covered_usd"], 6.0)
        self.assertEqual(r["tool_costs"][0]["total_usd"], 6.0)

    def test_deny_rules_name_the_settings_claude_code_reads(self):
        saved = {k: os.environ.get(k) for k in ("CLAUDE_CONFIG_DIR", "BAROGRAPH_CLAUDE_DIR")}
        try:
            os.environ.pop("BAROGRAPH_CLAUDE_DIR", None)
            os.environ["CLAUDE_CONFIG_DIR"] = "/Users/x/claude-work"
            self.assertEqual(cr.settings_file(), "/Users/x/claude-work/settings.json")
            # barograph's own setting wins, as in scripts/common.sh.
            os.environ["BAROGRAPH_CLAUDE_DIR"] = "/Users/x/claude-barograph"
            self.assertEqual(cr.settings_file(), "/Users/x/claude-barograph/settings.json")
        finally:
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v

    def test_connectors_named_by_an_id_join_their_server(self):
        # The desktop app names claude.ai connectors by an id; the terminal, claude_ai_<Name>.
        drive, gmail, other = ("0d1e2f3a-0000-4000-8000-000000000001", "0d1e2f3a-0000-4000-8000-000000000002",
                               "0d1e2f3a-0000-4000-8000-000000000003")
        a = collector()
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        a.update(inc("cost_usd_total", [({"model": "opus"}, 10.0)], ("model",)))
        a.update(inc("priced_tokens_total", [
            ({"category": "mcp_tool_definitions", "model": "opus", "size": "under_50k", "source": "main"}, 1e6)],
            ("category", "model", "size", "source")))
        a.update(inc("tool_priced_tokens_total", [
            ({"tool": "mcp__claude_ai_Drive__search", "server": "claude_ai_Drive", "part": "definition"}, 10e3),
            ({"tool": "mcp__claude_ai_Drive__fetch", "server": "claude_ai_Drive", "part": "definition"}, 10e3),
            ({"tool": "mcp__%s__search" % drive, "server": drive, "part": "definition"}, 10e3),
            ({"tool": "mcp__%s__fetch" % drive, "server": drive, "part": "definition"}, 10e3),
            ({"tool": "mcp__claude_ai_Gmail__send", "server": "claude_ai_Gmail", "part": "definition"}, 5e3),
            ({"tool": "mcp__%s__send" % gmail, "server": gmail, "part": "definition"}, 5e3),
            # Matches no named server: shown, never suggested.
            ({"tool": "mcp__%s__update" % other, "server": other, "part": "definition"}, 30e3)],
            ("tool", "server", "part")))
        a.update(inc("tool_uses_total", [({"tool": "mcp__%s__search" % drive, "server": drive}, 1.0)], ("tool", "server")))
        r = run(a)
        # $10 / 1M priced tokens: 10k is $0.10.
        self.assertEqual([(x["name"], x["always_on_usd"]) for x in r["unused_tools"]],
                         [("mcp__claude_ai_Drive__fetch", 0.2), ("mcp__claude_ai_Gmail", 0.1)])
        self.assertEqual(r["unused_tools"][1]["switch"], 'deniedMcpServers: [{"serverName": "claude.ai Gmail"}]')
        self.assertEqual(r["unused_tools"][1]["what"], "MCP server, 1 tool (send), none called")
        servers = {x["server"]: x for x in r["servers"]}
        self.assertEqual(set(servers), {"claude_ai_Drive", "claude_ai_Gmail", other})
        self.assertEqual((servers["claude_ai_Drive"]["tools"], servers["claude_ai_Drive"]["uses"],
                          servers["claude_ai_Drive"]["called"]), (2, 1, True))
        self.assertFalse(servers[other]["called"])
        self.assertNotIn(drive, json.dumps(r))

    def test_the_source_reporting_now_wins_over_imported_history(self):
        a = collector("otlp")
        key = "tlast_over_time(%scollector_info[%s])" % (P, W)
        # Imported past sessions carry the session-file source, until the import ended.
        a[key] = [({"source": "sessions", "version": "2.1.0"}, time.time() - 7200)] + a[key]
        self.assertEqual(run(a)["collector"]["source"], "otlp")

    def test_a_split_that_covers_little_says_so(self):
        a = collector()
        a.update(inc("cost_usd_total", [({}, 10.0)]))
        a.update(inc("cost_usd_total", [({"model": "opus"}, 10.0)], ("model",)))
        a.update(inc("priced_tokens_total", [
            ({"category": "tool_results", "model": "opus", "size": "under_50k", "source": "main"}, 100e3)],
            ("category", "model", "size", "source")))
        a.update(inc("request_tokens_total", [({"model": "opus"}, 2e5)], ("model",)))
        a.update(inc("tokens_total", [({"model": "opus"}, 1e6)], ("model",)))
        r = run(a)
        self.assertEqual(r["context"]["tokens_split_share"], 0.2)
        self.assertTrue(any("covers only 20% of the tokens" in f["finding"] for f in r["flags"]))

    def test_no_request_makeup_says_why(self):
        r = run(collector())
        self.assertIn("session files", r["context"]["note"])
        self.assertNotIn("levers", r)
        cr.to_markdown(r)

    def test_main_rejects_out_of_range_windows(self):
        for argv in (["--hours", "0"], ["--top", "1000"]):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                sys.argv = ["claude_report.py"] + argv
                cr.main()


if __name__ == "__main__":
    unittest.main(verbosity=1)
