# Querying barograph directly

Use this when the report raises a question it can't answer, such as *when* a spike
happened or *who* caused it.

## Connecting

Use the bundled helper. It finds the port and data folder, and authenticates
through barograph's netrc file, so the password never appears on a command line:

```bash
Q="<this skill's folder>/scripts/query.py"
python3 -I "$Q" '<promql>'                              # now, sorted by value
python3 -I "$Q" '<promql>' --at '2026-12-07 15:00'      # at a past moment
python3 -I "$Q" '<promql>' --range 48h --step 1h        # one point per hour
python3 -I "$Q" '{__name__=~"barograph_.*"}' | head        # discover series
```

VictoriaMetrics' own `/metrics` and admin endpoints need an admin key that barograph
gives no client, so they return 401. Use queries and `du` instead. Never print or
copy the netrc file.

## Metric names

- `barograph_*` come from the barograph exporter. Per-process metrics carry the labels `app`,
  `process` and `user`: `barograph_process_cpu_percent`, `_footprint_bytes`,
  `_wakeups_per_second`, `_disk_write_bytes_per_second`, `_energy_watts`, `_threads`,
  `_count`. Processes beyond the exporter's cap are folded into `app="_other"`.
  Machine metrics include `barograph_memory_pressure` (0 normal, 1 warn,
  2 critical), `barograph_memory_bytes{kind}`, `barograph_swap_used_bytes`,
  `barograph_thermal_state` (0–3, always present), `barograph_fan_speed_rpm{fan}`, `barograph_thermal_pressure{level}`
  (root exporter only), `barograph_battery_*`, `barograph_system_power_watts`,
  `barograph_powermetrics_*` (root exporter only), and `barograph_exporter_collect_seconds`.
- Telegraf metrics are `<measurement>_<field>`, tagged `db="telegraf"`:
  `cpu_usage_active{cpu="cpu-total"}`, `system_load1`, `disk_used_percent{path}`,
  `net_bytes_recv{interface}`, `processes_zombies`.

## Pitfalls

- Wrap cross-metric arithmetic in `sum()` or `max()`. Telegraf series carry extra
  labels (`db`, `device`, …), so `a + b` across them fails with "duplicate output
  timeseries" or silently matches nothing.
- Rank processes by totals, not `avg_over_time`, because short-lived processes inflate averages:
  `sum by (app) (sum_over_time(barograph_process_cpu_percent[48h])) * <interval> / 100 / 3600` = core-hours.
- Rates already per second (`*_per_second`) total as `sum_over_time(...) * interval` bytes.
  Not `integrate()`: it goes on with the last rate while the Mac sleeps or the program does not run.
- Use subqueries for aggregate-over-time: `max_over_time((sum by (app) (x))[48h:1m])`.
- The sampling interval may differ from 10 s (`BAROGRAPH_INTERVAL`): samples per hour = 3600 / interval.

## Ready-made queries

```promql
# Who used the CPU in each hour, in core-minutes (with --range 48h --step 1h,
# or --at for one hour). Not avg_over_time: short-lived processes inflate it.
topk(5, sum by (app) (sum_over_time(barograph_process_cpu_percent[1h])) * <interval> / 100 / 60)

# Hourly peak CPU and load
max_over_time(cpu_usage_active{cpu="cpu-total"}[1h])
max_over_time(system_load1[1h])

# Memory pressure timeline
max(barograph_memory_pressure)

# Samples per hour (360 at 10 s = fully recorded; low or 0 = asleep or barograph down)
max(count_over_time(barograph_memory_available_percent[1h])) or vector(0)

# Battery charge and adapter state per hour
last_over_time(barograph_battery_charge_percent[1h])
avg_over_time(barograph_power_adapter_connected[1h])

# Disk written per hour, and top writers in that hour (GB)
increase(barograph_disk_written_bytes_total[1h]) / 1e9
topk(3, sum by (process) (sum_over_time(barograph_process_disk_write_bytes_per_second[1h])) * <interval> / 1e9)

# Is a process's memory growing? (hourly)
sum(barograph_process_footprint_bytes{app="Safari"})

# Is a process count climbing?
sum(barograph_process_count{app="MTLCompilerService"})
```
