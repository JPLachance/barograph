# 2. Combine proven tools with a native exporter

- **Status:** Accepted
- **Date:** 2026-12-06

## Context

barograph must record what each app does, keep weeks of history and show it. General collectors
were made for Linux. On a Mac, most of them report resident memory, which says little because
macOS compresses memory.

## Options

- **A general collector only,** such as node_exporter, Telegraf's process plugin or
  OpenTelemetry. Its values do not match what macOS shows.
- **Our own exporter for what is special to macOS,** and existing tools for the rest.

## Decision

Use VictoriaMetrics to store, Grafana to draw and Telegraf for the usual system values. Homebrew
installs them, and we do not change them. Write one small Swift program, `barograph-exporter`,
that reads what macOS itself uses. It has no third-party dependencies.

## Consequences

- The values match Activity Monitor.
- We maintain little code, but we depend on the releases of three other projects.
- The exporter calculates speeds itself, so a process number that macOS uses again does not make
  a false spike.

## Source

Made before the repository was public. The reasons come from the documentation of that time.
They do not say which other databases or dashboards were compared.
