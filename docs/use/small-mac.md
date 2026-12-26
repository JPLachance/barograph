# Use a small Mac

On a MacBook Air, or a Mac with 16 GB of memory or less, use two settings that make barograph
lighter. They work for a new install and for an existing one.

**New install:**

```bash
git clone https://github.com/JPLachance/barograph.git ~/barograph
BAROGRAPH_GRAFANA_MODE=on-demand BAROGRAPH_INTERVAL=30 ~/barograph/scripts/install.sh
barograph
```

**barograph is already installed:**

```bash
BAROGRAPH_GRAFANA_MODE=on-demand BAROGRAPH_INTERVAL=30 barograph install
```

This restarts barograph and keeps your data. barograph remembers the settings for the next
installs. If you use the [root exporter](root-exporter.md), run its install command again too:
it has its own copy of the interval.

## What the settings do

| Setting | What you get | What you give up |
|---|---|---|
| `BAROGRAPH_GRAFANA_MODE=on-demand` | Grafana, the program that draws the charts, runs only while you use it. This saves 150 to 190 MB of memory and most wakeups. | The dashboards take a few seconds to open. |
| `BAROGRAPH_INTERVAL=30` | barograph measures every 30 seconds, not every 10. Disk writes, disk space and much of the CPU use go down, to about a third (estimate). | You can miss a spike shorter than 30 seconds. |

Open the dashboards with `barograph`, which starts Grafana. Grafana stops after 30 minutes
without use, or when you run `barograph stop`. **Recording never stops.**

## What to expect

These values are estimates, from [measurements on a larger Mac](../explain/costs.md).

| | Default settings | Small Mac settings |
|---|---|---|
| Memory, with no dashboard open | 500 to 600 MB | about 400 MB |
| CPU | about 3% of one core | about 1% of one core |
| Most disk space, for 30 days of history | 2 to 4 GB | 1 to 1.5 GB |

To use less disk space, also keep less history: add `BAROGRAPH_RETENTION=14d`.

## Check it after two days

Open *macOS Overview* and look at *Memory pressure*. If it is yellow or red while
`victoria-metrics` is near the top of *Top processes by memory (footprint)*, please [open an
issue](https://github.com/JPLachance/barograph/issues). The database's memory limit is 512 MB on
every Mac, and you cannot change it yet.

## Go back to the defaults

```bash
BAROGRAPH_GRAFANA_MODE=always BAROGRAPH_INTERVAL=10 barograph install
```
