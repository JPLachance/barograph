# barograph: notes for AI agents

barograph records a Mac's per-process and system metrics into a local VictoriaMetrics
and shows them in Grafana. Users read the README; this file is only what an agent
can't easily work out from the code.

## Commands

```bash
cd exporter && swift build -c release -Xswiftc -warnings-as-errors && swift test   # exporter
scripts/tests/security-invariants.sh && scripts/tests/mutation-test.sh             # security checks
scripts/tests/common-test.sh                                                       # script behaviour
scripts/tests/local-ci.sh                                                          # everything CI runs, plus zizmor online, actionlint, Semgrep
shellcheck -x scripts/*.sh scripts/barograph scripts/tests/*.sh .githooks/pre-commit  # lint
python3 dashboards/generate.py                                                     # regenerate dashboards
python3 -I skills/barograph-health/scripts/health_report.py --hours 24               # health report, live data
```

`scripts/tests/e2e-stack.sh` needs `brew install victoriametrics grafana telegraf`.
Install the pre-commit hook with `git show main:scripts/install-hooks.sh | bash -s` (main's installer copies
main's hook into `.git/barograph-hooks`); never run the installer from the working tree,
and never point `core.hooksPath` at `.githooks`.

## Gotchas

- Security measures are enforced by `security-invariants.sh`, the pre-commit hook
  and CI. If a change weakens one on purpose, update that invariant in the same
  commit and say why. A new measure needs a new invariant plus a line in
  `mutation-test.sh` that proves the invariant catches its removal.
- Dashboard JSON is generated: edit `dashboards/generate.py`, never the JSON.
- The VictoriaMetrics password only ever travels through files
  (`curl --netrc-file "$BAROGRAPH_VAR/secrets/vm.netrc"`), never argv or output.
- `barograph install` restarts the user's running stack. Don't run it to test a change
  unless asked.
- Keep the exporter and the skill script free of third-party dependencies, and keep
  every service on `127.0.0.1`.
- The repository is public: Actions minutes are free, but macOS jobs are slow, so
  run `scripts/tests/local-ci.sh` before pushing. `main` and `v*` tags are
  protected by rulesets; changes land through pull requests.
- Security findings also come from AI-assisted reviews (security-review scans), not
  only from CI. Most of them are design flaws no rule-based scanner finds. Fix
  each one with an invariant and a mutation line, as above.
- Recorded metrics are private. Issues, PRs and commits may contain aggregate
  numbers, never process lists or timelines.

## Questions about a Mac's health or barograph's overhead

Follow `skills/barograph-health/SKILL.md`. On Macs with 16 GB of memory or less,
recommend the README's memory-limited install (on-demand Grafana, 30 s interval).
