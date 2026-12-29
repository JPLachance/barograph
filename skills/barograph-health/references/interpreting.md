# Interpreting barograph data

## Readings that mislead

**A short-lived process averaging hundreds of % CPU.** `avg_over_time()` only
averages the samples in which a series exists, so a scanner that ran at 500% for
20 seconds "averages" 500%. Rank by core-hours, as the script does. Use peaks only
to answer "what spiked".

**High load average.** macOS's load average is the number of threads runnable or
waiting for a CPU, averaged over 1, 5 and 15 minutes. Unlike Linux, it doesn't
count threads blocked on disk. Short spikes far above the core count happen when
many daemons start at once, typically on wake or during maintenance. It matters
only when CPU busy % is also high for minutes and the person noticed slowness.

**Gaps in the data.** The Mac was asleep, or barograph was stopped. Sparse hours on
battery overnight mean sleep with brief maintenance wakes (dark wakes, Power Nap).
Gaps while the Mac was clearly in use mean barograph was down (`barograph status`).
Never treat sleep as idle time.

**One exporter collection lasting minutes.** It began just before sleep and ended
after wake. Only the p99 matters.

**Memory "used" at 50–70%.** macOS fills spare memory with file cache
(`cached_files`) and frees it instantly. Judge memory by **pressure** and **swap**.

**`kernel_task` and `launchd` as top disk writers.** macOS charges file-system
metadata writes (APFS) to `kernel_task`. It charges some delayed writes made on
behalf of apps to `launchd`: system logs, the Spotlight index, app caches. The
real files show only in `sudo fs_usage -w -f diskio`; suggest the person run it,
don't guess. Steady background writes alone aren't a health problem. Apple
doesn't publish SSD endurance ratings, so don't quote one.

**Fast fans.** Fans follow heat, so look for the cause in the minutes before `fan_fastest_at`. If CPU, GPU
and power were normal then, say that barograph cannot tell: a warm room, charging or blocked vents
can do it. `fans` = 0 is a Mac without a fan. No `fans` line means that they could not be read.

**`caffeinate` keeping the Mac awake.** Check its parent (`ps -o ppid= -p <pid>`).
AI agents often run `caffeinate -i -t 300` during a session, so it may be you.

**Many copies of a system service** (MTLCompilerService, distnoted, cfprefsd).
Normal when the count stays flat. Mention it only if it keeps climbing.

**A large browser process.** Normal if it later drops (peak vs now). A leak is
steady growth over hours (`memory_growth_gb`), confirmed on its chart.

**"(other processes, folded)".** The exporter keeps up to 3,000 process entries
and merges the rest into one. It's a bucket, not a process.

**No system processes, no CPU/GPU power, no `thermal_pressure`.** The optional
root exporter isn't installed (`running_as_root` = 0), so per-process data covers
only this user. Say so in the scope, and suggest
`sudo ~/barograph/scripts/install-root-exporter.sh` only if the question needs it.

**Settings in the report are today's.** `pmset` values and sleep blockers are read
now; they may have changed during the window. Before blaming a past event (e.g. a
night without sleep) on a current value, check `pmset -g log` around that time and
ask whether the setting was changed.

**barograph log warnings.** These come from the end of each log, not only the window.
Telegraf `connection refused` right after an install or reboot is VictoriaMetrics
starting. Deprecation warnings are configuration upkeep, not machine health.

## Thresholds that matter

| Signal | Act when |
|---|---|
| Memory pressure (0 normal, 1 warning, 2 critical) | warning > 5% of the time, or any critical |
| Swap | several GB, or swap-outs climbing during normal work |
| Thermal state (0 nominal, 1 fair, 2 serious, 3 critical) | serious or worse beyond brief bursts. Fair under load is normal |
| CPU busy (whole Mac) | p95 > 70% for hours: find the process |
| Startup disk | > 85% used. macOS needs free space for swap and updates |
| Disk I/O errors | any. Suggest a backup and Disk Utility First Aid |
| Exporter collection p99 | > 2 s |
| Display sleep (`pmset`) | `0` (never): with the display on, the Mac never idle-sleeps. Fix in System Settings → Lock Screen |

**Battery.** `health_pct` is full-charge capacity divided by design capacity, so it
can differ by a few points from System Settings' *Maximum Capacity*, which Apple
computes its own way. Quote System Settings (`system_profiler SPPowerDataType`) for
the official figure and condition.
macOS reports *Service Recommended* when capacity has dropped significantly; Apple
batteries are designed to keep 80% of original capacity (the AppleCare+ replacement
threshold). Below 80%, mention service options. If the battery sits at ~100% on
AC most of the time:
- Apple silicon on macOS 26.4 or later: set a charge limit in System Settings →
  Battery → Charging (80–100%).
- Older systems or Intel Macs: make sure Optimized Battery Charging is on
  (System Settings → Battery → ⓘ next to Battery Health).

Check the `machine` section (`arch`, `macos`) before choosing.

## What barograph itself should cost

Reference: one Apple silicon laptop, ~1,000 processes, 10 s interval, root
exporter on, Grafana always running. Scale with process count and interval.

| | Reference | Investigate above |
|---|---|---|
| CPU | ~3% of one core (VictoriaMetrics ~1, Grafana ~0.8, exporter ~0.7, Telegraf ~0.4, powermetrics ~0.3) | 5% |
| Memory | ~550 MB average (VictoriaMetrics ~320, Grafana ~155) | 1.2 GB |
| Disk writes | 20–45 KB/s | 100 KB/s |
| Grafana folder | ~600 MB, fixed (bundled plugins) | — |

**Disk space.** VictoriaMetrics deletes data a whole month at a time, on the 1st of
the following month. It therefore peaks at **retention + up to one month** of data.
The script projects that peak from the `data/` folder (the cache folder is rebuildable and excluded) as MB per recorded day × (retention days + 31). The
first day includes one-off index growth, so the projection is high on new installs
and becomes accurate after a few days. If it keeps growing faster than expected,
check `active_series` for runaway series. VictoriaMetrics also wants ≥ 20% of its
disk free.

**Ways to lower the cost**, cheapest first:
- `BAROGRAPH_GRAFANA_MODE=on-demand barograph install`: Grafana runs only while
  dashboards are open. Saves ~0.8% of a core, ~150 MB and ~145 wakeups/s.
- `BAROGRAPH_INTERVAL=30 barograph install`: roughly a third of the CPU, writes and
  storage. Spikes shorter than 30 s may be missed.
- `BAROGRAPH_RETENTION=14d barograph install`: less disk, no CPU or memory change.

On Macs with 16 GB or less, recommend the first two together:
[Use a small Mac](../../../docs/use/small-mac.md).
