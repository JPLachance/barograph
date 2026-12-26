# 12. Design before code, then review twice at most

- **Status:** Accepted
- **Date:** 2026-12-20

## Context

The first pull requests for Claude Code usage needed many rounds of review. Most later findings
were in the corrections of the round before. That is a problem of design, not of review.

## Options

- **More rounds of review.** Each one costs time and finds the next patch.
- **Write the design first,** and limit the reviews.

## Decision

Before a change that adds state, write what must always be true, and what occurs if each step
fails. Write one test for each such rule. Review the full branch at most twice. If the second
review finds a problem in a correction, make the design simpler.

## Consequences

- Fewer rounds, and simpler code.
- Small changes do not need a design note.

## Source

See [pull request 11](https://github.com/JPLachance/barograph/pull/11). The full rule is in
[AGENTS.md](../../AGENTS.md).
