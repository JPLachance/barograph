# Develop

Do the [setup in CONTRIBUTING.md](../../CONTRIBUTING.md#set-up) first. To find the right file,
use [Architecture](architecture.md).

## Test your change

You do not have to install your change to test it. The tests use other ports and a temporary
home folder.

| You changed | Run |
|---|---|
| Swift | `cd exporter && swift build -c release -Xswiftc -warnings-as-errors && swift test` |
| A shell script | `scripts/tests/common-test.sh`, and `shellcheck -x` on the file |
| The desktop widgets | The Swift tests, then `scripts/tests/widget-app-test.sh` from the root of the repository. To see each widget as a picture, set `BAROGRAPH_RENDER_DIR` to a folder for `swift test --filter Pictures`. |
| Python | The test with the same name in `scripts/tests/`, and `scripts/tests/python-compat.sh /usr/bin/python3` |
| Swift, without a Mac | `scripts/tests/linux-swift.sh`. It leaves out the exporter and the menu bar view. |
| A dashboard | `python3 dashboards/generate.py`, then commit the JSON too |
| A dashboard's queries, on Linux | `scripts/tests/demo-stack.sh python3 -I scripts/tests/dashboard-check.py` |
| Documentation | `python3 -I scripts/tests/docs-check.py` |
| A security measure | `scripts/tests/security-invariants.sh && scripts/tests/mutation-test.sh` |
| Installation, Grafana or VictoriaMetrics settings | `(cd exporter && swift build -c release) && scripts/tests/e2e-stack.sh`, which starts the real programs. On Linux with Docker, only `scripts/tests/e2e-stack.sh`, and not as root. |
| A shell script or Python, without a Mac | `scripts/tests/bash-3.2.sh bash scripts/tests/common-test.sh`, or `scripts/tests/python-3.9.sh` |

A stand-in for a program, such as a made-up VictoriaMetrics, must calculate its answer from the query that it gets, or refuse the
query. If it knows the answer by itself, the test also passes with a wrong query. To see which mistakes your Python tests do not
notice, commit, then run `python3 -I scripts/tests/proof.py origin/main`: it changes the operators and numbers in your lines, one
at a time.

Before you push, run everything:

```bash
scripts/tests/local-ci.sh
```

It takes about 35 minutes, most of it for the mutation test. With `--quick`, it skips the end-to-end test. On Linux with Docker, it runs
all that does not need a Mac.

To see what the exporter measures, without a database:

```bash
cd exporter && swift build -c release && .build/release/barograph-exporter --once
```

## See it with made-up data

On Linux with Docker, `scripts/tests/demo-stack.sh COMMAND` starts barograph's dashboards with made-up data,
runs your command, then deletes everything. With `bash` as the command, you can look around: `$BAROGRAPH_URL` is
the address of the dashboards.

## Try it for real

`scripts/install.sh`, from your clone, replaces the barograph that runs on your Mac with your
version. It keeps the data. To go back, run the same script from `main`.

If you use the [root exporter](../use/root-exporter.md), also run its install command, each time:
`install.sh` does not replace it.

## Change a dashboard

Try the change in Grafana first. Then write it in `dashboards/generate.py` and run it. Grafana
loads the new files within 30 seconds, and **this overwrites what you changed in the browser**.

## Change a security measure

A *security measure* is a setting or a check that stops an attack. Examples: a Grafana option, a
flag of VictoriaMetrics, a file permission.

`security-invariants.sh` fails if a measure disappears. `mutation-test.sh` removes each measure
in a copy, and fails if `security-invariants.sh` does not see it.

| You want to | Do this in one commit |
|---|---|
| Add a measure | Add the measure, a check in `security-invariants.sh`, and a line in `mutation-test.sh` that removes it |
| Remove or weaken one | Change the measure and its check. Give the reason in the commit message. |

Then update the [threat model](../security/THREAT-MODEL.md).

## The pre-commit hook

The hook does the security checks before each commit. It runs a copy of `main`'s version from
`.git/barograph-hooks`. It never runs the files that you commit: a branch from another person
could then run any code on your Mac.

So:

- Install it only with [the command in CONTRIBUTING.md](../../CONTRIBUTING.md#set-up), and run
  that command again when the hook changes on `main`.
- Never run `install-hooks.sh` from your working tree.
- Never point `core.hooksPath` at `.githooks`.
- Keep `refs/heads/main` in the command. The short name `main` could also be a tag from another
  repository.

## What CI does

| Check | When |
|---|---|
| Security invariants, mutation test, script and Python tests | Every pull request |
| Lint, dashboards, documentation, licenses | Every pull request |
| Workflow security (zizmor), secrets (TruffleHog), code (Semgrep) | Every pull request |
| CodeQL for Python and GitHub Actions | Every pull request and each week, through GitHub's default setup. It is a setting on GitHub, not a workflow in this repository. |
| CodeQL for Swift, in [swift-scan.yml](../../.github/workflows/swift-scan.yml). A finding makes the check red. It is not in GitHub's Security tab. | Pull requests that change the Swift code, and two times each week. It needs a Mac: CodeQL cannot read Swift on Linux. |
| Swift that does not need a Mac, the dashboards' queries and the end-to-end test, on Linux | Every pull request |
| Everything that needs a Mac, in [macos.yml](../../.github/workflows/macos.yml): the exporter, the menu bar view, and the scripts with macOS's own tools | Pull requests that change `exporter/`, `scripts/barograph`, a shell script in `scripts/`, `common-test.sh` or `e2e-stack.sh`, and two times each week |
| OpenSSF Scorecard | Each week, and on `main` |
| Record of what each job contacts (Harden-Runner) | Every job, except the release and the factory |

GitHub has few Macs for public repositories. A job that gets none stops after 15 minutes, and says nothing about the
change. So put a new check on Linux if it can run there. No Mac job is a required check of `main`.

Do not add your own Mac as a runner. The repository is public, so a pull request could then run a stranger's code on it.

## See what CI contacts

[Harden-Runner](https://github.com/step-security/harden-runner), by the company StepSecurity, is the
first step of each job. It runs in *audit* mode: it records, and does not limit what the job may contact.
It has one exception: on Linux it also blocks the addresses on StepSecurity's list of known attacks.

It records each address that a step contacts, the program that did it, and changes to our source files
during the job. This shows an attack that no scan of the code can show: an action or a tool that was
good yesterday, and today sends what it finds to a stranger.

To see the record:

1. Open a run on GitHub, and select its summary.
2. Follow the link of Harden-Runner. You do not have to sign in.
3. Look at *Network Events*. Ask of each address: does this step need it?

After about 100 runs of a job, StepSecurity knows its usual addresses and marks a new one. The free plan
does not send an alert, so look at the page.

Know these limits:

- **The record is public,** like the logs of our CI. It goes to StepSecurity's servers.
- **`release.yml` and `factory.yml` do not use it.** It is a third party's program that runs as root and
  gets the job's token. Those jobs hold a key, or can change the repository. The gate of the factory uses
  only `actions/checkout` and our own code.
- **Its program for macOS is not open source.** The one for Linux is, except during a trial of StepSecurity's
  paid plan. That one also records the method and the address of HTTPS requests.
- **It is free only for public repositories** on GitHub's own runners.

`security-invariants.sh` fails if a job does not start with it, or if `release.yml` or `factory.yml` does.

## See what the Swift scan found

GitHub's logs are public. For a pull request, the log shows each finding. For `main`, it shows only their number,
because the weakness is not corrected yet. To see them, scan on your Mac. Nobody has tried these commands yet:

```bash
brew install codeql jq
db="$(mktemp -d /tmp/barograph-swift.XXXXXX)"  # CodeQL splits a path that has a space
codeql database create "$db/swift" --language=swift --source-root=exporter \
  --command="swift build --scratch-path $db/build"
codeql database analyze "$db/swift" --download --format=sarif-latest --output="$db/swift.sarif" \
  codeql/swift-queries:codeql-suites/swift-security-extended.qls
scripts/tests/sarif-check.sh "$db/swift.sarif"
```

## Look for new security problems

These checks stop old problems from coming back, and find known patterns. They do not find a bad
design. Before a release, also do a review that reasons about the code, for example with
`/security-review` in Claude Code. Fix each finding as a new measure.
