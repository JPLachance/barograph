# 15. Organize the documentation by task

- **Status:** Accepted
- **Date:** 2026-12-26

## Context

The README had more than 700 lines. It was the guide, the reference, the explanation and the
developer manual at the same time. A new user could not see what to do first, and the same fact
was in several places.

## Options

- **A shorter README only.** The details would have no place.
- **A documentation website.** Better search, but one more thing to build, host and secure.
- **Pages in the repository, by type of need.** GitHub shows them as they are.

## Decision

Follow [Diátaxis](https://diataxis.fr): separate pages to do, to look up and to understand. Add
a part for maintainers, and these records. The README only helps a person decide and install.
Write in simple English, and write each fact once. A program checks the links and the reference
pages against the code.

## Consequences

- A person finds a page by what they want to do.
- A change to a command, a setting or a metric fails CI until its page is correct.
- There is no search other than GitHub's.

## Source

The request for this documentation, and [Write documentation](../maintain/write-docs.md).
