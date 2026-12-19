#!/usr/bin/env python3
"""Run one PromQL query against barograph's VictoriaMetrics and print a compact table.

Read-only; uses barograph's vm.netrc so the password never appears on a command line.
Python 3.9+, standard library only.

  python3 -I query.py 'topk(5, sum by (app) (avg_over_time(barograph_process_cpu_percent[1h])))'
  python3 -I query.py 'max_over_time(system_load1[1h])' --range 48h --step 1h
"""
import argparse
import re
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True   # leave no __pycache__ in the skill folder
sys.path.insert(0, str(Path(__file__).resolve().parent))
from health_report import VM, locate  # noqa: E402


def seconds(s):
    m = re.fullmatch(r"(\d+)([smhd])", s)
    if not m:
        raise argparse.ArgumentTypeError("use a duration like 90m, 48h or 7d")
    return int(m.group(1)) * {"s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]


def main():
    p = argparse.ArgumentParser(description="Query barograph's VictoriaMetrics (read-only).")
    p.add_argument("promql")
    p.add_argument("--range", type=seconds, help="look back this far and return a series (e.g. 48h)")
    p.add_argument("--step", type=seconds, default=3600, help="series resolution (default 1h)")
    p.add_argument("--at", help="instant query at this local time, e.g. '2026-12-07 15:00'")
    a = p.parse_args()

    loc = locate()
    vm = VM(loc["port"], loc["var"] / "secrets/vm.netrc")
    labels = lambda m: ", ".join("%s=%s" % kv for kv in m.items() if kv[0] not in ("__name__", "db")) or "(total)"
    try:
        if a.range:
            res = vm._get("/api/v1/query_range", {"query": a.promql, "start": time.time() - a.range,
                                                   "end": time.time(), "step": a.step})
            for s in res:
                print(labels(s["metric"]))
                for t, v in s["values"]:
                    print("  %s  %.4g" % (time.strftime("%a %d %H:%M", time.localtime(float(t))), float(v)))
        else:
            params = {"query": a.promql}
            if a.at:
                params["time"] = time.mktime(time.strptime(a.at, "%Y-%m-%d %H:%M"))
            res = vm._get("/api/v1/query", params)
            for s in sorted(res, key=lambda s: -float(s["value"][1])):
                print("%12.4g  %s" % (float(s["value"][1]), labels(s["metric"])))
        if not res:
            print("(no data)")
    except Exception as e:  # HTTP errors carry the PromQL error message
        body = getattr(e, "read", lambda: b"")().decode(errors="replace")[:300]
        print("query failed: %s %s" % (e, body), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
