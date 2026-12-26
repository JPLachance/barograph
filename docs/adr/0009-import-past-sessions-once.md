# 9. Import past sessions once

- **Status:** Accepted
- **Date:** 2026-12-20

## Context

Claude Code keeps up to 30 days of sessions on the disk. barograph started with an empty
dashboard, although this history was there.

## Options

- **Start from now.** Simple, but a new user waits for days.
- **Let the reader catch up.** All the past use then appears at the moment of the install.
- **Import each value at the time when it occurred.**

## Decision

Import the history once, with its real times. First ask the database when recording began, and
import only what is older. If the database does not answer, import nothing. Give the live reader
its start position before the first value is sent, so that a new try after a failure counts nothing
twice. If the live reader already recorded from the start, it keeps its own position.

## Consequences

- The dashboard is useful on the first day.
- Nothing counts twice.
- After the import, barograph must empty the database's query cache. It uses a key that can do
  only that.

## Source

See [pull request 9](https://github.com/JPLachance/barograph/pull/9).
