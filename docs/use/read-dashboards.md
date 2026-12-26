# Read the dashboards

Run `barograph` to open the dashboards. There are three:

| Dashboard | Question it answers |
|---|---|
| *macOS Overview* | What did my whole Mac do, and which apps caused it? |
| *macOS Process Explorer* | What did one app do over time? |
| *Claude Code: where the tokens go* | What used my Claude Code tokens? It is empty until you [turn it on](claude-code.md). |

To change dashboard, open *Dashboards* in Grafana's menu. Grafana is the program that draws the
charts.

## Answer a question

| Question | Where to look |
|---|---|
| Why was my Mac slow at 3 pm? | *Overview*: set the time range, then compare *CPU usage* with *Top processes by CPU*. Check *System states* for memory pressure. |
| Why was it hot or loud? | *Overview*: *Thermal* and *System states*, then *Top processes by CPU* and *GPU utilization* at the same time. |
| What drained the battery? | *Overview*: *Top processes by energy*, then *Top processes by wakeups*. |
| Does an app leak memory? | *Process Explorer*: type `.*Name.*` in *Name regex*, with the app's name, select seven days, and look at *Memory footprint*. A leak goes up and does not come down until the app quits. |
| What wrote so much to disk? | *Overview*: *Top processes by disk writes*. |
| Do I need more memory? | *Overview*: *Memory pressure* and *Swap & compression activity*, not *Memory used*. |

## Read the values correctly

- **CPU of a process can be more than 100%.** 100% is one full CPU core. An app that uses four
  cores shows 400%.
- **High *Memory used* is normal.** macOS fills free memory to go faster. *Memory pressure*
  tells you if memory is short: *Normal* is good, *Warning* and *Critical* are not.
- **Memory of a process is its physical footprint.** It is the same number as the *Memory*
  column in Activity Monitor.
- **Load is the number of tasks that want a CPU core.** *Load (1m) / cores* above 100% means
  that tasks wait. A short time above 100% is not a problem.
- **A *wakeup* is an app that interrupts an idle CPU.** Many wakeups use battery, even when the
  CPU use is low.
- **A gap in a chart** means that nothing was recorded. Usually, your Mac was asleep.

Point at the ⓘ beside a chart's title to read what the chart shows.

## Explore one app

![The macOS Process Explorer dashboard: CPU, memory, disk, energy and wakeups per app](../images/process-explorer.png)

<sub>The data in this picture is made up. The browser's memory (yellow) goes up all
afternoon: this is what a leak can look like.</sub>

At the top of *macOS Process Explorer*:

- **Group by** `app` adds an app's helper processes together. `process` shows each name
  separately.
- **Name regex** keeps only the names that match, for example `.*Chrome.*`. Keep the `.*` on both
  sides, and write capital letters as the app does.
- **User** keeps the processes of one account.
- **Top N** sets how many lines each chart shows.

## Change a dashboard

You can edit a dashboard in Grafana, but an update of barograph replaces your changes. To keep
them, use *Save as* and give the copy a new name.

For your own questions, see [Query the data](query-data.md).
