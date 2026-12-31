#!/usr/bin/env python3
"""Asks VictoriaMetrics every question that the dashboards ask, and fails if it refuses one.

A panel whose query is wrong only shows "No data" in Grafana, so no other test sees it.
Run it next to the made-up data; panels without data are only listed, because
the made-up Mac does not have every metric. It also compares the panels that add up a
rate with the made-up samples: a program that ran two times must not count in between.

Usage: scripts/tests/demo-stack.sh python3 -I scripts/tests/dashboard-check.py
"""
import importlib.util
import json
import re
import sys
import time
import urllib.error
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("health_report", ROOT / "skills/barograph-health/scripts/health_report.py")
health_report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(health_report)

# What Grafana puts in place of its own variables, for a view of the last six hours.
BUILT_IN = {"__range": "6h", "__interval": "30s", "__rate_interval": "2m"}

# Panels that add up a rate per second: (dashboard, panel, its query, the rate, units in one of the panel's).
TOTALS = [
    ("macos-overview.json", "Processes (selected range)", "D", 'barograph_process_disk_write_bytes_per_second{process="claude"}', 1),
    ("claude-code.json", "Energy used by Claude Code locally", "A", 'barograph_process_energy_watts{process="claude"}', 3600),
]
# (__range, __interval, hours before now): the usual view, a zoom into the first run, and more than there is.
VIEWS = [("6h", "30s", 0), ("2m", "10s", 5.3), ("365d", "2h", 0)]
DEMO_STEP = 30   # seconds between two samples, STEP in docs/images/demo_data.py


def variables(dashboard):
    chosen = dict(BUILT_IN)
    for variable in dashboard["templating"]["list"]:
        value = variable.get("current", {}).get("value", "")
        chosen[variable["name"]] = variable["allValue"] if value == "$__all" else value
    return chosen


def fill(query, chosen):
    return re.sub(r"\$(?:(\w+)|\{(\w+)[^}]*\})", lambda m: str(chosen[m.group(1) or m.group(2)]), query)


def wrong_totals(vm):
    """The panels of TOTALS that do not show what their samples add up to."""
    wrong, now = [], time.time()
    for name, title, ref, rate, units in TOTALS:
        dashboard = json.loads((ROOT / "dashboards" / name).read_text(encoding="utf-8"))
        query = next(t["expr"] for p in dashboard["panels"] if p["title"] == title for t in p["targets"] if t["refId"] == ref)
        for view, interval, hours in VIEWS:
            at = now - hours * 3600
            chosen = {**variables(dashboard), "__range": view, "__interval": interval}
            rows = vm._get("/api/v1/query", {"query": fill(query, chosen), "time": at})
            shown = sum(float(r["value"][1]) for r in rows if r["metric"].get("process", "claude") == "claude")
            true = sum(v for _, v in vm.samples("%s[%s]" % (rate, view), at)) * DEMO_STEP / units
            if not true or abs(shown / true - 1) > 0.02:
                wrong.append("%s, %s, %s: shows %.4g, and the samples add up to %.4g" % (name, title, view, shown, true))
    return wrong


def main():
    where = health_report.locate()
    vm = health_report.VM(where["port"], where["var"] / "secrets/vm.netrc")
    refused = asked = 0
    for path in sorted((ROOT / "dashboards").glob("*.json")):
        dashboard = json.loads(path.read_text(encoding="utf-8"))
        chosen, empty = variables(dashboard), []
        for panel in dashboard["panels"]:
            for target in panel.get("targets", []):
                asked += 1
                query = fill(target["expr"], chosen)
                try:
                    if not vm._get("/api/v1/query", {"query": query}):
                        empty.append(panel["title"])
                except (urllib.error.HTTPError, RuntimeError) as error:
                    refused += 1
                    detail = error.read().decode(errors="replace") if hasattr(error, "read") else error
                    print("  ✘ %s, %s: %s\n    %s" % (path.name, panel["title"], detail, query))
        if empty:
            print("%s: no made-up data in %s" % (path.name, ", ".join(dict.fromkeys(empty))))
    wrong = wrong_totals(vm)
    for line in wrong:
        print("  ✘ " + line)
    print("dashboards: %d of %d queries refused, %d of %d totals wrong" % (refused, asked, len(wrong), len(TOTALS) * len(VIEWS)))
    return 1 if refused or wrong or not asked else 0


if __name__ == "__main__":
    sys.exit(main())
