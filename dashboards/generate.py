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

    def row(self, title, collapsed=False):
        self.newline()
        self.add({"type": "row", "title": title, "collapsed": collapsed, "panels": []}, 24, 1)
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


def stat(title, expr, unit="short", desc="", thresholds=None, mappings=None, decimals=None,
         color_mode="background", graph=True):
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
                    "colorMode": color_mode, "graphMode": "area" if graph else "none",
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


def unit_override(name_regex, unit, axis="right"):
    return {"matcher": {"id": "byRegexp", "options": name_regex},
            "properties": [{"id": "unit", "value": unit},
                           {"id": "custom.axisPlacement", "value": axis}]}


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
    L.row("Wakeups & paging", collapsed=False)
    L.add(timeseries("Top processes by wakeups", [target(
        'topk_avg(10, sum by (process) (barograph_process_wakeups_per_second))', "{{process}}")],
        "short", desc="Idle wakeups per second. High values drain battery even at low CPU."), 12, 8)
    L.add(timeseries("Top processes by page-ins", [target(
        'topk_avg(10, sum by (process) (barograph_process_pageins_per_second))', "{{process}}")],
        "short", desc="Pages read back from disk/compressor. Spikes under memory pressure point to thrashing."), 12, 8)

    # --- Table
    L.row("Top processes over the selected range")
    tbl = {
        "type": "table", "title": "Processes (selected range)", "datasource": DS,
        "description": "Averages and peaks over the time range picked at the top right. Sorted by average CPU.",
        "targets": [
            target("sort_desc(avg_over_time(barograph_process_cpu_percent[$__range]))", "", "A", True, "table"),
            target("max_over_time(barograph_process_cpu_percent[$__range])", "", "B", True, "table"),
            target("max_over_time(barograph_process_footprint_bytes[$__range])", "", "C", True, "table"),
            target("integrate(barograph_process_disk_write_bytes_per_second[$__range])", "", "D", True, "table"),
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


if __name__ == "__main__":
    out = Path(__file__).resolve().parent
    for name, d in [("macos-overview.json", overview()), ("macos-processes.json", processes())]:
        (out / name).write_text(json.dumps(d, indent=2) + "\n")
        print(f"wrote {out / name}")
