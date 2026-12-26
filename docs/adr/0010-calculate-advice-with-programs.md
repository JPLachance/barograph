# 10. Calculate advice with programs

- **Status:** Accepted
- **Date:** 2026-12-22

## Context

barograph can say what to change to use fewer Claude tokens. Most advice about tokens has no
measurement behind it, and some of it makes the results worse without saying so. An analysis by
Claude also uses tokens.

## Options

The sources give the choice, but do not list other options.

## Decision

Programs calculate every number and write how sure it is: measured, modeled or to test. The
skills only choose, explain and ask. Reports never write. A change to Claude Code's settings needs
`--yes`, and can be undone. `pin` and `unpin` need no `--yes`: they change only barograph's list.

## Consequences

- The same data gives the same advice.
- There is no saving in the report for something that we did not measure or model.

## Source

See [pull request 14](https://github.com/JPLachance/barograph/pull/14), [pull request
22](https://github.com/JPLachance/barograph/pull/22) and the [barograph-optimize
skill](../../skills/barograph-optimize/SKILL.md).
