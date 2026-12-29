# Architecture

This page shows where things are in the code, and what must always be true. Read [How it
works](../explain/how-it-works.md) first: it shows the parts and how data moves between them.

## Where to look

| To change… | Look in |
|---|---|
| What barograph measures | `exporter/Sources/barograph-exporter/` |
| What the fans' controller is asked | `exporter/Sources/Fans/`, which is tested without a Mac |
| Claude Code usage | `exporter/Sources/barograph-usage/` |
| The menu bar view | `exporter/Sources/barograph-menubar/`, which only draws |
| What the menu bar can show, and how it reads | `exporter/Sources/MetricItems/`, which is tested without a screen |
| The desktop widgets | `exporter/Sources/MetricWidgets/`. If you change `Intent.swift`, also change `config/widget/Metadata.appintents`. |
| The app bundle, and what the widgets' sandbox allows | `scripts/build-app.sh` |
| The connection to the database | `exporter/Sources/BarographCore/`, which all our programs use |
| What Telegraf measures | `config/telegraf.conf` |
| Grafana's settings | `config/grafana/` |
| A chart | `dashboards/generate.py`. The JSON files are its output: do not edit them. |
| The `barograph` command | `scripts/barograph`, which starts the other scripts |
| Settings, their checks and the passwords | `scripts/common.sh` |
| Reports for AI agents, and `barograph claude tune` | `skills/` |
| Tests | `scripts/tests/`, `exporter/Tests/` |
| CI and releases | `.github/workflows/` |
| The gate that publishes the scheduled tasks' changes | `scripts/factory/`, `.github/workflows/factory.yml` |

### barograph-exporter

`main.swift` runs the loop: it calls each collector, then sends the values.

| File | Reads |
|---|---|
| `ProcessCollector.swift` | Each process, from `proc_pid_rusage` |
| `KeyAdmission.swift` | Nothing. It limits how many new process names become series. |
| `SystemCollector.swift` | Memory, swap, memory pressure, thermal state |
| `IOKitCollector.swift` | Disk, GPU, battery, power |
| `FanCollector.swift` | Fan speed, from the SMC. It only reads. |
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

Some rules link to the decision that explains them.

- **Every service listens only on `127.0.0.1`.** [Why](../adr/0002-keep-everything-on-this-mac.md)
- **A password or key goes through a file.** It is never in a command's arguments or its output.
- **Root never runs a file that the user can change.** [Why](../adr/0003-make-root-optional.md)
- **Our code has no third-party dependencies.** This applies to the Swift programs, the
  skills' scripts and `claude_settings.py`. [Why](../adr/0001-combine-proven-tools-with-a-native-exporter.md)
- **Each security measure has a test that fails without it.** [How](develop.md#change-a-security-measure)
- **barograph never changes telemetry that another tool configured.** [Why](../adr/0007-never-take-over-another-telemetry-setup.md)
- **Each request to Claude is counted once,** also after a restart or an import. [Why](../adr/0009-import-past-sessions-once.md)
- **The number of series has a limit.** Any account can choose a process name, so names must not
  fill the database.

## Languages and versions

- **Swift** 5.9 or later, with the Command Line Tools only. Xcode is not necessary.
- **Bash** 3.2, the version in macOS, and also Bash 5.
- **Python** 3.9, the version in Apple's Command Line Tools, with the standard library only.
