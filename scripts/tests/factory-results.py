#!/usr/bin/env python3
"""Counts what the factory delivers: its pull requests in each month, for each task.

Each number is of its own month: a pull request counts as opened in the month that it was opened, and as merged or closed
in the month that it ended. median_days is the time from the opening to the merge, of those merged in that month.

Reads GitHub's public API without a key, and prints only numbers and the names of our tasks.
Usage: python3 -I scripts/tests/factory-results.py
"""
import importlib.util
import json
import statistics
import sys
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path

# The gate knows which pull requests are the factory's.
spec = importlib.util.spec_from_file_location("gate", Path(__file__).resolve().parents[1] / "factory/gate.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)

ROW = "%-7s  %-8s  %6s  %6s  %6s  %11s"


def github(path):
    request = urllib.request.Request(gate.API + path, headers={"Accept": "application/vnd.github+json", "User-Agent": "barograph-factory"})
    try:
        with gate.HTTPS_ONLY.open(request, timeout=30) as answer:
            return json.loads(answer.read())
    except urllib.error.HTTPError as error:
        sys.exit("GitHub answered %d" % error.code)
    except (OSError, ValueError):
        sys.exit("GitHub did not answer")


def pulls(get):
    found, page = [], 1
    while True:
        batch = get("%s/pulls?state=all&sort=created&direction=asc&per_page=%d&page=%d" % (gate.HERE, gate.PAGE, page))
        found += batch
        if len(batch) < gate.PAGE:
            return found
        page += 1


def days(start, end):
    start, end = (datetime.fromisoformat(moment.replace("Z", "+00:00")) for moment in (start, end))
    return (end - start).total_seconds() / 86400


def count(found):
    """{(month, task): what happened}"""
    months = {}

    def row(moment, task):
        return months.setdefault((moment[:7], task), {"opened": 0, "closed": 0, "days": []})

    for task, ours in gate.ours(found).items():
        for pull in ours:
            row(pull["created_at"], task)["opened"] += 1
            if pull["merged_at"]:
                row(pull["merged_at"], task)["days"].append(days(pull["created_at"], pull["merged_at"]))
            elif pull["closed_at"]:
                row(pull["closed_at"], task)["closed"] += 1
    return months


def main(get=github):
    print(ROW % ("month", "task", "opened", "merged", "closed", "median_days"))
    for (month, task), row in sorted(count(pulls(get)).items()):
        median = "%.1f" % statistics.median(row["days"]) if row["days"] else "-"
        print(ROW % (month, task, row["opened"], len(row["days"]), row["closed"], median))


if __name__ == "__main__":
    main()
