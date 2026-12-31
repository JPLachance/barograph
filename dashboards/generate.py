#!/usr/bin/env python3
"""Generates the barograph Grafana dashboards.

The JSON files next to this script are generated: edit this file and run
    python3 dashboards/generate.py
Queries use MetricsQL (VictoriaMetrics), e.g. topk_avg() which ranks series
by their average over the visible range instead of per point.
"""
import json
from pathlib import Path

DS = {"type": "prometheus", "uid": "barograph-vm"}
RATE = "$__rate_interval"


# ---------------------------------------------------------------- builders

class Layout:
    """Places panels left-to-right, wrapping at 24 columns."""

    def __init__(self):
        self.panels = []
        self.x = 0
        self.y = 0
        self.row_h = 0
        self.next_id = 1

    def add(self, panel, w, h):
        if self.x + w > 24:
            self.newline()
        panel["id"] = self.next_id
        self.next_id += 1
        panel["gridPos"] = {"x": self.x, "y": self.y, "w": w, "h": h}
        self.panels.append(panel)
        self.x += w
        self.row_h = max(self.row_h, h)

    def newline(self):
        if self.x:
            self.y += self.row_h
        self.x = 0
        self.row_h = 0

    def row(self, title):
        self.newline()
        self.add({"type": "row", "title": title, "collapsed": False, "panels": []}, 24, 1)
        self.newline()


def target(expr, legend="", ref="A", instant=False, fmt=None):
    t = {"datasource": DS, "refId": ref, "expr": expr, "legendFormat": legend or "__auto",
         "range": not instant, "instant": instant}
    if fmt:
        t["format"] = fmt
    return t


def targets(*pairs):
    return [target(e, l, chr(ord("A") + i)) for i, (e, l) in enumerate(pairs)]


def timeseries(title, tgts, unit="short", stack=False, desc="", fill=10, minv=None, maxv=None,
               legend_calcs=("mean", "max"), overrides=None, draw="line", decimals=None, no_value=None):
    custom = {
        "drawStyle": draw, "lineWidth": 1, "fillOpacity": 60 if stack else fill,
        "gradientMode": "opacity" if not stack else "none", "showPoints": "never",
        "spanNulls": 30000, "stacking": {"mode": "normal" if stack else "none", "group": "A"},
        "axisSoftMin": 0,
    }
    defaults = {"unit": unit, "custom": custom, "color": {"mode": "palette-classic"}}
    if minv is not None:
        defaults["min"] = minv
    if maxv is not None:
        defaults["max"] = maxv
    if decimals is not None:
        defaults["decimals"] = decimals
    if no_value:
        defaults["noValue"] = no_value
    return {
        "type": "timeseries", "title": title, "description": desc, "datasource": DS,
        "targets": tgts,
        "fieldConfig": {"defaults": defaults, "overrides": overrides or []},
        "options": {
            "tooltip": {"mode": "multi", "sort": "desc"},
            "legend": {"showLegend": True, "displayMode": "table" if legend_calcs else "list",
                       "placement": "right" if legend_calcs else "bottom",
                       "calcs": list(legend_calcs), "sortBy": "Mean" if "mean" in legend_calcs else None,
                       "sortDesc": True},
        },
    }


def stat(title, expr, unit="short", desc="", thresholds=None, mappings=None, decimals=None, graph=True):
    defaults = {
        "unit": unit, "color": {"mode": "thresholds"},
        "thresholds": {"mode": "absolute", "steps": thresholds or [{"color": "green", "value": None}]},
        "mappings": mappings or [],
    }
    if decimals is not None:
        defaults["decimals"] = decimals
    return {
        "type": "stat", "title": title, "description": desc, "datasource": DS,
        "targets": [target(expr)],
        "fieldConfig": {"defaults": defaults, "overrides": []},
        "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                    "colorMode": "background", "graphMode": "area" if graph else "none",
                    "textMode": "value", "justifyMode": "center"},
    }


def state_timeline(title, series, desc=""):
    """series: list of (expr, display name, {value: (text, color)}).

    Each row is shifted into its own value range (row i uses i*10 + value) so a
    single mapping table can colour every row without per-series overrides.
    """
    mapping = {}
    tgts = []
    for i, (expr, name, m) in enumerate(series):
        tgts.append(target(f"({expr}) + {i * 10}" if i else expr, name, chr(ord("A") + i)))
        for k, v in m.items():
            mapping[i * 10 + k] = v
    return {
        "type": "state-timeline", "title": title, "description": desc, "datasource": DS,
        "targets": tgts,
        "fieldConfig": {"defaults": {"color": {"mode": "fixed", "fixedColor": "text"},
                                     "mappings": value_map(mapping),
                                     "custom": {"fillOpacity": 75, "lineWidth": 0}},
                        "overrides": []},
        "options": {"showValue": "auto", "mergeValues": True, "rowHeight": 0.85, "alignValue": "left",
                    "legend": {"showLegend": False}, "tooltip": {"mode": "multi"}},
    }


def steps(*pairs):
    return [{"color": c, "value": v} for v, c in pairs]


def value_map(mapping):
    return [{"type": "value", "options": {str(k): {"text": t, "color": c, "index": i}
                                          for i, (k, (t, c)) in enumerate(mapping.items())}}]


def unit_override(name_regex, unit):
    return {"matcher": {"id": "byRegexp", "options": name_regex},
            "properties": [{"id": "unit", "value": unit},
                           {"id": "custom.axisPlacement", "value": "right"}]}


def negative_y(name_regex):
    return {"matcher": {"id": "byRegexp", "options": name_regex},
            "properties": [{"id": "custom.transform", "value": "negative-Y"}]}


def dashboard(uid, title, layout, variables=None, desc="", time_from="now-6h", links=None):
    return {
        "uid": uid, "title": title, "description": desc, "tags": ["barograph", "macos"],
        "timezone": "browser", "editable": True, "graphTooltip": 1,
        "time": {"from": time_from, "to": "now"}, "refresh": "30s",
        "timepicker": {"refresh_intervals": ["10s", "30s", "1m", "5m", "15m"]},
        "schemaVersion": 39, "version": 1,
        "templating": {"list": variables or []},
        "annotations": {"list": []},
        "links": links or [],
        "panels": layout.panels,
    }


CLOCK = "barograph_memory_available_percent"   # one series, in each sample
TOTAL_POINTS = 5000   # maxDataPoints of a panel with a total(): $__interval, the step of its subqueries, follows the range


def step(window):
    """Seconds between two samples inside the window. One sample has no answer. Not scrape_interval(): it
    also counts the time since the sample before the window, which can be hours."""
    samples = f"{CLOCK}[{window}]"
    return f"(tlast_over_time({samples}) - tfirst_over_time({samples})) / (count_over_time({samples}) - 1)"


# Seconds between two samples, from the data: the user can change BAROGRAPH_INTERVAL. Each answer is right or
# too long, so the shortest counts. Short windows are right for a Mac that wakes for a minute. They count only if
# one has more than 3 samples: with a long interval, only a restart puts two samples in one. Long windows are for
# a long interval, and the average of the whole range is for the first minutes after the installation.
SAMPLE_SECONDS = (f"scalar(min(median_over_time(({step('5m')})[$__range:$__interval])"
                  f" if (max_over_time(count_over_time({CLOCK}[5m])[$__range:$__interval]) > 3),"
                  f" median_over_time(({step('2h')})[$__range:$__interval]), {step('$__range')}))")


def total(rate):
    """What a rate per second adds up to in the selected range. Not integrate(): between two samples it
    goes on with the last rate, also while the Mac sleeps or the program does not run."""
    return f"sum_over_time({rate}[$__range]) * {SAMPLE_SECONDS}"


# ---------------------------------------------------------------- overview

PRESSURE = value_map({0: ("Normal", "green"), 1: ("Warning", "orange"), 2: ("Critical", "red")})
THERMAL = value_map({0: ("Nominal", "green"), 1: ("Fair", "yellow"), 2: ("Serious", "orange"), 3: ("Critical", "red")})


def overview():
    L = Layout()

    # --- Now
    L.add(stat("CPU busy", 'cpu_usage_active{cpu="cpu-total"}', "percent", decimals=0,
               thresholds=steps((None, "green"), (60, "orange"), (85, "red"))), 3, 4)
    L.add(stat("Load (1m) / cores", 'system_load1 / system_n_cpus', "percentunit", decimals=0,
               desc="1-minute load average divided by core count. Above 100% means work is queueing.",
               thresholds=steps((None, "green"), (0.8, "orange"), (1.2, "red"))), 3, 4)
    L.add(stat("Memory used", 'barograph_memory_used_bytes / barograph_memory_total_bytes', "percentunit", decimals=0,
               desc="App + wired + compressed memory (Activity Monitor's 'Memory Used'). Cached files are excluded: they are reclaimable.",
               thresholds=steps((None, "green"), (0.8, "orange"), (0.92, "red"))), 3, 4)
    L.add(stat("Memory pressure", 'barograph_memory_pressure', mappings=PRESSURE, graph=False,
               desc="The kernel's own verdict. Warning/Critical means the system is compressing, swapping or killing processes.",
               thresholds=steps((None, "green"), (1, "orange"), (2, "red"))), 3, 4)
    L.add(stat("Swap used", 'barograph_swap_used_bytes', "bytes",
               thresholds=steps((None, "green"), (1 << 30, "orange"), (8 << 30, "red"))), 3, 4)
    L.add(stat("GPU", 'max(barograph_gpu_device_utilization_percent)', "percent", decimals=0,
               thresholds=steps((None, "green"), (70, "orange"), (90, "red"))), 3, 4)
    L.add(stat("System power", 'barograph_system_power_watts', "watt", decimals=1,
               desc="Whole-machine power draw measured by the power controller (laptops).",
               thresholds=steps((None, "green"), (30, "orange"), (60, "red"))), 3, 4)
    L.add(stat("Thermal", 'barograph_thermal_state', mappings=THERMAL, graph=False,
               desc="macOS thermal state. Fair or worse means the system may be throttling.",
               thresholds=steps((None, "green"), (1, "yellow"), (2, "orange"), (3, "red"))), 3, 4)

    L.newline()
    L.add(state_timeline("System states", [
        ("max(barograph_memory_pressure)", "Memory pressure",
         {0: ("Normal", "green"), 1: ("Warning", "orange"), 2: ("Critical", "red")}),
        ("max(barograph_thermal_state)", "Thermal state",
         {0: ("Nominal", "green"), 1: ("Fair", "yellow"), 2: ("Serious", "orange"), 3: ("Critical", "red")}),
        ("max(barograph_thermal_pressure)", "Thermal pressure (root)",
         {0: ("Nominal", "green"), 1: ("Moderate", "yellow"), 2: ("Heavy", "orange"), 3: ("Trapping", "red"), 4: ("Sleeping", "purple")}),
        ("max(barograph_power_adapter_connected)", "Power",
         {0: ("On battery", "blue"), 1: ("On adapter", "#8e8e8e")}),
    ], desc="Discrete system states over time. Line these up with the charts below to see what changed."), 24, 5)

    # --- CPU
    L.row("CPU")
    L.add(timeseries("CPU usage", targets(
        ('cpu_usage_user{cpu="cpu-total"}', "user"),
        ('cpu_usage_system{cpu="cpu-total"}', "system"),
    ), "percent", stack=True, maxv=100, legend_calcs=("mean", "max")), 12, 8)
    L.add(timeseries("Top processes by CPU", [target(
        'topk_avg(10, sum by (process) (barograph_process_cpu_percent))', "{{process}}")],
        "percent", stack=True,
        desc="100% = one full core. Ranked by average over the visible time range."), 12, 8)
    L.add(timeseries("Load average", targets(
        ("system_load1", "1m"), ("system_load5", "5m"), ("system_load15", "15m"),
        ("system_n_cpus", "cores")), "short",
        overrides=[{"matcher": {"id": "byName", "options": "cores"},
                    "properties": [{"id": "custom.lineStyle", "value": {"fill": "dash", "dash": [10, 10]}},
                                   {"id": "color", "value": {"mode": "fixed", "fixedColor": "red"}}]}]), 12, 7)
    L.add(timeseries("Per-core usage", [target('cpu_usage_active{cpu!="cpu-total"}', "{{cpu}}")],
                     "percent", maxv=100, fill=0, legend_calcs=("mean",),
                     desc="Efficiency cores come first on Apple Silicon (cpu0, cpu1 on most chips)."), 12, 7)

    # --- Memory
    L.row("Memory")
    L.add(timeseries("Memory breakdown", [target('sum by (kind) (barograph_memory_bytes)', "{{kind}}")],
                     "bytes", stack=True,
                     desc="app = process memory, wired = kernel, compressed = held by the compressor, "
                          "cached_files = reclaimable file cache, free = unused.",
                     overrides=[
                         {"matcher": {"id": "byName", "options": n},
                          "properties": [{"id": "color", "value": {"mode": "fixed", "fixedColor": c}}]}
                         for n, c in [("app", "yellow"), ("wired", "red"), ("compressed", "purple"),
                                      ("cached_files", "blue"), ("free", "green")]]), 12, 8)
    L.add(timeseries("Top processes by memory (footprint)", [target(
        'topk_max(10, sum by (process) (barograph_process_footprint_bytes))', "{{process}}")],
        "bytes", legend_calcs=("last", "max"),
        desc="Physical footprint: the 'Memory' column in Activity Monitor. Summed over all instances of a process."), 12, 8)
    L.add(timeseries("Memory pressure", targets(
        ("100 - barograph_memory_available_percent", "pressure")),
        "percent", fill=20, maxv=100,
        desc="Share of memory the kernel considers unavailable (the Memory Pressure graph in Activity Monitor). "
             "The level (normal / warning / critical) is in System states at the top."), 8, 7)
    L.add(timeseries("Swap & compression activity", targets(
        (f"rate(barograph_vm_swapouts_pages_total[{RATE}]) * barograph_vm_page_size_bytes", "swap out"),
        (f"rate(barograph_vm_swapins_pages_total[{RATE}]) * barograph_vm_page_size_bytes", "swap in"),
        (f"rate(barograph_vm_compressions_pages_total[{RATE}]) * barograph_vm_page_size_bytes", "compressed"),
        (f"rate(barograph_vm_decompressions_pages_total[{RATE}]) * barograph_vm_page_size_bytes", "decompressed")),
        "Bps", desc="Sustained swap-out means RAM is genuinely short."), 8, 7)
    L.add(timeseries("Swap used", targets(("barograph_swap_used_bytes", "used"), ("barograph_swap_total_bytes", "allocated")),
                     "bytes", legend_calcs=("last", "max")), 8, 7)

    # --- Disk
    L.row("Disk")
    L.add(timeseries("Disk throughput", targets(
        (f"sum by (device) (rate(barograph_disk_read_bytes_total[{RATE}]))", "read {{device}}"),
        (f"sum by (device) (rate(barograph_disk_written_bytes_total[{RATE}]))", "write {{device}}")),
        "Bps", overrides=[negative_y("write.*")], desc="Reads above the axis, writes below."), 8, 8)
    L.add(timeseries("Disk IOPS & latency", targets(
        (f"sum by (device) (rate(barograph_disk_reads_total[{RATE}]))", "read IOPS {{device}}"),
        (f"sum by (device) (rate(barograph_disk_writes_total[{RATE}]))", "write IOPS {{device}}"),
        (f"rate(barograph_disk_read_time_ns_total[{RATE}]) / rate(barograph_disk_reads_total[{RATE}]) / 1e9", "read latency {{device}}"),
        (f"rate(barograph_disk_write_time_ns_total[{RATE}]) / rate(barograph_disk_writes_total[{RATE}]) / 1e9", "write latency {{device}}")),
        "iops", overrides=[unit_override(".*latency.*", "s")]), 8, 8)
    L.add(timeseries("Disk space used", [target('disk_used_percent', "{{path}}")], "percent",
                     maxv=100, legend_calcs=("last",)), 8, 8)
    L.add(timeseries("Top processes by disk writes", [target(
        'topk_avg(10, sum by (process) (barograph_process_disk_write_bytes_per_second))', "{{process}}")],
        "Bps", stack=True), 12, 8)
    L.add(timeseries("Top processes by disk reads", [target(
        'topk_avg(10, sum by (process) (barograph_process_disk_read_bytes_per_second))', "{{process}}")],
        "Bps", stack=True), 12, 8)

    # --- Network
    L.row("Network")
    L.add(timeseries("Network throughput", targets(
        (f"sum by (interface) (rate(net_bytes_recv[{RATE}])) > 0", "in {{interface}}"),
        (f"sum by (interface) (rate(net_bytes_sent[{RATE}])) > 0", "out {{interface}}")),
        "Bps", overrides=[negative_y("out.*")], desc="Received above the axis, sent below."), 12, 8)
    L.add(timeseries("Network errors & drops", targets(
        (f"sum(rate(net_err_in[{RATE}]) + rate(net_err_out[{RATE}]))", "errors"),
        (f"sum(rate(net_drop_in[{RATE}]) + rate(net_drop_out[{RATE}]))", "drops")),
        "pps"), 12, 8)

    # --- GPU, power, thermals
    L.row("GPU, power & thermals")
    L.add(timeseries("Fan speed", [target("barograph_fan_speed_rpm", "fan {{fan}}")], "rotrpm", decimals=0, legend_calcs=(),
        desc="Fans speed up after the Mac gets hot: look for the cause in the minutes before. 0 is a fan that stopped.",
        no_value="No fan in this Mac, or its speed cannot be read"), 24, 6)
    L.add(timeseries("GPU utilization", targets(
        ("barograph_gpu_device_utilization_percent", "device"),
        ("barograph_gpu_renderer_utilization_percent", "renderer"),
        ("barograph_gpu_tiler_utilization_percent", "tiler")), "percent", maxv=100), 8, 8)
    L.add(timeseries("Power", targets(
        ("barograph_system_power_watts", "system"),
        ("barograph_battery_power_watts", "battery (+charge / -discharge)"),
        ("barograph_powermetrics_processor_cpu_power / 1000", "CPU"),
        ("barograph_powermetrics_processor_gpu_power / 1000", "GPU"),
        ("barograph_powermetrics_processor_ane_power / 1000", "Neural Engine")),
        "watt", desc="CPU/GPU/ANE breakdown requires the root exporter (powermetrics)."), 8, 8)
    L.add(timeseries("Top processes by energy", [target(
        'topk_avg(10, sum by (process) (barograph_process_energy_watts))', "{{process}}")],
        "watt", stack=True, desc="Kernel-billed energy per process."), 8, 8)
    L.add(timeseries("GPU memory", targets(
        ("barograph_gpu_memory_in_use_bytes", "in use"),
        ("barograph_gpu_memory_allocated_bytes", "allocated")), "bytes", legend_calcs=("last", "max"),
        desc="Unified memory the GPU driver has allocated / is using."), 8, 7)
    L.add(timeseries("CPU cluster frequency", [target(
        'barograph_powermetrics_processor_clusters_freq_hz', "{{cluster}}")], "hertz", fill=0,
        desc="Requires the root exporter (powermetrics).",
        no_value="Needs the root exporter: sudo scripts/install-root-exporter.sh"), 8, 7)
    L.add(timeseries("Battery", targets(
        ("barograph_battery_charge_percent", "charge"),
        ("barograph_power_adapter_connected * 100", "on power adapter")), "percent", maxv=100,
        legend_calcs=("last",)), 8, 7)

    # --- Wakeups & paging
    L.row("Wakeups & paging")
    L.add(timeseries("Top processes by wakeups", [target(
        'topk_avg(10, sum by (process) (barograph_process_wakeups_per_second))', "{{process}}")],
        "short", desc="Idle wakeups per second. High values drain battery even at low CPU."), 12, 8)
    L.add(timeseries("Top processes by page-ins", [target(
        'topk_avg(10, sum by (process) (barograph_process_pageins_per_second))', "{{process}}")],
        "short", desc="Pages read back from disk/compressor. Spikes under memory pressure point to thrashing."), 12, 8)

    # --- Table
    L.row("Top processes over the selected range")
    tbl = {
        "type": "table", "title": "Processes (selected range)", "datasource": DS, "maxDataPoints": TOTAL_POINTS,
        "description": "Averages and peaks over the time range picked at the top right. Sorted by average CPU. "
                       "Disk written is not exact if BAROGRAPH_INTERVAL changed in this range.",
        "targets": [
            target("sort_desc(avg_over_time(barograph_process_cpu_percent[$__range]))", "", "A", True, "table"),
            target("max_over_time(barograph_process_cpu_percent[$__range])", "", "B", True, "table"),
            target("max_over_time(barograph_process_footprint_bytes[$__range])", "", "C", True, "table"),
            target(total("barograph_process_disk_write_bytes_per_second"), "", "D", True, "table"),
            target("avg_over_time(barograph_process_energy_watts[$__range])", "", "E", True, "table"),
            target("avg_over_time(barograph_process_wakeups_per_second[$__range])", "", "F", True, "table"),
        ],
        "transformations": [
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {
                "excludeByName": {"Time": True},
                "renameByName": {"Value #A": "CPU avg", "Value #B": "CPU peak", "Value #C": "Memory peak",
                                 "Value #D": "Disk written", "Value #E": "Energy avg",
                                 "Value #F": "Wakeups/s avg"}}},
            {"id": "sortBy", "options": {"sort": [{"field": "CPU avg", "desc": True}]}},
        ],
        "fieldConfig": {"defaults": {"custom": {"align": "auto", "filterable": True}}, "overrides": [
            {"matcher": {"id": "byRegexp", "options": "CPU.*"},
             "properties": [{"id": "unit", "value": "percent"}, {"id": "decimals", "value": 1},
                            {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "basic"}},
                            {"id": "max", "value": 100}]},
            {"matcher": {"id": "byName", "options": "Memory peak"},
             "properties": [{"id": "unit", "value": "bytes"}]},
            {"matcher": {"id": "byName", "options": "Disk written"},
             "properties": [{"id": "unit", "value": "bytes"}]},
            {"matcher": {"id": "byName", "options": "Energy avg"},
             "properties": [{"id": "unit", "value": "watt"}, {"id": "decimals", "value": 2}]},
            {"matcher": {"id": "byName", "options": "Wakeups/s avg"},
             "properties": [{"id": "decimals", "value": 1}]},
        ]},
        "options": {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}},
    }
    L.add(tbl, 24, 14)

    links = [{"title": "Process explorer", "type": "link", "url": "/d/barograph-processes", "icon": "dashboard"}]
    return dashboard("barograph-overview", "macOS Overview", L, links=links,
                     desc="Whole-machine view: CPU, memory, disk, network, GPU, power and the processes behind them.")


# ---------------------------------------------------------------- process explorer

def processes():
    variables = [
        {"type": "custom", "name": "group", "label": "Group by", "query": "process,app",
         "current": {"text": "app", "value": "app"},
         "options": [{"text": "process", "value": "process", "selected": False},
                     {"text": "app", "value": "app", "selected": True}],
         "description": "app rolls helper processes up into their parent .app bundle"},
        {"type": "textbox", "name": "filter", "label": "Name regex", "query": ".*",
         "current": {"text": ".*", "value": ".*"}},
        {"type": "query", "name": "user", "label": "User", "datasource": DS,
         "query": {"query": "label_values(barograph_process_count, user)", "refId": "user"},
         "definition": "label_values(barograph_process_count, user)",
         "includeAll": True, "multi": True, "allValue": ".*", "refresh": 2, "sort": 1,
         "current": {"text": "All", "value": "$__all"}},
        {"type": "custom", "name": "topn", "label": "Top N", "query": "5,10,15,25,50",
         "current": {"text": "10", "value": "10"},
         "options": [{"text": v, "value": v, "selected": v == "10"} for v in ["5", "10", "15", "25", "50"]]},
    ]

    sel = '{$group=~"$filter", user=~"$user"}'

    def q(metric, rank="topk_avg"):
        return f'{rank}($topn, sum by ($group) (barograph_process_{metric}{sel}))'

    L = Layout()
    L.add(timeseries("CPU", [target(q("cpu_percent"), "{{$group}}")], "percent", stack=True,
                     desc="100% = one core."), 12, 9)
    L.add(timeseries("Memory footprint", [target(q("footprint_bytes", "topk_max"), "{{$group}}")], "bytes",
                     legend_calcs=("last", "max")), 12, 9)
    L.add(timeseries("Disk reads", [target(q("disk_read_bytes_per_second"), "{{$group}}")], "Bps", stack=True), 12, 8)
    L.add(timeseries("Disk writes", [target(q("disk_write_bytes_per_second"), "{{$group}}")], "Bps", stack=True), 12, 8)
    L.add(timeseries("Energy", [target(q("energy_watts"), "{{$group}}")], "watt", stack=True), 12, 8)
    L.add(timeseries("Wakeups / s", [target(q("wakeups_per_second"), "{{$group}}")], "short"), 12, 8)
    L.add(timeseries("Page-ins / s", [target(q("pageins_per_second"), "{{$group}}")], "short"), 8, 8)
    L.add(timeseries("Threads", [target(q("threads", "topk_max"), "{{$group}}")], "short",
                     legend_calcs=("last", "max")), 8, 8)
    L.add(timeseries("Instances (process count)", [target(q("count", "topk_max"), "{{$group}}")], "short",
                     legend_calcs=("last", "max"),
                     desc="Number of running processes per group, e.g. browser renderer processes."), 8, 8)

    links = [{"title": "macOS Overview", "type": "link", "url": "/d/barograph-overview", "icon": "dashboard"}]
    return dashboard("barograph-processes", "macOS Process Explorer", L, variables, links=links,
                     desc="Drill into processes or apps: filter by name regex and user, group by process or app.")


# ---------------------------------------------------------------- Claude Code

# Metric names come from barograph-usage (exporter/Sources/barograph-usage).
CLAUDE_MODEL = '{model=~"$model"}'
CLAUDE_TOKENS = "barograph_claude_tokens_total"
CLAUDE_COST = "barograph_claude_cost_usd_total"
RANGE = "$__range"


def stat_now(title, expr, unit, desc="", decimals=None, thresholds=None, no_value=None):
    """One number over the selected range (an instant query, no sparkline)."""
    defaults = {"unit": unit, "color": {"mode": "thresholds"},
                "thresholds": {"mode": "absolute", "steps": thresholds or [{"color": "text", "value": None}]}}
    if decimals is not None:
        defaults["decimals"] = decimals
    if no_value:
        defaults["noValue"] = no_value
    return {
        "type": "stat", "title": title, "description": desc, "datasource": DS,
        "targets": [target(expr, instant=True)],
        "fieldConfig": {"defaults": defaults, "overrides": []},
        "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                    "colorMode": "value", "graphMode": "none", "textMode": "value", "justifyMode": "center"},
    }


def bars(title, expr, legend, unit="short", desc="", decimals=None):
    """A ranking over the selected range: horizontal bars, one per series."""
    defaults = {"unit": unit, "color": {"mode": "palette-classic"}, "min": 0}
    if decimals is not None:
        defaults["decimals"] = decimals
    return {
        "type": "bargauge", "title": title, "description": desc, "datasource": DS,
        "targets": [target(expr, legend, instant=True)],
        "fieldConfig": {"defaults": defaults, "overrides": []},
        "options": {"orientation": "horizontal", "displayMode": "basic", "valueMode": "text",
                    "showUnfilled": True, "namePlacement": "left", "sizing": "manual",
                    "minVizHeight": 18, "maxVizHeight": 22,
                    "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False}},
    }


def hourly(panel, points=56):
    """Hourly bars: usage comes in bursts, which per-minute lines hide.

    Grafana aligns a range query to its step, so the last point lands on the
    hour that started the current one. Each bar therefore covers the interval
    AFTER its timestamp (`offset -$__interval`, which MetricsQL allows): the
    current hour shows as it fills, and every bar is drawn where its usage
    happened (barAlignment 1)."""
    panel["interval"] = "1h"
    panel["maxDataPoints"] = points
    panel["fieldConfig"]["defaults"]["custom"]["barAlignment"] = 1
    for t in panel["targets"]:
        if "[$__interval])" not in t["expr"]:
            raise ValueError("hourly panel without [$__interval]: " + t["expr"])
        t["expr"] = t["expr"].replace("[$__interval])", "[$__interval] offset -$__interval)")
    return panel


# What each request carried (ContextTracker in barograph-usage). Priced tokens
# are uncached-input equivalents of the request's model; joined with Claude
# Code's own cost per model they become dollars that add up to the spend.
PRICED = "barograph_claude_priced_tokens_total"
REQUEST_TOKENS = "barograph_claude_request_tokens_total"
PRICED_KIND = "barograph_claude_priced_tokens_by_kind_total"
TOOL_PRICED = "barograph_claude_tool_priced_tokens_total"
TOOL_USES = "barograph_claude_tool_uses_total"
CONTEXT_REQS = "barograph_claude_context_requests_total"
FIXED = "system_prompt|tool_definitions|mcp_tool_definitions|tool_skill_agent_lists|memory_files|reminders"
HISTORY = "your_messages|claude_replies|claude_thinking|claude_tool_calls|tool_results|images|attached_files|skills|compaction_summary"
OUTPUT = "output_.*"
UNSEEN = "not_in_session_files|other"
# Tools Claude Code needs to work at all: never counted as ones to deny.
CORE_TOOLS = "Bash|Read|Edit|MultiEdit|Write|Glob|Grep|ToolSearch"
# What an empty panel means, where "No data" would leave you guessing.
NO_TIMING = "Only with the OpenTelemetry source: session files, and history imported from them, have no request timing"
NO_PROCESSES = "No process metrics in this range (barograph's exporter records them from when it runs)"
# MCP servers the Claude desktop app runs for itself, and the claude.ai connectors it
# names by an id rather than claude_ai_<Name>: never suggested for removal.
APP_SERVERS = "ccd_.*|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"


def called(by):
    """Tools (or servers) Claude called: in the range, or earlier when their calls and
    results are still in the conversations the range's requests carried."""
    return (f'((sum by ({by}) (increase({TOOL_USES}[{RANGE}])) > 0)'
            f' or (sum by ({by}) (increase({TOOL_PRICED}{{part=~"call|result"}}[{RANGE}])) > 0))')


def never_called():
    """Priced tokens of what was sent and never called: tools' definitions and list
    entries (core tools aside), and the instructions of MCP servers none of whose
    tools was called."""
    return (f'((sum(sum by (tool) (increase({TOOL_PRICED}{{part=~"definition|listing",tool!~"{CORE_TOOLS}|_server_instructions",server!~"{APP_SERVERS}"}}[{RANGE}]))'
            f' unless on (tool) {called("tool")}) or vector(0))'
            f' + (sum(sum by (server) (increase({TOOL_PRICED}{{part="instructions",server!~"builtin|{APP_SERVERS}"}}[{RANGE}]))'
            f' unless on (server) {called("server")}) or vector(0)))')
CATEGORY_NAMES = {
    "system_prompt": "Claude Code's system prompt",
    "tool_definitions": "Built-in tool definitions",
    "mcp_tool_definitions": "MCP tool definitions",
    "tool_skill_agent_lists": "Lists of tools, skills, agents, MCP instructions",
    "memory_files": "CLAUDE.md and memory files",
    "reminders": "Reminders Claude Code adds",
    "your_messages": "Your messages",
    "claude_replies": "Claude's earlier replies",
    "claude_thinking": "Claude's earlier thinking",
    "claude_tool_calls": "Claude's earlier tool calls",
    "tool_results": "Tool results",
    "images": "Images",
    "attached_files": "Files you attached or Claude edited",
    "skills": "Skill instructions in use",
    "compaction_summary": "Compaction summaries",
    "output_claude_replies": "Claude writing replies",
    "output_claude_thinking": "Claude thinking",
    "output_claude_tool_calls": "Claude writing tool calls",
    "not_in_session_files": "Not in the session files",
    "other": "Other",
}
KIND_NAMES = {"cache_read": "Re-read from the cache (0.025-0.1x)", "cache_write": "New, written to the cache (1.25-2x)",
              "cache_rewrite": "Sent again after the cache expired or changed (1.25-2x)", "input": "Uncached input (1x)",
              "output": "Written by Claude (5x)"}


def unattributed_cost(r, sel=""):
    """Cost Claude Code recorded without a model (no per-model breakdown), when no
    priced tokens in the range carry that label (a series that exists but did not
    grow does not count): it is shared over every priced token, so the parts
    still add up to the whole spend."""
    sel = ",".join(x for x in ('model="unknown"', sel) if x)
    return (f'((sum(increase({CLAUDE_COST}{{{sel}}}[{r}]))'
            f' unless on () (sum(increase({PRICED}{{model="unknown"}}[{r}])) > 0)) or vector(0))')


def model_rate(r):
    """Dollars per priced token, per model, from Claude Code's own cost estimate. Cost
    recorded without a model counts only in the all-models view (it matches the model
    selector only when every model is selected), so a selected model's parts add up to
    that model's spend."""
    unattributed = unattributed_cost(r, 'model=~"$model"')
    return (f'((sum by (model) (increase({CLAUDE_COST}{CLAUDE_MODEL}[{r}]))'
            f' / (sum by (model) (increase({PRICED}{CLAUDE_MODEL}[{r}])) > 0))'
            f' + on () group_left () ({unattributed}'
            f' / scalar(sum(increase({PRICED}[{r}])))))')


def all_models_rate():
    """Dollars per priced token over every model: tool series carry no model, so the
    tool panels cover all models whatever the model selector says. A model with cost
    but no priced tokens in the range (its requests not seen) is left out."""
    return (f'scalar(((sum(sum by (model) (increase({CLAUDE_COST}[{RANGE}])) and on (model) (sum by (model) (increase({PRICED}[{RANGE}])) > 0)))'
            f' or vector(0)) + {unattributed_cost(RANGE)}) / scalar(sum(increase({PRICED}[{RANGE}])))')


def usd(sel="", by="", r=RANGE, metric=PRICED):
    """Dollars of the priced tokens matching sel, summed by the given labels."""
    sel = ",".join(x for x in (sel, 'model=~"$model"') if x)
    grouped = f'sum by ({by + ", " if by else ""}model) (increase({metric}{{{sel}}}[{r}])) * on (model) group_left() {model_rate(r)}'
    return f'sum by ({by}) ({grouped})' if by else f'sum({grouped})'


def tool_usd(sel="", by="tool, server"):
    """Dollars of a tool's share, at the range's average price over all models (tool series carry no model)."""
    return f'sum by ({by}) (increase({TOOL_PRICED}{{{sel}}}[{RANGE}])) * {all_models_rate()}'


def names(mapping):
    """Overrides that show readable names for label values in a bar panel."""
    return [{"matcher": {"id": "byName", "options": k}, "properties": [{"id": "displayName", "value": v}]}
            for k, v in mapping.items()]


def fix(expr, fix_text, how):
    return f'label_set({expr}, "fix", "{fix_text}", "how", "{how}")'


def fixes_table():
    """Each lever with the dollars it acts on in the selected range."""
    unused = f'{never_called()} * {all_models_rate()}'
    rows = [
        (usd(f'category=~"{HISTORY}",size=~"100k_200k|over_200k"'),
         "Start fresh between tasks", "Re-reading conversations past 100k tokens. Run /clear when you switch tasks, /compact <focus> when one runs long."),
        (unused, "Remove tools and MCP servers you never call",
         "Their definitions, list entries and instructions ride along in every request. A whole server: deniedMcpServers "
         "(a permissions.deny rule leaves its instructions); a single tool: permissions.deny (see the tools table below). All models: tool series carry none."),
        (usd('category="tool_results"'), "Keep big tool output out of the conversation",
         "Every result is re-read on each later request. Read with offset/limit, grep instead of cat, let a subagent explore."),
        (usd('kind="cache_rewrite"', metric=PRICED_KIND), "Avoid cache re-writes",
         "Pauses past the cache lifetime, or switching model, tools or MCP servers mid-session, make Claude Code send everything again at write prices."),
        (usd('category="output_claude_thinking"'), "Think less on routine work",
         "Thinking is billed as output (5x). Use /effort low or medium for simple tasks."),
        (usd('source="subagent"'), "Pick the model for subagents",
         "Subagent work, by model in the panel on the right. Set model: in .claude/agents/*.md or CLAUDE_CODE_SUBAGENT_MODEL."),
        (usd(f'category=~"memory_files|reminders|tool_skill_agent_lists|skills"'), "Trim always-on instructions",
         "CLAUDE.md, skill and agent lists, MCP instructions. Shorten CLAUDE.md; uninstall skills and plugins you don't use."),
    ]
    tgts = [target(fix(e, f, h), "", chr(ord("A") + i), True, "table") for i, (e, f, h) in enumerate(rows)]
    return {
        "type": "table", "title": "What to change, ranked by the dollars it touches", "datasource": DS,
        "description": "Each line is the spend in the selected range that one change acts on: an upper bound on what it saves, not a promise. "
                       "Lines overlap (a big tool result in a long conversation counts in both). Dollars follow Claude Code's own cost estimate, "
                       "split by what each request carried (sizes measured in the session files).",
        "targets": tgts,
        "transformations": [
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {"excludeByName": {"Time": True},
                                           "indexByName": {"Value": 0, "fix": 1, "how": 2},
                                           "renameByName": {"Value": "At stake", "fix": "Change", "how": "Why and how"}}},
            {"id": "sortBy", "options": {"sort": [{"field": "At stake", "desc": True}]}}],
        "fieldConfig": {"defaults": {"custom": {"align": "auto", "cellOptions": {"type": "auto", "wrapText": True}}}, "overrides": [
            {"matcher": {"id": "byName", "options": "At stake"}, "properties": [
                {"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 2}, {"id": "custom.width", "value": 170},
                {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "lcd", "valueDisplayMode": "text"}},
                {"id": "color", "value": {"mode": "continuous-GrYlRd"}}]},
            {"matcher": {"id": "byName", "options": "Change"}, "properties": [{"id": "custom.width", "value": 290}]}]},
        "options": {"showHeader": True, "cellHeight": "md"},
    }


def tools_table():
    r = RANGE
    tgts = [
        # 0 for a tool called before the range (its calls are still in the conversations), no value for one never called.
        target(f'sum by (tool, server) (increase({TOOL_USES}[{r}]))'
               f' or (sum by (tool, server) (increase({TOOL_PRICED}{{part=~"call|result"}}[{r}])) > 0) * 0', "", "A", True, "table"),
        target(tool_usd('part=~"definition|listing|instructions"'), "", "B", True, "table"),
        target(tool_usd('part="call"'), "", "C", True, "table"),
        target(tool_usd('part="result"'), "", "D", True, "table"),
        target(tool_usd(), "", "E", True, "table"),
        target(f'{tool_usd()} / sum by (tool, server) (increase({TOOL_USES}[{r}]))', "", "F", True, "table"),
    ]
    money = lambda name: {"matcher": {"id": "byName", "options": name}, "properties": [
        {"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 2}, {"id": "custom.width", "value": 105}]}
    return {
        "type": "table", "title": "Every tool and MCP server: what it costs, how often Claude used it", "datasource": DS,
        "description": "All models, whatever the model selector says (tool series carry no model). "
                       "Always on: its definition (when loaded up front), its line in the list of tools found on demand, an MCP server's instructions; "
                       "sent with every request whether Claude calls it or not. Calls and results: what Claude sent and got back, re-read on every "
                       "later request of the conversation. Uses 0: called before the range, its calls are still in the conversations. "
                       "Never: a tool with a cost Claude never called, one to switch off in Claude Code's settings.json (~/.claude, or $CLAUDE_CONFIG_DIR): "
                       "its name in permissions.deny, or, when no tool of the server was called, the server in deniedMcpServers. "
                       "Only once every request in the range was seen whole (\"Requests seen whole\" below): one seen in part may "
                       "have called a tool listed here as never called. Leave the Claude desktop app's own servers (ccd_...) alone: "
                       "the app needs them. The app names claude.ai connectors by an id, so a connector can appear twice: as claude_ai_<Name> and as an id.",
        "targets": tgts,
        "transformations": [
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {"excludeByName": {"Time": True},
                                           "indexByName": {"tool": 0, "server": 1, "Value #A": 2, "Value #B": 3, "Value #C": 4, "Value #D": 5, "Value #E": 6, "Value #F": 7},
                                           "renameByName": {"tool": "Tool", "server": "Server", "Value #A": "Uses", "Value #B": "Always on",
                                                            "Value #C": "Calls", "Value #D": "Results", "Value #E": "Total", "Value #F": "Per use"}}},
            {"id": "sortBy", "options": {"sort": [{"field": "Total", "desc": True}]}}],
        "fieldConfig": {"defaults": {"custom": {"align": "auto"}}, "overrides": [
            money("Always on"), money("Calls"), money("Results"), money("Per use"),
            {"matcher": {"id": "byName", "options": "Total"}, "properties": [
                {"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 2}, {"id": "custom.width", "value": 150},
                {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "basic", "valueDisplayMode": "text"}},
                {"id": "color", "value": {"mode": "continuous-BlPu"}}]},
            {"matcher": {"id": "byName", "options": "Uses"}, "properties": [
                {"id": "custom.width", "value": 90}, {"id": "decimals", "value": 0},
                {"id": "mappings", "value": [{"type": "special", "options": {"match": "null", "result": {"text": "never", "color": "red", "index": 0}}}]},
                {"id": "custom.cellOptions", "value": {"type": "color-text"}}, {"id": "color", "value": {"mode": "fixed", "fixedColor": "text"}}]},
            {"matcher": {"id": "byName", "options": "Tool"}, "properties": [
                {"id": "mappings", "value": [{"type": "value", "options": {"_server_instructions": {"text": "(server instructions)", "index": 0}}}]}]},
            {"matcher": {"id": "byName", "options": "Server"}, "properties": [{"id": "custom.width", "value": 140}]}]},
        "options": {"showHeader": True, "cellHeight": "sm"},
    }


def claude():
    """Claude Code usage, recorded by barograph-usage (barograph claude enable)."""
    L = Layout()
    L.row("Where the money goes, and what to change")
    L.add(stat_now("Spend (estimate)", f'sum(increase({CLAUDE_COST}{CLAUDE_MODEL}[{RANGE}]))', "currencyUSD", decimals=2,
                   desc="Claude Code's own cost estimate. On a Pro or Max plan this is what the same work would cost on the API, not what you pay."), 4, 4)
    L.add(stat_now("Re-reading the conversation", usd(f'category=~"{HISTORY}"') + " / " + usd(), "percentunit", decimals=0,
                   desc="Share of spend that went to sending earlier messages, tool results and replies again with each new request."), 4, 4)
    L.add(stat_now("Sent with every request", f'sum(increase({REQUEST_TOKENS}{{category=~"{FIXED}",kind!="output",model=~"$model"}}[{RANGE}])) / sum(increase({CONTEXT_REQS}{CLAUDE_MODEL}[{RANGE}]))',
                   "short", decimals=1, desc="Average tokens of system prompt, tool definitions, lists and memory files each request starts with, before any conversation."), 4, 4)
    L.add(stat_now("Average context", f'sum(increase({REQUEST_TOKENS}{{kind!="output",model=~"$model"}}[{RANGE}])) / sum(increase({CONTEXT_REQS}{CLAUDE_MODEL}[{RANGE}]))',
                   "short", decimals=1, desc="Average input tokens per request: everything Claude read to write one reply."), 4, 4)
    L.add(stat_now("Cache re-writes", "(" + usd('kind="cache_rewrite"', metric=PRICED_KIND) + " or " + usd() + " * 0) / " + usd(), "percentunit", decimals=1,
                   thresholds=steps((None, "green"), (0.05, "orange"), (0.15, "red")),
                   desc="Share of spend that paid to write context the cache had already held: after a break longer than its lifetime, or when the model, tools or MCP servers changed."), 4, 4)
    L.add(stat_now("MCP servers never called", f'count(sum by (server) (increase({TOOL_PRICED}{{server!~"builtin|{APP_SERVERS}"}}[{RANGE}])) unless on (server) {called("server")}) or vector(0)',
                   "short", decimals=0, thresholds=steps((None, "green"), (1, "orange")),
                   desc="MCP servers whose tools and instructions were sent with requests in the selected range, and none of whose tools Claude called. "
                        "One deniedMcpServers entry removes each, instructions included (a permissions.deny rule leaves them), or turn it off in /mcp. The tools table names them. "
                        "The Claude desktop app's own servers (ccd_...) are left out: the app needs them. So are the claude.ai connectors it names by an id: "
                        "the same connectors appear as claude_ai_<Name>."), 4, 4)
    L.add(fixes_table(), 24, 9)
    L.add(bars("Where every dollar went", f'sort_desc({usd(by="category")})', "{{category}}", "currencyUSD", decimals=2,
               desc="Spend split by what each request carried. Re-read parts (earlier messages, tool results) are paid again on every request, "
                    "mostly at cache-read prices. Proportions are estimated from sizes in the session files; totals follow Claude Code's cost."), 12, 11)
    L.panels[-1]["fieldConfig"]["overrides"] = names(CATEGORY_NAMES)
    L.add(bars("How it was billed", f'sort_desc({usd(by="kind", metric=PRICED_KIND)})', "{{kind}}", "currencyUSD", decimals=2,
               desc="Cache reads cost 0.05x uncached input on Opus and Sonnet 5.5 and later (0.1x on Haiku and older models). Recordings made before that price was added used 0.1x for every model, so older ranges overstate cache reads. Cache writes 1.25x (5-minute) or 2x (1-hour); output 5x."), 6, 11)
    L.panels[-1]["fieldConfig"]["overrides"] = names(KIND_NAMES)
    L.add(bars("Spend by context size", f'sort_desc({usd(by="size")})', "{{size}}", "currencyUSD", decimals=2,
               desc="Spend of requests by how many tokens they carried. Long conversations cost more per reply: everything before is re-read."), 6, 11)
    L.panels[-1]["fieldConfig"]["overrides"] = names({"under_50k": "Under 50k tokens", "50k_100k": "50k to 100k", "100k_200k": "100k to 200k", "over_200k": "Over 200k"})

    L.row("Context, request by request")
    ctx = timeseries("How big each conversation got", [target('max by (project, session) (barograph_claude_session_context_tokens{project=~"$project"})', "{{project}} · {{session}}")],
                     unit="short", legend_calcs=("max",), fill=0,
                     desc="Tokens each request of a session carried, as the session went on. Drops are compactions or /clear; a line that keeps climbing is a conversation re-reading more on every reply.")
    ctx["fieldConfig"]["defaults"]["custom"]["thresholdsStyle"] = {"mode": "dashed"}
    ctx["fieldConfig"]["defaults"]["thresholds"] = {"mode": "absolute", "steps": steps((None, "transparent"), (100000, "orange"), (200000, "red"))}
    ctx["fieldConfig"]["defaults"]["color"] = {"mode": "palette-classic"}
    L.add(ctx, 12, 9)
    carried = timeseries("What requests carried, over time", [
        target(usd(f'category=~"{FIXED}"', r="$__interval"), "Sent with every request", "A"),
        target(usd(f'category=~"{HISTORY}"', r="$__interval"), "Re-reading the conversation", "B"),
        target(usd(f'category=~"{OUTPUT}"', r="$__interval"), "Claude writing", "C"),
        target(usd(f'category=~"{UNSEEN}"', r="$__interval"), "Not in the session files", "D")],
        unit="currencyUSD", stack=True, draw="bars", legend_calcs=("sum",), decimals=2)
    L.add(hourly(carried), 12, 9)

    L.row("Tools and MCP servers")
    L.add(tools_table(), 16, 11)
    L.add(bars("MCP servers and built-in tools", f'sort_desc({tool_usd(by="server")})', "{{server}}", "currencyUSD", decimals=2,
               desc="Everything each MCP server's tools cost (definitions, list entries, instructions, calls and results), next to built-in tools as a whole. All models."), 8, 11)

    L.row("At a glance (selected time range)")
    L.add(stat_now("Spend (estimate)", f'sum(increase({CLAUDE_COST}{CLAUDE_MODEL}[{RANGE}]))', "currencyUSD", decimals=2,
                 desc="Claude Code's own cost estimate (claude_code.cost.usage). On a Pro or Max plan this is what the same work would cost on the API, not what you pay."), 4, 4)
    L.add(stat_now("Tokens", f'sum(increase({CLAUDE_TOKENS}{CLAUDE_MODEL}[{RANGE}]))', "short", decimals=1), 4, 4)
    L.add(stat_now("Cache hit rate", f'sum(increase({CLAUDE_TOKENS}{{type="cacheRead",model=~"$model"}}[{RANGE}])) / sum(increase({CLAUDE_TOKENS}{{type=~"input|cacheRead|cacheCreation",model=~"$model"}}[{RANGE}]))',
                 "percentunit", decimals=1, thresholds=steps((None, "red"), (0.7, "orange"), (0.85, "green")),
                 desc="Share of input-side tokens read from the prompt cache. Reads cost a tenth of uncached input or less."), 4, 4)
    L.add(stat_now("Prompts", f'sum(increase(barograph_claude_prompts_total[{RANGE}]))', "short", decimals=0), 4, 4)
    L.add(stat_now("Cost per prompt", f'sum(increase({CLAUDE_COST}{CLAUDE_MODEL}[{RANGE}])) / sum(increase(barograph_claude_prompts_total[{RANGE}]))', "currencyUSD", decimals=2), 4, 4)
    L.add(stat_now("Sessions", f'sum(increase(barograph_claude_sessions_total[{RANGE}]))', "short", decimals=0), 4, 4)

    L.row("Spend over time")
    L.add(hourly(timeseries("Spend over time, by model", [target(f'sum by (model) (increase({CLAUDE_COST}{CLAUDE_MODEL}[$__interval]))', "{{model}}")],
                            unit="currencyUSD", stack=True, draw="bars", legend_calcs=("sum",), decimals=2)), 16, 8)
    L.add(bars("Spend by model", f'sort_desc(sum by (model) (increase({CLAUDE_COST}{CLAUDE_MODEL}[{RANGE}])))', "{{model}}", "currencyUSD", decimals=2), 8, 8)

    L.row("Where the tokens go")
    L.add(hourly(timeseries("Tokens over time, by type", [target(f'sum by (type) (increase({CLAUDE_TOKENS}{CLAUDE_MODEL}[$__interval]))', "{{type}}")],
                            unit="short", stack=True, draw="bars", legend_calcs=("sum",),
                            desc="cacheRead: context re-read from the prompt cache; cacheCreation: context written to it; input: uncached input; output: what the model wrote.")), 12, 8)
    L.add(bars("Spend by who asked", f'sort_desc(sum by (source, agent) (increase({CLAUDE_COST}{CLAUDE_MODEL}[{RANGE}])))', "{{source}} · {{agent}}", "currencyUSD", decimals=2,
               desc="main: your conversation; subagent: Task/Agent runs, by agent type; auxiliary: small helper calls such as titles."), 6, 8)
    mcp_skill = bars("Spend after MCP results, and with a skill on", "", "", "currencyUSD", decimals=2,
                     desc="mcp: requests that consumed an MCP tool's result (mcp_server.name). skill: requests made while a skill was active (skill.name).")
    mcp_skill["targets"] = [target(f'sort_desc(sum by (mcp_server) (increase({CLAUDE_COST}{{mcp_server!="none",model=~"$model"}}[{RANGE}])))', "mcp · {{mcp_server}}", "A", True),
                            target(f'sort_desc(sum by (skill) (increase({CLAUDE_COST}{{skill!="none",model=~"$model"}}[{RANGE}])))', "skill · {{skill}}", "B", True)]
    L.add(mcp_skill, 6, 8)

    L.row("Projects and sessions")
    tbl = {"type": "table", "title": "Most expensive sessions", "datasource": DS,
           "description": "Session = Claude Code's session.id (first 8 characters). Project = the folder the session ran in, from ~/.claude/projects folder names.",
           "targets": [
               target('sum by (project, session) (increase(barograph_claude_session_cost_usd_total{project=~"$project"}[$__range])) > 0', "", "A", True, "table"),
               target('sum by (project, session) (increase(barograph_claude_session_tokens_total{project=~"$project"}[$__range]))', "", "B", True, "table"),
               target('sum by (project, session) (increase(barograph_claude_session_tokens_total{type="cacheRead",project=~"$project"}[$__range])) / sum by (project, session) (increase(barograph_claude_session_tokens_total{type=~"input|cacheRead|cacheCreation",project=~"$project"}[$__range]))', "", "C", True, "table"),
               target('min by (project, session) (tfirst_over_time(barograph_claude_session_cost_usd_total{project=~"$project"}[$__range])) * 1000', "", "D", True, "table")],
           "transformations": [
               {"id": "merge", "options": {}},
               {"id": "organize", "options": {"excludeByName": {"Time": True},
                                              "indexByName": {"Value #D": 0, "project": 1, "session": 2, "Value #A": 3, "Value #B": 4, "Value #C": 5},
                                              "renameByName": {"Value #A": "Spend", "Value #B": "Tokens", "Value #C": "Cache hit", "Value #D": "Started", "project": "Project", "session": "Session"}}},
               {"id": "sortBy", "options": {"sort": [{"field": "Spend", "desc": True}]}},
               {"id": "limit", "options": {"limitField": 12}}],
           "fieldConfig": {"defaults": {"custom": {"align": "auto"}}, "overrides": [
               {"matcher": {"id": "byName", "options": "Spend"}, "properties": [{"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 2},
                   {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "basic"}}, {"id": "color", "value": {"mode": "continuous-BlPu"}}]},
               {"matcher": {"id": "byName", "options": "Tokens"}, "properties": [{"id": "unit", "value": "short"}, {"id": "decimals", "value": 1}, {"id": "custom.width", "value": 80}]},
               {"matcher": {"id": "byName", "options": "Cache hit"}, "properties": [{"id": "unit", "value": "percentunit"}, {"id": "decimals", "value": 0}, {"id": "custom.width", "value": 80}]},
               {"matcher": {"id": "byName", "options": "Started"}, "properties": [{"id": "unit", "value": "time:MMM D, HH:mm"}, {"id": "custom.width", "value": 120}]},
               {"matcher": {"id": "byName", "options": "Session"}, "properties": [{"id": "custom.width", "value": 90}]},
               {"matcher": {"id": "byName", "options": "Project"}, "properties": [{"id": "custom.width", "value": 130}]}]},
           "options": {"showHeader": True, "cellHeight": "sm"}}
    L.add(tbl, 15, 9)
    L.add(bars("Spend by project", 'sort_desc(sum by (project) (increase(barograph_claude_session_cost_usd_total{project=~"$project"}[$__range])))', "{{project}}", "currencyUSD", decimals=2), 9, 9)

    L.row("Context and cache")
    L.add(hourly(timeseries("Cache hit rate, by model", [target(
        f'sum by (model) (increase({CLAUDE_TOKENS}{{type="cacheRead",model=~"$model"}}[$__interval])) / sum by (model) (increase({CLAUDE_TOKENS}{{type=~"input|cacheRead|cacheCreation",model=~"$model"}}[$__interval]))', "{{model}}")],
        unit="percentunit", minv=0.5, maxv=1, legend_calcs=("mean", "min")), points=28), 6, 8)
    L.add(stat_now("Tokens split", f'clamp_max(sum(increase({REQUEST_TOKENS}{CLAUDE_MODEL}[{RANGE}])) / sum(increase({CLAUDE_TOKENS}{CLAUDE_MODEL}[{RANGE}])), 1)',
                   "percentunit", decimals=0, thresholds=steps((None, "orange"), (0.8, "green")),
                   desc="Share of the tokens Claude Code reported that barograph split into what requests carried. Below 100%, the dollars by part, "
                        "change and tool scale what was split up to the whole spend. Requests from before barograph started, from other "
                        "machines or from Claude Code's own background calls are not in the split."), 4, 8)
    L.add(stat_now("Split estimated within 10%", f'(sum(increase(barograph_claude_context_estimate_ratio_bucket{{le="1.1"}}[{RANGE}])) - sum(increase(barograph_claude_context_estimate_ratio_bucket{{le="0.9"}}[{RANGE}]))) / sum(increase(barograph_claude_context_estimate_ratio_count[{RANGE}]))',
                   "percentunit", decimals=0,
                   desc="Totals are exact. How a request's tokens split between its parts is estimated from their sizes in the session files, then scaled "
                        "to the exact total: this is the share of requests whose estimate was already within 10% before scaling."), 4, 8)
    L.add(stat_now("Requests seen whole", f'sum(increase({CONTEXT_REQS}{{coverage="full"}}[{RANGE}])) / sum(increase({CONTEXT_REQS}[{RANGE}]))',
                   "percentunit", decimals=0,
                   desc="Requests whose every part is in the session files. The rest started before barograph did, or their tool list was not written; "
                        "what is missing shows as 'Not in the session files'."), 4, 8)
    L.add(hourly(timeseries("Compactions", [target('sum by (trigger) (increase(barograph_claude_compactions_total[$__interval]))', "{{trigger}}")],
                            unit="short", stack=True, draw="bars", legend_calcs=("sum",),
                            desc="Each compaction summarises a full context window; frequent ones mean long, heavy sessions.")), 6, 8)

    L.row("Tools")
    L.add(bars("Tool calls", 'sort_desc(sum by (tool) (increase(barograph_claude_tool_calls_total[$__range])))', "{{tool}}", "short", decimals=0), 8, 8)
    L.add(bars("Slowest tools (p95)", 'sort_desc(histogram_quantile(0.95, sum by (tool, le) (increase(barograph_claude_tool_seconds_bucket[$__range]))))', "{{tool}}", "s"), 8, 8)
    L.add(bars("Tool failure rate", 'sort_desc(sum by (tool) (increase(barograph_claude_tool_calls_total{outcome="error"}[$__range])) / sum by (tool) (increase(barograph_claude_tool_calls_total[$__range])))', "{{tool}}", "percentunit", decimals=1), 8, 8)

    L.row("Model latency and errors")
    L.add(hourly(timeseries("Request duration p50 / p95, by model", [
        target('histogram_quantile(0.5, sum by (model, le) (increase(barograph_claude_api_request_seconds_bucket{model=~"$model"}[$__interval])))', "p50 {{model}}", "A"),
        target('histogram_quantile(0.95, sum by (model, le) (increase(barograph_claude_api_request_seconds_bucket{model=~"$model"}[$__interval])))', "p95 {{model}}", "B")],
        unit="s", legend_calcs=("mean", "max"), no_value=NO_TIMING)), 12, 8)
    L.add(hourly(timeseries("Time to first token (p50)", [target('histogram_quantile(0.5, sum by (model, le) (increase(barograph_claude_api_ttft_seconds_bucket{model=~"$model"}[$__interval])))', "{{model}}")],
                            unit="s", legend_calcs=("mean",), no_value=NO_TIMING)), 6, 8)
    L.add(hourly(timeseries("API errors (after retries)", [target('sum by (status) (increase(barograph_claude_api_errors_total[$__interval]))', "{{status}}")],
                            unit="short", stack=True, draw="bars", legend_calcs=("sum",), no_value="No API errors")), 6, 8)

    L.row("Claude Code on this Mac")
    L.add(timeseries("CPU: Claude Code and MCP servers", [target('sum by (process) (barograph_process_cpu_percent{process=~"claude|node"})', "{{process}}")],
                     unit="percent", stack=True, legend_calcs=("mean", "max"), no_value=NO_PROCESSES,
                     desc="From barograph's process metrics. node is where npx-launched MCP servers usually run."), 8, 7)
    L.add(timeseries("Memory footprint", [target('sum by (process) (barograph_process_footprint_bytes{process=~"claude|node"})', "{{process}}")],
                     unit="bytes", stack=True, legend_calcs=("mean", "max"), no_value=NO_PROCESSES), 8, 7)
    L.add(stat_now("Energy used by Claude Code locally", "sum(" + total('barograph_process_energy_watts{process=~"claude|node"}') + ") / 3600", "watth", decimals=1,
                   no_value=NO_PROCESSES,
                 desc="The local share only: CPU work on this Mac. The model's own compute happens in the cloud and isn't counted. "
                      "Not exact if BAROGRAPH_INTERVAL changed in this range."), 8, 7)
    L.panels[-1]["maxDataPoints"] = TOTAL_POINTS

    variables = [
        {"type": "query", "name": "model", "label": "Model", "datasource": DS, "query": {"query": f"label_values({CLAUDE_TOKENS}, model)", "refId": "m"},
         "includeAll": True, "multi": True, "allValue": ".*", "current": {"text": "All", "value": "$__all"}, "refresh": 2, "sort": 1},
        {"type": "query", "name": "project", "label": "Project", "datasource": DS, "query": {"query": "label_values(barograph_claude_session_cost_usd_total, project)", "refId": "p"},
         "includeAll": True, "multi": True, "allValue": ".*", "current": {"text": "All", "value": "$__all"}, "refresh": 2, "sort": 1},
    ]
    links = [{"title": "macOS Overview", "type": "link", "url": "/d/barograph-overview", "icon": "dashboard"}]
    d = dashboard("barograph-claude", "Claude Code: where the tokens go", L, variables, links=links, time_from="now-7d",
                  desc="Tokens, cost, cache and tools from Claude Code, recorded by barograph-usage: its OpenTelemetry export "
                       "received on 127.0.0.1, or its session files where another setup already collects that export. "
                       "Request latency and time to first token need the OpenTelemetry source.")
    d["tags"] = ["barograph", "claude-code"]
    d["refresh"] = "1m"
    return d


if __name__ == "__main__":
    out = Path(__file__).resolve().parent
    for name, d in [("macos-overview.json", overview()), ("macos-processes.json", processes()), ("claude-code.json", claude())]:
        (out / name).write_text(json.dumps(d, indent=2) + "\n")
        print(f"wrote {out / name}")
