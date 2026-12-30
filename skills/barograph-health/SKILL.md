---
name: barograph-health
description: Analyse a Mac's health from the metrics barograph recorded (CPU, memory pressure, swap, thermals, disk, battery, sleep, per-process usage), barograph's own overhead, and where Claude Code's tokens and money go. Use whenever someone with barograph installed asks how their Mac has been doing, why it was slow, hot, loud or drained its battery, what ran at a given time, whether something leaks memory, what to change, or whether barograph costs too much, even if they only say "my system health" or "my stored metrics". Also use when they ask where their Claude Code tokens or usage go, why it costs so much, or how to spend fewer tokens.
license: MIT
compatibility: macOS with barograph installed. Needs a shell and python3 3.9+ (the Xcode Command Line Tools provide it). Reads only 127.0.0.1.
---

# barograph health check

barograph records whole-machine and per-process metrics into a local VictoriaMetrics,
and Claude Code's usage once `barograph claude enable` turned it on. Bundled scripts
compute the numbers the same way every time. Your job is to interpret them, which
is where a naive reading goes wrong. For a question about Claude Code's tokens or
cost, go to section 4.

## 1. Collect

Run the script by its path inside this skill's folder. Your working directory may
not be the skill folder:

```bash
python3 -I <this skill's folder>/scripts/health_report.py --hours 48
```

- Match `--hours` to the question (24, 48, 168 for a week). `--json` gives the same
  data for further computation.
- `-I` stops Python from importing files from the current directory.
- If the script reports an error, relay it with its suggested command (`barograph status`
  or `barograph doctor`) and stop. There is nothing to analyse.

The output starts with mechanical **flags**, then each area: coverage, machine,
CPU, memory, thermal, disk, battery, power, network, top processes, barograph's own
cost, exporter health, sleep settings and recent barograph log warnings.

## 2. Interpret

Read `references/interpreting.md` before calling anything a problem. It covers:
- the readings that look bad but are normal on macOS (load average,
  `kernel_task`/`launchd` disk writes, sleep gaps, short-lived processes, the
  agent's own `caffeinate`);
- the thresholds that matter;
- advice that depends on the Mac's chip and macOS version.

To answer *when* or *who* (for example, what caused yesterday's spike), query
VictoriaMetrics hour by hour around the time with
`python3 -I <this skill's folder>/scripts/query.py '<promql>' --range 48h --step 1h`.
`references/queries.md` has metric names and ready-made queries. Read-only
commands that help: `pmset -g log | grep -E " Sleep | Wake "`,
`pmset -g assertions`, `ps -o pid,ppid,command -p <pid>`.

## 3. Report

Open with a one-sentence verdict and the honest scope, e.g. "recording started
45 h ago; the Mac slept 16 h of that". Then:

1. **What's fine.** A compact table, one row per area, each with the number that
   shows it.
2. **What to change.** Ranked by impact. Each item gives the evidence (number and
   time), why it matters, and the exact fix: a settings path or a command. Mark
   anything that needs `sudo`.
3. **Looks alarming but isn't.** One line per misleading reading you ruled out.
4. **barograph's own cost.** Only when asked, or when it exceeds the reference range.
   Give the CPU of each component, as a percentage of one core, and not only the
   total: it shows which part to make lighter.

Round to meaningful precision. Don't paste the raw report.

## 4. Claude Code usage

```bash
python3 -I <this skill's folder>/scripts/claude_report.py --hours 168
```

- A week (168) shows habits; 24 answers "today". `--json` gives the same data.
  If it reports an error, relay its command and stop.
- Read `references/claude-usage.md` before advising. It says what each number
  means, which readings mislead, and, for each flag's topic, the levers with their
  exact commands and settings, from Claude Code's documentation.
- To answer *when*, query hour by hour with `scripts/query.py` (metric names are in
  the reference).

Report: one sentence with the window actually covered and the estimated total
(on a subscription that is plan usage, not a bill). Then at most five changes,
ranked by the spend they apply to (start from the report's `levers`, and name the
tools in `unused_tools` when you advise denying some); each gives the evidence, the exact command or
setting (file, key and value) and what it costs, such as a longer cache lifetime's
pricier writes. Then what is already fine, such as a high cache hit rate. Don't
paste the raw report.

### What to switch off, per project

```bash
python3 -I <this skill's folder>/scripts/claude_tune.py --days 30
```

(`barograph claude tune` runs the same thing.) Use it when someone asks which MCP
servers, claude.ai connectors, plugins or skills they can turn off, or whether the
other prompt-cache lifetime would cost less. It reads the session files directly,
so it works without VictoriaMetrics (figures are then priced tokens, not dollars).
Per project, it lists what rode along in every request, how often it was used, its
cost per 30 days and the switch measured to remove it
(`references/claude-tune.md`), with ready-to-paste settings marked "not applied".
Relay a project's advice only when it has enough data (the report says when it
doesn't), and never apply it yourself: `barograph claude tune apply` shows what it
would write and writes only with `--yes`, which is the person's call. Its section
"Changes barograph claude tune apply made" checks each applied change against the
sessions started since: relay a "propose revert" verdict, and the
`barograph claude tune revert <id>` that undoes it.

Its "Auto-compact window" section is modeled, not exact: relay its figure with the
assumptions printed beside it (the size after a compaction, and that what a summary drops isn't
priced), and suggest trying the window for a week (`/autocompact <size>`) and
reading the report again, rather than presenting the saving as certain.

Its "Experiments" section compares two values of a setting that sessions alternate
between (`barograph claude tune experiment start`). Report its verdict as it is:
"measuring" and "no difference yet" mean no claim. A "keep" verdict comes with a
95% interval; suggest `barograph claude tune experiment stop <id> --keep a|b`, and
never run it yourself. Suggest an experiment (`effortLevel` one level lower, or a
cheaper model) for a project with routine sessions and real spend.

`barograph claude tune trim` lists personal skills whose long descriptions are worth
trimming. Checking one (`--skill NAME --yes`) spends tokens on `claude -p`, so
suggest it with its printed cost, and never run it with `--yes` yourself.

For someone who keeps coming back to a cold cache (long pauses between turns),
suggest `barograph claude statusline`: it shows the cache's minutes left and how
much a cold turn re-writes. It prints a setting for them to add; never add it yourself.

Never change Claude Code's settings yourself, and never touch the
`CLAUDE_CODE_ENABLE_TELEMETRY` or `OTEL_*` keys, which `barograph claude` manages.

## Ground rules

- **Read-only.** Recommend changes; don't make them. Ask before anything with `sudo`.
- **Private.** The metrics reveal what the person does all day. Keep them on the
  machine. Outside the conversation (issues, posts), use aggregate numbers only.
- **Evidence.** Every claim must trace to a number you saw. When the data can't
  answer something, say so and name the tool that can.
