# 6. Guard each security measure with a test

- **Status:** Accepted
- **Date:** 2026-12-06

## Context

A security measure is often one line in a configuration file. A person or an agent can remove it
by accident, and nothing visibly breaks.

## Options

The sources give the choice, but do not list other options.

## Decision

`security-invariants.sh` fails when a measure disappears, and names the threat.
`mutation-test.sh` removes each measure in a copy and makes sure that the first script sees it.
Both run in CI, and the first one runs before each commit. The commit hook runs a copy from
`main`, never the files of the branch.

## Consequences

- Nobody can weaken a measure without a visible change to its test.
- A new measure needs three changes: the measure, its check and its mutation.

## Source

Made before the repository was public. The reasons come from the documentation of that time. The
copy of the hook came on 2026-12-19, after a security review showed that a branch could run code
on a reviewer's Mac.
