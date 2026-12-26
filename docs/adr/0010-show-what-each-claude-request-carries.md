# 10. Show what each Claude request carries

- **Status:** Accepted
- **Date:** 2026-12-20

## Context

The first dashboard showed tokens by model and project. It did not show *why* a request is
large: tool definitions, old conversation or long results.

## Options

- **Only the totals.** Nothing new to read, but no answer to "what do I change?"
- **Divide each request into its parts,** from the session files.

## Decision

Read the session files with both sources. Divide Claude Code's exact token count by the size of
each part. Keep only sizes and tool names, in memory. Never keep text.

## Consequences

- The dashboard shows what to change, and what it costs.
- The totals are exact, but the parts are estimates.
- Conversations pass through `barograph-usage`. Row O15 of the [threat
  model](../security/THREAT-MODEL.md) has the limits that protect them.

## Source

See [pull request 8](https://github.com/JPLachance/barograph/pull/8).
