# Change Claude Code usage

This page has the rules and the tests for `barograph claude`, `barograph-usage` and the skills.
[Record Claude Code usage](../use/claude-code.md) explains what they do for a user.

## Rules

- **Never write Claude Code's settings while another tool configures its telemetry.** Claude Code
  sends telemetry to one place only, and the user's settings win over the shell. In that case,
  read the session files. [Why](../adr/0007-never-take-over-another-telemetry-setup.md)
- **Record only the labels in the list** in `OTLPIngest.attribution`. Never record an email, an
  account, a prompt's identifier, a path or text.
- **`ContextTracker` keeps only sizes and tool names,** and only in memory. It reads the session
  files with both sources, because only they show what a request carried.
- **Reports never write.** `tune` changes Claude Code's settings only in `claude_tune_apply.py`, and
  only when the user adds `--yes`.
- **Keep the two readers the same.** `claude_tune.py` and `ContextTracker` read the same
  test file, `scripts/tests/fixtures/tune-context.jsonl`. Change both together.

## Where things are

| File or folder | Job |
|---|---|
| `skills/barograph-health/` | Reads the history and reports. It has the report scripts. |
| `skills/barograph-optimize/` | Turns the reports into advice |
| … `/scripts/optimize.py` | The limits that decide if advice is worth it |
| … `/references/models.md` | Facts about the models, with a date. Read the sources again when a new model is available. |
| `scripts/skills.sh` | Links both skills in Claude Code's folder, on `barograph claude enable` |

[Architecture](architecture.md#barograph-usage) lists the Swift files and the other scripts.

## Test it

Run each test with `python3 -I scripts/tests/NAME`. The tests use made-up files. Never test a
command that writes with your real settings.

| You changed | Test |
|---|---|
| `claude_settings.py` | `claude-settings-test.py` |
| `claude_report.py` | `claude-report-test.py` |
| `claude_tune.py` | `claude-tune-test.py` |
| `claude_tune_apply.py` | `claude-tune-apply-test.py` |
| `claude_tune_trim.py` | `claude-tune-trim-test.py` |
| `claude_statusline.py` | `claude-statusline-test.py` |
| `optimize.py` | `claude-optimize-test.py` |
| `barograph-usage` | `cd exporter && swift test` |
