# barograph compared with other Mac monitors

Many tools show what your Mac does *now*. barograph records what each app did, so that you can
look at it *later*. Use this page to select the right tool, also if it is not barograph.

## Select a tool

| You want to… | Use |
|---|---|
| Look at your Mac now, with nothing to install | Activity Monitor, which is part of macOS |
| See live values in the menu bar, for free, and nothing more | [Stats](https://github.com/exelban/stats) |
| See live values, control the fans and get alerts | [iStat Menus](https://bjango.com/mac/istatmenus/) (paid) |
| Record history with an app, not a browser | [Mac Performance Monitor](https://github.com/Zesty0wl/mac-performance-monitor) |
| See the power and the clock speed of an Apple chip in Terminal | [macmon](https://github.com/vladkens/macmon) |
| Go back weeks, make your own charts and queries, ask an AI agent, or see your Claude Code tokens | **barograph** |

You can use barograph together with any of them.

## Compare the details

| Tool | Where you see it | How much history | For AI agents | Works on | License |
|---|---|---|---|---|---|
| **barograph** | Grafana, in your browser; also [the menu bar](../use/menu-bar.md) | 30 days, or the time that you set | Skills and queries that read the history | macOS 13 or later | MIT |
| **Activity Monitor** | App | Now, and the last 12 hours for energy | Nothing | Every Mac | Part of macOS |
| **Stats** | Menu bar | [24 hours](https://redirect.github.com/exelban/stats/issues/3820) | Nothing on its page | macOS 12 or later | MIT |
| **iStat Menus** | Menu bar | Graphs; its page does not say how long | Nothing on its page | macOS 13.5 or later | Paid |
| **Mac Performance Monitor** | Menu bar and app | The time that you set | A read-only MCP server | macOS 15 or later, Apple Silicon | MIT |
| **macmon** | Terminal | None of its own; Prometheus can store its values | JSON output | Apple Silicon, tested on macOS 14 or later | MIT |

These facts come from the page of each project, read between October and December 2026. Is one
wrong or out of date? [Open an issue](https://github.com/JPLachance/barograph/issues).

## What you give up with barograph

- You install it from Terminal, and it needs Homebrew.
- It runs a database and Grafana in the background. This uses more memory than a tool that shows only live values:
  see [What it costs](costs.md).
- Values are up to 15 seconds old.
- It does not send alerts, control the fans or record network traffic for each app.

## Can I build this myself with Prometheus and Grafana?

Yes, and barograph uses the same type of tools. General collectors such as `node_exporter` were
made for Linux, so they miss values that matter on a Mac, or show different ones. [How it
works](how-it-works.md#why-it-has-its-own-exporter) has the details. barograph gives you a
collector made for macOS, ready dashboards and safe default settings.
