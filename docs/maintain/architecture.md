# Architecture

This page shows where things are in the code, and what must always be true. Read [How it
works](../explain/how-it-works.md) first: it shows the parts and how data moves between them.

## Where to look

| To change… | Look in |
|---|---|
| What barograph measures | `exporter/Sources/barograph-exporter/` |
| Claude Code usage | `exporter/Sources/barograph-usage/` |
| The menu bar view | `exporter/Sources/barograph-menubar/`, which only draws |
| What the menu bar can show, and how it reads | `exporter/Sources/MetricItems/`, which is tested without a screen |
| The connection to the database | `exporter/Sources/BarographCore/`, which all our programs use |
| What Telegraf measures | `config/telegraf.conf` |
| Grafana's settings | `config/grafana/` |
| A chart | `dashboards/generate.py`. The JSON files are its output: do not edit them. |
| The `barograph` command | `scripts/barograph`, which starts the other scripts |
| Settings, their checks and the passwords | `scripts/common.sh` |
| Reports for AI agents, and `barograph claude tune` | `skills/` |
| Tests | `scripts/tests/`, `exporter/Tests/` |
| CI and releases | `.github/workflows/` |

### barograph-exporter

`main.swift` runs the loop: it calls each collector, then sends the values.

| File | Reads |
|---|---|
| `ProcessCollector.swift` | Each process, from `proc_pid_rusage` |
| `KeyAdmission.swift` | Nothing. It limits how many new process names become series. |
| `SystemCollector.swift` | Memory, swap, memory pressure, thermal state |
| `IOKitCollector.swift` | Disk, GPU, battery, power |
| `PowerMetricsCollector.swift` | Apple's `powermetrics`, as root only |

### barograph-usage

| File | Job |
|---|---|
| `OTLPServer.swift`, `Protobuf.swift`, `OTLPIngest.swift` | Receive Claude Code's telemetry, decode it, and keep only the allowed labels |
| `SessionReader.swift`, `Projects.swift` | Read Claude Code's session files, and find the name of the project |
| `ContextTracker.swift` | Divides each request's tokens by what the request carried |
| `Importer.swift` | Imports past sessions once |
| `UsageStore.swift` | Keeps the counters in memory between two pushes |

### Scripts

| Script | Job |
|---|---|
| `install.sh`, `uninstall.sh` | Install and remove everything that runs as you |
| `install-root-exporter.sh` | Installs the root exporter. It must stay safe when the user's files are hostile. |
| `status.sh`, `doctor.sh`, `ui.sh`, `grafana-idle.sh` | `barograph status`, `doctor` and `ui`, and the check that stops Grafana |
| `claude.sh`, `claude_settings.py` | `barograph claude`, and the only code that edits Claude Code's telemetry settings |
| `claude_tune_apply.py`, `claude_tune_trim.py` | The parts of `tune` that write, or that call Claude |
| `skills.sh` | Links the skills in Claude Code's folder |
| `sbom.sh`, `sbom_audit.py` | List the licenses of all components |

`claude_tune.py`, the report, is in `skills/barograph-health/scripts/`, because agents use it
too.

## What must always be true

Each rule has the decision that explains it.

- **Every service listens only on `127.0.0.1`.** [ADR
  3](../adr/0003-keep-everything-on-this-mac.md)
- **A password or key goes through a file.** It is never in a command's arguments or its output.
  [ADR 3](../adr/0003-keep-everything-on-this-mac.md)
- **Root never runs a file that the user can change.** [ADR
  4](../adr/0004-make-root-optional.md)
- **Our code has no third-party dependencies.** This applies to the Swift programs, the
  skills' scripts and `claude_settings.py`. [ADR
  2](../adr/0002-combine-proven-tools-with-a-native-exporter.md)
- **Each security measure has a test that fails without it.** [ADR
  6](../adr/0006-guard-each-security-measure-with-a-test.md)
- **barograph never changes telemetry that another tool configured.** [ADR
  9](../adr/0009-never-take-over-another-telemetry-setup.md)
- **Each request to Claude is counted once,** also after a restart or an import. [ADR
  11](../adr/0011-import-past-sessions-once.md)
- **The number of series has a limit.** Any account can choose a process name, so names must not
  fill the database.

## Languages and versions

- **Swift** 5.9 or later, with the Command Line Tools only. Xcode is not necessary.
- **Bash** 3.2, the version in macOS, and also Bash 5.
- **Python** 3.9, the version in Apple's Command Line Tools, with the standard library only.
