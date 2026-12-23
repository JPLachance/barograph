#!/usr/bin/env python3
"""The facts behind a better Claude Code setup, on one page (read-only).

Runs barograph-health's two reports (claude_report: what was recorded; claude_tune:
the session files), reads the few settings that matter, and sorts every possible
change by what backs it: ready (measured on this Mac), to test (published
results say it may pay; an experiment decides), habits, ruled out, and not
enough data. The thresholds are here, so the same data always gives the same
advice. Prints names and numbers only: no text, commands, paths or session ids.

Usage: python3 -I optimize.py [--days 30] [--json]
"""
import argparse
import json
import os
import re
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True   # leave no __pycache__ in the skill folder
HEALTH = Path(__file__).resolve().parents[2] / "barograph-health" / "scripts"
sys.path.insert(0, str(HEALTH))
try:
    import claude_report as cr  # noqa: E402
    import claude_tune as ct  # noqa: E402
except ImportError:
    sys.exit("This skill needs barograph-health beside it: link both from barograph's skills folder "
             "(barograph claude enable does it).")

WORTH_SHARE, WORTH_USD = 0.01, 1.0   # a change below 1% of the spend, or $1 per 30 days, is not worth a decision
MODELED_SHARE = 0.05                 # a modeled saving must clear 5%: the models leave things out
KEPT_DAYS = 30                       # Claude Code deletes session files after 30 days by default
ARM = 10                             # sessions per arm before an experiment says anything (claude_tune)
LOWER = {"xhigh": "high", "high": "medium", "medium": "low"}   # an experiment can't set max: lowered by hand
SETTINGS = ("model", "effortLevel", "promptCacheTtl", "subagentPromptCacheTtl", "autoCompactWindow",
            "disableClaudeAiConnectors")
ENV = ("ANTHROPIC_MODEL", "FORCE_PROMPT_CACHING_5M", "CLAUDE_CODE_PROMPT_CACHE_TTL",
       "CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL", "CLAUDE_CODE_EFFORT_LEVEL", "CLAUDE_CODE_SUBAGENT_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL_FORCE",
       "CLAUDE_CODE_AUTO_COMPACT_WINDOW", "ENABLE_TOOL_SEARCH", "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS")
PLAIN = re.compile(r"[A-Za-z0-9._:\[\]-]{1,64}")


def plain(v):
    """A setting's value if it is a flag, a number or a short name; never free text."""
    if isinstance(v, (bool, int)):
        return v
    return v if isinstance(v, str) and PLAIN.fullmatch(v) else "(set)"


def current_settings(claude_dir):
    """The settings this report is about, from your user settings. Other keys are not
    looked at, and env values only by the names in ENV."""
    data = ct.read_json(os.path.join(claude_dir, "settings.json")) or {}
    env = dict((k, v) for k, v in data["env"].items() if v != "") if isinstance(data.get("env"), dict) else {}
    out = dict((k, plain(data[k])) for k in SETTINGS if k in data)
    out.update(("env." + k, plain(env[k])) for k in ENV if k in env)
    per_model = data.get("modelSettings") if isinstance(data.get("modelSettings"), dict) else {}
    for m, s in sorted(per_model.items()):   # all of them: the advice looks up the model in use
        for k in ("effortLevel", "autoCompactWindow"):
            if isinstance(s, dict) and k in s:
                out["%s(%s)" % (k, plain(m))] = plain(s[k])
    out["statusLine"] = "statusLine" in data
    return out


def session_env(settings):
    """The listed variables around this script that user settings don't explain. They may
    come from the shell or from the project this session started in, so they are shown, not judged."""
    return dict((k, plain(os.environ[k])) for k in ENV if os.environ.get(k) and settings.get("env." + k) != plain(os.environ[k]))


def usd(v):
    return "$%.2f" % v if v < 100 else "$%.0f" % v


def pct(a, b):
    return "%.0f%%" % (100.0 * a / b) if b else "?"


def on(v):
    return str(v).lower() in ("1", "true", "yes", "on")


def unusable(cwd, folder=None):
    """Why advice for this project can't be used, or None: tune's own checks
    (claude_tune_apply.project_file) would refuse it, or its folder won't last."""
    if not cwd or not os.path.isdir(cwd):
        return "its folder no longer exists"
    real = os.path.realpath(cwd)
    if real.startswith(("/private/tmp/", "/private/var/folders/", "/tmp/")):
        return "a temporary folder"
    if not real.startswith(os.path.realpath(os.path.expanduser("~")) + os.sep):
        return "outside your home folder, where barograph writes no setting"
    if folder is not None and ct.folder_name(cwd) != folder:
        return "its session files name another folder"
    return None


def overridden(settings, *names):
    """Why a change would do nothing, or None: Claude Code takes these variables before its settings and commands."""
    for n in names:
        v = settings.get("env." + n)
        if v is not None and str(v).lower() not in ("0", "false", "no", "off"):
            return "env.%s=%s in user settings overrides it: change or remove it first" % (n, v)
    return None


def effort_blocked(p, level, settings, experiments):
    """(why, decided) when an effort experiment one level lower can't run in this
    project, or its own sessions already decided it; else None."""
    blocked = overridden(settings, "CLAUDE_CODE_EFFORT_LEVEL")
    if blocked:
        return blocked, False
    done = [x for x in experiments if not x.get("open") and x["project"] == p["project"] and x["key"] == "effortLevel"
            and x["b"] == LOWER[level]]
    if done:   # never pushed twice; the verdict fades as its sessions leave the window
        x = done[-1]
        return "already tested from %s (%s%s): start it again only if that was cut short" % (
            x.get("started", "?"), x["id"], ", " + x["verdict"] if x.get("keep") else ""), True
    files = ct.project_files(p["cwd"])
    if isinstance(files[0], dict) and "effortLevel" in files[0]:
        return "effortLevel is already set in its .claude/settings.local.json", False
    blocked = ct.experiment_overridden("effortLevel", files)
    if blocked:
        return blocked, False
    return None


def sort_out(tune, report, settings):
    """{ready, test, habits, ruled_out, waiting}: each entry {change, why, do, undo?}."""
    ready, test, habits, ruled, waiting = [], [], [], [], []
    # Per 30 days over the whole window: a project seen for one day says little about its month.
    per30 = 30.0 / max(tune["coverage"]["days_of_session_files"], 1.0)
    window = sum(p["spend"] for p in tune["projects"])
    money = tune["unit"] == "usd"
    span = "" if tune.get("window_days", 30) == 30 else " --days=%d" % tune["window_days"]   # the same report, rebuilt
    worth = max(WORTH_USD if money else 0.0, WORTH_SHARE * window * per30)
    levers = dict((x["change"], x) for x in report.get("levers") or [])
    covered = (report.get("context") or {}).get("spend_covered_usd") or 0

    live = []
    for p in tune["projects"]:
        gone = unusable(p.get("cwd"), p.get("folder")) or (p["not_enough_data"] if p.get("ambiguous") else None)
        if gone:
            if p.get("saving_per_30_days") or p["spend"] * per30 > worth:
                ruled.append({"change": "Anything for %s" % p["project"], "why": gone})
            continue
        live.append(p)

    # --- Exact: what rode along unused in every request ---
    # (tune leaves out what the settings already switch off.)
    def pending(items):
        return [x for x in items or [] if x.get("applies")]
    everywhere = pending((tune.get("everywhere") or {}).get("items"))
    saved = sum(x["per_30_days"] for x in everywhere)
    if money and everywhere and saved >= worth:
        ready.append({"change": "Switch off everywhere: " + ", ".join(x["item"] for x in everywhere[:8])
                                + (" and %d more" % (len(everywhere) - 8) if len(everywhere) > 8 else ""),
                      "evidence": "exact", "usd_per_30_days": saved, "why": "used in no project in 30 days, sent with every request",
                      "do": "barograph claude tune apply --everywhere%s (with every project's own switches; no session may be running)" % span, "undo": "barograph claude tune revert ID"})
    elif money and everywhere:
        ruled.append({"change": "Switching tools off everywhere", "why": "worth %s per 30 days" % usd(saved)})
    for p in live:
        saved = min(sum(x["per_30_days"] for x in pending(p.get("items"))), p.get("saving_per_30_days", 0))
        if p.get("not_enough_data"):
            if p["spend"] * per30 > worth:
                waiting.append({"change": "What to switch off in %s" % p["project"], "why": p["not_enough_data"]})
        elif money and saved >= worth:
            ready.append({"change": "Switch off what %s never uses" % p["project"], "evidence": "exact",
                          "usd_per_30_days": saved,
                          "why": "unused in %d sessions over %.0f days, sent with every request" % (p["sessions"], p["days"]),
                          "do": "barograph claude tune apply --project=%s%s" % (p["project"], span),
                          "undo": "barograph claude tune revert ID"})
        elif money:
            ruled.append({"change": "Switching tools off in %s" % p["project"],
                          "why": "what is left is worth %s per 30 days" % usd(saved)})

    # --- Replayed: the cache lifetime and the auto-compact window ---
    for key, name, setting, env in (
            ("cache_lifetime", "main conversations", "promptCacheTtl", "CLAUDE_CODE_PROMPT_CACHE_TTL"),
            ("cache_lifetime_subagents", "subagents", "subagentPromptCacheTtl", "CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL")):
        k = tune.get(key)
        if not money or not k or not k.get("paid"):
            continue
        best = min(("5m", "1h"), key=lambda t: k[t])
        saved = k["paid"] - k[best]
        pays = saved >= MODELED_SHARE * k["paid"] and saved >= WORTH_USD
        blocked = overridden(settings, "FORCE_PROMPT_CACHING_5M", env)
        if pays and blocked:
            waiting.append({"change": "Use the %s cache for %s" % (best, name), "why": blocked})
        elif pays and settings.get(setting) != best:
            ready.append({"change": "Use the %s cache for %s" % (best, name), "evidence": "replayed",
                          "usd_in_window": saved, "why": "replaying your pauses: paid %s, %s with %s" % (
                              usd(k["paid"]), usd(k[best]), best),
                          "do": '"%s": "%s" in user settings' % (setting, best),
                          "undo": 'set it back to "%s"' % settings[setting] if setting in settings else "remove the key"})
        else:
            ruled.append({"change": "Another cache lifetime for %s" % name,
                          "why": "paid %s; %s with 5m, %s with 1h" % (usd(k["paid"]), usd(k["5m"]), usd(k["1h"]))})
    c = tune.get("compaction")
    if money and c:
        saved = c.get("saving_per_30_days") or 0
        # The window in effect depends on the model, the settings and the session, and
        # /autocompact shows it: nothing here guesses it, or what to go back to.
        blocked = overridden(settings, "CLAUDE_CODE_AUTO_COMPACT_WINDOW")
        if saved < MODELED_SHARE * c["paid_per_30_days"] or saved < WORTH_USD:
            ruled.append({"change": "A smaller auto-compact window",
                          "why": "no window saves %.0f%% in the replay" % (100 * MODELED_SHARE)})
        elif blocked:
            waiting.append({"change": "Compact at %dK" % (c["best"] // 1000), "why": blocked})
        else:
            test.append({"change": "Compact at %dK" % (c["best"] // 1000), "evidence": "modeled",
                         "why": "%s less per 30 days over all models, before re-reading what a summary drops" % usd(saved),
                         "do": "/autocompact shows the window now: note it. If it is larger, /autocompact %dk, for each model "
                               "you use in long sessions; after a week, this report again" % (c["best"] // 1000),
                         "undo": "/autocompact with the window you noted, or /autocompact auto"})

    # --- To test: effort, the one lever with published gains that only your work can confirm ---
    running = [x for x in tune.get("experiments") or [] if x.get("open")]
    thinking = (levers.get("Think less on routine work") or {}).get("at_stake_usd") or 0
    for p in live:
        level = (p.get("ran_with") or {}).get("effortLevel")
        rate = p["sessions"] / max(p["days"], 1.0)
        if running or p["spend"] * per30 < worth:
            continue
        blocked = overridden(settings, "CLAUDE_CODE_EFFORT_LEVEL")
        if level == "max" and blocked:
            waiting.append({"change": "Effort high instead of max in %s" % p["project"], "why": blocked})
            continue
        if level == "max":
            test.append({"change": "Effort high instead of max in %s" % p["project"], "evidence": "published",
                         "why": "%s of the spend went to this project; barograph's experiments can't set max" % pct(p["spend"], window),
                         "do": "/effort high there, and max only for what fails", "undo": "/effort max"})
            break
        if level not in LOWER:
            continue
        blocked = effort_blocked(p, level, settings, tune.get("experiments") or [])
        if blocked:
            (ruled if blocked[1] else waiting).append(
                {"change": "Effort %s instead of %s in %s" % (LOWER[level], level, p["project"]), "why": blocked[0]})
            continue
        days = 2 * ARM / rate if rate else 999
        pace = "" if p["days"] >= 7 else ", a pace seen for only %.1f days" % p["days"]
        row = {"change": "Effort %s instead of %s in %s" % (LOWER[level], level, p["project"]), "evidence": "experiment",
               "why": "%s%s of the spend went to this project; about %.0f days to %d sessions%s" % (
                   "%s of recorded spend is thinking output; " % pct(thinking, covered) if thinking and covered else "",
                   pct(p["spend"], window), days, 2 * ARM, pace),
               "do": "barograph claude tune experiment start --project=%s effortLevel=%s%s" % (p["project"], LOWER[level], span),
               "undo": "barograph claude tune experiment stop ID"}
        most = min(tune.get("window_days", 30), KEPT_DAYS)
        if days > most:
            waiting.append({"change": row["change"], "why": "about %.0f days to %d sessions at this pace, and only the last %d days count"
                            % (days, 2 * ARM, most)})
        else:
            test.append(row)
            break   # one experiment at a time: two would blur each other

    # --- Subagents: whose model, and what they cost ---
    sub = report.get("subagents") or {}
    big = [x for x in sub.get("by_agent_and_model") or [] if re.search("opus|fable", x["model"])]
    big_usd = sum(x["spend_usd"] or 0 for x in big)
    blocked = overridden(settings, "CLAUDE_CODE_SUBAGENT_MODEL_FORCE")
    if big_usd >= WORTH_SHARE * covered and big_usd >= WORTH_USD and blocked:
        waiting.append({"change": "A cheaper model for some subagents", "why": blocked})
    elif big_usd >= WORTH_SHARE * covered and big_usd >= WORTH_USD:
        test.append({"change": "A cheaper model for some subagents", "evidence": "published",
                     "why": "%s on Opus or Fable subagents (%s)" % (usd(big_usd), ", ".join(
                         sorted(set("unnamed" if x["agent"] == "none" else x["agent"] for x in big)))),
                     "do": "per agent, never for reviews: references/playbook.md, Subagents"})

    elif not sub.get("by_agent_and_model") and (sub.get("token_share") or 0) >= 0.05:
        waiting.append({"change": "Which model subagents should use",
                        "why": "they used %s of all tokens, but session files don't say which agent or model spent it" % pct(sub["token_share"], 1)})

    # --- Habits: dollars a habit acts on, not a saving ---
    def habit(lever, change, do, floor=0.1):
        x = levers.get(lever)
        if x and (x["share"] or 0) >= floor:
            habits.append({"change": change, "acts_on_usd": x["at_stake_usd"], "share": x["share"], "why": x["why"], "do": do})
    habit("Start fresh between tasks", "Start fresh between tasks", "/clear between tasks; /compact FOCUS inside a long one"
          + ("" if settings["statusLine"] else "; barograph claude statusline shows when"))
    habit("Keep big tool output out of the conversation", "Keep big tool output out of the conversation",
          "references/playbook.md, Tool output")
    habit("Trim always-on instructions", "Trim always-on instructions", "references/playbook.md, Instructions")
    habit("Avoid cache re-writes", "Avoid cache re-writes",
          "pick the model and effort at the start; /clear before a pause of over an hour", 0.05)
    habits.sort(key=lambda x: -x["acts_on_usd"])
    betas_off = on(settings.get("env.CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS"))
    if betas_off or str(settings.get("env.ENABLE_TOOL_SEARCH")).lower() == "false":
        key = "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS" if betas_off else "ENABLE_TOOL_SEARCH"
        ready.append({"change": "Turn tool search back on", "evidence": "published",
                      "why": "%s turns it off, so every MCP tool's definition is sent with every request" % key,
                      "do": "remove env.%s from user settings" % key + (
                          ", unless a gateway you use rejects beta headers: ask first" if betas_off else ""), "undo": "put it back"})
    ready.sort(key=lambda x: -(x.get("usd_per_30_days") or x.get("usd_in_window") or 1e9))
    return {"ready": ready, "test": test, "habits": habits, "ruled_out": ruled, "waiting": waiting}


def build(days):
    claude_dir = cr.claude_dir()
    tune = ct.build(days, state=ct.load_state(), paths=True)
    report = cr.build(days * 24, 10)
    settings = current_settings(claude_dir)
    models = report.get("by_model") or []
    totals, cov = report.get("totals") or {}, tune["coverage"]
    out = {"generated": time.strftime("%Y-%m-%d %H:%M %Z"), "window_days": days, "unit": tune["unit"],
           "recorded": {"spend_usd": totals.get("spend_usd"), "days": cov["days_of_session_files"], "sessions": cov["sessions"],
                        "requests": cov["requests"], "projects": cov["projects"], "cache_hit_rate": totals.get("cache_hit_rate"),
                        "usd_per_prompt": totals.get("spend_per_prompt_usd"),
                        "tokens_before_any_conversation": (report.get("context") or {}).get("avg_tokens_sent_with_every_request")},
           "models": [{"model": m["model"], "share": m["share"], "spend_usd": m["spend_usd"]} for m in models[:5]],
           "settings": settings, "session_env": session_env(settings)}
    if report.get("error") or report.get("incomplete"):
        out["warning"] = report.get("error") or report["incomplete"]
    if tune.get("prices"):
        out.setdefault("warning", tune["prices"])
    out.update(sort_out(tune, report, settings))
    out["applied"] = [{"id": c["id"], "verdict": c["verdict"]} for c in tune.get("changes") or []]
    out["experiments"] = [{"id": x["id"], "project": x["project"], "setting": "%s: %s / %s" % (x["key"], x["a"], x["b"]),
                           "sessions": x["sessions"], "verdict": ("its hook is gone, so sessions no longer alternate: stop it and start again; "
                                       if x.get("hook_missing") else "") + x["verdict"], "open": x["open"]}
                          for x in tune.get("experiments") or []]
    return out


def to_markdown(r):
    k = r["recorded"]
    out = ["# Claude Code setup: the facts (%s, last %d days)" % (r["generated"], r["window_days"]), ""]
    if r.get("warning"):
        out += ["**Warning:** " + r["warning"], ""]
    out.append("Recorded: %s days, %s sessions, %s requests, %s projects%s." % (
        k["days"], k["sessions"], k["requests"], k["projects"],
        ", %s at list prices (plan usage on a subscription, not a bill)" % usd(k["spend_usd"]) if k["spend_usd"] else ""))
    if k["spend_usd"]:
        out += ["Cache hit rate %s; %s tokens sent before any conversation; %s per prompt." % (
                pct(k["cache_hit_rate"] or 0, 1), "{:,}".format(k["tokens_before_any_conversation"] or 0), usd(k["usd_per_prompt"] or 0)),
                "Spend by model: " + (", ".join("%s %s" % (m["model"], pct(m["share"] or 0, 1)) for m in r["models"]) or "none")]
    out.append("Set now: " + ", ".join("%s=%s" % kv for kv in r["settings"].items()))
    if r.get("session_env"):
        out.append("Also in this session's environment, from your shell or this project: %s. Where they are set, they win over "
                   "the settings and commands below." % ", ".join("%s=%s" % kv for kv in r["session_env"].items()))

    def section(title, rows, money=None):
        if not rows:
            return
        out.extend(["", "## " + title])
        for i, x in enumerate(rows, 1):
            worth = ""
            if x.get("usd_per_30_days"):
                worth = " [%s, %s per 30 days]" % (x["evidence"], usd(x["usd_per_30_days"]))
            elif x.get("usd_in_window"):
                worth = " [%s, %s in the window]" % (x["evidence"], usd(x["usd_in_window"]))
            elif x.get("acts_on_usd"):
                worth = " [acts on up to %s, %s; not a saving]" % (usd(x["acts_on_usd"]), pct(x["share"], 1))
            elif x.get("evidence"):
                worth = " [%s]" % x["evidence"]
            out.append("%d. %s%s: %s" % (i, x["change"], worth, x["why"]))
            if x.get("do"):
                out.append("   do: %s%s" % (x["do"], "; undo: " + x["undo"] if x.get("undo") else ""))
    section("Ready: measured on this Mac", r["ready"])
    section("To test: your own sessions decide", r["test"])
    section("Habits", r["habits"])
    section("Ruled out by the data", r["ruled_out"])
    section("Not enough data yet", r["waiting"])
    if r["applied"]:
        out += ["", "## Changes already applied"] + ["- %s: %s" % (c["id"], c["verdict"]) for c in r["applied"]]
    if r["experiments"]:
        out += ["", "## Experiments"] + ["- %s %s, %s: %d / %d sessions; %s%s" % (
            x["id"], x["project"], x["setting"], x["sessions"]["a"], x["sessions"]["b"], x["verdict"],
            "" if x["open"] else " (stopped)") for x in r["experiments"]]
    return "\n".join(out)


def main():
    p = argparse.ArgumentParser(description="The facts behind a better Claude Code setup (read-only).")
    p.add_argument("--days", type=int, default=30, help="window in days (default 30)")
    p.add_argument("--json", action="store_true", help="print JSON instead of Markdown")
    a = p.parse_args()
    if not 1 <= a.days <= 400:
        p.error("--days must be between 1 and 400")
    try:
        r = build(a.days)
    except ValueError as e:
        print("optimize: %s" % e, file=sys.stderr)
        return 1
    print(json.dumps(r, indent=1) if a.json else to_markdown(r))
    return 0


if __name__ == "__main__":
    sys.exit(main())
