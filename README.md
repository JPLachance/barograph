# barograph

**A flight recorder for your Mac.** barograph records every process, CPU, memory,
disk, network, GPU, power and thermals every 10 seconds, keeps 30 days of it,
and shows it in Grafana dashboards at **<http://mac.localhost:13000>**.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-tested-black)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-orange?logo=swift)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/JPLachance/barograph/badge)](https://scorecard.dev/viewer/?uri=github.com/JPLachance/barograph)

It is built so that you, and the AI agents you work with, can see what is going
on, where your machine's resources go, and what to optimize next.

Activity Monitor shows you *now*. barograph answers questions about the past:

- *What made the fans spin up at 3:14 pm on Tuesday?*
- *Which app has been slowly eating memory all week?*
- *Was the machine actually short on RAM, or just using it?*
- *What drained the battery overnight?*

Everything stays on your Mac. Every service listens on `127.0.0.1` only. There
are no accounts, no cloud and no telemetry.

---

## Contents

- [Quick start](#quick-start)
- [What you get](#what-you-get)
- [Everyday use](#everyday-use)
- [Optional extras](#optional-extras)
- [Configuration](#configuration)
- [How it works](#how-it-works)
- [What it costs your Mac](#what-it-costs-your-mac)
- [Privacy and security](#privacy-and-security)
- [Exploring the data](#exploring-the-data)
- [Ask an AI agent about your Mac](#ask-an-ai-agent-about-your-mac)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)
- [Limitations](#limitations)
- [Development](#development)
- [Licenses and enterprise use](#licenses-and-enterprise-use)

## Quick start

You need [Homebrew](https://brew.sh) and the Xcode Command Line Tools
(`xcode-select --install`).

```bash
git clone https://github.com/JPLachance/barograph.git ~/barograph
~/barograph/scripts/install.sh
barograph
```

The last command opens the dashboards at **<http://mac.localhost:13000>**. Data
starts appearing within a few seconds.

`mac.localhost` works in every browser with no setup: browsers and macOS treat
any name ending in `.localhost` as "this computer"
([RFC 6761](https://www.rfc-editor.org/rfc/rfc6761#section-6.3)), so there is no
`/etc/hosts` entry to add. <http://127.0.0.1:13000> works too.

For metrics on **every** process (system ones included) plus CPU, GPU and Neural
Engine power, run one optional step that asks for your password once:

```bash
sudo ~/barograph/scripts/install-root-exporter.sh
```

See [Optional extras](#optional-extras) for what it does.

### On a Mac with 16 GB of memory or less

The defaults suit a Mac with plenty of memory. On a MacBook Air or any Mac with
8–16 GB, install with these two settings instead:

```bash
git clone https://github.com/JPLachance/barograph.git ~/barograph
BAROGRAPH_GRAFANA_MODE=on-demand BAROGRAPH_INTERVAL=30 ~/barograph/scripts/install.sh
barograph
```

- **`BAROGRAPH_GRAFANA_MODE=on-demand`** runs Grafana only while you look at the
  dashboards. `barograph` starts it, and it stops by itself after 30 idle minutes.
  This saves about 150–190 MB of memory and most of the stack's wakeups.
  Recording never stops.
- **`BAROGRAPH_INTERVAL=30`** samples every 30 seconds instead of 10. This cuts CPU
  use, disk writes and stored data to roughly a third. The trade-off: a spike
  shorter than 30 seconds may not show up.

What to expect with these settings, scaled from the measurements in
[What it costs your Mac](#what-it-costs-your-mac):

| | Default settings | Memory-limited settings |
|---|---|---|
| Memory, no dashboard open | ~500–600 MB | ~400 MB |
| CPU | ~3% of one core | ~1% of one core |
| Disk space at peak (30-day retention) | ~2–4 GB | ~1–1.5 GB |

The installer remembers both settings. To keep less history too, add
`BAROGRAPH_RETENTION=14d`. To change your mind later, run `barograph install` again with
other values: no data is lost.

**Check it after a day or two.** Open *macOS Overview* and look at the barograph
processes (`victoria-metrics`, `grafana`, `telegraf`, `barograph-exporter`) in the
memory and CPU charts, or ask an AI agent with the
[health check skill](#ask-an-ai-agent-about-your-mac). If *Memory pressure* turns
yellow or red while barograph is near the top of the memory chart, please open an
issue: VictoriaMetrics' memory cap is currently fixed at 512 MiB whatever the
Mac's memory.

## What you get

### Two dashboards

**macOS Overview**: the whole machine at a glance.

- Health stats at the top: CPU, memory pressure, swap, disk, battery and power.
- A *System states* timeline showing memory pressure, thermal state and power source.
- CPU, memory, disk, network, GPU, power and wakeups. Each has a "top processes" chart next to it, so you can see *who* caused a spike.
- A table of the heaviest processes over the time range you pick.

**macOS Process Explorer**: one process or app over time.

- Filter by name (regex) and user, and group by process or by app (`Google Chrome Helper (Renderer)` × 40 becomes `Google Chrome`).
- Compare CPU, memory, disk I/O, energy, wakeups, page-ins and threads.

The "top" charts rank processes over the whole visible range, not each instant.
The legend stays stable as you zoom, and short spikes don't hide long-running hogs.

### Metrics that match what macOS reports

Generic collectors (node_exporter, Telegraf procstat, OpenTelemetry) were built
for Linux and get macOS subtly wrong. Most report RSS, which means little on a
Mac because of the memory compressor. barograph includes a small native Swift
exporter that reads what macOS itself uses:

| Area | What you get | Source |
|---|---|---|
| **Processes** | CPU %, **physical footprint** (the "Memory" column in Activity Monitor), disk read/write, energy (W), wakeups/s, page-ins/s, threads and instance count, per process *and* per `.app` | `proc_pid_rusage` |
| **Memory** | app, wired, compressed, cached files, free, **memory pressure**, swap, swap and compression rates | `host_statistics64`, `kern.memorystatus_*` |
| **Disk I/O** | bytes, IOPS and latency per physical disk | IORegistry |
| **GPU** | device, renderer and tiler utilisation, GPU memory | IORegistry |
| **Power** | whole-machine power draw, battery charge, health, charge and discharge rate | IORegistry `AppleSmartBattery` |
| **Thermals** | macOS thermal state | `ProcessInfo` |
| **CPU, load, network, disk space** | the usual system metrics | Telegraf |
| **With the root exporter** | CPU, GPU and Neural Engine power, per-cluster frequency and residency, thermal pressure | `powermetrics` |

Rates are computed per process inside the exporter. Processes that come and go
are still attributed correctly, and reused process IDs never show up as fake spikes.

## Everyday use

Once installed, everything runs in the background, starts at login and restarts
if it crashes. The `barograph` command works from any folder:

| Command | What it does |
|---|---|
| `barograph` | Open the dashboards (starts Grafana first if needed) |
| `barograph status` | Show whether every service is running and data is arriving |
| `barograph doctor` | Check the security settings of your install |
| `barograph logs` | Open the log folder |
| `barograph stop` | Stop Grafana now (on-demand mode only; recording continues) |
| `barograph claude enable` | Record where your Claude Code tokens go (see [below](#where-your-claude-code-tokens-go)) |
| `barograph install` | Re-run the installer, for example after changing a setting |
| `barograph uninstall` | Remove barograph (see [Uninstall](#uninstall)) |
| `barograph help` | List the commands |

`barograph status` looks like this:

```text
Services:
  ● victoriametrics    user agent, running (pid 812)
  ● telegraf           user agent, running (pid 813)
  ● grafana            user agent, running (pid 814)
  ● exporter           root daemon, running (pid 401)
Data:
  ● telegraf           last sample 4s ago
  ● exporter           last sample 4s ago
  ● process metrics    last sample 4s ago
  ● coverage           all processes + powermetrics (root)
  storage            412M on disk
```

## Optional extras

### Full coverage: every process, plus power metrics

Without root, macOS only lets the exporter read *your* processes. System processes
(`kernel_task`, `WindowServer`, `mds_stores`, …) are counted but have no CPU or
memory numbers, and `powermetrics` is unavailable. To cover everything:

```bash
sudo ~/barograph/scripts/install-root-exporter.sh
```

This copies the exporter to a root-owned path (`/usr/local/libexec/barograph/`) and
runs it as a launch daemon. The daemon never runs a file your user account could
modify. Re-run the command after updating barograph; `barograph status` reminds you when
the root daemon runs an older build.

### Where your Claude Code tokens go

If you use [Claude Code](https://code.claude.com), barograph can record its token
use, cost, cache hits, tools, MCP servers and skills, and show them in a third
dashboard, *Claude Code: where the tokens go*. It is off until you turn it on:

```bash
barograph claude enable      # then restart open Claude Code sessions
barograph claude status      # which source is on, and when data last arrived
barograph claude import      # write past sessions at the times they happened (enable does it once)
barograph claude disable     # stop, and undo the settings change
barograph claude tune        # read-only: what to switch off per project, in dollars
barograph claude tune apply  # show the settings it would write; --yes writes them
barograph claude tune revert c1 --yes   # undo one change (or --all)
barograph claude tune experiment start --project shop effortLevel=low --yes
barograph claude tune experiment stop c2 --keep b --yes
barograph claude tune trim   # which skill descriptions are worth trimming; --skill NAME --yes checks one
barograph claude statusline  # the statusLine setting for context, cache time left and a cold turn's re-write
```

**Or just ask.** `enable` also links barograph's two skills into `~/.claude/skills`, so in a
new Claude Code session you can say *"optimize my Claude Code setup"*. The
`barograph-optimize` skill reads what barograph measured and proposes at most a few
changes, each with its evidence, its exact command and its undo. It also names the
popular advice your own data rules out. It changes nothing until you say yes, and
effort or model changes are tested on your own sessions first, by the experiments
described below. Its advice on Opus 5.6 and Sonnet 5.6 is dated and sourced in
[`references/models.md`](skills/barograph-optimize/references/models.md). `disable`
removes the `barograph-optimize` link and `barograph uninstall` both; a skill of yours with
the same name is never touched.

`tune` reads the session files to find MCP servers, claude.ai connectors and skills
that ride along in every request of a project without being used there, and the
setting measured to remove each one. `tune apply` writes those settings into each
project's `.claude/settings.local.json` (and, with `--everywhere`, into your user
settings), records what each key held before, and refuses while a Claude Code
session runs in that project. Without `--yes` it shows the edits and a code; `--yes --plan CODE`
writes only if the edits are still the ones shown. A week later `tune` checks that newer sessions no
longer carry what was switched off, and proposes a revert where one still does.
`tune pin <item>` keeps an item whatever its use.

`tune experiment start` tries a lower effort level or another model in one project:
at the end of each session a `SessionEnd` hook switches `effortLevel` (or `model`)
in that project's `.claude/settings.local.json` between its usual value and the one
you give, so sessions alternate. `tune` then compares the two arms (what each
session's file says it ran with) on cost per session and on quality signals: tool
errors, rejected permissions, interruptions, compactions and requests per session.
It makes no claim before each arm has 10 sessions and the 95% interval of the cost
difference excludes zero, and suggests the cheaper value only if no signal got
worse. `tune experiment stop <id>` removes the hook and unsets the setting
(`--keep a` or `--keep b` keeps one value).

`tune trim` lists the personal skills Claude invokes whose descriptions are long,
with what trimming each to 250 characters would save and what checking it would
cost. `tune trim --skill NAME --yes` asks `claude -p` for a shorter description, then
replays up to five prompts that invoked the skill before, and prompts of sessions
that never did, against a temporary copy of the skill with that description (the
original switched off). It prints the proposal only if every earlier prompt still
invokes it and no other prompt does; you paste it into the skill yourself. It runs
only when the saving over 30 days is at least ten times the check's cost; prompts
reach `claude -p` on its standard input and no session file is kept.

`barograph claude statusline` prints a `statusLine` setting to add to
`~/.claude/settings.json` yourself (barograph never writes it). Claude Code then runs
`scripts/claude_statusline.py` after each reply, and the status line shows the
context size and the prompt cache's minutes left, for example
`context 142k of 1.0M · cache 1h: 37 min left`. Once the cache has gone cold, it shows
how many tokens the next turn writes to the cache again:
`cache cold: next turn re-writes 340k tokens`. It costs no tokens, uses only what
Claude Code passes it, and reads and writes no file. It shows no price: after a
resume, Claude Code's session cost and the session's requests cover different
turns, so no rate from them is reliable; `barograph claude tune` prices cache
lifetimes instead.

barograph gets the numbers from one of two places:

- **Claude Code's OpenTelemetry export**, on a Mac where nothing else collects it.
  `enable` adds six keys to the `env` block of `~/.claude/settings.json`, so that
  Claude Code sends its metrics and events to barograph on `127.0.0.1:14318`, with
  a token only barograph and Claude Code know. This is the richest source: it
  includes request latency and time to first token.
- **Claude Code's session files** (`~/.claude/projects`), on a Mac where your company,
  your shell or another tool already collects that export. Claude Code sends it to
  one place only, so barograph never takes it over: `enable` notices the other setup
  (managed settings, an MDM profile, server-managed settings, `OTEL_*` variables in
  your shell or launchd, or telemetry keys it did not write), tells you, changes no
  setting, and reads the session files instead. Your company keeps receiving
  everything it did before. `barograph claude enable --sessions` makes the same choice
  on any Mac. The format of these files is not documented, so a Claude Code update
  can change it; `barograph doctor` warns when lines stop matching.

With either source, barograph also reads the session files to split every request
into what it carried: Claude Code's system prompt, the definitions of built-in and
MCP tools, the lists of tools, skills and agents, CLAUDE.md and memory files, your
messages, Claude's earlier replies, thinking and tool calls, and tool results. The
dashboard opens with that:

- **Where every dollar went**, by what requests carried and how it was billed
  (cache reads, writes, re-writes after the cache expired, output).
- **What to change, ranked by the dollars it touches**: start fresh between tasks,
  deny tools and MCP servers Claude never calls, keep big tool output out of the
  conversation, avoid cache re-writes, think less on routine work, pick the model
  for subagents, trim always-on instructions. Each line says why and how.
- **How big each conversation got**, request by request: a compaction shows as a
  drop, `/clear` as a new line.
- **Every tool and MCP server**: what it costs (always on, calls, results) next to
  how often Claude called it, so tools that only cost show up as `never`, and how
  many MCP servers were sent with every request without Claude calling any of their
  tools (one `permissions.deny` rule removes each).

Token totals are exact; how they split between parts is estimated from the size of
each part, and the dashboard shows how close the estimate came and what share of
the tokens the split covers.

Either way, barograph keeps numbers only: no prompts, code, file paths, email
addresses or account ids, and session ids cut to 8 characters. What requests
carried is kept as sizes and tool names, in memory. Projects are named after their
folder.

`enable` also imports your past sessions once, at the times they happened, so the
dashboard starts with your history rather than at zero. It reads what is still in
the session files: Claude Code deletes them after 30 days unless
`cleanupPeriodDays` says otherwise, and VictoriaMetrics keeps what is newer than
`BAROGRAPH_RETENTION` (30 days). From then on barograph keeps the history that
Claude Code deletes. Claude Code records each session's cost as a running total
without a time, so the import shares it among the session's requests by their
tokens, weighted by price; tokens and requests are exact. If you already record,
`barograph install` imports once too: only what barograph has not recorded yet
(usage from before you enabled it, and what requests carried from before this
version), so nothing counts twice. The import runs once per Mac; `disable` and
`uninstall` keep its marker, since what it wrote stays in VictoriaMetrics. If it
stops half-way (VictoriaMetrics down, the Mac asleep), `barograph claude import`
goes on from where it stopped and sends only what VictoriaMetrics did not accept.
If the session files changed in between in a way that would count something twice,
it stops for good instead, says so, and keeps what was already sent.

It covers Claude Code in a terminal, in an IDE and in the Claude desktop app's
Code tab (local sessions). Chats in the Claude app, Cowork, cloud sessions (even
ones started from the desktop app) and sessions on another machine over SSH are not
recorded.

The cost is Claude Code's own estimate at API prices. On a Pro or Max plan it shows
what the same work would cost on the API, not what you pay.

To find what to change, ask an agent that has the
[health check skill](#ask-an-ai-agent-about-your-mac): *"Where did my Claude Code
tokens go this week, and what should I change?"* Its report ranks the same changes
by the dollars they touch, names the tools never called, ranks spend by model,
subagent, skill, MCP server, tool, project and session, flags cache rebuilds,
oversized contexts and spend while you were away, and points each one at the
Claude Code habit or setting that addresses it.

### On-demand Grafana (recommended on a MacBook Air)

Grafana uses about half of the stack's CPU and most of its wakeups, even with no
dashboard open. In on-demand mode it runs only while you use it: `barograph` starts
it, and it stops by itself after 30 idle minutes. Recording is never interrupted.

```bash
BAROGRAPH_GRAFANA_MODE=on-demand barograph install
```

### Metrics in the menu bar

```bash
BAROGRAPH_MENUBAR=on barograph install      # off removes it
```

The menu bar then shows CPU use and memory pressure. Click it to compare each value with
its 24-hour average, to open the dashboards, or to pick other metrics under **Show in
Menu Bar**: memory, swap, GPU, power, battery, free disk space, network, Claude Code spend.

**Any metric barograph records** can be there too. **Edit Items…** opens
`~/Library/Application Support/barograph/menubar.json`, where you add a query, or change
the order. The menu bar follows at its next reading, with no restart:

```json
{
  "items": [
    "cpu",
    { "label": "Docker", "query": "sum(barograph_process_cpu_percent{app=~\"Docker.*\"})", "unit": "percent" }
  ]
}
```

A query must give one number (use `sum()`, `max()` or a label filter); try it in Grafana's
Explore first. Units are `number`, `percent`, `bytes`, `bytes/s`, `watts` and `usd`. A `–`
means no recent data and `⚠` a failure, which the menu explains. Values are as fresh as the
sampling interval, so they lag by up to about 15 seconds with the default one. macOS hides
an item that is too wide, so metrics that don't fit are only in the menu (`…`).

With two metrics, it uses about 0.3% of one core and 14 MB of memory.

Nothing in the menu bar? macOS 26 and later ask you to allow each app under
**System Settings → Menu Bar**.

## Configuration

Set any of these when you run the installer. The installer remembers them for later runs:
the folder locations in `~/.config/barograph/paths.env`, everything else in `install.env`
inside the data folder.

| Variable | Default | Meaning |
|---|---|---|
| `BAROGRAPH_RETENTION` | `30d` | How long to keep data (`7d`, `90d`, `1y`, …; at least `24h`) |
| `BAROGRAPH_INTERVAL` | `10` | Sampling interval of the exporter, in seconds (1 to 3600; decimals such as `2.5` allowed) |
| `BAROGRAPH_GRAFANA_MODE` | `always` | `always`, or `on-demand` to run Grafana only while used |
| `BAROGRAPH_GRAFANA_IDLE_MINUTES` | `30` | On-demand mode: stop Grafana after this many idle minutes |
| `BAROGRAPH_MENUBAR` | `off` | `on` to show metrics in the menu bar (see [above](#metrics-in-the-menu-bar)) |
| `BAROGRAPH_HOST` | `mac.localhost` | The name in URLs (lowercased); must end in `.localhost`, or be `127.0.0.1` |
| `BAROGRAPH_GRAFANA_PORT` | `13000` | Grafana port |
| `BAROGRAPH_VM_PORT` | `18428` | VictoriaMetrics port |
| `BAROGRAPH_VAR` | `~/Library/Application Support/barograph` | Data folder (an absolute path) |
| `BAROGRAPH_LOGS` | `~/Library/Logs/barograph` | Log folder (an absolute path), including Grafana's log |
| `BAROGRAPH_OTLP_PORT` | `14318` | Where Claude Code sends its usage, after `barograph claude enable` (never 4317, 4318 or 9464, which OpenTelemetry collectors use) |
| `BAROGRAPH_CLAUDE_DIR` | `~/.claude` | Claude Code's folder (follows `CLAUDE_CONFIG_DIR`) |

```bash
BAROGRAPH_RETENTION=90d BAROGRAPH_INTERVAL=30 barograph install
```

Both services use unprivileged ports above 10000, bound to `127.0.0.1`, so
barograph never needs root to serve its UI and stays clear of the ports
development servers usually take (3000, 8080, …). If you change
`BAROGRAPH_VM_PORT` while the root exporter is installed, re-run
`sudo ~/barograph/scripts/install-root-exporter.sh`; `barograph status` reminds you.

## How it works

barograph combines three proven open-source tools with one small native exporter.
Each runs as a `launchd` agent under your user account:

```text
 ┌──────────────────┐  Influx line protocol   ┌───────────────────┐   PromQL / MetricsQL   ┌─────────────┐
 │ Telegraf         │ ──────────────────────▶ │                   │ ◀───────────────────── │  Grafana    │
 │ cpu, load, disk  │                         │  VictoriaMetrics  │                        │  dashboards │
 │ space, network   │  Prometheus text (push) │  storage, 30 days │                        │             │
 ├──────────────────┤ ──────────────────────▶ │                   │                        └──────▲──────┘
 │ barograph-exporter  │                         └───────────────────┘                               │
 │ Swift, native    │                                                              http://mac.localhost:13000
 └──────────────────┘
```

| Component | Role | Listens on |
|---|---|---|
| [VictoriaMetrics](https://victoriametrics.com) | Time-series storage. Fast, compact (~1 byte per sample), single binary. | `127.0.0.1:18428` |
| [Telegraf](https://www.influxdata.com/time-series-platform/telegraf/) | Standard system metrics: CPU, load, disk space, network | (none) |
| `barograph-exporter` | macOS-specific and per-process metrics (this repository) | (none, it pushes) |
| `barograph-usage` | Claude Code usage, once enabled (this repository) | `127.0.0.1:14318` with the OpenTelemetry source, otherwise nothing |
| `barograph-menubar` | Metrics in the menu bar, once enabled (this repository) | (none) |
| [Grafana](https://grafana.com/oss/grafana/) | Dashboards and ad-hoc exploration | `127.0.0.1:13000` |

VictoriaMetrics, Telegraf and Grafana are installed unmodified from Homebrew. The
dashboards and data source are set up automatically (provisioned) on first start.

**Resilience.** If VictoriaMetrics is down or restarting, the exporter keeps up to
64 MB (about 2 hours) of samples in memory and fills the gap when it comes back.
Telegraf buffers the same way.

## What it costs your Mac

Measured with barograph's own metrics on an M1 Max running ~900 processes, with the
root exporter enabled and dashboards closed:

| | Total | Breakdown |
|---|---|---|
| **CPU** | ~3.3% of one core (spikes to ~30% while a dashboard refreshes) | Grafana ~1.5%, VictoriaMetrics ~1%, exporter + `powermetrics` ~0.9%, Telegraf ~0.3% |
| **Memory** | ~490 MB average, ~600 MB peak | VictoriaMetrics ~260 MB (mostly cache), Grafana ~190 MB, Telegraf ~55 MB, exporter ~45 MB |
| **Wakeups** | ~270/s | Grafana ~180/s |
| **Power** | ~50 mW estimated (~25 mW without Grafana) | Its share of CPU time × measured CPU power |
| **Disk writes** | ~25–35 KB/s | VictoriaMetrics |
| **Disk space** | **~1.5–3 GB per 30 days of data** | ~500 samples/s at ~1 byte each, plus index. VictoriaMetrics deletes whole months, so disk peaks at the retention period plus up to one month |

With on-demand Grafana stopped, the stack used ~1.8% of one core and ~77 wakeups/s,
and about 190 MB less memory.

**On a MacBook Air:** barograph is light enough for a fanless machine and costs
roughly 1–3% of battery life under light use. On a 16 GB Air it is comfortable.
On an 8 GB Air the ~0.5 GB of memory can matter when the machine is already under
memory pressure. Install with the
[memory-limited settings](#on-a-mac-with-16-gb-of-memory-or-less).

## Privacy and security

- **Local only.** All services bind to `127.0.0.1` on unprivileged ports above
  10000. Nothing is reachable from your network, and no firewall or system
  network settings are changed. Grafana snapshots, public dashboards and cloud
  features are switched off, so nothing can be published from the UI either.
- **No telemetry.** Grafana's usage reporting, update checks and news feed are
  turned off. The only network access is Homebrew installing packages and
  Grafana's first-start download of its built-in data source plugin.
- **Web pages can't read your history.** The recorded data needs a random
  password, generated at install and kept in a file only you can read. Web
  pages get no CORS access, and Grafana refuses requests made under another
  site's name (DNS rebinding). Grafana's default `admin:admin` account is
  disabled.
- **No login for you.** Grafana gives anonymous visitors on this Mac the Editor
  role. That suits a single-user Mac. On a Mac shared with other accounts,
  note that **those accounts can open the dashboards** and see process names
  and resource use, though not contents, arguments or network destinations.
- **Root is opt-in and minimal.** Only the optional root exporter runs as root,
  from a root-owned copy in root-owned folders. Root never runs a file your
  user account can change. The installer itself runs from your checkout, so
  run it only from a checkout you trust (see [SECURITY.md](SECURITY.md)).
- **Claude Code usage is opt-in.** `barograph claude enable` never redirects a
  company's Claude Code telemetry, and keeps numbers only (see
  [above](#where-your-claude-code-tokens-go)). The receiver accepts only Claude
  Code's binary format with its token, under its own host name, so web pages and
  other accounts cannot write to it.
- **Check it yourself.** `barograph doctor` probes your install the way a
  hostile web page or another account would, and reports anything open:

  ```text
  VictoriaMetrics (127.0.0.1:18428)
    ✔ refuses queries without the password
    ✔ sends no CORS headers to other origins
  Grafana (http://mac.localhost:13000)
    ✔ redirects foreign Host headers (DNS-rebinding protection)
    ✔ default admin:admin login is refused
  ...
  ```

Found a vulnerability? Report it privately: see [SECURITY.md](SECURITY.md).
The threat model is in [docs/security/THREAT-MODEL.md](docs/security/THREAT-MODEL.md).

## Exploring the data

Use Grafana's **Explore** view. A few
starting points:

```promql
# Which apps used the most CPU over the last 24 hours?
topk(10, avg_over_time(sum by (app) (barograph_process_cpu_percent)[24h:]))

# Who is writing to disk right now?
topk(5, sum by (process) (barograph_process_disk_write_bytes_per_second))

# When was the machine actually short on memory?
barograph_memory_pressure > 0

# Which process wakes the CPU the most (bad for battery)?
topk(5, sum by (process) (barograph_process_wakeups_per_second))
```

All exporter metrics start with `barograph_`. Telegraf metrics keep their usual
names (`cpu_usage_user`, `disk_used_percent`, `net_bytes_recv`, …). To list every
metric, open Explore and use the metrics browser.

## Ask an AI agent about your Mac

`skills/barograph-health` is an [Agent Skill](https://agentskills.io): a folder with
instructions and a script that teach an AI agent to read your barograph history and
answer questions like *"How has my Mac been doing the past 48 hours? Anything I
should change?"*, *"What made it busy yesterday at 3 pm?"*, *"Is barograph itself
too expensive to keep running?"* or, with Claude Code usage on, *"Where do my Claude
Code tokens go?"*

The agent runs `skills/barograph-health/scripts/health_report.py` (standard-library
Python, read-only), which summarises CPU, memory pressure, swap, thermals, disk,
battery, sleep, the heaviest processes and barograph's own cost. The agent then explains
what is fine, ranks what to change, and calls out the readings that look alarming
but are normal on macOS. For Claude Code, it runs `claude_report.py` in the same
folder and follows `references/claude-usage.md`, which maps each finding to the
command or setting from Claude Code's documentation.

The skill needs an agent that runs **on this Mac** with a shell, because barograph only
listens on `127.0.0.1`. Cloud chat apps can't reach it.

| Agent | Install |
|---|---|
| Claude Code, inside this repository | Nothing to do: `.claude/skills/barograph-health` links to it |
| Claude Code, everywhere | `barograph claude enable` links it. Without Claude Code usage: `ln -s ~/barograph/skills/barograph-health ~/.claude/skills/barograph-health` |
| Another agent that supports Agent Skills | Link or copy `skills/barograph-health` into that agent's skills folder (see its docs) |
| Any other agent with a shell | Ask: *"Read ~/barograph/skills/barograph-health/SKILL.md and follow it to check my Mac's health."* |

You can also run the report yourself:

```bash
python3 -I ~/barograph/skills/barograph-health/scripts/health_report.py --hours 48
```

Your metrics stay on your Mac. The skill tells the agent not to send them anywhere
and not to change any setting without asking. The agent's own model provider still
sees whatever the agent reads, as with any agent session.

## Troubleshooting

| Symptom | Fix |
|---|---|
| The page doesn't load | Run `barograph status`. In on-demand mode Grafana may be stopped; `barograph` starts it. |
| `mac.localhost` doesn't resolve | Some VPN or DNS-filtering tools override it; use <http://127.0.0.1:13000>, or install with `BAROGRAPH_HOST=127.0.0.1`. |
| `barograph vmui` says it was removed | A browser logged in to VictoriaMetrics lets any web page write fake metrics into it. Query in Grafana's **Explore** view instead, and quit the browser once to drop a saved login. |
| No root exporter data after upgrading | VictoriaMetrics now needs a password: run `sudo ~/barograph/scripts/install-root-exporter.sh` once. |
| System processes show no CPU or memory | Expected without root; see [Full coverage](#full-coverage-every-process-plus-power-metrics). |
| No root exporter data after moving `BAROGRAPH_VAR` (or `barograph doctor`: "no recent root-exporter samples") | The new data folder has a new VictoriaMetrics password and the root exporter still sends the old one: run `sudo ~/barograph/scripts/install-root-exporter.sh`. |
| "root daemon runs an older build" | `sudo ~/barograph/scripts/install-root-exporter.sh` |
| `barograph: command not found` | Run `~/barograph/scripts/install.sh`; it links `barograph` into Homebrew's `bin`. |
| Something else | Logs are in `~/Library/Logs/barograph` (`barograph logs`); the root exporter logs to `/Library/Logs/barograph`. |

## Uninstall

```bash
sudo ~/barograph/scripts/uninstall.sh --root-only   # remove the root exporter, if installed
barograph uninstall                                 # stop and remove the services, keep recorded data
barograph uninstall --purge                         # ...and also delete recorded data and logs
```

`sudo ~/barograph/scripts/uninstall.sh --purge` removes everything in one go, root
exporter included. `--root-only` cannot be combined with `--purge`: it removes only
the root exporter and deletes no data, so the pair is rejected.

`--purge` only deletes the default folders, or folders that the installer created
for a custom `BAROGRAPH_VAR` or `BAROGRAPH_LOGS`, and only inside your home folder. If
you pointed a setting at a folder that already existed, barograph leaves that folder
alone and tells you so.

Uninstalling also takes barograph's keys out of Claude Code's settings, and its skill
links out of Claude Code's skills folder, if `barograph claude enable` put them there.

Homebrew packages are left installed. Remove them with
`brew uninstall victoriametrics telegraf grafana`.

## Limitations

- Per-process **network** traffic is not collected yet. macOS only exposes it
  through `nettop` and the private NetworkStatistics framework.
- Processes that start *and* exit between two samples (10 s by default) don't
  appear individually, though their usage still counts in the system totals.
- `powermetrics` output differs between macOS versions and chips. barograph exports
  its numeric values generically as `barograph_powermetrics_*` and skips
  per-frequency histograms.
- The same process can appear under slightly different names with and without
  root, when macOS truncates the name.
- Claude Code usage from session files has no request latency or time to first
  token, and its cost can lag, since Claude Code updates its totals there from time
  to time. A repository's
  own `.claude/settings.json` can still point Claude Code's telemetry elsewhere for
  that project; `barograph claude status` does not see it.
- Tested on macOS 27 on Apple Silicon. The exporter targets macOS 13+, but older
  versions and Intel Macs are untested. Reports are welcome. On Intel Macs,
  `powermetrics` has no Neural Engine (ANE) sampler, so barograph leaves it out there.

## Development

```text
exporter/                       Swift package: barograph-exporter
  Sources/barograph-exporter/
    ProcessCollector.swift      per-process metrics (libproc)
    SystemCollector.swift       memory, swap, pressure, thermal state
    IOKitCollector.swift        disk, GPU, battery, power
    PowerMetricsCollector.swift powermetrics (root only)
    main.swift                  sampling loop, buffering push to VictoriaMetrics
  Sources/BarographCore/        the connection to VictoriaMetrics, shared by every program
  Sources/MetricItems/          which metrics to show and how: no interface, fully tested
  Sources/barograph-menubar/    the menu bar view
config/
  telegraf.conf
  grafana/                      grafana.ini + provisioning (data source, dashboards)
dashboards/
  generate.py                   generates the dashboard JSON; edit this, not the JSON
scripts/
  barograph                        the `barograph` command
  install.sh, uninstall.sh      per-user install / removal
  install-root-exporter.sh      optional root exporter
  status.sh, ui.sh, grafana-idle.sh
  doctor.sh                     `barograph doctor`: security self-check
  sbom.sh, sbom_audit.py        SBOM generation and license audit
  tests/                        security invariants, mutation, behaviour and end-to-end tests
skills/barograph-health/           Agent Skill: health check from the recorded metrics
skills/barograph-optimize/         Agent Skill: a better Claude Code setup, from the recorded usage
sbom/                           CycloneDX SBOMs and the license audit
docs/security/                  threat model, open-source readiness (SLSA, OpenSSF)
.githooks/pre-commit            runs the security checks before each commit (install: see below)
```

Common tasks:

```bash
cd exporter && swift build -c release && .build/release/barograph-exporter --once  # print one sample
python3 dashboards/generate.py                                                 # regenerate the dashboards
barograph install                                                                 # rebuild and restart everything
shellcheck -x scripts/*.sh scripts/barograph scripts/tests/*.sh                   # lint the scripts
cd exporter && swift test                                                      # exporter unit tests
scripts/tests/security-invariants.sh                                           # security measures all in place
scripts/tests/e2e-stack.sh                                                     # end-to-end security test
python3 -I skills/barograph-health/scripts/health_report.py --hours 24            # health report from live data
python3 -I skills/barograph-health/scripts/claude_report.py --hours 168           # Claude Code usage report from live data
scripts/tests/local-ci.sh                                                      # every CI check, on this Mac
git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s                                # install the pre-commit hook (main's installer)
```

**Security measures are guarded by tests.** If you remove or weaken one (a
Grafana setting, a VictoriaMetrics flag, a check in a script), the pre-commit
hook and CI fail and name the threat it guarded against. If the change is
intended, update `scripts/tests/security-invariants.sh` in the same commit and
explain why. A new security measure needs a new invariant, and a matching
line in `scripts/tests/mutation-test.sh` to prove the invariant works.

The pre-commit hook runs from `.git/barograph-hooks`, a copy of `main`'s hook and
invariants, never from the files you are committing. Install it, and update it
when the hook or its tests change on `main`, with `main`'s own installer:
`git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s`. Running the installer from the working tree
would run whatever version the checked-out branch has, and a bare `main` could
name a tag fetched from someone else's remote. A branch from someone
else therefore cannot change the code that runs on your commit.

**Finding new problems.** The invariants only stop known fixes from being
undone. CodeQL, zizmor, Semgrep, shellcheck and the secret scanners find known
patterns. None of them finds design flaws, such as a check that ignores macOS
ACLs or a token a pull request can reach. For those, use reviews that reason
about the code, such as an AI-assisted security review
(`/security-review` or `/claude-security` in Claude Code), before a release. Pick a vulnerability scan; an attack surface analysis is a
different report.

Fix what they find the same way: the fix, an invariant, and a mutation line.

Grafana reloads dashboard files within 30 seconds. You can edit dashboards in the
Grafana UI, but the next file change overwrites those edits. Port anything you want
to keep into `dashboards/generate.py`.

CI (`.github/workflows/`) runs the security invariants and the mutation test,
checks the dashboards and licenses, lints the scripts and workflows
(shellcheck, zizmor), scans for secrets (TruffleHog) and code issues (Semgrep), and tracks the
OpenSSF Scorecard. CodeQL (Swift, Python and GitHub Actions, extended queries)
runs through GitHub's default code-scanning setup on every pull request and
weekly; a ruleset blocks merging on its high-severity alerts. The macOS job
(exporter build and tests, the end-to-end security test) is slower, so it runs
only on pull requests that change the exporter, scripts or config, or on demand. `scripts/tests/local-ci.sh` runs all of it on your Mac. Tagged
releases are built only from commits on `main`, and carry signed SLSA build
provenance.

### Contributing

Issues and pull requests are welcome, especially per-process network metrics,
testing on Intel Macs and older macOS versions, and new dashboard panels.
[CONTRIBUTING.md](CONTRIBUTING.md) explains the setup, the checks and the rules;
everyone follows the [Code of Conduct](CODE_OF_CONDUCT.md). Report security
issues privately, as [SECURITY.md](SECURITY.md) describes, not in issues.
Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Licenses and enterprise use

barograph itself is [MIT-licensed](LICENSE). It installs VictoriaMetrics (Apache-2.0),
Telegraf (MIT) and Grafana (AGPL-3.0) from Homebrew, unmodified.

[`sbom/`](sbom/) holds CycloneDX SBOMs for every component (about 3,500 packages)
and a reviewed license audit. **In short:** employees can install and use barograph on
work laptops in compliance with every license. The one thing to check is whether
your company's open-source policy allows AGPL software (Grafana) at all. Running it
unmodified on `127.0.0.1` triggers no AGPL obligations. Full reasoning is in
[sbom/LICENSE-AUDIT.md](sbom/LICENSE-AUDIT.md).

After upgrading components, regenerate the SBOMs and the audit with `scripts/sbom.sh`
(needs `brew install syft`).
