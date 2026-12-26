# Query the data

The dashboards answer the usual questions. For your own questions, write a query in *PromQL*,
the query language of Prometheus. barograph's database, VictoriaMetrics, uses the same language
with [some additions](https://docs.victoriametrics.com/victoriametrics/metricsql/).

## Run a query

1. Run `barograph`.
2. In Grafana's menu, open *Explore*.
3. Select *Code*, paste a query and run it.

## Start from an example

```promql
# Which apps used the most CPU over the last 24 hours? In hours of one core.
# 10 is the interval in seconds. Use your BAROGRAPH_INTERVAL. If you changed it in these
# 24 hours, the result is wrong.
topk(10, sum by (app) (sum_over_time(barograph_process_cpu_percent[24h])) * 10 / 100 / 3600)

# Which processes write to disk now?
topk(5, sum by (process) (barograph_process_disk_write_bytes_per_second))

# When was memory short? 1 is a warning, 2 is critical.
barograph_memory_pressure > 0

# Which processes wake the CPU the most?
topk(5, sum by (process) (barograph_process_wakeups_per_second))
```

*No data* can be a good answer: memory was never short.

[Metrics](../reference/metrics.md) lists every name that you can use. The [query reference of
the health skill](../../skills/barograph-health/references/queries.md) has more examples and the
common mistakes.

## Query from Terminal

```bash
python3 -I ~/barograph/skills/barograph-health/scripts/query.py 'max_over_time(barograph_memory_pressure[1h])' --range 24h --step 1h
```

This shows the highest memory pressure in each hour.

The script reads the database's password from its file, so the password never shows on screen.
