#!/usr/bin/env python3
"""Compares barograph with its targets, and fails if it misses one.

  - CI: how long the checks take, and how often GitHub gives us a Mac. From GitHub, with `gh`.
  - --mac: what barograph costs on this Mac, from its own metrics over seven days.

Change a target here only with the maintainer's agreement, and never to make a miss disappear.
When barograph gets better and stays better, tighten it.

Usage: python3 -I scripts/tests/scorecard.py [--mac] [--json]
"""
import argparse
import json
import math
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPOSITORY = "JPLachance/barograph"
DAYS = 14

# name: (kind of limit, value, unit)
CI_TARGETS = {
    "CI, 90th percentile": ("max", 5, "minutes"),
    "macOS job, 90th percentile, without the wait": ("max", 5, "minutes"),
    "macOS jobs that got a Mac": ("min", 90, "%"),
    "Jobs that failed, then passed unchanged": ("max", 0, "jobs"),
    "Workflows that fail on main": ("max", 0, "workflows"),
}
# What docs/explain/costs.md tells users, with a little room for a busy week.
MAC_TARGETS = {
    "CPU": ("max", 3.5, "% of one core"),
    "Memory, average": ("max", 520, "MB"),
    "Wakeups": ("max", 290, "per second"),
    "Disk writes": ("max", 36, "KB per second"),
}


def percentile(values, share):
    """The smallest value that at least `share` of the values do not exceed."""
    ordered = sorted(values)
    return ordered[max(0, math.ceil(share * len(ordered)) - 1)] if ordered else None


def minutes(start, end):
    parse = lambda text: datetime.fromisoformat(text.replace("Z", "+00:00"))
    return (parse(end) - parse(start)).total_seconds() / 60


def ci_values(runs, jobs, main_runs):
    """runs, main_runs: workflow runs, the newest of each workflow first. jobs: every attempt of their jobs, with "workflow"."""
    done = [r for r in runs if r["status"] == "completed"]
    ci = [minutes(r["run_started_at"], r["updated_at"]) for r in done
          if r["name"] == "CI" and r["conclusion"] == "success"]
    # A newer push cancels a job too. Only a job that waited for its Mac in vain lasts this long.
    mac = [j for j in jobs if j["workflow"] == "macOS" and j["conclusion"] in ("success", "failure", "cancelled")]
    got = [j for j in mac if j["runner_name"]]
    starved = [j for j in mac if not j["runner_name"] and minutes(j["started_at"], j["completed_at"]) >= 14]
    passed = {(j["run_id"], j["name"]) for j in jobs if j["conclusion"] == "success"}
    flaky = [j for j in jobs if j["conclusion"] == "failure" and (j["run_id"], j["name"]) in passed]
    latest = {}
    for run in main_runs:
        if run["status"] == "completed" and run["event"] != "pull_request" and run["conclusion"] != "cancelled":
            latest.setdefault(run["path"], run["conclusion"])   # not its name: GitHub gives some a new one each time
    return {
        "CI, 90th percentile": percentile(ci, 0.9),
        "macOS job, 90th percentile, without the wait":
            percentile([minutes(j["started_at"], j["completed_at"]) for j in got if j["conclusion"] == "success"], 0.9),
        "macOS jobs that got a Mac": 100 * len(got) / (len(got) + len(starved)) if got or starved else None,
        "Jobs that failed, then passed unchanged": len(flaky),
        "Workflows that fail on main": sum(1 for conclusion in latest.values() if conclusion != "success"),
    }


def github(path):
    answer = subprocess.run(["gh", "api", "repos/%s/%s" % (REPOSITORY, path)], capture_output=True, text=True, check=False)
    if answer.returncode:
        sys.exit("GitHub did not answer: %s" % answer.stderr.strip()[:300])
    return json.loads(answer.stdout)


def measure_ci():
    since = (datetime.now(timezone.utc) - timedelta(days=DAYS)).strftime("%Y-%m-%d")
    workflows = {w["path"]: w["id"] for w in github("actions/workflows")["workflows"]}
    runs = []
    for file in ("ci.yml", "macos.yml"):
        path = "actions/workflows/%d/runs?per_page=100&created=%%3E%%3D%s" % (workflows[".github/workflows/" + file], since)
        runs += github(path)["workflow_runs"]

    def jobs_of(run):
        jobs = github("actions/runs/%d/jobs?filter=all&per_page=100" % run["id"])["jobs"]
        return [dict(job, workflow=run["name"]) for job in jobs if job["status"] == "completed"]

    interesting = [r for r in runs if r["name"] == "macOS" or r["run_attempt"] > 1]
    def main_runs_of(workflow):   # each one apart: a rare workflow is not among the newest runs of all
        return github("actions/workflows/%d/runs?branch=main&per_page=100" % workflow)["workflow_runs"]

    with ThreadPoolExecutor(8) as pool:
        jobs = [job for some in pool.map(jobs_of, interesting) for job in some]
        main_runs = [run for some in pool.map(main_runs_of, workflows.values()) for run in some]
    return ci_values(runs, jobs, main_runs)


def measure_mac():
    script = ROOT / "skills/barograph-health/scripts/health_report.py"
    answer = subprocess.run([sys.executable, "-I", str(script), "--hours", "168", "--json"], capture_output=True, text=True, check=False)
    if answer.returncode:
        sys.exit("No health report: %s" % (answer.stderr or answer.stdout).strip()[:300])
    return mac_values(json.loads(answer.stdout)["barograph_cost"])


def mac_values(cost):
    total = lambda rows: sum(row["value"] for row in rows) if rows else None
    return {
        "CPU": total(cost["cpu_pct_of_one_core_by_app"]),
        "Memory, average": total(cost["memory_mb_avg_by_app"]),
        "Wakeups": total(cost["wakeups_per_s_by_app"]),
        "Disk writes": cost["disk_write_kb_per_s"],
    }


def score(targets, values):
    """One row for each target. A target without a value is not reached: we cannot see it."""
    rows = []
    for name, (kind, limit, unit) in targets.items():
        value = values.get(name)
        reached = value is not None and (value <= limit if kind == "max" else value >= limit)
        rows.append({"name": name, "value": None if value is None else round(value, 1),
                     "target": limit, "kind": kind, "unit": unit, "reached": reached})
    return rows


def main():
    parser = argparse.ArgumentParser(description="Compare barograph with its targets.")
    parser.add_argument("--mac", action="store_true", help="what barograph costs on this Mac, instead of CI")
    parser.add_argument("--json", action="store_true")
    options = parser.parse_args()
    rows = score(MAC_TARGETS, measure_mac()) if options.mac else score(CI_TARGETS, measure_ci())
    if options.json:
        print(json.dumps(rows, indent=1))
    else:
        print("%s\n" % ("This Mac, last 7 days" if options.mac else "CI, last %d days" % DAYS))
        for row in rows:
            print("%s %-46s %8s %s (target: %s %s)" % ("✔" if row["reached"] else "✘", row["name"],
                  "no data" if row["value"] is None else row["value"], row["unit"],
                  "at most" if row["kind"] == "max" else "at least", row["target"]))
    return 0 if all(row["reached"] for row in rows) else 1


if __name__ == "__main__":
    sys.exit(main())
