# Decision records

A *decision record* (ADR) explains one important decision: the problem, the options, the choice
and what follows from it. Read one before you change what it decided.

| # | Decision | Status | Date |
|---|---|---|---|
| 1 | [Record decisions](0001-record-decisions.md) | Accepted | 2026-12-26 |
| 2 | [Combine proven tools with a native exporter](0002-combine-proven-tools-with-a-native-exporter.md) | Accepted | 2026-12-06 |
| 3 | [Keep everything on this Mac](0003-keep-everything-on-this-mac.md) | Accepted | 2026-12-06 |
| 4 | [Make root optional](0004-make-root-optional.md) | Accepted | 2026-12-06 |
| 5 | [Offer Grafana on demand](0005-offer-grafana-on-demand.md) | Accepted | 2026-12-06 |
| 6 | [Guard each security measure with a test](0006-guard-each-security-measure-with-a-test.md) | Accepted | 2026-12-06 |
| 7 | [Build releases from tags on main](0007-build-releases-from-tags-on-main.md) | Accepted | 2026-12-19 |
| 8 | [Receive Claude Code's telemetry ourselves](0008-receive-claude-code-telemetry-ourselves.md) | Accepted | 2026-12-19 |
| 9 | [Never take over another telemetry setup](0009-never-take-over-another-telemetry-setup.md) | Accepted | 2026-12-19 |
| 10 | [Show what each Claude request carries](0010-show-what-each-claude-request-carries.md) | Accepted | 2026-12-20 |
| 11 | [Import past sessions once](0011-import-past-sessions-once.md) | Accepted | 2026-12-20 |
| 12 | [Design before code, then review twice at most](0012-design-before-code.md) | Accepted | 2026-12-20 |
| 13 | [Calculate advice with programs](0013-calculate-advice-with-programs.md) | Accepted | 2026-12-22 |
| 14 | [Treat a CodeRabbit approval as a hint](0014-treat-a-coderabbit-approval-as-a-hint.md) | Accepted | 2026-12-24 |
| 15 | [Organize the documentation by task](0015-organize-documentation-by-task.md) | Accepted | 2026-12-26 |

- **Accepted:** we follow it.
- **Proposed:** we have not decided.
- **Superseded:** a newer record replaces it.

Records 2 to 14 were written on 2026-12-26 from pull requests, commits, the threat model and
planning notes. Each one names its source. Where a source does not give a reason or the other
options, the record says so.

## When to write one

Write a record when a decision is hard to reverse, or when a person will later ask "why?".
Examples: a new dependency, a new listener, a new place for data, a rule for contributors. A bug
fix does not need one.

## How to write one

1. Copy [the template](template.md) to `NNNN-short-title.md`, with the next number.
2. Keep it to one page. Give the real options, also the ones that you did not choose.
3. Add it to the table above.
4. Put it in the pull request that makes the change.

## How to change one

Do not rewrite the decision in an accepted record. Write a new record. Then change the status of
the old one to `Superseded by` and a link to the new one. You can correct a link or a spelling
mistake.
