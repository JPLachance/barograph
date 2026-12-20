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

    info = vm.vector("last_over_time(%scollector_info[%s])" % (P, q.W))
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
    if failures:
        rep["incomplete"] = ("%d of the report's queries failed (%s): numbers can be missing or too low. "
                             "Run it again; if it keeps failing, run `barograph status`."
                             % (len(failures), ", ".join(sorted(set(failures)))))
    rep["flags"] = flags(rep)
    return rep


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
