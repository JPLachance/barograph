#!/usr/bin/env python3
"""barograph health report: summarise a Mac's recorded metrics over a time window.

Read-only. Queries the VictoriaMetrics that barograph runs on 127.0.0.1 and runs a
few local commands (pmset, sw_vers, du). Standard library only; Python 3.9+.
Never sends data anywhere else and never prints the VictoriaMetrics password.

Usage: python3 -I health_report.py [--hours 48] [--json]
"""
import argparse
import base64
import json
import math
import netrc
import os
import platform
import re
import statistics
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

# The menu bar view runs inside barograph.app, so its app is "barograph".
BAROGRAPH_APPS = "victoria-metrics|grafana|telegraf|barograph-exporter|barograph-usage|barograph|powermetrics"
FOLDED = "_other"  # the exporter folds processes beyond its cap into this key


# --- Locating barograph ----------------------------------------------------------

def read_env_file(path):
    out = {}
    try:
        for line in Path(path).read_text().splitlines():
            m = re.match(r'^\s*(?:export\s+)?([A-Z_][A-Z0-9_]*)=(.*)$', line)
            if m:
                out[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    except OSError:
        pass
    return out


def locate():
    home = Path.home()
    paths = read_env_file(home / ".config/barograph/paths.env")
    var = Path(os.environ.get("BAROGRAPH_VAR") or paths.get("BAROGRAPH_VAR")
               or home / "Library/Application Support/barograph").expanduser()
    logs = Path(os.environ.get("BAROGRAPH_LOGS") or paths.get("BAROGRAPH_LOGS")
                or home / "Library/Logs/barograph").expanduser()
    env = read_env_file(var / "install.env")
    return {"var": var, "logs": logs, "settings": env,
            "port": os.environ.get("BAROGRAPH_VM_PORT") or env.get("BAROGRAPH_VM_PORT") or "18428"}


def retention_days(value):
    """barograph/VictoriaMetrics retention: 24h, 30d, 12w, 1y, or a bare number of months."""
    m = re.fullmatch(r"(\d+)([hdwy]?)", (value or "30d").strip())
    if not m:
        return 30.0
    n, unit = int(m.group(1)), m.group(2)
    return {"h": n / 24, "d": n, "w": n * 7, "y": n * 365, "": n * 31}[unit]


# Never through a proxy: http_proxy or ALL_PROXY in the environment would
# otherwise receive every query, and the VictoriaMetrics password with it.
NO_PROXY_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


class VM:
    def __init__(self, port, netrc_path):
        # The port comes from the environment or install.env: only a port number
        # may reach the URL, so the password can only ever go to this Mac.
        if not re.fullmatch(r"[1-9][0-9]{3,4}", str(port)) or not 1024 < int(port) <= 65535:
            raise ValueError("invalid VictoriaMetrics port: %r" % (port,))
        self.base = "http://127.0.0.1:%d" % int(port)
        self.auth = None
        try:
            creds = netrc.netrc(str(netrc_path)).authenticators("127.0.0.1")
            if creds:
                token = base64.b64encode(("%s:%s" % (creds[0], creds[2])).encode()).decode()
                self.auth = "Basic " + token
        except (OSError, netrc.NetrcParseError):
            pass

    def _get(self, path, params):
        req = urllib.request.Request("%s%s?%s" % (self.base, path, urllib.parse.urlencode(params)))
        if self.auth:
            req.add_header("Authorization", self.auth)
        with NO_PROXY_OPENER.open(req, timeout=60) as r:
            body = json.load(r)
        if body.get("status") != "success":
            raise RuntimeError(body.get("error", "query failed"))
        return body["data"]["result"]

    def vector(self, q):
        try:
            return [({k: v for k, v in s["metric"].items() if k != "__name__"}, float(s["value"][1]))
                    for s in self._get("/api/v1/query", {"query": q})]
        except Exception:
            return []

    def scalar(self, q):
        v = self.vector(q)
        return v[0][1] if v else None

    def times(self, selector):
        """When each raw sample of one series was recorded."""
        try:
            return [t for s in self._get("/api/v1/query", {"query": selector})[:1] for t, _ in s["values"]]
        except Exception:
            return []

    def samples(self, selector, at):
        """(time, value) of each raw sample of all its series, in a range that ends at `at`."""
        try:
            return [(float(t), float(v)) for s in self._get("/api/v1/query", {"query": selector, "time": at})
                    for t, v in s["values"]]
        except Exception:
            return []

    def matrix(self, q, start, step, end=None):
        try:
            return self._get("/api/v1/query_range",
                             {"query": q, "start": start, "end": end or time.time(), "step": step})
        except Exception:
            return []


# --- Local, non-metric checks -------------------------------------------------

def run(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception:
        return ""


def du_mb(path):
    m = re.match(r"(\d+)", run(["du", "-sk", str(path)]))
    return round(int(m.group(1)) / 1024, 1) if m else None


def sleep_settings():
    res, section = {}, None
    for line in run(["pmset", "-g", "custom"]).splitlines():
        if line.strip().endswith(":") and not line.startswith(" "):
            section = line.strip().rstrip(":")
            res[section] = {}
        elif section:
            parts = line.split()
            if len(parts) >= 2 and parts[0] in ("displaysleep", "sleep", "powernap", "lowpowermode"):
                res[section][parts[0]] = parts[-1]
    return res


def sleep_blockers():
    out = []
    for line in run(["pmset", "-g", "assertions"]).splitlines():
        m = re.match(r'\s*pid (\d+)\(([^)]+)\): \[[^\]]+\] (\S+) (PreventUserIdleSystemSleep|PreventSystemSleep)'
                     r' named: "([^"]*)"', line)
        if m:
            out.append({"pid": int(m.group(1)), "process": m.group(2), "age": m.group(3), "name": m.group(5)})
    return out


def log_warnings(logdir, per_file=4):
    """Most frequent distinct warning/error lines per barograph log, timestamps stripped."""
    out = []
    for f in sorted(Path(logdir).glob("*.log")):
        try:
            lines = f.read_text(errors="replace").splitlines()[-3000:]
        except OSError:
            continue
        counts = {}
        for line in lines:
            if not re.search(r"(\bE!|\bW!|level=(warn|error)|\twarn\t|\terror\t|panic|fatal)", line):
                continue
            key = re.sub(r"\d{4}-\d\d-\d\dT[\d:.]+(Z|[+-]\d\d:\d\d)?", "", line)
            key = re.sub(r"\b(t|userId|orgId|uname)=\S*\s*", "", key)
            key = re.sub(r"127\.0\.0\.1:\d+", "127.0.0.1", key)
            key = re.sub(r"\s+", " ", key).strip()[:150]
            counts[key] = counts.get(key, 0) + 1
        for key, c in sorted(counts.items(), key=lambda kv: -kv[1])[:per_file]:
            out.append("%s (x%d): %s" % (f.name, c, key))
    return out


# --- Report -------------------------------------------------------------------

def top(vm, q, n=8, scale=1.0, label="app"):
    rows = sorted(vm.vector(q), key=lambda r: -r[1])[:n]
    out = []
    for labels, v in rows:
        name = labels.get(label) or labels.get("process") or "?"
        out.append({"name": "(other processes, folded)" if name == FOLDED else name, "value": round(v * scale, 3)})
    return out


def sampling_interval(vm, hours, setting):
    """Seconds between two samples, read from the data, so that a changed BAROGRAPH_INTERVAL
    does not skew totals. The setting counts only before there are two samples."""
    metric, found = "barograph_memory_available_percent", []
    # The busiest hour has the most samples. That is too long if no hour was recorded in full:
    # barograph is new, or the Mac wakes for minutes at a time.
    per_hour = vm.scalar("max_over_time(count_over_time(%s[1h])[%dh:1h])" % (metric, hours))
    if per_hour and per_hour > 1:
        found.append(3600 / per_hour)
    # So never longer than the usual step of the last day: the median ignores gaps and restarts.
    times = vm.times("%s[%dh]" % (metric, min(hours, 24)))
    if len(times) > 1:
        found.append(statistics.median(b - a for a, b in zip(times, times[1:])))
    return min(found) if found else float(setting or 10)


def first_time(vm, metric, value, hours, step):
    """When `metric` first had `value`, its highest one. tmax_over_time gives the last time, which can be an
    hour later, and a subquery does not see what occurs between two steps."""
    now = time.time()
    start = now - hours * 3600
    # VictoriaMetrics rounds the period, and can leave out its last two steps: without them, a peak of now is lost.
    end = now + 2 * 60 * int(step[:-1])
    for series in vm.matrix("max(max_over_time(%s[%s]))" % (metric, step), start, step, end):
        for at, highest in series["values"]:
            if float(highest) >= value:   # it is in this step: read the step's own samples
                found = [t for t, v in vm.samples("%s[%s]" % (metric, step), at) if v == value and t >= start]
                if found:
                    return min(found)
    return None


def unrecorded(vm, first, interval):
    """The clock hours since the first sample with less than half of their samples,
    neighbours joined: the Mac slept or was off, or barograph was stopped."""
    if first is None:
        return []
    spans = []
    # The first full clock hour ends here. An hour without any sample has no count: it is a 0.
    end_of_first = (math.ceil(first / 3600) + 1) * 3600
    for series in vm.matrix("max(count_over_time(barograph_memory_available_percent[1h])) or vector(0)", end_of_first, "1h"):
        for t, samples in series["values"]:
            # VictoriaMetrics rounds the end of a long range up, to an hour that is not over.
            if t <= time.time() and float(samples) * interval < 1800:
                if spans and spans[-1][1] == t - 3600:
                    spans[-1][1] = t
                else:
                    spans.append([t - 3600, t])
    return [" to ".join(time.strftime("%a %d %H:%M", time.localtime(t)) for t in span) for span in spans]


def build(hours):
    loc = locate()
    try:
        vm = VM(loc["port"], loc["var"] / "secrets/vm.netrc")
    except ValueError as e:
        return {"window_hours": hours, "error": "%s. Fix BAROGRAPH_VM_PORT, then run `barograph doctor`." % e}
    W = "%dh" % hours
    rep = {"window_hours": hours, "generated": time.strftime("%Y-%m-%d %H:%M %Z"),
           "settings": {k: v for k, v in loc["settings"].items() if "PASS" not in k.upper()}}

    if vm.scalar("count(barograph_exporter_info)") is None:
        why = "the password file is missing or unreadable" if vm.auth is None else "is barograph installed and running?"
        rep["error"] = ("Cannot read barograph metrics from VictoriaMetrics on 127.0.0.1:%s (%s). "
                        "Run `barograph status` or `barograph doctor`." % (loc["port"], why))
        return rep

    iv = sampling_interval(vm, hours, loc["settings"].get("BAROGRAPH_INTERVAL"))
    # Subquery resolution: fine for short windows, coarser for long ones (keeps queries fast).
    sub = "%dm" % max(1, int(hours * 60 / 1500))
    samples = vm.scalar("count_over_time(barograph_memory_available_percent[%s])" % W) or 0
    n = "scalar(count_over_time(barograph_memory_available_percent[%s]))" % W
    first = vm.scalar("min(tfirst_over_time(barograph_memory_available_percent[%s]))" % W)
    rep["coverage"] = {
        "first_sample_in_window": time.strftime("%Y-%m-%d %H:%M", time.localtime(first)) if first else None,
        "recorded_hours": round(samples * iv / 3600, 1),
        "sampling_interval_s": round(iv, 1),
        "peaks_resolution": sub,  # peaks/time-in-state are sampled at this step
        "hours_mostly_unrecorded": unrecorded(vm, first, iv),
    }

    rep["machine"] = {
        "model": run(["sysctl", "-n", "hw.model"]),
        "arch": platform.machine(),
        "macos": run(["sw_vers", "-productVersion"]),
        "cores": vm.scalar("max(system_n_cpus)"),
        "memory_gb": round((vm.scalar("max(barograph_memory_total_bytes)") or 0) / 1e9, 1),
        "uptime_h": round((vm.scalar("max(system_uptime)") or 0) / 3600, 1),
    }

    cpu = 'cpu_usage_active{cpu="cpu-total"}'
    rep["cpu"] = {
        "avg_pct": vm.scalar("avg(avg_over_time(%s[%s]))" % (cpu, W)),
        "p95_pct": vm.scalar("max(quantile_over_time(0.95, %s[%s]))" % (cpu, W)),
        "max_pct": vm.scalar("max(max_over_time(%s[%s]))" % (cpu, W)),
        "load1_max": vm.scalar("max(max_over_time(system_load1[%s]))" % W),
    }
    used = "(sum(barograph_memory_used_bytes)/sum(barograph_memory_total_bytes)*100)"
    rep["memory"] = {
        "used_pct_avg": vm.scalar("avg_over_time(%s[%s:%s])" % (used, W, sub)),
        "used_pct_max": vm.scalar("max_over_time(%s[%s:%s])" % (used, W, sub)),
        # 0 normal, 1 warning, 2 critical
        "pressure_time_pct": vm.scalar("avg_over_time((max(barograph_memory_pressure) > bool 0)[%s:%s])*100" % (W, sub)),
        "pressure_max": vm.scalar("max(max_over_time(barograph_memory_pressure[%s]))" % W),
        "swap_used_gb_max": vm.scalar("max(max_over_time(barograph_swap_used_bytes[%s]))/1e9" % W),
        "swapouts_pages": vm.scalar("sum(increase(barograph_vm_swapouts_pages_total[%s]))" % W),
        "breakdown_gb_now": {r[0].get("kind"): round(r[1] / 1e9, 2) for r in vm.vector("barograph_memory_bytes")},
    }
    # thermal_state (0 nominal, 1 fair, 2 serious, 3 critical) always exists.
    # powermetrics' thermal_pressure needs the root exporter and also reports
    # "Sleeping" (4), so it is only used for detail, never for time-in-state.
    rep["thermal"] = {
        "state_max": vm.scalar("max(max_over_time(barograph_thermal_state[%s]))" % W),
        "fair_or_worse_time_pct": vm.scalar("avg_over_time((max(barograph_thermal_state) >= bool 1)[%s:%s])*100" % (W, sub)),
        "serious_or_worse_time_pct": vm.scalar("avg_over_time((max(barograph_thermal_state) >= bool 2)[%s:%s])*100" % (W, sub)),
        "powermetrics_levels_seen": sorted({r[0].get("level") for r in vm.vector(
            "count by (level) (count_over_time(barograph_thermal_pressure[%s]))" % W)} - {None}),
    }
    # Without a count, the fans could not be read, or an older barograph recorded: say nothing.
    fans = vm.scalar("max(max_over_time(barograph_fan_count[%s]))" % W)
    if fans is not None:
        rep["thermal"]["fans"] = fans
    fastest = vm.scalar("max(max_over_time(barograph_fan_speed_rpm[%s]))" % W) if fans else None
    if fastest is not None:
        at = first_time(vm, "barograph_fan_speed_rpm", fastest, hours, sub)
        rep["thermal"].update({
            "fan_rpm_avg": vm.scalar("max(avg_over_time(barograph_fan_speed_rpm[%s]))" % W),
            "fan_rpm_max": fastest,
            "fan_fastest_at": time.strftime("%a %d %H:%M", time.localtime(at)) if at else None,
            # Halfway between the slowest and the fastest speed of the fan.
            "fan_above_half_time_pct": vm.scalar(
                "avg_over_time((max((barograph_fan_speed_rpm - barograph_fan_min_rpm) / "
                "(barograph_fan_max_rpm - barograph_fan_min_rpm)) > bool 0.5)[%s:%s])*100" % (W, sub)),
        })
    rep["disk"] = {
        "data_volume_used_pct": vm.scalar('max(disk_used_percent{path=~"/System/Volumes/Data|/"})'),
        "data_volume_free_gb": vm.scalar('min(disk_free{path=~"/System/Volumes/Data|/"})/1e9'),
        "other_volumes_used_pct": {r[0].get("path"): round(r[1], 1) for r in vm.vector(
            'max by (path) (disk_used_percent{path!~"/System/Volumes/Data|/"})')},
        "written_gb": vm.scalar("sum(increase(barograph_disk_written_bytes_total[%s]))/1e9" % W),
        "written_gb_per_h_last_6h": vm.scalar("sum(increase(barograph_disk_written_bytes_total[6h]))/6e9"),
        "io_errors": vm.scalar("sum(increase(barograph_disk_read_errors_total[{0}]) + increase(barograph_disk_write_errors_total[{0}]))".format(W)),
    }
    if vm.scalar("max(barograph_battery_present)"):
        rep["battery"] = {
            "charge_pct": vm.scalar("max(barograph_battery_charge_percent)"),
            "health_pct": vm.scalar("max(barograph_battery_health_percent)"),
            "cycles": vm.scalar("max(barograph_battery_cycle_count)"),
            "on_ac_time_pct": vm.scalar("avg_over_time(max(barograph_power_adapter_connected)[%s:%s])*100" % (W, sub)),
            "at_100_on_ac_time_pct": vm.scalar(
                "avg_over_time((max(barograph_battery_charge_percent) >= bool 99 and on() "
                "max(barograph_power_adapter_connected) == 1)[%s:%s])*100" % (W, sub)),
        }
    rep["power_w"] = {
        "system_avg": vm.scalar("avg(avg_over_time(barograph_system_power_watts[%s]))" % W),
        "system_max": vm.scalar("max(max_over_time(barograph_system_power_watts[%s]))" % W),
    }
    rep["network"] = {
        "errors": vm.scalar("sum(increase(net_err_in[{0}]) + increase(net_err_out[{0}]))".format(W)),
        "drops": vm.scalar("sum(increase(net_drop_in[{0}]) + increase(net_drop_out[{0}]))".format(W)),
        "packets": vm.scalar("sum(increase(net_packets_recv[{0}]) + increase(net_packets_sent[{0}]))".format(W)),
    }

    # CPU is totalled as core-hours, never averaged: avg_over_time only covers
    # the samples in which a process existed, so a 20-second burst by a
    # short-lived process would look like a permanent 500%.
    pc = "barograph_process_cpu_percent"
    fp = "barograph_process_footprint_bytes"
    back = max(int(hours) - 2, 1)
    rep["processes"] = {
        "cpu_core_hours_by_app": top(vm, "sum by (app) (sum_over_time(%s[%s])) * %s / 100 / 3600" % (pc, W, iv), 10),
        "cpu_peak_pct_by_app": top(vm, "max_over_time((sum by (app) (%s))[%s:%s])" % (pc, W, sub), 6),
        "memory_gb_by_app_now": top(vm, "sum by (app) (%s)" % fp, 8, 1e-9),
        "memory_gb_by_app_peak": top(vm, "max_over_time((sum by (app) (%s))[%s:%s])" % (fp, W, sub), 8, 1e-9),
        # Leak hint: the app's total, averaged over the last 2 h minus over the first 2 h, > 200 MB. The
        # total first: a sum of each process's average counts each short-lived process as if it had stayed.
        "memory_growth_gb": top(vm, "(avg_over_time((sum by (app) (%s))[2h:1m]) - "
                                    "avg_over_time((sum by (app) (%s))[2h:1m] offset %dh)) > 2e8" % (fp, fp, back), 6, 1e-9),
        "wakeups_per_s_by_process": top(vm, "sum by (process) (sum_over_time(barograph_process_wakeups_per_second[%s])) / %s"
                                        % (W, n), 8, label="process"),
        "disk_write_gb_by_process": top(vm, "sum by (process) (sum_over_time(barograph_process_disk_write_bytes_per_second[%s])) * %s / 1e9"
                                        % (W, iv), 8, label="process"),
        "process_count_by_app_now": top(vm, "sum by (app) (barograph_process_count)", 5),
        "total_now": vm.scalar("sum(barograph_process_count)"),
    }

    sel = 'app=~"%s"' % BAROGRAPH_APPS
    # data/ holds samples and index; cache/ is rebuildable and not part of growth.
    vm_mb = du_mb(loc["var"] / "victoriametrics/data")
    # Storage growth uses everything recorded so far, not just the window.
    all_samples = vm.scalar("count_over_time(barograph_memory_available_percent[400d])") or samples
    rec_days = all_samples * iv / 86400
    ret = retention_days(loc["settings"].get("BAROGRAPH_RETENTION"))
    per_day = vm_mb / rec_days if vm_mb and rec_days >= 0.5 else None
    rep["barograph_cost"] = {
        "cpu_pct_of_one_core_by_app": top(vm, "sum by (app) (sum_over_time(%s{%s}[%s])) / %s" % (pc, sel, W, n), 8),
        "memory_mb_avg_by_app": top(vm, "sum by (app) (sum_over_time(%s{%s}[%s])) / %s" % (fp, sel, W, n), 8, 1e-6),
        "memory_mb_peak_total": vm.scalar("max_over_time(sum(%s{%s})[%s:%s])/1e6" % (fp, sel, W, sub)),
        "disk_write_kb_per_s": vm.scalar("sum(sum_over_time(barograph_process_disk_write_bytes_per_second{%s}[%s])) / %s / 1e3"
                                         % (sel, W, n)),
        "wakeups_per_s_by_app": top(vm, "sum by (app) (sum_over_time(barograph_process_wakeups_per_second{%s}[%s])) / %s"
                                    % (sel, W, n), 8),
        "storage_mb": {"victoriametrics_data": vm_mb,
                       "victoriametrics_cache": du_mb(loc["var"] / "victoriametrics/cache"), "grafana": du_mb(loc["var"] / "grafana"), "logs": du_mb(loc["logs"])},
        "victoriametrics_mb_per_recorded_day": round(per_day, 1) if per_day else None,
        "recorded_days_total": round(rec_days, 1),
        # VictoriaMetrics drops whole monthly partitions on the 1st of the
        # month, so disk peaks at retention + up to one month of data.
        "victoriametrics_peak_gb_projected": round(per_day * (ret + 31) / 1000, 1) if per_day else None,
        "retention_days": ret,
        "active_series": vm.scalar('count({__name__=~".+"})'),
    }
    rep["exporter"] = {
        "collect_s_p50": vm.scalar("max(quantile_over_time(0.5, barograph_exporter_collect_seconds[%s]))" % W),
        "collect_s_p99": vm.scalar("max(quantile_over_time(0.99, barograph_exporter_collect_seconds[%s]))" % W),
        "collect_s_max": vm.scalar("max(max_over_time(barograph_exporter_collect_seconds[%s]))" % W),
        "running_as_root": vm.scalar("max(barograph_exporter_running_as_root)"),
        "unreadable_processes": vm.scalar("max(barograph_exporter_processes_unreadable)"),
        "process_keys_folded_max": vm.scalar("max(max_over_time(barograph_exporter_process_keys_folded[%s]))" % W),
    }
    rep["sleep"] = {"settings": sleep_settings(), "blockers_now": sleep_blockers()}
    rep["log_warnings"] = log_warnings(loc["logs"])
    rep["flags"] = flags(rep)
    return rep


def flags(r):
    """Mechanical first pass. The agent interprets; these are only pointers."""
    f = []

    def add(sev, msg):
        f.append({"severity": sev, "finding": msg})

    m, d, b, t = r["memory"], r["disk"], r.get("battery"), r["thermal"]
    if (m.get("pressure_time_pct") or 0) > 5 or (m.get("pressure_max") or 0) >= 2:
        add("high", "Memory pressure elevated %.0f%% of the time (max level %s)" % (m["pressure_time_pct"] or 0, m["pressure_max"]))
    if (m.get("swap_used_gb_max") or 0) > 2:
        add("medium", "Swap reached %.1f GB" % m["swap_used_gb_max"])
    if (t.get("serious_or_worse_time_pct") or 0) > 0.5:
        add("medium", "Thermal state serious or worse %.1f%% of the time" % t["serious_or_worse_time_pct"])
    if (d.get("data_volume_used_pct") or 0) > 85:
        add("high", "Startup disk %.0f%% full" % d["data_volume_used_pct"])
    if d.get("io_errors"):
        add("high", "%.0f disk I/O errors" % d["io_errors"])
    if b:
        if b.get("health_pct") is not None and b["health_pct"] < 80:
            add("medium", "Battery health %.1f%% after %s cycles (below 80%%)" % (b["health_pct"], fmt(b.get("cycles"))))
        if (b.get("at_100_on_ac_time_pct") or 0) > 50:
            add("low", "Battery held at ~100%% on AC %.0f%% of the time" % b["at_100_on_ac_time_pct"])
    for section, vals in r["sleep"]["settings"].items():
        if vals.get("displaysleep") == "0":
            add("medium", "Display never sleeps on %s; while the display is on the Mac never idle-sleeps" % section)
    for g in r["processes"]["memory_growth_gb"]:
        add("low", "%s memory grew %.2f GB across the window (check its chart before calling it a leak)" % (g["name"], g["value"]))
    mc, ex = r["barograph_cost"], r["exporter"]
    if sum(x["value"] for x in mc["cpu_pct_of_one_core_by_app"]) > 5:
        add("medium", "barograph uses more than 5% of one core")
    if (ex.get("collect_s_p99") or 0) > 2:
        add("medium", "Exporter collections are slow (p99 > 2 s)")
    if ex.get("running_as_root") == 0:
        add("info", "Root exporter not installed: per-process data covers only this user's processes, no CPU/GPU power")
    if ex.get("process_keys_folded_max"):
        add("info", "Exporter hit its process cap; some processes are folded into one 'other' entry")
    return f


def fmt(v):
    if isinstance(v, float):
        return ("%.3g" % v) if abs(v) < 1000 else "{:,.0f}".format(v)
    return v


def to_markdown(r):
    if "error" in r:
        return "# barograph health report\n\n**Error:** %s\n" % r["error"]
    out = ["# barograph health report: last %g h (generated %s)" % (r["window_hours"], r["generated"]), "",
           "## flags (mechanical first pass)"]
    out += ["- [%s] %s" % (x["severity"], x["finding"]) for x in r["flags"]] or ["- none"]
    for key in ("coverage", "machine", "cpu", "memory", "thermal", "disk", "battery", "power_w",
                "network", "processes", "barograph_cost", "exporter", "sleep"):
        if key not in r:
            continue
        out += ["", "## " + key]
        for k, v in r[key].items():
            if isinstance(v, list) and v and isinstance(v[0], dict) and set(v[0]) == {"name", "value"}:
                out.append("- %s: %s" % (k, ", ".join("%s %s" % (x["name"], fmt(x["value"])) for x in v)))
            elif isinstance(v, list):
                out.append("- %s: %s" % (k, "; ".join(map(str, v)) if v else "none"))
            elif isinstance(v, dict):
                out.append("- %s: %s" % (k, ", ".join("%s=%s" % (a, fmt(b)) for a, b in v.items()) or "none"))
            else:
                out.append("- %s: %s" % (k, fmt(v)))
    out += ["", "## log_warnings (end of each log, not limited to the window)"]
    out += ["- " + w for w in r["log_warnings"]] or ["- none"]
    out += ["", "## settings", "- " + (", ".join("%s=%s" % kv for kv in r["settings"].items()) or "defaults")]
    return "\n".join(out)


def main():
    p = argparse.ArgumentParser(description="Summarise a Mac's health from the metrics barograph recorded (read-only).")
    p.add_argument("--hours", type=int, default=48, help="window to analyse, in hours (default 48)")
    p.add_argument("--json", action="store_true", help="print JSON instead of Markdown")
    a = p.parse_args()
    if not 1 <= a.hours <= 24 * 400:
        p.error("--hours must be between 1 and 9600")
    # Elsewhere, only next to a test's made-up data (scripts/tests/demo-stack.sh).
    if sys.platform != "darwin" and not (locate()["var"] / "secrets/vm.netrc").is_file():
        p.error("barograph runs on macOS; run this on the Mac that records the metrics")
    rep = build(a.hours)
    print(json.dumps(rep, indent=1, default=str) if a.json else to_markdown(rep))
    return 1 if "error" in rep else 0


if __name__ == "__main__":
    sys.exit(main())
