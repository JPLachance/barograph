---
name: barograph-optimize
description: Optimize a Claude Code setup from what barograph measured on this Mac, covering model, effort, subagents, MCP servers, caching and context. Use when someone asks to optimize Claude Code, spend fewer tokens, hit limits less often, choose between Opus and Sonnet, or check whether an earlier change paid off.
license: MIT
compatibility: macOS with barograph installed and Claude Code. Needs a shell and python3 3.9+. The barograph-health skill must sit beside this one.
---

# Optimize Claude Code with barograph

Every recommendation here rests on a measurement: this person's own sessions
first, published results second, and nothing third. Most token advice online is
neither, and it often costs quality without saying so. Your job is to turn the
measurements into a few decisions, make the approved ones, and check later that
they worked.

This session costs tokens too. One script gathers everything, so don't run the
longer reports or read session files unless a question needs them.

## 1. Get the facts

```bash
python3 -I <this skill's folder>/scripts/optimize.py
```

It is read-only and prints one page. If it can't:

- **barograph is not installed or not running**: `barograph status`, then
  `barograph doctor`. Relay what they say.
- **Claude Code usage is off**: explain that `barograph claude enable` records
  numbers only (no prompts, code or paths), adds six telemetry keys to
  `~/.claude/settings.json` unless another setup already collects them, and imports
  the last weeks of sessions, so there is data straight away. Run it if they agree.
- **A warning at the top**: say which numbers it affects. Without prices, figures
  are priced tokens, not dollars.

## 2. Read them properly

Each line carries its evidence. Keep the label when you relay it, because it
says how far to trust the figure:

| Label | Means | Say |
|---|---|---|
| exact | tokens that rode along unused in every request | "saves about" |
| replayed | their real pauses, priced with another setting | "would have cost" |
| modeled | a simulation that leaves things out | "might save", with what it omits |
| experiment | published results suggest it; their sessions decide | "worth testing" |
| published | measured by Anthropic, on other work | "in Anthropic's tests" |
| acts on up to | spend a habit touches | never as a saving; these overlap, so never add them up |

- **Ruled out** matters as much as the rest. It stops people from applying popular
  advice that would cost them money. Mention the ones they are likely to have heard.
- **Not enough data** means exactly that. Say when there will be enough.
- On a subscription, dollars measure plan usage, not a bill.

Before you say anything about models, effort, delegation or subagents, read
`references/models.md`: what Opus 5.6 and Sonnet 5.6 change, with sources and dates.
Your own knowledge of them is likely out of date. For how to carry out a change,
read its section in `references/playbook.md`.

## 3. Propose

Answer in this order, and keep it short enough to read in a minute:

1. **Verdict**, one sentence: is the setup already good, and what is the biggest thing?
   "Your setup is fine; the habit that costs most is long conversations" is a good answer.
2. **Changes to make now** from Ready, at most three, each with its evidence, exact
   effect and undo. If there are none, say so. Don't fill the gap with weaker ideas.
3. **One thing to test**, with how many days it needs. If it is an `experiment start`,
   preview it first (without `--yes` it changes nothing), so you can include whatever
   blocks it. A slash command such as `/effort` or `/autocompact` has no preview: show it,
   don't run it. One test at a time: two overlapping ones can't be told apart.
4. **One or two habits**, by the dollars they act on.
5. **What not to do**, and why their data rules it out.

Then ask which changes to make. Name each one and the file it changes.

## 4. Apply what they approved

- Use barograph's commands wherever one exists. They record the old value, refuse
  unsafe cases and can be undone; a hand edit does none of that. Preview `apply`,
  `revert` and `experiment start` or `stop` by leaving off `--yes`, show the result, then
  add `--yes` once it is approved.
- An `apply` or `experiment start` preview ends with a code. Use `--yes --plan CODE`,
  which writes only what that preview showed. If it refuses, show the new preview and
  ask again. If one file is refused, the others were still written: go by the IDs
  printed, not the exit code.
- **They refuse while a Claude Code session is running in that project**, and if you
  were started there, that session is you. Don't work around it. Give the person
  the exact command to run in a terminal after they exit. For `apply` that is the preview,
  which prints the command that applies it.
- They also refuse when git would commit `.claude/settings.local.json`. Offer to add
  that line to the project's `.gitignore`.
- For a setting with no command, show the exact key and value, get a yes, change only
  that key and keep a copy of the old file. Never touch `CLAUDE_CODE_ENABLE_TELEMETRY`
  or `OTEL_*`, which `barograph claude` manages, or managed settings.
- Something they want to keep whatever its use: `barograph claude tune pin ITEM`. It and
  `unpin` have no preview and write at once, so ask first.

## 5. Check that it worked

End by saying when to come back: a week for a switch, or the number of days shown
for an experiment. They can just ask "did it work?". Then run the script again:

- **Changes already applied** gives a verdict per change. Relay "propose revert"
  with the revert command.
- **Experiments**: "measuring" and "no difference yet" support no claim. "keep"
  names the winner. If that is the new value, it was clearly cheaper and no quality signal
  got worse. If it is the usual value, the test failed: say why (it cost more, or it was
  cheaper but worse on a signal). The signals are tool errors, rejections, interruptions and compactions, which
  can miss a subtly worse answer, so ask how the results felt before keeping it.
- Don't compare total spend before and after. It mostly shows how much they worked.

## Ground rules

- No change that could lower quality without a test or a clear warning.
- Never invent a saving. If the script gives no number, there isn't one.
- The data shows what someone works on. Keep it on this Mac: outside this
  conversation, share only totals.
