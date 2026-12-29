# Decision records

A *decision record* (ADR) explains one important decision about the product: the problem, the
options, the choice and what follows from it. Read one before you change what it decided.

| # | Decision | Status | Date |
|---|---|---|---|
| 1 | [Combine proven tools with a native exporter](0001-combine-proven-tools-with-a-native-exporter.md) | Accepted | 2026-12-06 |
| 2 | [Keep everything on this Mac](0002-keep-everything-on-this-mac.md) | Accepted | 2026-12-06 |
| 3 | [Make root optional](0003-make-root-optional.md) | Accepted | 2026-12-06 |
| 4 | [Offer Grafana on demand](0004-offer-grafana-on-demand.md) | Accepted | 2026-12-06 |
| 5 | [Build releases from tags on main](0005-build-releases-from-tags-on-main.md) | Accepted | 2026-12-19 |
| 6 | [Receive Claude Code's telemetry ourselves](0006-receive-claude-code-telemetry-ourselves.md) | Accepted | 2026-12-19 |
| 7 | [Never take over another telemetry setup](0007-never-take-over-another-telemetry-setup.md) | Accepted | 2026-12-19 |
| 8 | [Show what each Claude request carries](0008-show-what-each-claude-request-carries.md) | Accepted | 2026-12-20 |
| 9 | [Import past sessions once](0009-import-past-sessions-once.md) | Accepted | 2026-12-20 |
| 10 | [Calculate advice with programs](0010-calculate-advice-with-programs.md) | Accepted | 2026-12-22 |
| 11 | [Build the widgets on the user's Mac](0011-build-the-widgets-on-the-users-mac.md) | Accepted | 2026-12-28 |

- **Accepted:** we follow it.
- **Proposed:** we have not decided.
- **Superseded:** a newer record replaces it.

These records were written on 2026-12-26 from pull requests, commits, the threat model and
planning notes. Each one names its source. Where a source does not give a reason or the other
options, the record says so.

## When to write one

Write a record when a decision is hard to reverse, or when a person will later ask "why?".
Examples: a new dependency, a new listener, a new place for data. A bug fix does not need one.

Records are only for the product. How we work goes in [CONTRIBUTING.md](../../CONTRIBUTING.md) or
[AGENTS.md](../../AGENTS.md).

## How to write one

1. Copy [the template](template.md) to `NNNN-short-title.md`, with the next number.
2. Keep it to one page. Give the real options, also the ones that you did not choose.
3. Add it to the table above.
4. Put it in the pull request that makes the change.

## How to change one

Do not rewrite the decision in an accepted record. Write a new record. Then change the status of
the old one to `Superseded by` and a link to the new one, and its status in the table above to
`Superseded`. You can correct a link or a spelling
mistake.
