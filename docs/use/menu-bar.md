# Show metrics in the menu bar

barograph can show live values at the top of your screen. It shows the metrics that you select,
and compares each one with its average of the last 24 hours.

```bash
BAROGRAPH_MENUBAR=on barograph install
```

This restarts barograph and keeps your data. The menu bar then shows *CPU* and *Pressure* (memory
pressure).

**Nothing in the menu bar?** On macOS 26 and later, allow barograph in *System Settings > Menu
Bar*.

## Use it

Click the values to open the menu. It shows each value beside its average of the last 24 hours, so
you see if your Mac works more than usual.

- **Show in Menu Bar** adds or removes a metric: CPU, memory, swap, GPU, power, battery, free disk
  space, network, or what [Claude Code](claude-code.md) cost.
- **Open Dashboards** does the same as the `barograph` command.
- **Quit** closes the menu bar view until your next login.

| You see | Meaning |
|---|---|
| `–` | No recent data |
| `⚠` | The value could not be read. The menu tells you why. |
| `…` | The other metrics do not fit. They are in the menu. |

A value is usually up to two intervals old: 20 seconds by default. If the data stops, the last
value stays for one minute, or for three intervals if that is longer. Then you see `–`. A value over a
longer time, such as the cost of Claude Code in the last 24 hours, stays until that time has passed.

## Show a metric of your own

You can show any value that barograph records. Select **Edit Items…** in the menu. This opens
`menubar.json`, a file in the [data folder](../reference/files-and-ports.md). This example shows
the CPU use of the whole Mac, then of Docker:

```json
{
  "items": [
    "cpu",
    { "label": "Docker", "query": "sum(barograph_process_cpu_percent{app=~\"Docker.*\"})", "unit": "percent" }
  ]
}
```

| Part | What to write |
|---|---|
| A name, such as `"cpu"` | A metric from the menu: `cpu`, `memory`, `pressure`, `swap`, `gpu`, `power`, `battery`, `disk`, `download`, `upload` or `claude` |
| `label` | The text before the value |
| `query` | A [PromQL query](query-data.md) that gives one number. Use `sum()` or `max()` to make one number of many. |
| `unit` | `number`, `percent`, `bytes`, `bytes/s`, `watts` or `usd` |

Try the query in Grafana's *Explore* page first. The order in the file is the order in the menu
bar, and 20 items is the maximum. Save the file: the menu bar changes at its next reading.

Other people can see your menu bar when you share your screen. The metrics from the menu show only
numbers. An item of your own also shows its label.

## Turn it off

```bash
BAROGRAPH_MENUBAR=off barograph install
```

This also turns off the [desktop widgets](desktop-widgets.md). Your `menubar.json` stays, for the next
time.
