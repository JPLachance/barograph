#!/usr/bin/env python3
"""barograph Claude Code usage report: where the tokens and the money went, and
which habits or settings cost the most.

Read-only. Queries the VictoriaMetrics that barograph runs on 127.0.0.1 through
health_report's client (no proxy, port checked, password read from the netrc
file and never printed). Standard library only; Python 3.9+.

The numbers come from `barograph claude` (Claude Code's OpenTelemetry export or
its session files). Costs are Claude Code's own estimates, at list price unless
an organization set `modelPricing`: on a subscription they measure usage, not a
bill.

Usage: python3 -I claude_report.py [--hours 168] [--top 10] [--json]
"""
import argparse
import json
import os
import re
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True   # leave no __pycache__ in the skill folder
sys.path.insert(0, str(Path(__file__).resolve().parent))
from health_report import VM, locate  # noqa: E402

P = "barograph_claude_"
TOKENS, COST = P + "tokens_total", P + "cost_usd_total"
TYPES = ("input", "output", "cacheRead", "cacheCreation")
CONTEXT = ("input", "cacheRead", "cacheCreation")   # what the model reads on each request
NONE = ("none", "", "_other")
# What each request carried (from the session files, with either source).
PRICED, PRICED_KIND = P + "priced_tokens_total", P + "priced_tokens_by_kind_total"
TOOL_PRICED, TOOL_USES = P + "tool_priced_tokens_total", P + "tool_uses_total"
REQUEST_TOKENS = P + "request_tokens_total"
FIXED = ("system_prompt", "tool_definitions", "mcp_tool_definitions", "tool_skill_agent_lists", "memory_files", "reminders")
HISTORY = ("your_messages", "claude_replies", "claude_thinking", "claude_tool_calls", "tool_results", "images",
           "attached_files", "skills", "compaction_summary")
ALWAYS_ON = ("definition", "listing", "instructions")
INSTRUCTIONS = "_server_instructions"
# Tools Claude Code needs to work at all: never suggested for a deny rule.
CORE_TOOLS = ("Bash", "Read", "Edit", "MultiEdit", "Write", "Glob", "Grep", "ToolSearch")
# MCP servers the Claude desktop app runs for itself (sessions, sidebar, window):
# denying them could break the app, so they are never suggested.
APP_SERVER_PREFIX = "ccd_"
# The desktop app names claude.ai connectors by an id (mcp__<id>__<tool>) where the
# terminal names them claude_ai_<Name>. A server named by an id whose tools are
# exactly one named server's is that server; any other is never suggested for a
# deny rule (nobody could tell what it removes).
CONNECTOR_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


# What a cache read costs relative to an uncached input token (list prices,
# https://platform.claude.com/docs/en/about-claude/pricing, read 2026-12-22): a tenth,
# except on Opus and Sonnet 5.5 and later, and Fable and Mythos 5.1 and later. A
# version newer than this table is taken to keep its family's latest ratio.
# ContextTracker.cacheReadWeight is the same table.
MODEL_VERSION = re.compile(r"(?:^|[-.])(opus|sonnet|fable|mythos)-(\d{1,2})(?!\d)(?:[-.](\d{1,2})(?!\d))?")


def cache_read_weight(model):
    m = MODEL_VERSION.search(model or "")
    if not m:
        return 0.1
    version = (int(m.group(2)), int(m.group(3) or 0))
    if m.group(1) in ("opus", "sonnet"):
        return 0.05 if version >= (5, 5) else 0.1
    return 0.025 if version >= (5, 1) else 0.1


def suggestible(server):
    return not server.startswith(APP_SERVER_PREFIX) and not CONNECTOR_ID.fullmatch(server)


def fold_connector_ids(*series):
    """Each of `series` ({(tool, server, ...): value}) with servers named by an id
    renamed to the named server that offers exactly the same tools, when only one does."""
    def short(t, sv):
        prefix = "mcp__" + sv + "__"
        return t[len(prefix):] if t.startswith(prefix) else t
    offers = {}
    for s in series:
        for t, sv, *_ in s:
            if sv != "builtin" and t != INSTRUCTIONS:
                offers.setdefault(sv, set()).add(short(t, sv))
    alias = {}
    for sv, own in offers.items():
        if CONNECTOR_ID.fullmatch(sv):
            same = [n for n, other in offers.items() if other == own and not CONNECTOR_ID.fullmatch(n)]
            if len(same) == 1:
                alias[sv] = same[0]
    folded = []
    for s in series:
        out = {}
        for (t, sv, *rest), v in s.items():
            if sv in alias:
                t, sv = (t if t == INSTRUCTIONS else "mcp__%s__%s" % (alias[sv], short(t, sv))), alias[sv]
            key = (t, sv, *rest)
            out[key] = out.get(key, 0) + v
        folded.append(out)
    return folded


def num(v, nd=4):
    return None if v is None else round(v, nd)


def ratio(a, b):
    return a / b if a is not None and b else None


class Q:
    """Queries over one window. Every counter is read with increase() over the window."""

    def __init__(self, vm, hours):
        self.vm, self.W = vm, "%dh" % hours

    def inc(self, metric, by=(), where=""):
        sel = "%s{%s}" % (metric, where) if where else metric
        q = "sum%s (increase(%s[%s]))" % (" by (%s)" % ", ".join(by) if by else "", sel, self.W)
        rows = self.vm.vector(q)
        if not by:
            return rows[0][1] if rows else 0.0
        return {tuple(l.get(k, "") for k in by) if len(by) > 1 else l.get(by[0], ""): v for l, v in rows}

    def quantile(self, metric, q, by=(), where=""):
        sel = "%s_bucket{%s}" % (metric, where) if where else metric + "_bucket"
        grp = ", ".join(tuple(by) + ("le",))
        rows = self.vm.vector("histogram_quantile(%s, sum by (%s) (increase(%s[%s])))" % (q, grp, sel, self.W))
        if not by:
            return rows[0][1] if rows else None
        return {l.get(by[0], ""): v for l, v in rows}


def token_split(q, by, where=""):
    """{key: {type: tokens}} for one grouping label (or a tuple of labels)."""
    by = (by,) if isinstance(by, str) else tuple(by)
    out = {}
    for k, v in q.inc(TOKENS, by + ("type",), where).items():
        key = k[:-1] if len(by) > 1 else k[0]
        out.setdefault(key, {})[k[-1]] = v
    return out


def hit_rate(t):
    return ratio(t.get("cacheRead", 0), sum(t.get(x, 0) for x in CONTEXT))


def ranked(spend, total, top, extra=None, name="name"):
    rows = []
    for key, usd in sorted(spend.items(), key=lambda kv: -kv[1])[:top]:
        row = {name: key, "spend_usd": num(usd, 4), "share": num(ratio(usd, total), 3)}
        if extra:
            row.update(extra(key))
        rows.append(row)
    return rows


def build(hours, top):
    loc = locate()
    try:
        vm = VM(loc["port"], loc["var"] / "secrets/vm.netrc")
    except ValueError as e:
        return {"window_hours": hours, "error": "%s. Fix BAROGRAPH_VM_PORT, then run `barograph doctor`." % e}
    # health_report's client answers a failed query with no data; count failures so
    # that a timeout or an error never reads as zero usage.
    failures = []
    real_get = vm._get

    def counted_get(path, params):
        try:
            return real_get(path, params)
        except Exception as e:
            failures.append(type(e).__name__)
            raise
    vm._get = counted_get
    q = Q(vm, hours)
    rep = {"window_hours": hours, "generated": time.strftime("%Y-%m-%d %H:%M %Z")}

    # The label set reported last: an import writes the session-file source for
    # the past, ahead of whichever source records now.
    info = sorted(vm.vector("tlast_over_time(%scollector_info[%s])" % (P, q.W)), key=lambda x: -x[1])
    if not info:
        why = "the password file is missing or unreadable" if vm.auth is None else \
            "VictoriaMetrics did not answer (%s): run `barograph status`" % failures[0] if failures else \
            "Claude Code usage is off or recorded nothing in this window"
        rep["error"] = ("No Claude Code usage in barograph's VictoriaMetrics on 127.0.0.1:%s (%s). "
                        "Run `barograph claude status`; `barograph claude enable` turns it on." % (loc["port"], why))
        return rep
    # tlast_over_time: the time of the last report even when the agent stopped long ago.
    last = vm.scalar("max(tlast_over_time(%scollector_info[%s]))" % (P, q.W))
    first = vm.scalar("min(tfirst_over_time(%scollector_info[%s]))" % (P, q.W))
    rep["collector"] = {"source": info[0][0].get("source"), "version": info[0][0].get("version"),
                        "last_report_min_ago": num((time.time() - last) / 60, 1) if last else None,
                        # Less than the window when usage was turned on (or barograph installed) inside it.
                        "hours_covered": num(min(hours, (time.time() - first) / 3600), 1) if first else None}

    # --- Totals ---------------------------------------------------------------------
    tokens = {t: q.inc(TOKENS, ("type",)).get(t, 0.0) for t in TYPES}
    spend = q.inc(COST)
    requests = q.inc(P + "api_requests_total")
    prompts = q.inc(P + "prompts_total")
    context = sum(tokens[t] for t in CONTEXT)
    rep["totals"] = {
        "spend_usd": num(spend, 4),
        "tokens": {t: int(v) for t, v in tokens.items()},
        "cache_hit_rate": num(hit_rate(tokens), 3),        # cacheRead / everything the model read
        "cache_write_share": num(ratio(tokens["cacheCreation"], context), 3),
        "api_requests": int(requests),
        "prompts": int(prompts),
        "sessions_started": int(q.inc(P + "sessions_total")),
        "sessions_with_spend": len([v for v in q.inc(P + "session_cost_usd_total", ("session",)).values() if v > 0]),
        "spend_per_prompt_usd": num(ratio(spend, prompts), 4),
        "context_tokens_per_request": int(ratio(context, requests) or 0),
        "output_tokens_per_request": int(ratio(tokens["output"], requests) or 0),
    }

    # --- Models, sources, subagents, effort, speed -----------------------------------------
    by_model_tokens = token_split(q, "model")
    model_requests = q.inc(P + "api_requests_total", ("model",))
    model_spend = q.inc(COST, ("model",))

    def model_extra(m):
        t = by_model_tokens.get(m, {})
        mtok = sum(t.values()) / 1e6
        return {"tokens_total": int(sum(t.values())), "cache_hit_rate": num(hit_rate(t), 3),
                "usd_per_million_tokens": num(ratio(model_spend.get(m), mtok), 3),
                "context_tokens_per_request": int(ratio(sum(t.get(x, 0) for x in CONTEXT), model_requests.get(m)) or 0),
                "output_tokens_per_request": int(ratio(t.get("output", 0), model_requests.get(m)) or 0)}
    rep["by_model"] = ranked(model_spend, spend, top, model_extra, "model")
    # From session files, cost is known per model only, so the split by source
    # (main, subagent, ...) comes from tokens: token_share is the comparable figure.
    by_source_tokens = token_split(q, "source")
    all_tokens = sum(sum(t.values()) for t in by_source_tokens.values())
    source_spend = q.inc(COST, ("source",))
    rep["by_source"] = ranked({k: source_spend.get(k, 0.0) for k in set(source_spend) | set(by_source_tokens)},
                              spend, top, lambda k: {
        "tokens_total": int(sum(by_source_tokens.get(k, {}).values())),
        "token_share": num(ratio(sum(by_source_tokens.get(k, {}).values()), all_tokens), 3),
        "cache_hit_rate": num(hit_rate(by_source_tokens.get(k, {})), 3)}, "source")
    sub = q.inc(COST, ("agent", "model"), 'source="subagent"')
    rep["subagents"] = {
        "spend_usd": num(sum(sub.values()), 4),
        "share": num(ratio(sum(sub.values()), spend), 3),
        "token_share": num(ratio(sum(by_source_tokens.get("subagent", {}).values()), all_tokens), 3),
        "by_agent_and_model": [{"agent": a, "model": m, "spend_usd": num(v, 4)}
                               for (a, m), v in sorted(sub.items(), key=lambda kv: -kv[1])[:top]],
        "runs_by_agent": {a: int(v) for a, v in q.inc(P + "subagent_runs_total", ("agent",)).items()},
    }
    rep["by_effort"] = ranked(q.inc(COST, ("effort",)), spend, top, name="effort")
    rep["by_speed"] = ranked(q.inc(COST, ("speed",)), spend, top, name="speed")

    # --- Skills, MCP servers, plugins (cost of the requests they were active in) ---------
    for key, label in (("skills", "skill"), ("mcp_servers", "mcp_server"), ("mcp_tools", "mcp_tool"), ("plugins", "plugin")):
        rep[key] = ranked({k: v for k, v in q.inc(COST, (label,)).items() if k not in NONE}, spend, top, name=label)

    # --- Projects and sessions ------------------------------------------------------------
    sess_tok = {}
    for (s, p, t), v in q.inc(P + "session_tokens_total", ("session", "project", "type")).items():
        sess_tok.setdefault((s, p), {})[t] = sess_tok.get((s, p), {}).get(t, 0) + v
    sess_cost = q.inc(P + "session_cost_usd_total", ("session", "project"))
    # Requests without a session id count in the total only, so this is at most the total.
    rep["totals"]["spend_in_sessions_usd"] = num(sum(sess_cost.values()), 4)
    proj_tok, proj_cost, proj_sessions = {}, {}, {}
    for (s, p), t in sess_tok.items():
        acc = proj_tok.setdefault(p, {})
        for k, v in t.items():
            acc[k] = acc.get(k, 0) + v
    for (s, p), v in sess_cost.items():
        proj_cost[p] = proj_cost.get(p, 0) + v
        proj_sessions[p] = proj_sessions.get(p, 0) + (1 if v > 0 else 0)
    rep["projects"] = ranked(proj_cost, spend, top, lambda p: {
        "sessions": proj_sessions.get(p, 0), "tokens_total": int(sum(proj_tok.get(p, {}).values())),
        "cache_hit_rate": num(hit_rate(proj_tok.get(p, {})), 3)}, "project")
    rep["sessions"] = []
    for r in ranked(sess_cost, spend, top, lambda k: {"tokens_total": int(sum(sess_tok.get(k, {}).values())),
                                                      "cache_hit_rate": num(hit_rate(sess_tok.get(k, {})), 3)}):
        session, project = r.pop("name")
        rep["sessions"].append(dict(session=session, project=project, **r))

    # --- Tools: calls, failures, time, and how much they put into the context -------------
    calls = q.inc(P + "tool_calls_total", ("tool", "outcome"))
    per_tool = {}
    for (tool, outcome), v in calls.items():
        d = per_tool.setdefault(tool, {"calls": 0, "errors": 0})
        d["calls"] += v
        d["errors"] += v if outcome == "error" else 0
    rejected = q.inc(P + "tool_decisions_total", ("tool",), 'decision="reject"')
    for tool, v in rejected.items():
        per_tool.setdefault(tool, {"calls": 0, "errors": 0})
    result_b = q.inc(P + "tool_result_bytes_total", ("tool",))
    input_b = q.inc(P + "tool_input_bytes_total", ("tool",))
    p95 = q.quantile(P + "tool_seconds", 0.95, ("tool",))
    all_result = sum(result_b.values())
    rep["tools"] = []
    for tool, d in sorted(per_tool.items(), key=lambda kv: (-result_b.get(kv[0], 0), -rejected.get(kv[0], 0)))[:top]:
        rep["tools"].append({
            "tool": tool, "calls": int(d["calls"]), "error_rate": num(ratio(d["errors"], d["calls"]), 3),
            "rejected": int(rejected.get(tool, 0)),   # refused by a permission rule, mode or prompt
            "p95_s": num(p95.get(tool), 2), "result_kb": num(result_b.get(tool, 0) / 1024, 1),
            "result_share": num(ratio(result_b.get(tool, 0), all_result), 3),
            "result_kb_per_call": num(ratio(result_b.get(tool, 0) / 1024, d["calls"]), 1),
            "input_kb_per_call": num(ratio(input_b.get(tool, 0) / 1024, d["calls"]), 1)})

    # --- Compactions and API health --------------------------------------------------------
    comp = q.inc(P + "compactions_total", ("trigger",))
    comp_tok = q.inc(P + "compaction_tokens_total", ("trigger", "phase"))
    rep["compactions"] = {trig: {"count": int(n),
                                 "avg_tokens_before": int(ratio(comp_tok.get((trig, "before")), n) or 0),
                                 "avg_tokens_after": int(ratio(comp_tok.get((trig, "after")), n) or 0)}
                          for trig, n in comp.items() if n > 0}
    errors = q.inc(P + "api_errors_total", ("status",))
    rep["api"] = {
        "errors_by_status": {k: int(v) for k, v in errors.items() if v > 0},
        "error_rate": num(ratio(sum(errors.values()), requests + sum(errors.values())), 3),
        "refusals": int(q.inc(P + "api_refusals_total")),
        # Responses whose stream broke or that Claude Code stopped reading.
        "responses_cut_short": int(q.inc(P + "api_requests_total", where='outcome=~"failed|cancelled"')),
        "latency_p50_s": num(q.quantile(P + "api_request_seconds", 0.5), 2),
        "latency_p95_s": num(q.quantile(P + "api_request_seconds", 0.95), 2),
        "ttft_p50_s": num(q.quantile(P + "api_ttft_seconds", 0.5), 2),
    }

    # --- Hours: when the money went, and spend in hours without a prompt -----------------
    start = time.time() - (hours - 1) * 3600
    hourly_cost = {int(float(t)): float(v) for s in vm.matrix("sum(increase(%s[1h]))" % COST, start, "1h")
                   for t, v in s["values"]}
    hourly_prompts = {int(float(t)): float(v) for s in vm.matrix("sum(increase(%sprompts_total[1h]))" % P, start, "1h")
                      for t, v in s["values"]}
    idle = sum(v for t, v in hourly_cost.items() if hourly_prompts.get(t, 0) < 0.5)
    rep["hours"] = {
        "spend_in_hours_without_prompts_usd": num(idle, 4),
        "share_without_prompts": num(ratio(idle, sum(hourly_cost.values())), 3),
        "busiest": [{"hour_ending": time.strftime("%a %d %H:%M", time.localtime(t)), "spend_usd": num(v, 4),
                     "prompts": int(hourly_prompts.get(t, 0))}
                    for t, v in sorted(hourly_cost.items(), key=lambda kv: -kv[1])[:5] if v > 0],
    }
    # Names past barograph-usage's caps (2,000 series per metric, 200 new sessions a
    # day) are counted under "_other": the rankings above can't name them.
    rep["collector"]["samples_folded"] = int(q.inc(P + "series_folded_total"))
    rep.update(context_makeup(q, spend, top))
    if failures:
        rep["incomplete"] = ("%d of the report's queries failed (%s): numbers can be missing or too low. "
                             "Run it again; if it keeps failing, run `barograph status`."
                             % (len(failures), ", ".join(sorted(set(failures)))))
    rep["flags"] = flags(rep)
    return rep


def claude_dir_as_set():
    """Claude Code's folder as configured, in the same order as barograph's own scripts
    (scripts/common.sh), made absolute but not resolved: where .claude.json lives
    depends on it (claude_tune.claude_json_path)."""
    raw = os.environ.get("BAROGRAPH_CLAUDE_DIR") or os.environ.get("CLAUDE_CONFIG_DIR") or "~/.claude"
    return os.path.normpath(os.path.abspath(os.path.expanduser(raw)))


def claude_dir():
    """Claude Code's folder, resolved. It must be inside your home folder, as
    claude_settings.claude_folder requires for writing: barograph reads only your
    own Claude Code's files."""
    home = os.path.realpath(os.path.expanduser("~"))
    real = os.path.realpath(claude_dir_as_set())
    if not real.startswith(home + os.sep):
        raise ValueError("Claude Code's folder %s is not inside your home folder" % real)
    return real


def settings_file():
    """Claude Code's user settings, where permissions.deny goes."""
    base = os.environ.get("BAROGRAPH_CLAUDE_DIR") or os.environ.get("CLAUDE_CONFIG_DIR") or "~/.claude"
    return str(Path(base) / "settings.json")


def server_switch(server):
    """The setting that removes an unused MCP server, from the form its tool names
    carry. deniedMcpServers wants the name as configured: claude.ai connectors are
    "claude.ai <Name>" (claude_ai_<Name> in tool names, spaces made "_"); a plugin's
    server (plugin_<plugin>_<server>) is removed with its plugin; any other server's
    name is the one /mcp lists (tool names turn characters other than letters,
    digits, "_" and "-" into "_")."""
    if server.startswith("claude_ai_"):
        return 'deniedMcpServers: [{"serverName": "claude.ai %s"}]' % server[len("claude_ai_"):].replace("_", " ")
    if server.startswith("plugin_"):
        return "remove its plugin through /plugin, or turn the server off in /mcp"
    return 'deniedMcpServers: [{"serverName": "<%s, as /mcp lists it>"}]' % server


def repriced(q, priced):
    """priced ({(category, model, size, source): priced tokens}) with cache reads at
    each model's own price, and the factor for tool parts, which carry no model.
    barograph up to 0.2.0 recorded every cache read at a tenth of the input price.
    The weight a source's reads were recorded with is their priced tokens over their
    tokens, so each model's and source's total comes out right however it was recorded.
    In a window that holds both weights, the split of that total by category is
    approximate; so is the split by context size (reads by size are not recorded)."""
    tokens = q.inc(REQUEST_TOKENS, ("category", "model", "source"), 'kind="cache_read"')
    recorded = q.inc(PRICED_KIND, ("model", "source"), 'kind="cache_read"')
    read = {}
    for (c, m, s), v in tokens.items():
        read[(m, s)] = read.get((m, s), 0) + v
    whole = {}
    for (c, m, z, s), v in priced.items():
        whole[(c, m, s)] = whole.get((c, m, s), 0) + v
    factor = {}
    for ms in read:
        used = ratio(recorded.get(ms), read[ms])
        if used is None or not 0.02 <= used <= 0.12:   # not a weight barograph ever used
            continue
        delta = {k: v * (cache_read_weight(ms[0]) - used) for k, v in tokens.items() if k[1:] == ms and whole.get(k)}
        fixed = {k: max(0.0, whole[k] + d) for k, d in delta.items()}
        target = sum(whole[k] + d for k, d in delta.items())
        # A category can't go below zero: what that cut off comes out of the others, so the total holds.
        scale = ratio(target, sum(fixed.values())) if target > 0 else None
        if scale is not None:
            factor.update((k, v * scale / whole[k]) for k, v in fixed.items())
    out = {(c, m, z, s): v * factor.get((c, m, s), 1) for (c, m, z, s), v in priced.items()}

    def carried(d):
        return sum(v for (c, m, z, s), v in d.items() if not c.startswith("output_"))
    return out, ratio(carried(out), carried(priced)) or 1


def model_rates(q, priced=None):
    """Each model's dollars per priced token in the window (its cost over its priced
    tokens), the rate over every model, and cost recorded without a model. Cost
    without a model is shared over every priced token, so the parts still add up to
    the whole spend. claude_tune prices with the same rates."""
    if priced is None:
        priced, _ = repriced(q, q.inc(PRICED, ("category", "model", "size", "source")))
    model_cost = q.inc(COST, ("model",))
    model_priced = {}
    for (c, m, z, s), v in priced.items():
        if v > 0:   # a series that exists but did not grow in the window is no evidence
            model_priced[m] = model_priced.get(m, 0) + v
    # A known model with cost but no priced tokens (its requests were not seen) is
    # not shared: the split does not cover it, and tokens_split_share says so.
    unmatched = model_cost.get("unknown", 0) if "unknown" not in model_priced else 0
    extra = ratio(unmatched, sum(model_priced.values())) or 0
    rate = {m: (ratio(model_cost.get(m), v) or 0) + extra for m, v in model_priced.items()}
    overall = ratio(sum(v for m, v in model_cost.items() if m in model_priced) + unmatched,
                    sum(model_priced.values())) or 0
    return rate, overall, unmatched


def context_makeup(q, spend, top):
    """What requests carried and what each tool costs, in dollars of Claude Code's
    own estimate: priced tokens (uncached-input equivalents) times each model's
    dollars per priced token in the window."""
    priced = q.inc(PRICED, ("category", "model", "size", "source"))
    if not priced:
        return {"context": {"note": "No request makeup recorded in this window: it needs barograph 0.2 or later "
                                    "and Claude Code's session files (~/.claude/projects)."}}
    priced, tool_factor = repriced(q, priced)
    rate, overall, unmatched = model_rates(q, priced)

    def dollars(pred):
        return sum(v * rate.get(m, 0) for (c, m, z, s), v in priced.items() if pred(c, z, s))

    known = dollars(lambda c, z, s: True)
    cats = {}
    for (c, m, z, s), v in priced.items():
        cats[c] = cats.get(c, 0) + v * rate.get(m, 0)
    kinds = {}
    reads = q.inc(REQUEST_TOKENS, ("model",), 'kind="cache_read"')
    for (k, m), v in q.inc(PRICED_KIND, ("kind", "model")).items():
        if k == "cache_read" and m in reads:
            v = reads[m] * cache_read_weight(m)
        kinds[k] = kinds.get(k, 0) + v * rate.get(m, 0)
    sizes = {}
    for (c, m, z, s), v in priced.items():
        sizes[z] = sizes.get(z, 0) + v * rate.get(m, 0)
    reqs = q.inc(P + "context_requests_total", ("coverage",))
    n = sum(reqs.values())
    tok = q.inc(P + "request_tokens_total", ("category",), 'kind!="output"')
    within = (q.inc(P + "context_estimate_ratio_bucket", where='le="1.1"')
              - q.inc(P + "context_estimate_ratio_bucket", where='le="0.9"'))
    # Requests the split covers, against every token Claude Code reported: below
    # 1, the dollar figures scale what was seen up to the whole spend.
    seen = sum(q.inc(P + "request_tokens_total", ("model",)).values())
    reported = sum(q.inc(TOKENS, ("model",)).values())
    ctx = {
        "requests": int(n),
        "tokens_split_share": num(min(1.0, ratio(seen, reported) or 0), 3) if reported else None,
        "requests_seen_whole": num(ratio(reqs.get("full", 0), n), 3),
        "split_estimated_within_10pct": num(ratio(within, q.inc(P + "context_estimate_ratio_count")), 3),
        "avg_context_tokens": int(ratio(sum(tok.values()), n) or 0),
        "avg_tokens_sent_with_every_request": int(ratio(sum(v for c, v in tok.items() if c in FIXED), n) or 0),
        "spend_covered_usd": num(known, 4),     # the requests found in session files, at each model's rate
        "spend_by_part": ranked(cats, known, len(cats), name="part"),
        "spend_by_billing": ranked(kinds, known, len(kinds), name="kind"),
        "spend_by_context_size": ranked(sizes, known, len(sizes), name="size"),
    }

    # Tools and MCP servers: everything each one costs, next to its uses.
    parts = q.inc(TOOL_PRICED, ("tool", "server", "part"))
    uses = q.inc(TOOL_USES, ("tool", "server"))
    offered = q.inc(P + "tool_offered_total", ("tool", "server", "state"))
    parts, uses, offered = fold_connector_ids(parts, uses, offered)
    tools = {}
    for (t, sv, part), v in parts.items():
        d = tools.setdefault((t, sv), {"always_on": 0.0, "call": 0.0, "result": 0.0})
        d["always_on" if part in ALWAYS_ON else part if part in ("call", "result") else "result"] += v * tool_factor * overall
    for key in uses:
        tools.setdefault(key, {"always_on": 0.0, "call": 0.0, "result": 0.0})
    # Called: in the window, or earlier (its calls and results are still in the
    # conversations the window's requests carried).
    called = {key for key, d in tools.items() if uses.get(key, 0) > 0 or d["call"] > 0 or d["result"] > 0}
    server_called = {sv for (t, sv) in called}
    rows = []
    for (t, sv), d in tools.items():
        total = sum(d.values())
        u = int(uses.get((t, sv), 0))
        rows.append({"tool": "(server instructions)" if t == INSTRUCTIONS else t, "server": sv, "uses": u,
                     "called": (t, sv) in called if t != INSTRUCTIONS else sv in server_called,
                     "always_on_usd": num(d["always_on"], 4), "calls_usd": num(d["call"], 4),
                     "results_usd": num(d["result"], 4), "total_usd": num(total, 4),
                     "per_use_usd": num(ratio(total, u), 4),
                     "sent_loaded": int(offered.get((t, sv, "loaded"), 0)),
                     "sent_deferred": int(offered.get((t, sv, "deferred"), 0))})
    rows.sort(key=lambda r: -r["total_usd"])
    # What to switch off: an MCP server none of whose tools was called is one
    # deniedMcpServers entry, which removes its list entries and its instructions
    # (a permissions.deny rule mcp__<server> leaves the instructions in every
    # request: references/claude-tune.md); otherwise a deny rule per tool.
    unused = []
    for sv in sorted({sv for (t, sv) in tools if sv != "builtin" and sv not in server_called and suggestible(sv)}):
        always = sum(d["always_on"] for (t, s), d in tools.items() if s == sv)
        if always > 0:
            # A few of its tools, by cost, so a server named by an id can be recognised.
            own = sorted(((d["always_on"], t) for (t, s), d in tools.items() if s == sv and t != INSTRUCTIONS),
                         reverse=True)
            prefix = "mcp__" + sv + "__"
            examples = [t[len(prefix):] if t.startswith(prefix) else t for _, t in own[:3]]
            unused.append({"name": "mcp__" + sv,
                           "switch": server_switch(sv),
                           "what": "MCP server, %d tool%s%s, none called"
                                   % (len(own), "" if len(own) == 1 else "s",
                                      " (%s)" % ", ".join(examples) if examples else ""),
                           "always_on_usd": num(always, 4)})
    for (t, sv), d in tools.items():
        if (t == INSTRUCTIONS or (t, sv) in called or t in CORE_TOOLS or d["always_on"] <= 0
                or not suggestible(sv)):
            continue
        if sv == "builtin" or sv in server_called:
            unused.append({"name": t, "switch": 'permissions.deny: "%s"' % t,
                           "what": "built-in tool, never called" if sv == "builtin"
                           else "tool of MCP server %s, never called" % sv, "always_on_usd": num(d["always_on"], 4)})
    unused.sort(key=lambda x: -x["always_on_usd"])
    # A request not seen whole may have carried calls of a tool listed here as
    # never called: suggest nothing to deny unless every request was seen whole.
    partial = int(n - reqs.get("full", 0))
    if partial > 0:
        unused = []
    servers = {}
    for r in rows:
        d = servers.setdefault(r["server"], {"server": r["server"], "called": r["server"] in server_called,
                                             "tools": 0, "uses": 0, "always_on_usd": 0.0, "total_usd": 0.0})
        d["tools"] += 0 if r["tool"] == "(server instructions)" else 1
        d["uses"] += r["uses"]
        d["always_on_usd"] += r["always_on_usd"]
        d["total_usd"] += r["total_usd"]
    server_rows = sorted(({**d, "always_on_usd": num(d["always_on_usd"], 4), "total_usd": num(d["total_usd"], 4),
                           "share": num(ratio(d["total_usd"], known), 3)} for d in servers.values()),
                         key=lambda d: -d["total_usd"])

    # The levers, each with the dollars it acts on (an upper bound on the saving; they overlap).
    def lever(change, usd, why, how):
        return {"change": change, "at_stake_usd": num(usd, 4), "share": num(ratio(usd, known), 3), "why": why, "how": how}
    unused_usd = sum(x["always_on_usd"] for x in unused)
    unused_servers = sum(1 for x in unused if x["what"].startswith("MCP server"))
    top_results = sorted((r for r in rows if r["results_usd"] > 0), key=lambda r: -r["results_usd"])[:3]
    levers = [
        lever("Start fresh between tasks", dollars(lambda c, z, s: c in HISTORY and z in ("100k_200k", "over_200k")),
              "re-reading conversations past 100k tokens", "/clear when switching tasks; /compact <focus> when one task runs long"),
        lever("Remove tools and MCP servers never called", unused_usd,
              ("%d requests were not seen whole, so a tool they called could look unused: nothing to deny until "
               "every request in the window is seen whole" % partial) if partial else
              "%d MCP servers and %d tools cost something and were never called"
              % (unused_servers, len(unused) - unused_servers),
              'each entry\'s switch, in %s: a whole server in "deniedMcpServers" (a permissions.deny rule '
              "would leave its instructions in every request), single tools in \"permissions\": {\"deny\": [...]}; "
              "or disable the server in /mcp" % settings_file()),
        lever("Keep big tool output out of the conversation", cats.get("tool_results", 0),
              "tool results are re-read on every later request" + (
                  " (most: %s)" % ", ".join(r["tool"] for r in top_results) if top_results else ""),
              "Read with offset/limit, grep or head instead of cat, a subagent for exploration"),
        lever("Avoid cache re-writes", kinds.get("cache_rewrite", 0),
              "context the cache had held was written again at write prices",
              "breaks longer than the cache lifetime, or a model, tool or MCP server change mid-session, cause it"),
        lever("Think less on routine work", cats.get("output_claude_thinking", 0),
              "thinking is billed as output (5x input)", "/effort low or medium for simple tasks"),
        lever("Pick the model for subagents", dollars(lambda c, z, s: s == "subagent"),
              "subagent requests", "model: in .claude/agents/*.md, or CLAUDE_CODE_SUBAGENT_MODEL"),
        lever("Trim always-on instructions",
              sum(cats.get(c, 0) for c in ("memory_files", "reminders", "tool_skill_agent_lists", "skills")),
              "CLAUDE.md, skill and agent lists, MCP instructions, reminders",
              "shorten CLAUDE.md; remove skills, plugins and agents you don't use"),
    ]
    levers.sort(key=lambda x: -(x["at_stake_usd"] or 0))
    if unmatched > 0:
        ctx["cost_without_model_usd"] = num(unmatched, 4)   # shared over every model's priced tokens
    return {"context": ctx, "levers": levers, "tool_costs": rows[:top * 3], "unused_tools": unused[:top * 3],
            "servers": server_rows[:top]}


def flags(r):
    """Mechanical first pass with the evidence for each. The agent decides what matters
    and reads references/claude-usage.md for the levers; these are only pointers."""
    f = []

    def add(sev, topic, msg):
        f.append({"severity": sev, "topic": topic, "finding": msg})

    t, spend = r["totals"], r["totals"]["spend_usd"] or 0
    if r.get("incomplete"):
        add("high", "collector", r["incomplete"])
    if (t.get("spend_in_sessions_usd") or 0) > spend * 1.1 + 0.01:
        add("info", "collector", "Per-session spend adds to $%.2f but the total is $%.2f: trust the totals, "
            "not the per-session split, for this window" % (t["spend_in_sessions_usd"], spend))
    context = sum(t["tokens"].get(x, 0) for x in CONTEXT)
    col = r.get("collector", {})
    if (col.get("hours_covered") or r["window_hours"]) < r["window_hours"] * 0.9:
        add("info", "collector", "Usage was recorded for only the last %.0f h of the %g h window"
            % (col["hours_covered"], r["window_hours"]))
    if (col.get("last_report_min_ago") or 0) > 10:
        add("high", "collector", "barograph-usage last reported %.0f min ago: run `barograph claude status`" % col["last_report_min_ago"])
    hit = t.get("cache_hit_rate")
    if context > 1e6 and hit is not None and hit < 0.85:
        add("high", "cache", "Only %.0f%% of the context the model read came from the prompt cache"
            % (t["cache_hit_rate"] * 100))
    if context > 1e6 and (t.get("cache_write_share") or 0) > 0.15:
        add("medium", "cache", "%.0f%% of what the model read was written to the cache: frequent cache rebuilds"
            % (t["cache_write_share"] * 100))
    if t.get("context_tokens_per_request", 0) > 150000:
        add("medium", "context", "Average request carries %dk tokens of context" % (t["context_tokens_per_request"] / 1000))
    sa = r["subagents"]
    if col.get("source") == "sessions":
        if spend > 1 and (sa.get("token_share") or 0) > 0.2:
            add("medium", "subagents", "Subagents used %.0f%% of all tokens" % (sa["token_share"] * 100))
    elif spend > 1 and (sa.get("share") or 0) > 0.2:
        pricey = [x for x in sa["by_agent_and_model"] if any(k in x["model"] for k in ("opus", "fable"))]
        detail = (", %s of it on %s" % ("$%.2f" % sum(x["spend_usd"] for x in pricey), pricey[0]["model"])) if pricey else ""
        add("medium", "subagents", "Subagents spent $%.2f (%.0f%%)%s" % (sa["spend_usd"], sa["share"] * 100, detail))
    high_effort = sum(x["share"] or 0 for x in r["by_effort"] if x["effort"] in ("max", "xhigh"))
    if spend > 1 and high_effort > 0.5:
        add("low", "effort", "%.0f%% of spend ran at xhigh or max effort" % (high_effort * 100))
    fast = sum(x["share"] or 0 for x in r["by_speed"] if x["speed"] == "fast")
    if spend > 1 and fast > 0.1:
        add("low", "fast mode", "%.0f%% of spend used fast mode" % (fast * 100))
    for m in r["mcp_servers"]:
        if (m["share"] or 0) > 0.1:
            add("medium", "mcp", "Requests that consumed %s's tool results cost %.0f%% of spend" % (m["mcp_server"], m["share"] * 100))
    for x in r["tools"]:
        if x["calls"] >= 10 and ((x["result_kb_per_call"] or 0) > 20 or (x["result_share"] or 0) > 0.4):
            add("medium", "tool output", "%s returned %.0f KB per call on average (%.0f%% of all tool output that entered the context)"
                % (x["tool"], x["result_kb_per_call"] or 0, (x["result_share"] or 0) * 100))
        if x["calls"] >= 10 and (x["error_rate"] or 0) > 0.25:
            add("low", "tool errors", "%s failed %.0f%% of %d calls" % (x["tool"], x["error_rate"] * 100, x["calls"]))
        if x["rejected"] >= 10:
            add("low", "tool errors", "%s was refused %d times by a permission rule, mode or prompt" % (x["tool"], x["rejected"]))
    auto = r["compactions"].get("auto", {}).get("count", 0)
    if auto >= 3:
        add("medium", "context", "%d automatic compactions: sessions run into the context limit" % auto)
    if spend > 1 and r["sessions"] and (r["sessions"][0]["share"] or 0) > 0.4:
        s = r["sessions"][0]
        add("medium", "sessions", "One session (%s in %s) cost %.0f%% of spend" % (s["session"], s["project"], s["share"] * 100))
    h = r["hours"]
    if spend > 1 and (h.get("share_without_prompts") or 0) > 0.15:
        # Hours are whole clock hours, so a prompt late in an hour hides that hour's background spend.
        add("medium", "background", "$%.2f (%.0f%%) was spent in hours without a single prompt"
            % (h["spend_in_hours_without_prompts_usd"], h["share_without_prompts"] * 100))
    if (r["api"].get("error_rate") or 0) > 0.05:
        add("low", "api", "%.0f%% of API requests failed after retries" % (r["api"]["error_rate"] * 100))
    ctx, known = r.get("context", {}), r.get("context", {}).get("spend_covered_usd") or 0
    if known > 0.5:
        by = {x["change"]: x for x in r["levers"]}
        fresh = by["Start fresh between tasks"]
        if (fresh["share"] or 0) > 0.25:
            add("high", "context", "$%.2f (%.0f%%) went to re-reading conversations past 100k tokens: start fresh between tasks"
                % (fresh["at_stake_usd"], fresh["share"] * 100))
        unused = by["Remove tools and MCP servers never called"]
        if (unused["share"] or 0) > 0.01:
            names = ", ".join(x["name"] for x in r["unused_tools"][:6])
            add("medium", "tools", "$%.2f (%.1f%%) paid for tools and MCP servers never called: %s (%s). "
                "Switch them off: deniedMcpServers for a whole server, permissions.deny for a tool"
                % (unused["at_stake_usd"], unused["share"] * 100, unused["why"], names))
        rewrite = by["Avoid cache re-writes"]
        if (rewrite["share"] or 0) > 0.08:
            add("medium", "cache", "$%.2f (%.0f%%) re-wrote context the cache had held (breaks past its lifetime, or a model or tool change)"
                % (rewrite["at_stake_usd"], rewrite["share"] * 100))
        results = by["Keep big tool output out of the conversation"]
        if (results["share"] or 0) > 0.25:
            add("medium", "tool output", "Tool results re-read later were %.0f%% of spend (%s)" % (results["share"] * 100, results["why"]))
        if ctx.get("avg_tokens_sent_with_every_request", 0) > 25000:
            add("low", "context", "Every request starts with %dk tokens of system prompt, tools, lists and memory before any conversation"
                % (ctx["avg_tokens_sent_with_every_request"] / 1000))
        if ctx.get("tokens_split_share") is not None and ctx["tokens_split_share"] < 0.8:
            add("medium", "collector", "The split covers only %.0f%% of the tokens Claude Code reported: dollar figures by part, "
                "lever and tool scale what was seen up to the whole spend" % (ctx["tokens_split_share"] * 100))
        if (ctx.get("requests_seen_whole") or 1) < 0.7:
            add("info", "collector", "Only %.0f%% of requests were seen whole in the session files: the rest count as not_in_session_files"
                % (ctx["requests_seen_whole"] * 100))
    if col.get("samples_folded"):
        add("info", "collector", "Some names went past barograph-usage's series caps and are counted under _other")
    if col.get("source") == "sessions":
        add("info", "collector", "Read from session files: cost is split by model and session only (use token_share for "
            "sources), and there is no skill, plugin or MCP attribution, API latency or tool input size")
    return f


def fmt(v):
    if isinstance(v, float):
        if abs(v) >= 1000:
            return "{:,.0f}".format(v)
        return ("%.2f" % v).rstrip("0").rstrip(".") if abs(v) >= 1 else "%.3g" % v
    if isinstance(v, int) and abs(v) >= 10000:
        return "{:,}".format(v)
    return str(v)


def table(rows):
    if not rows:
        return ["- none"]
    keys = list(rows[0])
    out = ["| " + " | ".join(keys) + " |", "|" + "---|" * len(keys)]
    out += ["| " + " | ".join(fmt(r.get(k)) for k in keys) + " |" for r in rows]
    return out


def to_markdown(r):
    if "error" in r:
        return "# barograph Claude Code usage\n\n**Error:** %s\n" % r["error"]
    out = ["# barograph Claude Code usage: last %g h (generated %s)" % (r["window_hours"], r["generated"]), ""]
    if r.get("incomplete"):
        out += ["**Incomplete:** " + r["incomplete"], ""]
    out += ["Costs are Claude Code's estimates (list price unless an organization set modelPricing).", "", "## flags (mechanical first pass)"]
    out += ["- [%s] %s: %s" % (x["severity"], x["topic"], x["finding"]) for x in r["flags"]] or ["- none"]
    if r.get("levers"):
        out += ["", "## levers (dollars each change acts on; upper bounds, they overlap)"] + table(r["levers"])
    out += ["", "## collector"] + ["- %s: %s" % (k, fmt(v)) for k, v in r["collector"].items()]
    out += ["", "## totals"] + ["- %s: %s" % (k, ", ".join("%s=%s" % (a, fmt(b)) for a, b in v.items())
                                              if isinstance(v, dict) else fmt(v)) for k, v in r["totals"].items()]
    for key in ("by_model", "by_source", "by_effort", "by_speed", "skills", "mcp_servers", "mcp_tools", "plugins",
                "projects", "sessions", "tools"):
        out += ["", "## " + key] + table(r[key])
    sa = r["subagents"]
    out += ["", "## subagents", "- spend_usd: %s (share %s)" % (fmt(sa["spend_usd"]), fmt(sa["share"])),
            "- runs_by_agent: %s" % (", ".join("%s=%s" % kv for kv in sa["runs_by_agent"].items()) or "none")]
    out += table(sa["by_agent_and_model"])
    out += ["", "## compactions"] + (["- %s: %s" % (k, ", ".join("%s=%s" % (a, fmt(b)) for a, b in v.items()))
                                       for k, v in r["compactions"].items()] or ["- none"])
    out += ["", "## api"] + ["- %s: %s" % (k, fmt(v)) for k, v in r["api"].items()]
    ctx = r.get("context", {})
    out += ["", "## context (what requests carried)"] + ["- %s: %s" % (k, fmt(v)) for k, v in ctx.items() if not isinstance(v, list)]
    for key in ("spend_by_part", "spend_by_billing", "spend_by_context_size"):
        if ctx.get(key):
            out += ["", "### " + key] + table(ctx[key])
    for key in ("servers", "tool_costs", "unused_tools"):
        if key in r:
            out += ["", "## " + key] + table(r[key])
    h = r["hours"]
    out += ["", "## hours", "- spend in hours without prompts: $%s (share %s)" % (
        fmt(h["spend_in_hours_without_prompts_usd"]), fmt(h["share_without_prompts"]))] + table(h["busiest"])
    return "\n".join(out)


def main():
    p = argparse.ArgumentParser(description="Where Claude Code's tokens and money went, from barograph's metrics (read-only).")
    p.add_argument("--hours", type=int, default=168, help="window to analyse, in hours (default 168, a week)")
    p.add_argument("--top", type=int, default=10, help="rows per ranking (default 10)")
    p.add_argument("--json", action="store_true", help="print JSON instead of Markdown")
    a = p.parse_args()
    if not 1 <= a.hours <= 24 * 400:
        p.error("--hours must be between 1 and 9600")
    if not 1 <= a.top <= 100:
        p.error("--top must be between 1 and 100")
    rep = build(a.hours, a.top)
    print(json.dumps(rep, indent=1, default=str) if a.json else to_markdown(rep))
    return 1 if "error" in rep else 0


if __name__ == "__main__":
    sys.exit(main())
