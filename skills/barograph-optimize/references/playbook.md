# How to make each change

Read only the section you need. `models.md` has the evidence behind the model advice.

## Contents

- Unused tools, servers and skills
- Effort
- Model
- Subagents
- Delegating a large build
- Conversations
- Tool output
- Instructions
- Cache

## Unused tools, servers and skills

```bash
barograph claude tune apply --project=LABEL          # shows what it would write
barograph claude tune apply --project=LABEL --yes --plan CODE   # writes what that preview showed, to .claude/settings.local.json there
barograph claude tune revert ID --yes                # undoes it
```

It switches off only what the project never used, once there are 10 sessions over 14 days.
`--everywhere` covers user settings and needs 30 days. `barograph claude tune` lists the
items: read them out before applying, since a server used once a quarter still looks unused.

## Effort

Test it in the project with the most spend:

```bash
barograph claude tune experiment start --project=LABEL effortLevel=low   # a preview; then add --yes --plan CODE
barograph claude tune experiment stop ID --keep a|b
```

Sessions then alternate between the usual level and the new one. It needs 10 sessions of
each. While it runs, ask them not to use `/effort` there, because it blurs the comparison.

To change it without a test: `/effort` in a session saves the level for that model. An
`effortLevel` key in user settings is ignored for Opus and Sonnet 5.5 and later; in a
project's settings it works. For one hard task, raise it with `/effort high` and lower it
afterwards; on current models that keeps the cache.

## Model

`/model` at the start of a session, not in the middle: a switch rebuilds the whole cache.
To compare two models on their work: `experiment start --project=LABEL model=claude-sonnet-5-6`.
Suggest that only for projects with routine work and tests that catch mistakes.

## Subagents

First find out which agents spend the money. `unnamed` often means the reviewers started by
`/code-review`. To check, run `claude_report.py --hours 720` in barograph-health's `scripts` folder and
compare that skill's spend with the subagents'.

- Set the model per agent: `model:` and `effort:` in `~/.claude/agents/NAME.md`.
- **Avoid `CLAUDE_CODE_SUBAGENT_MODEL`** unless they want every agent that names no model to
  change, which can include their code reviewers.
- The built-in Explore agent runs on the main model. If the report shows real spend on it, a
  user agent named `Explore` replaces it. A smaller model is fine for finding where
  things are, and poor at judging whether they are right:

```markdown
---
name: Explore
description: Read-only search across many files. Returns conclusions, not file dumps.
model: haiku
tools: Read, Grep, Glob, Bash
omitClaudeMd: true
---

Find what was asked. Change nothing. Reply with paths, line numbers and conclusions only.
```

## Delegating a large build

Only when the work won't fit in one context, or splits into parts that don't depend on each
other. Otherwise the main model at lower effort is the better-supported choice.

1. The main session writes a spec: goal, numbered testable behaviour, files and interfaces,
   what is out of scope, and milestones that each end with a check to run.
2. The person approves it.
3. One Sonnet agent per part gets the spec's path as its whole prompt. A fixed tool list keeps its
   context small.
4. The main session runs the checks and reads the risky parts: core logic, error paths,
   public interfaces, security.
5. After two failed rounds, the main session takes the part over.

If the project already defines a design or spec process, use that instead of a second one.
The agent, for `~/.claude/agents/spec-builder.md`, created only if they ask for this:

```markdown
---
name: spec-builder
description: Builds one part of an approved spec file. For large, fully specified work only.
model: sonnet
effort: medium
tools: Read, Edit, Write, Bash, Grep, Glob
---

Build the part of the spec you are given. Read the spec, then only the files it points to.
Run each check. Never weaken a test. Don't commit. If the spec contradicts the code or
leaves out a decision that changes behaviour, stop and report it. Finish with every change
you made, the check results, and anything that failed or that you assumed.
```

## Conversations

Every request re-reads the whole conversation. `/clear` between unrelated tasks is the
largest habit for most people; `/clear NAME` and `/resume` bring one back. Inside one long task,
`/compact FOCUS` at a natural break.

`barograph claude statusline` prints a setting that shows the context size and the
cache's minutes left. It costs no tokens. barograph never writes it: with their yes, add it
to `~/.claude/settings.json`, unless a status line is already set there.

## Tool output

A tool's result is re-read on every later request. Read files with an offset and limit, search
before opening, and use quiet flags and `tail` for builds and tests. If one tool dominates
the report, look for the command behind it. A short line in CLAUDE.md naming the project's quiet
test command is often enough.

## Instructions

CLAUDE.md, skill lists and server instructions go with every request. Keep CLAUDE.md under 200
lines, and move a workflow used now and then into a skill. `barograph claude tune trim`
lists skills whose descriptions are worth shortening. Checking one spends tokens, so show its
printed cost and let them decide.

## Cache

The main conversation already gets the 1-hour cache on a subscription within plan usage, and
5 minutes otherwise. Change `promptCacheTtl` or `subagentPromptCacheTtl` only if the script lists it
under Ready.
What rebuilds a cache: a pause longer than its lifetime, another model, fast mode, `/compact`,
and a Claude Code update.
