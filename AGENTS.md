# barograph: notes for AI agents

barograph records a Mac's per-process and system metrics into a local VictoriaMetrics
and shows them in Grafana. Users read the README and `docs/`; this file is only what an agent
can't easily work out from the code.

## Commands

```bash
cd exporter && swift build -c release -Xswiftc -warnings-as-errors && swift test   # exporter
scripts/tests/security-invariants.sh && scripts/tests/mutation-test.sh             # security checks
scripts/tests/common-test.sh                                                       # script behaviour
scripts/tests/local-ci.sh                                                          # everything CI runs, plus zizmor online, actionlint, Semgrep
shellcheck -x scripts/*.sh scripts/barograph scripts/tests/*.sh .githooks/pre-commit  # lint
python3 dashboards/generate.py                                                     # regenerate dashboards
python3 -I scripts/tests/docs-check.py                                             # links, index, reference pages against the code
python3 -I skills/barograph-health/scripts/health_report.py --hours 24               # health report, live data
python3 -I skills/barograph-health/scripts/claude_report.py --hours 168              # Claude Code usage report, live data
```

`scripts/tests/e2e-stack.sh` needs `brew install victoriametrics grafana telegraf`.
Install the pre-commit hook with `git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s` (the full name: a fetched tag
called `main` would win over a bare `main`; main's installer copies
main's hook into `.git/barograph-hooks`); never run the installer from the working tree,
and never point `core.hooksPath` at `.githooks`.

## Gotchas

- Security measures are enforced by `security-invariants.sh`, the pre-commit hook
  and CI. If a change weakens one on purpose, update that invariant in the same
  commit and say why. A new measure needs a new invariant plus a line in
  `mutation-test.sh` that proves the invariant catches its removal.
- The menu bar view (`barograph-menubar`) only draws. What to show and how it reads belongs
  in `MetricItems`, which has no interface code and is tested without a screen.
- Dashboard JSON is generated: edit `dashboards/generate.py`, never the JSON.
- The VictoriaMetrics password only ever travels through files
  (`curl --netrc-file "$BAROGRAPH_VAR/secrets/vm.netrc"`), never argv or output.
- `barograph install` restarts the user's running stack. Don't run it to test a change
  unless asked.
- Keep the exporter, `barograph-usage`, `scripts/claude_settings.py` and the skill
  script free of third-party dependencies, and keep every service on `127.0.0.1`.
- Claude Code usage (`barograph claude`): never write Claude Code settings while
  another setup configures its telemetry (Claude Code exports to one place, and
  user settings win over the shell); fall back to the session files. With either
  source the session-file reader also runs, for what each request carried
  (`ContextTracker`): it keeps sizes and tool names only, in memory. Keep labels
  to the allow-list in `OTLPIngest.attribution` (no emails, account or prompt ids,
  paths or text). Test the settings helper with
  `python3 -I scripts/tests/claude-settings-test.py`, the usage report with
  `python3 -I scripts/tests/claude-report-test.py`, and `barograph claude tune`
  (read-only; it shares a fixture with `ContextTracker`'s tests, keep both in step)
  with `python3 -I scripts/tests/claude-tune-test.py`. `barograph claude tune apply`
  (`scripts/claude_tune_apply.py`) is the only part of tune that writes; test it with
  `python3 -I scripts/tests/claude-tune-apply-test.py`, never against real settings.
- The repository is public: Actions minutes are free, but macOS jobs are slow, so
  run `scripts/tests/local-ci.sh` before pushing. `main` and `v*` tags are
  protected by rulesets; changes land through pull requests.
- Security findings also come from AI-assisted reviews (security-review scans), not
  only from CI. Most of them are design flaws no rule-based scanner finds. Fix
  each one with an invariant and a mutation line, as above.
- Recorded metrics are private. Issues, PRs and commits may contain aggregate
  numbers, never process lists or timelines.

- `skills/barograph-optimize` turns those reports into advice. Its thresholds live in
  `scripts/optimize.py`, model facts in `references/models.md` (dated: re-read the
  sources when a model ships). `scripts/skills.sh` links both skills on
  `barograph claude enable`. Test with `python3 -I scripts/tests/claude-optimize-test.py`.

- Documentation is part of the change: `docs/maintain/write-docs.md` says where each fact
  goes and how to write it. Each fact has one page. Commands, settings and metrics must
  match `docs/reference/` (`docs-check.py`, in CI).
- Read `docs/adr/README.md` before you change a design. A decision that is hard to
  reverse needs a new record in the same pull request; never rewrite an accepted one.

## Design before code, then one review

Review loops come from design flaws found after the code exists. Before coding a
change that adds state (files, fields, limits, processes, hand-overs), write a
short design note: what must always hold (each request counted once, a retry
never resends what was accepted, the password never reaches argv), every piece of
new state and what happens if it is missing, stale, half-written or written by
two copies, a failure walk (a crash before, during and after each write, send,
rename and process stop), each limit, and the inputs that look alike (JSON 0 and
1 against booleans, since Swift's `is Bool` takes both; macOS's own Python 3.9).
Choose the simplest design that keeps every invariant, reusing tested behaviour
(the reader's restart path, existing file formats) over new state. Write one test
per invariant, with limits set tiny and a failure injected at each step.

Before every push, run `scripts/tests/local-ci.sh` and review the whole branch
once (`/code-review high <base>..HEAD`); fix findings by class. At most two
review passes per push: a second-pass finding in code the first pass's fixes
added means the design is wrong, so simplify instead of patching. Push once per
round, and list the review threads again a few minutes after pushing.

CodeRabbit (`.coderabbit.yaml`) reviews at full depth. It may approve a pull
request, but only while the settings in `docs/security/CODERABBIT.md` are in place: if a
review's `Source mode` is `Auto` or `Trusted PR override`, tell the maintainer and follow
the steps there. It never approves a pull request that touches the paths under `overrides` (CI, the Git hook, the checks, the
guidelines, its own rules). It doesn't start by itself while the repository has fewer
than 10 stars: after each push, once CI is green, comment `@coderabbitai review`. Its
approval never replaces the maintainer's review.

## Questions about a Mac's health, barograph's overhead or Claude Code usage

Follow `skills/barograph-health/SKILL.md`. On Macs with 16 GB of memory or less,
recommend the settings in `docs/use/small-mac.md` (on-demand Grafana, 30 s interval).
