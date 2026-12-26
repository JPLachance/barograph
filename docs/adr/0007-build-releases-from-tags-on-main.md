# 7. Build releases from tags on main

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

People run our program, some of them as root. They need a way to know that a file came from this
code. Also, a tag that anyone could push would publish a release.

## Options

The sources give the choice, but do not list other options.

## Decision

GitHub's rules let only administrators create a `v*` tag, and block changes to it. The workflow
refuses a commit that is not on `main`. It builds the program, and signs a statement of where
and how it was built (SLSA provenance) and a list of its components (SBOM).

## Consequences

- Anyone can verify a release with [one command](../../SECURITY.md#verifying-a-release).
- A wrong release needs a new version.

## Source

The [threat model](../security/THREAT-MODEL.md), rows C6 and C11, and the [release
guide](../maintain/release.md).
