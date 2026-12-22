# Opus 5.6 and Sonnet 5.6: what the evidence says

Read 2026-12-22, the day after both were released. If this is more than about two
months old, or a newer model is in use, check the sources before relying on it.

## Contents

- Facts
- Published results
- What follows for a setup
- What nobody has measured yet
- Sources

## Facts

| | Opus 5.6 | Sonnet 5.6 | Haiku 5.5 |
|---|---|---|---|
| Input / output, per million tokens | $4 / $20 | $2 / $10 | from $0.10 / $0.50 |
| Cache read | $0.20 (0.05x input) | $0.10 (0.05x) | 0.1x input |
| Cache write, 5 minutes / 1 hour | $5 / $8 | $2.50 / $4 | 1.25x / 2x input |
| Default effort | medium | medium | medium |
| Anthropic's description | long-running agentic coding and knowledge work | well-scoped coding, agent and enterprise work | high-volume, latency-sensitive tasks |

- Sonnet costs exactly half of Opus for every kind of token, so it is cheaper only
  while it needs less than twice the tokens.
- Thinking is always on for both. **Effort is the main control over cost.**
- An effort level doesn't mean the same amount of thinking as on the 5.5 models:
  retest a level carried over from them.
- Cache reads are a twentieth of the input price, not a tenth. Re-reading context is
  cheaper than older advice assumes, and writing it again costs 25 to 40 times a read.
- Changing effort mid-session keeps the cache on Opus and Sonnet 5.5 and later (API key
  or subscription). Changing the model rebuilds it, and so does `opusplan`
  each time it enters or leaves plan mode.
- Opus 5.6 can read more than a task needs in research work, and is more likely to run
  long commands. Sonnet 5.6 pulls more tools into its context than 5.5.

## Published results

From Anthropic, on Opus and Sonnet 5.6 (launch post):

| FrontierCode 2.0 | Score | Cost per attempt |
|---|---|---|
| Opus 5.6, medium | 56% | not stated in the text (lower than Opus 5.5's) |
| Opus 5.6, xhigh | 57.6% | not stated in the text |
| Sonnet 5.6, xhigh | 52.1% | not stated in the text |
| Sonnet 5.6, medium | 47% | $0.59 |
| Sonnet 5.6, low | 42% | $0.48 |

- For Opus, going from medium to xhigh added under 2 points.
- "Costs around 10% more at default levels in Claude Code": Sonnet 5.6 against 5.5.
- Third-party write-ups give Opus 5.6 at low as about 56% for $1.28, and Sonnet 5.6 at
  xhigh as $1.61. They disagree with each other on details, so treat this as a reason
  to test Opus at low, not as a fact.

From Anthropic, on the previous generation (cost guide; not yet repeated on 5.6):

- **Effort against quality** (SWE-bench Pro subset, Opus 5.5): low 87.4% for $0.11, medium
  92.8% for $0.21, high 95.3% for $0.29, xhigh 96.7% for $0.74.
- **It depends on the work.** At low, Opus 5.5 found far fewer defects in a defect search
  (34 points lower) for a fifth of the cost.
- **Low first, then high on the failures** solved about 97% for $0.17 per task; high for
  everything solved about 95% for $0.29.
- **Delegating** to cheaper subagents won in only two situations: work larger than one
  context window (Opus with Sonnet subagents: a third less, about the same score),
  and routine work with a few very expensive cases. For one dependent chain of work, or work that
  fits in one context, the main model alone at lower effort won every time.
- **Haiku subagents on coding**: 32% cheaper and about 4 points worse, the same trade as
  simply lowering effort.

## What follows for a setup

1. **Opus 5.6 at medium is the sensible default.** Going higher buys little on average;
   keep high and xhigh for work that failed or can't be allowed to.
2. **The first thing to test is one effort level lower**, not another model. It keeps
   one conversation, one cache and one context.
3. **Don't run Sonnet 5.6 above medium to match Opus.** Its cost climbs towards Opus's
   and its score stays below. Use Opus instead.
4. **Sonnet 5.6 at medium suits well-specified work** where a check (tests, a build)
   catches mistakes: about half the price per attempt, with more failed attempts.
5. **Delegate for size, not by habit**: when the work splits into independent parts or
   won't fit in one context. "Opus plans, Sonnet builds" is popular, but on work that
   fits in one context the evidence is against it.
6. **Keep reviews, security and design on Opus.** Missed defects are where lower effort
   and smaller models lost most.
7. **Leave the advisor out.** In Anthropic's coding test it added 1.7 points, at the edge of
   noise, for 2.1 times the cost. Claude Code's `/advisor` is deprecated and stops
   working on subscriptions and Console accounts on January 5, 2027.

## What nobody has measured yet

Delegation with the 5.6 models, and either model on this person's work. The first is a
reason for caution. The second is what `barograph claude tune experiment` is for.

## Sources

- https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6
- https://platform.claude.com/docs/en/about-claude/pricing
- https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence
- https://platform.claude.com/docs/en/build-with-claude/effort
- https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-6
- https://code.claude.com/docs/en/prompt-caching, /model-config, /sub-agents, /advisor
