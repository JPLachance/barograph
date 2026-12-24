# CodeRabbit approvals

CodeRabbit reviews pull requests. This page is about its approvals: what they may
rest on, and the settings outside this repository that make that true.

## What must hold

1. A branch never supplies the policy that decides whether it is approved.
2. No pull request merges before the required checks pass on its latest commit, whatever
   CodeRabbit said and whoever merges.
3. An approval from CodeRabbit is never enough to merge.

`.coderabbit.yaml` can't do this alone. By default CodeRabbit reviews a branch of this
repository with that branch's copy of the file, and it doesn't wait for GitHub Actions
before it approves. So `auto_approvals.enabled` stays `false` until 1 and 2 are set up.

| Layer | Where | Holds | If it is lost |
|---|---|---|---|
| Pinned configuration | CodeRabbit, web | 1 | the next layer still withholds approval from any branch that edits the policy |
| Global overrides | CodeRabbit, web | 1 | the pin still holds |
| Ruleset "main checks" | GitHub | 2 | the `main` ruleset still asks for the checks, but an admin can bypass it |
| Code owner review | GitHub, `main` ruleset | 3 | don't remove it |

## Set up, in this order

`main` needs its own `.coderabbit.yaml` (with approvals off) before step 2 pins it.

1. **Require the checks from everyone.** In
   [Rules](https://github.com/JPLachance/barograph/settings/rules), choose
   New ruleset > Import a ruleset, and pick
   [main-checks.json](../../.github/rulesets/main-checks.json). It has no bypass list, so
   a pending or failed check also stops an admin. Leave the `main` ruleset as it is: it
   also asks for CodeQL's checks, which don't run on a fork's pull request, so an admin
   must stay able to pass over those.
2. **Pin the configuration.** In [CodeRabbit](https://app.coderabbit.ai), open
   Review > Review settings, select barograph, then Configuration source. Choose
   "Default branch", turn off "Allow configuration changes from trusted PRs" and save.
3. **Add the global overrides.** In Review > Review settings > Organization defaults, set
   View mode to "Global overrides" and add the YAML below. It applies to every repository
   of the account and can only withhold an approval, never give one. CodeRabbit puts it on
   top of any file, comment or description.
4. **Confirm.** On an open pull request, comment `@coderabbitai configuration`. The lines
   below must name "Organization global overrides" as their source. In the next review,
   "Run configuration" must say `Source mode: Default branch`.
5. **Turn approvals on.** Only then set `enabled: true` in `.coderabbit.yaml`, on `main`
   through a pull request, with the new checksum (`CR_SHA`) in
   `scripts/tests/security-invariants.sh`.

```yaml
reviews:
  auto_approvals:
    allow_author_approval: false
    overrides:
      - enabled: false
        paths:
          - "**/.*"
          - "**/.*/**"
          - .github/**
          - .githooks/**
          - .coderabbit.yaml
          - "**/AGENTS.md"
          - "**/AGENT.md"
          - "**/CLAUDE.md"
          - "**/GEMINI.md"
          - "**/REVIEW.md"
          - "**/SKILL.md"
          - CONTRIBUTING.md
          - SECURITY.md
          - docs/security/**
          - scripts/install-hooks.sh
          - scripts/sbom_audit.py
          - scripts/tests/common-test.sh
          - scripts/tests/e2e-stack.sh
          - scripts/tests/local-ci.sh
          - scripts/tests/mutation-test.sh
          - scripts/tests/security-invariants.sh
          - scripts/tests/semgrep.sh
          - sbom/reviewed.json
```

If a review ever says `Source mode: Auto`, set `enabled` back to `false` (and `CR_SHA` with it)
and repeat step 2.

## What remains

- CodeRabbit has no setting that makes it wait for GitHub Actions. An approval can show
  while a check is still running or has failed. A required check then still stops the merge.
- The two CodeRabbit settings live in its web app. Nothing in this repository can enforce
  them; step 4 is how to look.
- An admin can still edit or disable a ruleset. That takes a deliberate change in
  GitHub's settings, not a click on the merge button.
- The checks run from the pull request's own branch, so a change to a check judges
  itself. CodeRabbit never approves a change to the security checks above; it may approve
  one to other tests. A maintainer reads both.
- A pull request can merge on checks that ran before another one merged. The checks run
  again on `main` after each merge.

Sources, read 2026-12-24:
[configuration branch](https://docs.coderabbit.ai/configuration/branch),
[code guidelines](https://docs.coderabbit.ai/knowledge-base/code-guidelines),
[enforcing settings](https://docs.coderabbit.ai/configuration/guides/enforce),
[automatic approvals](https://docs.coderabbit.ai/pr-reviews/automatic-approvals),
[GitHub rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository).
