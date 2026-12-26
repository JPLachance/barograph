# 3. Make root optional

- **Status:** Accepted
- **Date:** 2026-12-06

## Context

macOS lets a normal program measure only the processes of its own user. Power values from
Apple's `powermetrics` also need root. But a program that runs as root can harm the whole Mac if
someone takes control of it.

## Options

The sources give the choice, but do not list other options.

## Decision

Everything runs as the user. One separate script installs the exporter as root. It copies the
program to a folder that only root can change, so nobody else can replace the program that runs.

## Consequences

- The first install needs no password.
- The root exporter has its own copy of the program and of its settings. After an update, the
  user must install it again.

- The install script itself runs as root from the user's folder. Row R5 of the [threat
  model](../security/THREAT-MODEL.md) accepts this risk.

## Source

Made before the repository was public. The reasons come from the documentation of that time. See
also the [threat model](../security/THREAT-MODEL.md), section 5.
