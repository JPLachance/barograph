# 9. Never take over another telemetry setup

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

Claude Code sends its telemetry to one place only. Many companies already collect it. If
barograph wrote its own address in the settings, the company would silently lose its data, or
its credentials would come to barograph.

## Options

- **Do nothing on those Macs.** Safe, but the dashboard stays empty.
- **Read the session files** that Claude Code writes on the Mac. This changes no setting, but
  the format is not documented.
- **Always read the session files.** One way for all, but without the response times.

## Decision

Use one source on each Mac. If nothing else collects the telemetry, receive it. If something
does, or if we cannot be sure, change no setting and read the session files.

## Consequences

- barograph works next to a company's setup.
- A new version of Claude Code can change the files. barograph counts the lines that it does not
  know, and `barograph doctor` warns about them.

## Source

See [pull request 7](https://github.com/JPLachance/barograph/pull/7), and row O8 of the [threat
model](../security/THREAT-MODEL.md).
