# barograph: a Mac system monitor with history

**A flight recorder for your Mac.** barograph is a free, open-source system monitor for
macOS that remembers. Every 10 seconds, it records how much CPU, memory, disk and energy each
app uses. It keeps 30 days of history on your Mac and shows it in Grafana dashboards.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-tested-black)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/JPLachance/barograph/badge)](https://scorecard.dev/viewer/?uri=github.com/JPLachance/barograph)

![The macOS Overview dashboard: six hours of CPU, memory and power, with one app causing a spike at 3 pm](docs/images/macos-overview.png)

<sub>The data in this picture is made up.</sub>

Activity Monitor shows you *now*. barograph answers questions about the past:

- Why was my Mac slow, hot or loud at 3:14 pm on Tuesday?
- Which app used more and more memory all week?
- What drained the battery overnight?
- Where did my [Claude Code tokens](docs/use/claude-code.md) go, and what did they cost?

You can [find the answers in the dashboards](docs/use/find-the-cause.md), or
[ask an AI agent](docs/use/ask-an-agent.md) on your Mac to find them.

**Is it the right tool for you?** For fan control or alerts, other tools are better. [Compare barograph with Activity Monitor, Stats, iStat Menus and
others](docs/explain/compare.md).

## Install

You need a Mac with macOS 13 or later, [Homebrew](https://brew.sh), and Apple's Command
Line Tools (`xcode-select --install`).

> **Does your Mac have 16 GB of memory or less?** Use the
> [settings for a small Mac](docs/use/small-mac.md) instead of the second command.

```bash
git clone https://github.com/JPLachance/barograph.git ~/barograph
~/barograph/scripts/install.sh
barograph
```

The last command opens the dashboards at <http://mac.localhost:13000>. The first data
appears in a few seconds. barograph then records in the background and starts again
each time you log in.

**Next:** [take the first steps](docs/use/get-started.md). It takes five minutes.

## Use it every day

| Command | What it does |
|---|---|
| `barograph` | Opens the dashboards |
| `barograph status` | Shows if barograph is recording |
| `barograph doctor` | Checks that your data is protected |
| `barograph help` | Lists the other commands |

## Do more

| I want to… | Read |
|---|---|
| Know why my Mac was slow, hot or low on battery | [Find the cause](docs/use/find-the-cause.md) |
| Understand the charts | [Read the dashboards](docs/use/read-dashboards.md) |
| See live values in the menu bar | [Show metrics in the menu bar](docs/use/menu-bar.md) |
| See the last hours or days on the desktop | [Show desktop widgets](docs/use/desktop-widgets.md) |
| See system processes, and CPU and GPU power | [Record every process](docs/use/root-exporter.md) |
| Know where my Claude Code tokens go | [Record Claude Code usage](docs/use/claude-code.md) |
| Keep more history, or change another setting | [Configuration](docs/reference/configuration.md) |
| Fix a problem | [Troubleshoot](docs/use/troubleshoot.md) |
| Update or remove barograph | [Update or uninstall](docs/use/update-or-uninstall.md) |

[**All the documentation**](docs/README.md)

## Before you install

- **Your data stays on your Mac.** There is no account, no cloud and no telemetry. Other
  computers cannot connect to barograph. [Privacy](docs/explain/privacy.md) tells you what
  is recorded and who can see it.
- **It uses some of your Mac.** Expect about 500 MB of memory, 3% of one CPU core and 2 to
  4 GB of disk. [What it costs](docs/explain/costs.md) has the measurements.
- **It has limits.** For example, it does not record network traffic per app, and it is
  tested on macOS 27 with Apple Silicon only.
  [See all the limits](docs/explain/how-it-works.md#limits).

## Get help or take part

- Ask a question in [Discussions](https://github.com/JPLachance/barograph/discussions).
- Report a bug in [Issues](https://github.com/JPLachance/barograph/issues).
- Report a security problem [in private](SECURITY.md).
- Change the code or the documentation: start with [CONTRIBUTING.md](CONTRIBUTING.md).

## License

barograph has the [MIT License](LICENSE). It installs VictoriaMetrics (Apache-2.0),
Telegraf (MIT) and Grafana (AGPL-3.0) from Homebrew and does not change them. To use it on
a company laptop, read the [license audit](sbom/LICENSE-AUDIT.md).
