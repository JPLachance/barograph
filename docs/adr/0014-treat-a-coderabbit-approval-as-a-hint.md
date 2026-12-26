# 14. Treat a CodeRabbit approval as a hint

- **Status:** Accepted
- **Date:** 2026-12-24

## Context

CodeRabbit is a service that reviews pull requests with AI. It can also approve them. But at
first it read its rules from the branch that it reviewed, so a branch could loosen its own
rules. It does not wait for CI. Another person can possibly ask it to approve.

## Options

- **Keep approvals off.**
- **Turn them on, and let them count for a merge.**
- **Turn them on, as information only.**

## Decision

First keep approvals off, until CodeRabbit reads its rules from `main` only and a GitHub rule
stops every merge while a required check fails. Then turn them on, as information. A maintainer
still reviews every change. CodeRabbit never approves a change to CI, the security checks or its
own rules.

## Consequences

- A small change gets a fast second opinion.
- Part of the protection is on CodeRabbit's website, so we must check it by hand. [CodeRabbit
  approvals](../security/CODERABBIT.md) has the steps.

## Source

See [pull request 25](https://github.com/JPLachance/barograph/pull/25) and [pull request
28](https://github.com/JPLachance/barograph/pull/28).
