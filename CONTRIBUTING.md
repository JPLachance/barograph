# Contributing to barograph

Thanks for helping. barograph is small on purpose: a native exporter, a few shell
scripts and generated dashboards around three Homebrew components. Contributions
that keep it that way are the easiest to accept.

This page has the setup and the rules. For the rest, read:

- [Architecture](docs/maintain/architecture.md): where things are, and what must always be true.
- [Develop](docs/maintain/develop.md): how to test each type of change.
- [Write documentation](docs/maintain/write-docs.md): where each fact goes.
- [Decision records](docs/adr/README.md): why barograph is built this way.

Please follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues
privately, as [SECURITY.md](SECURITY.md) describes, never in a public issue.

## Good first contributions

- Per-process network metrics.
- Testing on Intel Macs and older macOS versions (13 and 14), with your
  `barograph doctor` and `barograph status` output in the issue.
- New dashboard panels.
- Fuzzing `MetricSink` and the `powermetrics` parser.

Open an issue before a large change, so we can agree on the approach first.

## Set up

You need a Mac, [Homebrew](https://brew.sh) and the Xcode Command Line Tools.

```bash
git clone https://github.com/JPLachance/barograph.git
cd barograph
brew install shellcheck gitleaks zizmor actionlint semgrep          # checks
brew install victoriametrics grafana telegraf                        # end-to-end test
git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s                     # pre-commit hook
```

The pre-commit hook runs from `.git/barograph-hooks`, a copy of `main`'s hook. Never
run the installer from your working tree, and never point `core.hooksPath` at
`.githooks`: [Develop](docs/maintain/develop.md#the-pre-commit-hook) explains why.

`scripts/install.sh` restarts a running barograph stack. You don't need it to work on
the code: the tests below run against spare ports and a temporary `HOME`.

## Before you open a pull request

```bash
scripts/tests/local-ci.sh      # every CI check, on your Mac (add --quick to skip the end-to-end test)
```

While you work, run only the tests [for the part that you changed](docs/maintain/develop.md#test-your-change).

## Rules of the road

- **Tests come with the change.** A bug fix adds a test that fails without it. A new
  feature adds unit tests (exporter), behaviour tests (`scripts/tests/common-test.sh`)
  or an end-to-end check (`scripts/tests/e2e-stack.sh`), whichever reaches it.
- **Security measures are guarded.** Removing or weakening one (a Grafana setting, a
  VictoriaMetrics flag, a check in a script) fails the invariants.
  [Change a security measure](docs/maintain/develop.md#change-a-security-measure) says what to do.
- **Documentation comes with the change.** Correct each page that your change makes
  wrong. An important decision needs a [decision record](docs/adr/README.md#when-to-write-one).
- **Dashboards are generated.** Edit `dashboards/generate.py`, never the JSON.
- **No third-party dependencies** in the exporter or the skill scripts.
- **Everything stays on `127.0.0.1`.** No telemetry, no network calls off the Mac.
- **Secrets travel through files**, never on a command line or in output.
- **Recorded metrics are private.** Issues, pull requests and commits may quote
  aggregate numbers, never process lists or timelines from your Mac. Redact
  `barograph status` and `barograph doctor` output if it shows anything you would not post.
- Add a line under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md) for anything a
  user would notice.

## Pull requests

- A maintainer reads your change before any check runs, so the first checks can take some days to start.
- One topic per pull request, with a clear title in the imperative ("Add …", "Fix …").
- `main` takes changes only through pull requests, with green checks and a
  maintainer's review. Commits must be signed
  ([how to](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits)).
- CodeRabbit may review your pull request. [CODERABBIT.md](docs/security/CODERABBIT.md)
  says when it may approve one, and [.coderabbit.yaml](.coderabbit.yaml) has every rule.
  To ask for a review, comment `@coderabbitai review`.
  A maintainer still reviews every change before it merges.
- Maintainers squash-merge, so the pull request title becomes the commit message.

## Releases

Maintainers follow [Release](docs/maintain/release.md). To verify a release, see
[SECURITY.md](SECURITY.md#verifying-a-release).

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE), the project's license.
