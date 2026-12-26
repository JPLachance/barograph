# Reach the targets

The targets are numbers in `scripts/tests/scorecard.py`. This task keeps CI fast and barograph light.

1. Run `python3 -I scripts/tests/scorecard.py`.
2. If you can reach the maintainer's Mac, run `python3 -I scripts/tests/scorecard.py --mac` there.
   It only reads. Bring back these totals, and nothing else.
3. Work on the missed target that costs users or the maintainer most. Find the cause before you
   change something: read the jobs' steps and logs, or profile the program.
4. If all targets are reached, look for the slowest step in CI. Improve it only if every pull
   request gains 30 seconds or more.
5. If a value was much better than its target for a month, propose a tighter target.

**A macOS job that never started** is not a failed test. GitHub had no free Mac, and stopped it after
15 minutes. If the latest run on `main` ended this way, start it again (`rerun-failed-jobs`), and count
it. Never correct it with a longer time limit. What helps: fewer macOS jobs, because Linux does more.

**A test that fails, then passes unchanged,** is a bug. Find what it depends on: time, order, a port or
the network. Never add a retry, and never skip the test.
