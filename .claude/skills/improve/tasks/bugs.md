# Find bugs before users do

Attack one part in each run. Select the one that changed most in the last two weeks. If none changed,
count down the table with the number of the week (`date +%V`), and start again at the top after the last.

| Part | How |
|---|---|
| `Protobuf.swift`, `OTLPIngest.swift`, `OTLPServer.swift` | Random and damaged requests, wrong lengths, slow clients |
| `SessionReader.swift`, `ContextTracker.swift`, `Importer.swift` | Session files that are cut, very long, rewritten during a read, or have unknown fields |
| `claude_settings.py`, `claude_tune_apply.py` | Damaged or unusual settings, two copies at the same time, a stop in the middle of a write |
| `common.sh`, `install.sh`, `uninstall.sh` | Folder names with spaces, quotes or links; a second run after a stop in the middle |
| `health_report.py`, `claude_report.py`, `optimize.py` | No data, one sample, a gap, a process with a hostile name |
| Dashboards | Each panel, with no data, with one sample and with 30 days |

1. Write a small fuzz program outside the repository. Run it for 10 minutes at most. Use a fixed seed, so
   that you can repeat a failure. For a dashboard or a report, change a copy of `docs/images/demo_data.py`
   and give it to the demo: `BAROGRAPH_DEMO_DATA=COPY scripts/tests/demo-stack.sh ...`.
2. Also read the maintainer's open issues with the label `bug`: `python3 -I scripts/tests/owner_text.py issues`.
   Try to reproduce them from their description.
3. For a failure, find the smallest input that causes it. Decide what the correct behavior is from the
   documentation, not from the code.
4. Add that input as a test, then fix the cause. Look for the same mistake in the other parts.

If nothing fails, propose no change: a test that never failed has little value.
