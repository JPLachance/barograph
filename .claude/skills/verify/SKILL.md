---
name: verify
description: Prove that a change to barograph works, by running it and looking at the result, in the cloud or on a Mac. Use after you change code, a dashboard, a skill or a script in this repository, and before you say that it is done.
---

# Verify a change

Tests that pass are not enough. Run what you changed, and look at it as a user would.

## 1. Prepare a cloud session

On a Mac, skip this step: `CONTRIBUTING.md` has the setup.

```bash
docker info >/dev/null 2>&1 || (sudo dockerd >/tmp/dockerd.log 2>&1 &)
python3 -m venv /tmp/checks && /tmp/checks/bin/pip install --quiet shellcheck-py actionlint-py zizmor
export PATH="/tmp/checks/bin:$PATH"
```

## 2. Run the part that you changed

| You changed | Do this | Then look at |
|---|---|---|
| Swift for Claude Code usage or metric items | `scripts/tests/linux-swift.sh` | The test that you added |
| A shell script, or a setting of Grafana, VictoriaMetrics or Telegraf | `scripts/tests/bash-3.2.sh bash scripts/tests/common-test.sh` (on a Mac: `/bin/bash scripts/tests/common-test.sh`), then `scripts/tests/e2e-stack.sh` as a user other than root | The lines of `barograph doctor` |
| A dashboard | `scripts/tests/demo-stack.sh python3 -I scripts/tests/dashboard-check.py`, then `scripts/tests/demo-stack.sh node scripts/tests/screenshot.js UID /tmp/dashboard.png`. UID is the changed dashboard: `barograph-overview`, `barograph-processes` or `barograph-claude` | The picture: open it, and read each panel that you changed |
| The health report | `scripts/tests/demo-stack.sh python3 -I skills/barograph-health/scripts/health_report.py --hours 6` | The numbers, against `docs/images/demo_data.py` |
| Another Python script | Its test in `scripts/tests/`, then the script itself | Its output |
| A skill's instructions | Its cases in `evals/`: [how](../improve/tasks/skills.md) | The answer that a user gets |
| Something that these cannot show | A real Mac, step 4 | |

`demo-stack.sh` runs barograph's real dashboards with made-up data, and deletes everything when
its command ends. It needs Docker on Linux: on a Mac, do these checks in a cloud session. If the made-up data does not have what you need, add it to
`docs/images/demo_data.py`.

## 3. Run every check

`scripts/tests/local-ci.sh`. It leaves out what the computer does not have, and says
so. In a cloud session, that is the Mac's part, Semgrep and the search for secrets: CI does these on the
pull request.

## 4. Use a Mac

Linux cannot run `barograph-exporter`, the menu bar view, the desktop widgets or the installation, and its `stat`, `sed`
and `ls` are not macOS's.
For these, run `scripts/tests/local-ci.sh` on a Mac, from a separate copy of the branch. It uses
its own ports and a temporary home folder. Never run `barograph install` for a test: it restarts
the user's barograph.

`local-ci.sh` does not run the installer or the uninstaller. If you changed one, say in step 5 that it is
not tested, and ask the maintainer to try it.

## 5. Say what you saw

Give the command, the result, and what you did not test. If you did not look at it, do not say
that it works.
