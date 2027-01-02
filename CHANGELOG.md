# Changelog

All notable changes to barograph are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Until 1.0.0, a minor
version may change metric names, settings or command-line options; each such
change is listed under **Changed**.

## [Unreleased]

## [0.4.1] - 2027-01-02

### Fixed

- *Disk written* in the table of processes (*macOS Overview*), and *Energy used by Claude Code locally*,
  no longer count the hours in which the Mac slept or the program did not run. A backup that wrote 420 GB in a
  week of made-up data showed 26 TB.
- When you ask what barograph itself costs, the `barograph-health` skill now gives the CPU of
  each component, not only the total.
- The `barograph-health` skill no longer says that an app's memory grew because the app starts
  many short-lived processes. It compares the app's total memory.

## [0.4.0] - 2026-12-29

### Added

- A menu bar view: `BAROGRAPH_MENUBAR=on barograph install` shows the metrics you pick,
  built-in or any PromQL query of your own, in the menu bar. Its menu adds each one's
  24-hour average and opens the dashboards. See [the guide](docs/use/menu-bar.md).
- Desktop widgets, on macOS 14 and later: `BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS=on barograph
  install` lets you put the last hours or days of any metric in your menu bar on the desktop. See
  [the guide](docs/use/desktop-widgets.md).
- `barograph open` can open one dashboard at a range: `barograph open processes 6h`.
- Fan speed: barograph records the speed of each fan, without root. *macOS Overview* has a chart, and
  the health report says when the fans were the fastest. It never changes their speed.

### Changed

- New documentation. The README is shorter, and `docs/` has a guide for each task,
  complete reference pages, a comparison with other tools, a guide for maintainers and the
  records of past decisions. Start at [docs/README.md](docs/README.md).

### Fixed

- The health report's cost of barograph itself now includes `barograph-usage` and the menu
  bar view. Its memory is the average over the whole period: a Grafana that runs only
  sometimes counted as if it ran all the time.
- The health report left out the hours in which nothing at all was recorded, so a Mac that
  slept for a full night could show no gap. It now lists each gap with its start and end.
- The health report's recorded hours, CPU hours and disk writes were many times too high in the
  first two hours after the installation, and on a Mac that never woke for a full hour.
- `barograph doctor` no longer reports wrong file permissions when GNU's `stat` comes before
  macOS's in your `PATH`.

### Security

- Another account on your Mac could write fake metrics through Grafana, without a login.
  Grafana's raw data source proxy is now closed. Run `barograph install` after you update;
  `barograph doctor` checks it.
- `sudo scripts/uninstall.sh` now refuses a copy of barograph that another account can
  change, as `install-root-exporter.sh` does.

## [0.3.0] - 2026-12-23

### Added

- `barograph claude tune apply` and `experiment start` show a code with their preview;
  `--yes --plan CODE` writes nothing unless the edits are still exactly the ones shown.
- `barograph claude tune` leaves out what your settings already switch off.
- The `barograph-optimize` skill: ask Claude Code to *"optimize my Claude Code
  setup"*. Its read-only `optimize.py` puts the usage report, `tune` and the few
  settings that matter on one page, sorted by what backs each change: measured here,
  to test, a habit, ruled out, or not enough data. `barograph claude enable` links it
  and `barograph-health` into Claude Code's skills folder; `disable` removes the
  `barograph-optimize` link, and uninstall both.
- `barograph claude tune [--days N] [--json]`, read-only: per project, which MCP
  servers, claude.ai connectors, plugins and skills ride along in every request
  without being used there, what each costs per 30 days, and the setting measured
  to remove it (`deniedMcpServers`, `disableClaudeAiConnectors`, `skillOverrides`),
  as settings to paste, never applied. It also replays each conversation's pauses
  under a 5-minute and a 1-hour prompt cache. It reads Claude Code's session files
  directly and prices with each model's rate from VictoriaMetrics, or in priced
  tokens without it. The skill's new `claude_tune.py` runs it.
- `barograph claude tune apply [--project LABEL]... [--everywhere] [--yes]` writes
  that advice into each project's `.claude/settings.local.json` (and your user
  settings for "off everywhere"), only with `--yes` and never while a Claude Code
  session runs there or where git would commit the file. Each change and what it
  replaced goes into `$BAROGRAPH_VAR/tune/changes.json`; `barograph claude tune
  revert <id>|--all` undoes it, leaving anything changed since as it is. `tune`
  then checks each change against the sessions started since, and proposes a
  revert where what was switched off still rides along or was used.
  `barograph claude tune pin <item>` keeps an item whatever its use.
- `barograph claude tune` models the auto-compact window: it replays each
  conversation as if Claude Code had compacted at 100K to 1M tokens, prices each
  window against what was paid, and suggests the cheapest that keeps the median
  conversation at one compaction or fewer (`autoCompactWindow`, never applied by
  `tune apply`). The size a conversation has after a compaction comes from the
  compactions it sees, or an assumed 40,000 tokens; every assumption is printed
  beside the figures. It also
  replays subagents' conversations under both cache lifetimes
  (`subagentPromptCacheTtl`).
- `barograph claude tune experiment start --project LABEL effortLevel=VALUE|model=VALUE`
  alternates a setting by session in one project: a `SessionEnd` hook switches it
  between the project's usual value and the given one for the next session. `tune`
  compares the two arms (read from each session's own file) on cost and on quality
  signals (tool errors, rejected permissions, interruptions, compactions, requests
  per session), with 95% intervals, and makes no claim before 10 sessions per arm.
  `tune experiment stop <id> [--keep a|b]` removes the hook and unsets the setting
  or keeps one value.
- `barograph claude tune trim [--skill NAME --yes]`: for a personal skill Claude
  invokes, `claude -p` proposes a description of at most 250 characters, and the
  proposal is shown only if a trigger check passes: the prompts that invoked the
  skill before still invoke a copy with the new description, and prompts of
  sessions that never did don't. It runs only when the saving over 30 days is ten
  times the check's cost, and never writes your skill.
- `barograph claude statusline`: prints a Claude Code `statusLine` setting (you add
  it) for a status line that shows the context size, the prompt cache's minutes
  left and, once the cache is cold, how many tokens the next turn re-writes. It
  costs no tokens and reads and writes no file.

### Changed

- Cache reads are priced per model: 0.05x the input price on Opus and Sonnet 5.5 and
  later, 0.025x on Fable and Mythos 5.1 and later, 0.1x elsewhere. barograph used 0.1x for all,
  which overstated re-read context and understated thinking and cache re-writes. The
  usage report corrects data recorded before this version; the dashboard's
  breakdown is right from the update on.
- `barograph claude tune experiment` takes a project's usual effort level and model
  from its three latest sessions outside experiments, not from the whole window.
- `claude_report.py`'s `unused_tools` entries give a `switch` (was `deny`): an MCP
  server none of whose tools was called goes in `deniedMcpServers`, because a
  `permissions.deny` rule `mcp__<server>` leaves the server's instructions in every
  request (measured with Claude Code 2.1.353: `references/claude-tune.md`). The
  dashboard's advice says the same.
- `barograph-usage --admin-key-file` is now `--cache-key-file`. Run
  `barograph install` after updating: it creates the new key, and
  `barograph claude enable` and `import` ask for it.

### Security

Found by a CodeRabbit Deep Scan:

- The pre-commit hook's installer and the documented command name `refs/heads/main`
  in full. A tag called `main`, fetched from someone else's remote, could replace the
  hook with code that ran on your next commit.
- Importing past sessions resets VictoriaMetrics' query cache with a key of its own.
  It used the admin key, which can delete the history, so a program squatting the
  port could have received it.
- `barograph install` drops macOS ACLs inherited from a parent folder, which could
  open the data folder and secrets to another account despite their modes.
  `barograph doctor` reports them.
- `barograph claude tune revert` and an experiment's switch refuse a linked `.claude`
  folder, or one another account can change, as `apply` does.
- The pre-commit hook and the invariants refuse symbolic links before reading
  anything: one to `/dev/zero` hung them.

## [0.2.0] - 2026-12-21

### Added

- Claude Code usage, opt-in with `barograph claude enable`: tokens, cost, cache
  hits, tools, MCP servers, skills, subagents, sessions and projects, in a new
  dashboard, *Claude Code: where the tokens go*. A new user agent,
  `barograph-usage`, receives Claude Code's OpenTelemetry export on
  `127.0.0.1:14318`, or reads Claude Code's session files where a company or
  another tool already collects that export; it never takes the export over.
  `barograph claude disable`, `barograph claude status`, and Claude Code checks in
  `barograph status` and `barograph doctor`.
- What each Claude Code request carried, with either source: system prompt, tool
  definitions per tool and MCP server, lists of tools, skills and agents, memory
  files, your messages, Claude's replies, thinking and tool calls, tool results.
  The Claude Code dashboard now opens with where every dollar went, the changes
  that touch the most dollars, how big each conversation got, and every tool and
  MCP server's cost next to its uses; `claude_report.py` gains the same `levers`,
  `tool_costs`, `unused_tools` and `servers`. Sizes and tool names only, in memory.
- Past Claude Code sessions, at the times they happened: `barograph claude enable`
  imports them once, and so does `barograph install` on a Mac that already records
  (or `barograph claude import`). It reads what the session files still hold,
  writes into VictoriaMetrics, with each sample's own time, only what barograph
  had not recorded, and hands over to the live reader where it ended, so nothing
  is counted twice. Each session's cost is shared among its requests by their
  price-weighted tokens. An import that stopped half-way goes on from where it
  stopped, without sending anything twice.
- An empty panel on the Claude Code dashboard says why: request timing needs the
  OpenTelemetry source, CPU and memory need barograph's process metrics.
- Settings `BAROGRAPH_OTLP_PORT` and `BAROGRAPH_CLAUDE_DIR`.
- The health check skill answers "where do my Claude Code tokens go?": a new
  read-only `claude_report.py` ranks spend and flags what to change, and
  `references/claude-usage.md` maps each flag to the habit or setting from Claude
  Code's documentation.

### Changed

- The exporter's push and password-file code moved to a shared `BarographCore`
  module, used by both programs. No change in behaviour.

## [0.1.0] - 2026-12-19

First public release.

### Added

- A native Swift exporter that records per-process CPU, physical footprint,
  disk I/O, energy, wakeups, page-ins, threads and instance counts, per process
  and per `.app`, plus memory pressure, swap, disk, GPU, battery, power and
  thermal state, as macOS itself reports them.
- An optional root exporter (`sudo scripts/install-root-exporter.sh`) for every
  process on the Mac and `powermetrics` CPU, GPU and Neural Engine power.
- A local stack: VictoriaMetrics (30-day retention), Telegraf and Grafana from
  Homebrew, every service bound to `127.0.0.1`, started at login.
- Two Grafana dashboards, *macOS Overview* and *macOS Process Explorer*, at
  <http://mac.localhost:13000>.
- The `barograph` command: `status`, `doctor`, `logs`, `stop`, `install`,
  `uninstall` and `help`.
- A memory-limited mode for Macs with 16 GB or less:
  `BAROGRAPH_GRAFANA_MODE=on-demand` and `BAROGRAPH_INTERVAL=30`.
- `barograph doctor`, which probes a running install the way an attacker would.
- `scripts/uninstall.sh`, with `--purge` to delete recorded data and
  `--root-only` to remove only the root exporter.
- The `barograph-health` agent skill, which answers questions about a Mac's
  health and barograph's own overhead from the recorded metrics.
- Security invariants with a mutation test, an end-to-end security test,
  a threat model, CycloneDX SBOMs and a reviewed license audit.
- Release binaries with signed SLSA build provenance and an SBOM attestation.

### Changed

- `scripts/uninstall.sh --root-only --purge` now exits with status 2 and changes
  nothing. Before, `--purge` was silently ignored with `--root-only`, so no data
  was deleted although the command asked for it. To remove everything, root
  exporter included, run `sudo scripts/uninstall.sh --purge`.

### Security

- Grafana's own `/metrics` endpoint is off. It showed Grafana's exact version
  and when you use the dashboards to every local account, and to web pages
  through DNS rebinding. In on-demand mode it stays on for the idle check, behind
  a password. `barograph doctor` checks it. Run `barograph install` to apply.

[Unreleased]: https://github.com/JPLachance/barograph/compare/v0.4.1...HEAD
[0.4.1]: https://github.com/JPLachance/barograph/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/JPLachance/barograph/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/JPLachance/barograph/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/JPLachance/barograph/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/JPLachance/barograph/releases/tag/v0.1.0
