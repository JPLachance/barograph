# 6. Receive Claude Code's telemetry ourselves

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

Claude Code can export its usage with OpenTelemetry, a standard protocol. Something on the Mac
must receive it. Each record also contains an email address and account numbers, which we do not
want to store.

## Options

- **The OpenTelemetry Collector.** Well known, but it has no Homebrew formula and brings
  hundreds of components.
- **A listener in Telegraf.** No new program, but it can only identify the sender with
  certificates, and our rule is that Telegraf does not listen.
- **Our own receiver.** More code to maintain.

## Decision

Write a small receiver in Swift, in `barograph-usage`. It needs a token, accepts only this Mac,
and keeps only a fixed list of labels.

## Consequences

- The receiver drops email addresses, account numbers, prompts and paths. It keeps the names of
  skills, plugins, agents, MCP servers and tools, also the names that the user chose. The names of
  project folders are recorded too, but they come from the session files.
- We added no program from another project.
- We maintain a decoder for the protocol, and test it with random input.

## Source

See [pull request 7](https://github.com/JPLachance/barograph/pull/7).
