# 2. Keep everything on this Mac

- **Status:** Accepted
- **Date:** 2026-12-06

## Context

The history shows which apps a person used, and when. Other accounts, and web pages in the
browser, can send requests to a program that listens on the same Mac. VictoriaMetrics has no
password by default, so a web page could read, change or delete the history.

## Options

- **No password,** because the services listen only on `127.0.0.1`. This does not stop a web
  page or another account.
- **A password on the database,** and Grafana without a login.
- **A login for Grafana too.** The threat model keeps it as a possible addition for shared Macs.

## Decision

All services listen only on `127.0.0.1`, and barograph sends nothing off the Mac by itself.
Only the user can start [the exceptions](../explain/privacy.md#where-it-goes). VictoriaMetrics needs a random password, which goes only through files that the user alone can read. Grafana has
no login, but no administrator account that works, and it refuses other site names.

## Consequences

- A person installs barograph and never sees a password.
- Another account on the same Mac can read the dashboards. We accept this for a Mac with one
  user, and [Privacy](../explain/privacy.md) says so.

## Source

Made before the repository was public. The reasons come from the documentation of that time. See
also the [threat model](../security/THREAT-MODEL.md), rows V1 to V9 and G1 to G10.
