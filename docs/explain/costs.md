# What it costs

barograph runs all the time, so it must be light. These values were measured with barograph
itself, on an M1 Max with about 900 processes, the default settings, the root exporter, and no
dashboard open.

| | Total | Largest part |
|---|---|---|
| **CPU** | 3.3% of one core | Grafana 1.5%, VictoriaMetrics 1% |
| **Memory** | 490 MB on average, 600 MB at most | VictoriaMetrics 260 MB, Grafana 190 MB |
| **Wakeups** | 270 per second | Grafana 180 per second |
| **Power** | about 50 mW (estimate) | Grafana, about half |
| **Disk writes** | 55 to 80 KB per second | VictoriaMetrics |
| **Disk space** | 1.5 to 3 GB for 30 days of data | VictoriaMetrics |

**Disk writes are higher than our target of 36 KB per second.** Two seven-day measurements, one
day apart in late December 2026, gave 78 and then 56 KB per second.

While a dashboard is open, CPU use can reach 30% of one core for a moment at each refresh.

**Disk space grows, then stops.** VictoriaMetrics deletes one full month at a time. So the disk
holds up to one month more than the 30 days that you keep. Plan for 2 to 4 GB.

**On a MacBook Air**, expect barograph to use 1 to 3% of the battery in light use. This is an
estimate.

**[Desktop widgets](../use/desktop-widgets.md)** are off by default. They change with the menu bar, so macOS
draws them again up to once every 10 seconds while the display is on. On one Mac with six widget settings, three
of them on the desktop, the widgets used 1.2% of one core. macOS's own `chronod` and `NotificationCenter` used 1.9%
together, which includes all other widgets. While the display is off, nothing is drawn.

The trends are read every 5 minutes. With 30 days of made-up data, all built-in metrics and three top lists,
this took 0.15 seconds, and about half a second of the database's CPU time.

**The [menu bar view](../use/menu-bar.md)** is off by default. With two metrics, it adds about 0.3%
of one core, 14 MB of memory and less than one wakeup per second.

## Make it lighter

| Change | Effect |
|---|---|
| Run Grafana only while you use it | CPU goes down to 1.8% of one core, wakeups to 77 per second, and memory by about 190 MB |
| Measure every 30 seconds | Disk writes, disk space and much of the CPU use go down, to about a third (estimate) |
| Keep 14 days | Less disk space |

[Use a small Mac](../use/small-mac.md) shows how to do the first two.

## Measure it on your Mac

Look for `victoria-metrics`, `grafana`, `telegraf` and `barograph-exporter` in *macOS Process
Explorer*. Or [ask your agent](../use/ask-an-agent.md): *Does barograph itself use too much?*
