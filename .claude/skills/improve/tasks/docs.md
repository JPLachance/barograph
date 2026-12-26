# Keep the documentation true

`docs-check.py` compares lists with the code. This task finds what it cannot see.

1. Read what changed on `main` since the last pull request of this task, or in the last 30 days. For each
   change, look for sentences that it made wrong: in `README.md`, `docs/`, `AGENTS.md`, `.agents/` and `skills/`.
2. Do one guide in `docs/use/` as a new user, with only what the page says. Change the guide each time.
   In the cloud, use `scripts/tests/demo-stack.sh` for the dashboards.
3. Check the facts that become old, one group in each run. Use primary sources, and correct the date.

   | Facts | Page |
   |---|---|
   | Claude's models and prices | `skills/barograph-optimize/references/models.md` |
   | Claude Code's settings and telemetry | `skills/barograph-health/references/` |
   | Other tools | `docs/explain/compare.md` |
   | What barograph costs | `docs/explain/costs.md`, against the last `scorecard.py --mac` result |

4. If the same type of mistake came back, make `docs-check.py` find it.

Do not rewrite text that is correct. [Write documentation](../../../../docs/maintain/write-docs.md) has the
style.
