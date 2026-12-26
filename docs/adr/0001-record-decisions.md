# 1. Record decisions

- **Status:** Accepted
- **Date:** 2026-12-26

## Context

People and AI agents both change barograph. The reasons for its design were in pull requests,
commit messages and conversations. A new maintainer could not find them, and could undo a
decision without knowing why it was made.

## Options

- **Keep the reasons in pull requests.** No work, but you must already know which one to read.
- **One page per decision, in the repository.** The reasons are next to the code and change with
  it.

## Decision

Write one short page for each important decision, in `docs/adr/`. Records 2 to 14 were written
on this date from the sources that each one names.

## Consequences

- You can read why something is the way it is, without asking.
- A change to an old decision needs a new record. That is more work, on purpose.

## Source

The request that led to this documentation.
