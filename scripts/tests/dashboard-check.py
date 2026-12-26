#!/usr/bin/env python3
"""Asks VictoriaMetrics every question that the dashboards ask, and fails if it refuses one.

A panel whose query is wrong only shows "No data" in Grafana, so no other test sees it.
Run it next to the made-up data; panels without data are only listed, because
the made-up Mac does not have every metric.

Usage: scripts/tests/demo-stack.sh python3 -I scripts/tests/dashboard-check.py
"""
import importlib.util
import json
import re
import sys
import urllib.error
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("health_report", ROOT / "skills/barograph-health/scripts/health_report.py")
health_report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(health_report)

# What Grafana puts in place of its own variables, for a view of the last six hours.
BUILT_IN = {"__range": "6h", "__interval": "30s", "__rate_interval": "2m"}


def variables(dashboard):
    chosen = dict(BUILT_IN)
    for variable in dashboard["templating"]["list"]:
        value = variable.get("current", {}).get("value", "")
        chosen[variable["name"]] = variable["allValue"] if value == "$__all" else value
    return chosen


def fill(query, chosen):
    return re.sub(r"\$(?:(\w+)|\{(\w+)[^}]*\})", lambda m: str(chosen[m.group(1) or m.group(2)]), query)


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
    print("dashboards: %d of %d queries refused" % (refused, asked))
    return 1 if refused or not asked else 0


if __name__ == "__main__":
    sys.exit(main())
