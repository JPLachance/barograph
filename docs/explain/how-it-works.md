# How it works

barograph measures your Mac, stores the values in a database, and draws them. Everything runs on
your Mac.

```mermaid
flowchart LR
  mac(["Your Mac"]) --> exporter["barograph-exporter<br>processes, memory, GPU, power"]
  mac --> telegraf["Telegraf<br>CPU, network, disk space"]
  claude(["Claude Code<br>(optional)"]) --> usage["barograph-usage<br>tokens and cost"]
  exporter --> vm[("VictoriaMetrics<br>30 days of history")]
  telegraf --> vm
  usage --> vm
  vm --> grafana["Grafana<br>dashboards"]
  vm --> menubar["barograph-menubar<br>menu bar (optional)"]
  menubar --> widget["barograph-widget<br>desktop widgets (optional)"]
  vm --> skills["Skills<br>for AI agents"]
```

| Part | Job | Made by |
|---|---|---|
| `barograph-exporter` | Measures each process, and the values that only macOS knows | barograph |
| `barograph-usage` | Records [Claude Code usage](../use/claude-code.md), if you turn it on | barograph |
| `barograph-menubar` | Shows [metrics in the menu bar](../use/menu-bar.md), if you turn it on | barograph |
| `barograph-widget` | Shows trends in [desktop widgets](../use/desktop-widgets.md), if you turn them on | barograph |
| [Telegraf](https://www.influxdata.com/time-series-platform/telegraf/) | Measures CPU, load, network and disk space | InfluxData |
| [VictoriaMetrics](https://victoriametrics.com) | Stores the values | VictoriaMetrics |
| [Grafana](https://grafana.com/oss/grafana/) | Draws the dashboards | Grafana Labs |

Homebrew installs the last three, without changes.

## What occurs every 10 seconds

1. `barograph-exporter` asks macOS about each process and about the whole Mac. It calculates the
   speed of each process since the last time, for example its CPU use.
2. It sends the values to VictoriaMetrics. Telegraf does the same with its own values.
3. An open dashboard asks VictoriaMetrics for new data every 30 seconds.

If VictoriaMetrics is down, the exporter keeps up to 64 MB of values in memory, which is about
two hours. It sends them when VictoriaMetrics is back.

## Why it has its own exporter

Most tools of this kind were made for Linux. On a Mac, they give values that do not help. For
example, they report *resident memory*, which ignores the memory that macOS compresses.
barograph reads the values that macOS itself uses, so they match Activity Monitor.

It also calculates each process's speed before it sends it. macOS uses process numbers again
after a process stops; this way, two processes with the same number do not become one.

## Limits

- **Network traffic per app** is not recorded. macOS has no public way for a program to read it.
- **Very short processes** do not appear by name if they start and stop between two
  measurements. Their use still counts in the totals.
- **`powermetrics`**, Apple's power tool, gives different values on each chip and macOS version.
  barograph records what your Mac gives. An Intel Mac has no Neural Engine values.
- **Fan speed** comes from a part of macOS that Apple does not document. An update can stop it: then
  barograph records no speed.
- **Names can differ** a little with and without the root exporter, because macOS sometimes
  shortens them.
- **Tested on macOS 27 with Apple Silicon.** It is made for macOS 13 and later, but older
  versions and Intel Macs are not tested. [Tell
  us](https://github.com/JPLachance/barograph/discussions) if you use one.

## Read more

- [What it costs](costs.md) and [Privacy](privacy.md)
- [Files and ports](../reference/files-and-ports.md)
- [Architecture](../maintain/architecture.md), for people who change the code
- [Decision records](../adr/README.md), for the reasons
