# CodeRabbit approvals

CodeRabbit reviews pull requests. This page is about its approvals: what they may
rest on, and the settings outside this repository that make that true.

## What must hold

1. A branch never supplies the policy that decides whether it is approved.
2. No pull request merges before the required checks pass on its latest commit, whatever
   CodeRabbit said and whoever merges.
3. An approval from CodeRabbit is never enough to merge what others wrote, or what judges a change.

`.coderabbit.yaml` can't do this alone. By default CodeRabbit reviews a branch of this
repository with that branch's copy of the file, and it doesn't wait for GitHub Actions
before it approves. So `auto_approvals.enabled` is `true` only while the settings below
are in place.

On its own, it approves when the latest commit is reviewed, no major or critical finding is open, merge
risk is moderate or lower and the error-mode checks in `.coderabbit.yaml` pass. It never
approves a change to the paths in the YAML below, and authors can't tell it to approve
their own pull request.

GitHub counts the code owner's review as given when the owner opened the pull request. Claude's sessions
open theirs in the maintainer's name. So there, CodeRabbit's approval meets the review rule: GitHub shows
"approved" although no person read the change.

| Layer | Where | Holds | If it is lost |
|---|---|---|---|
| Pinned configuration | CodeRabbit, web | 1 | the next layer still withholds approval from any branch that edits the policy |
| Global overrides | CodeRabbit, web | 1 | the pin still holds |
| Ruleset "main checks" | GitHub | 2 | the `main` ruleset still asks for the checks, but an admin can bypass it |
| Code owner review | GitHub, `main` ruleset | 3, for pull requests by others | don't remove it |
| Paths without approval | the YAML below | 3, for the maintainer's own pull requests | read such a pull request before you merge it |

## Set up, in this order

These steps are done for this repository. To redo them, or to set up a fork or another
account, first set `enabled: false` in `.coderabbit.yaml` on `main`.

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
3. **Add the global overrides.** In Review > Review settings > Organization defaults, open
   Global overrides > Policy YAML and paste the YAML below (it is in CodeRabbit's V3 format;
   `.coderabbit.yaml` is V2, where the same keys sit one level higher). It applies to
   every repository of the account and can only withhold an approval, never give one.
   CodeRabbit puts it on top of any file, comment or description.
4. **Confirm.** On an open pull request that edits `.coderabbit.yaml`, comment
   `@coderabbitai configuration` and nothing else. It must use the file from `main`, not
   from the pull request, and name "Organization global overrides" as the source of the
   lines below. Any other pull request looks right even while the switch in step 2 is on.
5. **Turn approvals on.** Only then set `enabled: true` in `.coderabbit.yaml`, on `main`
   through a pull request, with the new checksum (`CR_SHA`) in
   `scripts/tests/security-invariants.sh`.

```yaml
version: 3
reviews:
  behavior:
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
            - "**/*Package.swift"
            - "**/Package@*.swift"
            - "**/Package.resolved"
            - "**/*SecurityTests.swift"
            - scripts/factory/**
            - scripts/install-hooks.sh
            - scripts/sbom_audit.py
            - "scripts/tests/**/*.sh"
            - scripts/tests/claude-settings-test.py
            - scripts/tests/dashboard-check.py
            - scripts/tests/docs-check.py
            - scripts/tests/docs-check-test.py
            - scripts/tests/factory-test.py
            - scripts/tests/owner-text-test.py
            - scripts/tests/owner_text.py
            - scripts/tests/proof.py
            - scripts/tests/proof-test.py
            - scripts/tests/sbom-audit-test.py
            - scripts/tests/scorecard.py
            - scripts/tests/scorecard-test.py
            - sbom/reviewed.json
```

If a review's `Source mode` is ever `Auto` or `Trusted PR override`, branches supply their
own rules again, and turning approvals off on `main` doesn't reach them. In this order:

1. Add `enabled: false` under `auto_approvals` in the global overrides. It stops new
   approvals everywhere.
2. Dismiss the approvals CodeRabbit already gave on open pull requests.
3. Repeat steps 2 and 4 above for every repository on the account, since they share that
   line, then remove it.

## Who can cost money

CodeRabbit has no setting that lets only one person start its work on a repository owned by
a user account, and its docs don't say that strangers can't. So the limit is on the money:

- Keep "Pay as you go file reviews" off in
  [Usage-based add-on](https://app.coderabbit.ai/settings/subscription?tab=usage), and
  don't activate billing or paid Agent usage. Reviews of public repositories need neither.
- During a trial, going over the review limit can turn pay-as-you-go to "Automatic", with
  no cap. It bills once a paid plan starts, so check it before choosing one.
- For paid reviews, use "On demand" with a spending cap: only people with a seat can
  approve one. Give out seats by hand.

## What remains

- CodeRabbit has no setting that makes it wait for GitHub Actions. An approval can show
  while a check is still running or has failed. A required check then still stops the merge.
- Someone other than the author can comment `@coderabbitai approve`, and the docs don't
  say that it takes write access. It resolves CodeRabbit's findings and skips its error-mode
  checks; the merge-risk limit and the paths above still hold. A review started with
  `--with-config` may also change settings that the global overrides don't hold. So an
  approval is a hint, never a reason to skip the maintainer's review.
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
[review commands](https://docs.coderabbit.ai/reference/review-commands),
[usage-based reviews](https://docs.coderabbit.ai/management/usage-based-addon),
[plans](https://docs.coderabbit.ai/management/plans),
[configuration branch](https://docs.coderabbit.ai/configuration/branch),
[code guidelines](https://docs.coderabbit.ai/knowledge-base/code-guidelines),
[enforcing settings](https://docs.coderabbit.ai/configuration/guides/enforce),
[automatic approvals](https://docs.coderabbit.ai/pr-reviews/automatic-approvals),
[GitHub rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository).
