#!/usr/bin/env python3
"""barograph claude tune trim: Claude proposes a shorter description for a personal
skill it triggers, and the proposal must pass a trigger check before it is shown.

  claude_tune_trim.py [--days N]              which skills are worth trimming (read-only)
  claude_tune_trim.py --skill NAME --yes      propose and check one (spends tokens)

A skill's description rides along in every request, so a long one costs every
request; Claude picks skills by it, so a shorter one must still trigger. Without
--yes it only reads: each personal skill Claude invoked, its description's length,
what trimming it to TARGET characters would save per 30 days, and what the check
would cost. The check spends tokens, so it runs only for a skill whose saving over
30 days is at least WORTH times its cost.

The check: claude -p proposes a description of at most TARGET characters; then the
prompts that invoked the skill before (up to MAX_TRIALS, read from your session
files) and as many prompts of sessions that never invoked it are replayed through
claude -p in a temporary folder holding a copy of the skill with the proposed
description, the original switched off (skillOverrides). It passes when every
earlier prompt still invokes the copy and no other prompt does. Each replay stops at
Claude's first reply, so it costs one request.

What it never does: write your skill (it prints the proposal and you paste it), keep
a prompt on disk or in a command line (prompts go to claude -p on its standard
input, from memory), or leave a session file (--no-session-persistence). Its
temporary folder is removed when it ends.

Standard library only; run it with python3 -I. Exit status: 0 done, 1 error, 2
usage, 3 not worth checking or the proposal failed the check.
"""
import argparse
import collections
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "skills", "barograph-health", "scripts"))
import claude_tune as ct  # noqa: E402

TARGET = 250        # characters a proposed description may have
WORTH = 10          # the saving over 30 days must be this many times the check's cost
MAX_TRIALS = 5      # prompts replayed of each kind
MAX_PROMPT = 4000   # characters of a prompt replayed
MAX_SKILL_FILE = 262144
TRIAL_TIMEOUT = 120
CHARS_PER_TOKEN = 4.0   # to turn TARGET into the tokens a listing entry would take
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")


class Refused(Exception):
    pass


# --- Reading -------------------------------------------------------------------------------

def description(text):
    """The description in a SKILL.md's frontmatter, or None: a plain or quoted value,
    or a folded or literal block (joined by spaces)."""
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return None
    for i, line in enumerate(lines[1:], 1):
        if line.strip() == "---":
            return None
        if line.startswith("description:"):
            v = line[len("description:"):].strip()
            if v in ("", "|", ">", "|-", ">-", "|+", ">+"):
                block = []
                for nxt in lines[i + 1:]:
                    if nxt.strip() == "---" or (nxt and not nxt[0].isspace()):
                        break
                    block.append(nxt.strip())
                v = " ".join(x for x in block if x)
            else:
                for nxt in lines[i + 1:]:   # a plain or quoted value can go on over indented lines
                    if not nxt or not nxt[0].isspace() or nxt.strip() == "---":
                        break
                    v += " " + nxt.strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
                    v = v[1:-1]
            return v or None
    return None


def skills(claude_dir):
    """{name: description} for each personal skill: <Claude folder>/skills/<name>/SKILL.md,
    a folder and file this account owns, not links."""
    out = {}
    root = os.path.join(claude_dir, "skills")
    if not ct.owned_dir(root, follow=True):
        return out
    for name in ct.list_dir(root):
        if not NAME.match(name) or not ct.owned_dir(os.path.join(root, name), follow=False):
            continue
        opened = ct.open_owned(os.path.join(root, name, "SKILL.md"))
        if opened is None:
            continue
        f, size, _ = opened
        with f:
            if size > MAX_SKILL_FILE:
                continue
            d = description(f.read(MAX_SKILL_FILE).decode("utf-8", "replace"))
        if d:
            out[name] = d
    return out


def prompt_text(obj):
    """What the person typed in a user line, or None (tool results, commands, reminders,
    and text Claude Code put there: a skill's body, caveats, compaction summaries)."""
    if obj.get("isMeta") is True or obj.get("isCompactSummary") is True:
        return None
    msg = obj.get("message")
    content = msg.get("content") if isinstance(msg, dict) else None
    if isinstance(content, list):
        texts = [b.get("text") for b in content if isinstance(b, dict) and b.get("type") == "text"]
        if len(texts) != len(content):
            return None   # tool results ride with it
        content = "\n".join(t for t in texts if isinstance(t, str))
    if not isinstance(content, str) or not content.strip() or content.lstrip().startswith("<"):
        return None
    return content[:MAX_PROMPT]


def prompts(claude_dir, name, since):
    """(prompts that invoked name, prompts of sessions that never did), newest first, up
    to MAX_TRIALS each. In memory only."""
    hits, others = [], []
    root = os.path.join(claude_dir, "projects")
    stats = collections.defaultdict(int)   # whatever ct.lines counts
    files = [x for x in ct.session_files(root, stats, since) if not x[3]]
    for _, _, rel, _ in sorted(files, key=lambda x: -ct.written_at(os.path.join(root, x[2]))):
        if len(hits) >= MAX_TRIALS and len(others) >= MAX_TRIALS:
            break
        opened = ct.open_owned(os.path.join(root, rel))
        if opened is None:
            continue
        f, size, _ = opened
        first, last, reply, invoked = None, None, None, False
        with f:
            for obj in ct.lines(f, size, stats):
                if obj.get("type") == "user" and obj.get("isSidechain") is not True:
                    p = prompt_text(obj)
                    if p:
                        last, reply = p, None
                        first = first or p
                elif obj.get("type") == "assistant" and isinstance(obj.get("message"), dict) \
                        and obj.get("isSidechain") is not True:
                    mid = obj["message"].get("id")
                    reply = mid if reply is None else reply   # Claude's first message after the prompt
                    for b in obj["message"].get("content") or []:
                        if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") == "Skill" \
                                and isinstance(b.get("input"), dict) and b["input"].get("skill") == name:
                            invoked = True
                            # A replay is judged on the first reply: only a prompt whose first
                            # reply called the skill is one that invoked it.
                            if last and mid == reply and len(hits) < MAX_TRIALS and last not in hits:
                                hits.append(last)
                    if mid != reply:
                        last = None
        if not invoked and first and len(others) < MAX_TRIALS and first not in others:
            others.append(first)
    return hits, others


def candidates(claude_dir, days, now=None, rates=None):
    """Each personal skill Claude invoked: its description's length, what it costs per
    30 days, what trimming it to TARGET would save, and what checking would cost."""
    now = time.time() if now is None else now
    scan = ct.Scan(claude_dir, now, days).run()
    rate, overall, _ = ct.prices(days) if rates is None else rates

    def value(model, priced):
        return priced * (rate.get(model, overall) if rate else 1.0)
    firsts, spent, start = {}, {}, None
    for r in scan.requests.values():
        k = (r["project"]["folder"], r["session"])
        if r["time"] is not None and (k not in firsts or r["time"] < firsts[k][0]):
            firsts[k] = (r["time"], value(r["model"], r["input_priced"]))
        start = r["time"] if start is None or (r["time"] is not None and r["time"] < start) else start
        for (kind, n), (tok, priced) in r["items"].items():
            if kind == "skill":
                s = spent.setdefault(n, [0.0, 0.0, 0])
                s[0] += value(r["model"], priced)
                s[1] += tok
                s[2] += 1
    per30 = 30.0 / max(1.0, min(days, (now - start) / ct.DAY)) if start else 0.0
    first_costs = sorted(v for _, v in firsts.values())
    trial = first_costs[len(first_costs) // 2] if first_costs else 0.0   # a fresh session's first request
    uses = {}
    for p in scan.projects.values():
        for (kind, n), c in p["uses"].items():
            if kind == "skill":
                uses[n] = uses.get(n, 0) + c
    out = []
    for name, d in sorted(skills(claude_dir).items()):
        if not uses.get(name):
            continue   # never invoked by Claude: tune's report handles it (off, or user-invocable-only)
        cost, tokens, requests = spent.get(name, (0.0, 0.0, 0))
        cost30 = cost * per30
        listed = tokens / requests if requests else 0.0   # what Claude Code sends for it, not the file's text
        trimmed = (TARGET + len(name) + 4) / CHARS_PER_TOKEN
        saving = cost30 * max(0.0, listed - trimmed) / listed if listed else 0.0
        check = trial * (1 + 2 * MAX_TRIALS)
        out.append({"skill": name, "length": len(d), "listed_tokens": listed, "uses": uses[name], "per_30_days": cost30,
                    "saving_per_30_days": saving, "check_cost": check,
                    "worth_it": len(d) > TARGET and saving >= WORTH * check})
    return {"unit": "usd" if rate else "priced_tokens", "skills": out}


# --- Claude -----------------------------------------------------------------------------------

QUIET = {"disableAllHooks": True, "env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "0"}}


def claude_argv(name):
    """claude -p for one replay, with your settings (your skills, login and model) and
    over them: none of your hooks, no telemetry, the original skill switched off. No
    prompt here (it goes on standard input), no session file, no MCP servers, only
    the Skill tool."""
    return ["claude", "-p", "--no-session-persistence", "--strict-mcp-config", "--tools", "Skill",
            "--output-format", "stream-json", "--verbose",
            "--settings", json.dumps(dict(QUIET, skillOverrides={name: "off"}))]


def quiet_env():
    """claude -p's environment: yours, with telemetry off, so a replay is not
    recorded as your own usage."""
    env = dict(os.environ)
    env["CLAUDE_CODE_ENABLE_TELEMETRY"] = "0"
    return env


def first_reply(argv, prompt, cwd, popen=subprocess.Popen):
    """The content blocks of Claude's first message for prompt. Claude Code streams a
    message block by block, so it reads on until a tool call or the end of the turn,
    then stops the process: one request. A timer stops it after TRIAL_TIMEOUT."""
    proc = popen(argv, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                 env=quiet_env())
    timer = threading.Timer(TRIAL_TIMEOUT, proc.kill)
    timer.start()
    blocks, first = [], None
    try:
        proc.stdin.write(prompt)
        proc.stdin.close()
        for line in proc.stdout:
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if not isinstance(ev, dict) or ev.get("type") == "result":
                break
            msg = ev.get("message") if ev.get("type") == "assistant" else None
            if not isinstance(msg, dict):
                continue
            first = msg.get("id") if first is None else first
            if msg.get("id") != first:
                break   # a second message: the first is whole
            blocks += [b for b in msg.get("content") or [] if isinstance(b, dict)]
            if any(b.get("type") == "tool_use" for b in blocks):
                break
        return blocks
    finally:
        timer.cancel()
        if proc.poll() is None:
            proc.kill()
        proc.wait()


def propose(name, old, cwd, popen=subprocess.Popen):
    ask = ("Rewrite this description of the Claude Code skill %r in at most %d characters, on one line. Keep every "
           "situation it should be used in, drop examples and repetition. Reply with the description only.\n\n%s"
           % (name, TARGET, old))
    blocks = first_reply(["claude", "-p", "--no-session-persistence", "--strict-mcp-config", "--tools", "",
                          "--output-format", "stream-json", "--verbose", "--settings", json.dumps(QUIET)], ask, cwd, popen)
    text = " ".join(b.get("text", "") for b in blocks if isinstance(b, dict) and b.get("type") == "text").strip()
    text = text.strip("\"'")
    if not text or len(text) > TARGET or "\n" in text or "---" in text:
        raise Refused("Claude's proposal was not one line of at most %d characters" % TARGET)
    return text


def check(name, proposal, hits, others, popen=subprocess.Popen, say=print):
    """Replays hits and others against a copy of the skill with the proposal: (passed, failures)."""
    if not NAME.fullmatch(name):
        raise Refused("%r is not a skill name" % name)
    trial = tempfile.mkdtemp(prefix="barograph-trim-")
    try:
        copy = name + "-trial"
        os.makedirs(os.path.join(trial, ".claude", "skills", copy), mode=0o700)
        with open(os.path.join(trial, ".claude", "skills", copy, "SKILL.md"), "w") as f:
            f.write("---\nname: %s\ndescription: %s\n---\n\nA trial copy for barograph claude tune trim.\n"
                    % (copy, json.dumps(proposal)))
        argv = claude_argv(name)
        failures = 0
        for kind, batch in (("invoked it before", hits), ("never invoked it", others)):
            for i, p in enumerate(batch, 1):
                blocks = first_reply(argv, p, trial, popen)
                fired = any(isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") == "Skill"
                            and isinstance(b.get("input"), dict) and b["input"].get("skill") == copy
                            for b in blocks)
                ok = fired == (kind == "invoked it before")
                failures += not ok
                say("    prompt %d that %s: %s" % (i, kind, "ok" if ok else ("not invoked" if not fired else "invoked")))
        return failures == 0 and bool(hits), failures
    finally:
        shutil.rmtree(trial, ignore_errors=True)


def trim(claude_dir, name, days, yes, now=None, rates=None, popen=subprocess.Popen, say=print):
    rep = candidates(claude_dir, days, now=now, rates=rates)
    u = rep["unit"]
    row = next((s for s in rep["skills"] if s["skill"] == name), None)
    if row is None:
        say("%s: not a personal skill Claude invoked in the last %d days" % (name, days))
        return 3
    name = row["skill"]   # from now on the folder name as listed, never the one given
    say("%s: description %d characters, %s per 30 days; trimming to %d would save about %s, checking costs about %s"
        % (name, row["length"], ct.amount(row["per_30_days"], u), TARGET, ct.amount(row["saving_per_30_days"], u),
           ct.amount(row["check_cost"], u)))
    if not row["worth_it"]:
        say("Not worth checking: the saving over 30 days must be %d times the check's cost." % WORTH)
        return 3
    if not yes:
        say("Nothing was run. Run it again with --yes to propose and check (it spends about %s)."
            % ct.amount(row["check_cost"], u))
        return 0
    hits, others = prompts(claude_dir, name, (now or time.time()) - days * ct.DAY)
    if not hits:
        say("No prompt that invoked it is left in the session files: nothing to check against.")
        return 3
    work = tempfile.mkdtemp(prefix="barograph-trim-")
    try:
        proposal = propose(name, skills(claude_dir)[name], work, popen)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    say("Proposed (%d characters): %s" % (len(proposal), proposal))
    passed, failures = check(name, proposal, hits, others, popen, say)
    if not passed:
        say("It failed the trigger check (%d of %d prompts): keep the description you have." % (failures, len(hits) + len(others)))
        return 3
    say("It passed the trigger check on %d prompts. To use it, replace the description line of %s with:"
        % (len(hits) + len(others), os.path.join(claude_dir, "skills", name, "SKILL.md")))
    say("description: " + json.dumps(proposal))
    return 0


def main():
    p = argparse.ArgumentParser(description="Propose and check a shorter description for a skill Claude invokes.")
    p.add_argument("--skill", help="a personal skill's name; without it, list the candidates")
    p.add_argument("--days", type=int, default=30)
    p.add_argument("--yes", action="store_true", help="propose and check (spends tokens)")
    p.add_argument("--json", action="store_true")
    a = p.parse_args()
    if not 1 <= a.days <= 400 or (a.skill is not None and not NAME.match(a.skill)) or (a.yes and not a.skill):
        p.error("--days between 1 and 400, a skill name, and --yes only with --skill")
    try:
        claude_dir = ct.claude_report.claude_dir()
        if a.skill:
            return trim(claude_dir, a.skill, a.days, a.yes)
        rep = candidates(claude_dir, a.days)
        if a.json:
            print(json.dumps(rep, indent=2))
            return 0
        u = rep["unit"]
        print("| skill | description | uses | per 30 days | trimmed to %d saves | check costs | worth it |" % TARGET)
        print("|---|---|---|---|---|---|---|")
        for s in rep["skills"]:
            print("| %s | %d chars | %d | %s | %s | %s | %s |" % (
                s["skill"], s["length"], s["uses"], ct.amount(s["per_30_days"], u), ct.amount(s["saving_per_30_days"], u),
                ct.amount(s["check_cost"], u), "yes" if s["worth_it"] else "no"))
        if not rep["skills"]:
            print("No personal skill was invoked by Claude in the window.")
        return 0
    except (Refused, ValueError, OSError) as e:
        print("barograph claude tune trim: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
