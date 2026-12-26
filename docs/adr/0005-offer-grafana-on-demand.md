# 5. Offer Grafana on demand

- **Status:** Accepted
- **Date:** 2026-12-06

## Context

Grafana used about half of barograph's CPU and most of its wakeups, even with no dashboard open.
This matters on a laptop with a small battery or little memory.

## Options

- **Always run Grafana.** The dashboards open at once.
- **Run it only while someone uses it.** Lighter, but the dashboards take a few seconds to open.

## Decision

Always run it by default. With `BAROGRAPH_GRAFANA_MODE=on-demand`, `barograph` starts it, and it
stops after 30 minutes without use. The documentation recommends this mode for Macs with 16 GB
of memory or less.

## Consequences

- Recording never stops, because it does not need Grafana.
- A small service checks each minute if Grafana is in use. For this it reads Grafana's own
  metrics. They were open to all local programs, so since 2026-12-19 they are off, except in
  this mode, where they need a password.

## Source

Made before the repository was public. The reasons come from the documentation of that time.
[What it costs](../explain/costs.md) has the measurements. The threat model has the metrics
problem, row G10.
