# Metrics

A *metric* is a value that barograph records over time. A *label*, such as `app`, divides a
metric: there is one series of values per app. To use these names, see [Query the
data](../use/query-data.md).

A name that ends in `_total` is a counter that only goes up. Use `rate()` or `increase()` with
it.

## Processes

Labels: `process` (the name), `app` (the app that it belongs to) and `user` (the account).
Processes with the same labels are added together.

| Metric | Meaning |
|---|---|
| `barograph_process_cpu_percent` | CPU use. 100 is one full core. |
| `barograph_process_footprint_bytes` | Memory, as in Activity Monitor's *Memory* column |
| `barograph_process_disk_read_bytes_per_second` | Disk reads |
| `barograph_process_disk_write_bytes_per_second` | Disk writes |
| `barograph_process_energy_watts` | Power that macOS attributes to the process |
| `barograph_process_wakeups_per_second` | Times that the process woke an idle CPU |
| `barograph_process_pageins_per_second` | Memory pages read back from disk |
| `barograph_process_threads` | Threads |
| `barograph_process_count` | Running processes with these labels |

Without the [root exporter](../use/root-exporter.md), macOS gives the use of your own processes only.
The others are counted in `barograph_process_count`, but they have no CPU, memory, disk or energy.

In each measurement, barograph keeps at most 3,000 combinations of labels, and adds the
smallest ones together as `_other`. If very many new names appear in a short time, a new name can
also go in `_other`, even if the process is large.

## Memory

| Metric | Meaning |
|---|---|
| `barograph_memory_bytes` | Memory by `kind`: `app`, `wired`, `compressed`, `cached_files`, `free` |
| `barograph_memory_used_bytes` | App, wired and compressed memory: Activity Monitor's *Memory Used* |
| `barograph_memory_total_bytes` | Memory in the Mac |
| `barograph_memory_pressure` | 0 normal, 1 warning, 2 critical |
| `barograph_memory_available_percent` | Memory that macOS considers available |
| `barograph_memory_compressor_uncompressed_bytes` | Size of the compressed memory before compression |
| `barograph_swap_used_bytes` | Swap in use |
| `barograph_swap_total_bytes` | Swap that macOS reserved |
| `barograph_vm_<event>_pages_total` | Memory pages, by event: `pageins`, `pageouts`, `swapins`, `swapouts`, `compressions`, `decompressions`, `faults`, `cow_faults`, `purges` |
| `barograph_vm_page_size_bytes` | Size of one page |

## Disk

Label: `device`, such as `disk0`.

| Metric | Meaning |
|---|---|
| `barograph_disk_read_bytes_total` | Bytes read |
| `barograph_disk_written_bytes_total` | Bytes written |
| `barograph_disk_reads_total` | Read operations |
| `barograph_disk_writes_total` | Write operations |
| `barograph_disk_read_time_ns_total` | Time spent on reads, in nanoseconds |
| `barograph_disk_write_time_ns_total` | Time spent on writes, in nanoseconds |
| `barograph_disk_read_errors_total` | Read errors |
| `barograph_disk_write_errors_total` | Write errors |

## GPU

Label: `gpu`, a number.

| Metric | Meaning |
|---|---|
| `barograph_gpu_device_utilization_percent` | Total GPU use |
| `barograph_gpu_renderer_utilization_percent` | Use of the renderer |
| `barograph_gpu_tiler_utilization_percent` | Use of the tiler |
| `barograph_gpu_memory_in_use_bytes` | Memory that the GPU uses |
| `barograph_gpu_memory_allocated_bytes` | Memory reserved for the GPU |

## Power, battery and heat

Your Mac gives only the values that its hardware has.

| Metric | Meaning |
|---|---|
| `barograph_system_power_watts` | Power that the whole Mac uses |
| `barograph_system_power_in_watts` | Power that comes in |
| `barograph_power_adapter_connected` | 1 if a power adapter is connected |
| `barograph_power_adapter_rated_watts` | Maximum power of the adapter |
| `barograph_battery_present` | 1 if the Mac has a battery |
| `barograph_battery_charge_percent` | Charge |
| `barograph_battery_charging` | 1 while the battery charges |
| `barograph_battery_power_watts` | Power into (+) or out of (-) the battery |
| `barograph_battery_health_percent` | Capacity now, compared with a new battery |
| `barograph_battery_cycle_count` | Charge cycles |
| `barograph_battery_temperature_celsius` | Battery temperature |
| `barograph_thermal_state` | 0 nominal, 1 fair, 2 serious, 3 critical |
| `barograph_fan_count` | Fans in the Mac. 0 if it has none. Nothing if barograph cannot read them. |
| `barograph_fan_speed_rpm` | Speed of a fan, in turns per minute. 0 if it stopped. Label: `fan`, a number. |
| `barograph_fan_min_rpm` | Slowest speed that the Mac gives for this fan. Label: `fan`. |
| `barograph_fan_max_rpm` | Fastest speed that the Mac gives for this fan. Label: `fan`. |

## With the root exporter only

| Metric | Meaning |
|---|---|
| `barograph_thermal_pressure` | How much macOS slows the Mac because of heat. Label: `level`. |
| `barograph_powermetrics_<section>_<value>` | Values from Apple's `powermetrics` tool, for `processor`, `gpu` and `ane` (the Neural Engine). They differ by chip and macOS version. |

To list the `powermetrics` names on your Mac, run this query in *Explore*:

```promql
group by (__name__) ({__name__=~"barograph_powermetrics_.*"})
```

## The exporter itself

| Metric | Meaning |
|---|---|
| `barograph_exporter_info` | Always 1. The label `version` gives the version. |
| `barograph_exporter_running_as_root` | 1 for the root exporter |
| `barograph_exporter_collect_seconds` | Time that one measurement took |
| `barograph_exporter_processes_seen` | Processes found |
| `barograph_exporter_processes_unreadable` | Processes that macOS did not let it measure |
| `barograph_exporter_processes_not_scanned` | Processes left out because there were more than 4,096 |
| `barograph_exporter_process_keys_folded` | Names added together as `_other` |

## System metrics from Telegraf

Telegraf records these groups. The links lead to its documentation, which lists each value.

| Names that start with | Meaning | Example |
|---|---|---|
| [`cpu_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/cpu) | CPU use, in total and per core | `cpu_usage_active{cpu="cpu-total"}` |
| [`mem_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/mem) | Memory. Prefer `barograph_memory_*`, which matches macOS. | `mem_used_percent` |
| [`swap_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/swap) | Swap | `swap_used` |
| [`system_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/system) | Load, number of cores, uptime | `system_load1` |
| [`disk_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/disk) | Disk space | `disk_used_percent` |
| [`net_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/net) | Network traffic and errors, per interface | `net_bytes_recv` |
| [`processes_`](https://github.com/influxdata/telegraf/tree/master/plugins/inputs/processes) | Number of processes, by state | `processes_running` |

## Claude Code usage

These names start with `barograph_claude_`. The [usage reference of the health
skill](../../skills/barograph-health/references/claude-usage.md#metrics) lists them.
