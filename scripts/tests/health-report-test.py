#!/usr/bin/env python3
"""Tests for the skill's health report: the hours that it says were not recorded, and
what it says that barograph itself costs, and the time between two samples.

Run: python3 -I scripts/tests/health-report-test.py
"""
import os
import re
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True   # leave no __pycache__ in the checkout
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "skills", "barograph-health", "scripts"))
import health_report as hr  # noqa: E402

HOUR = 3600
INTERVAL = 30   # seconds between two samples


class FakeVM:
    """Answers a count per hour as VictoriaMetrics does: an hour without a sample is
    missing, unless the query gives a value for it, and a range can end in the future."""

    def __init__(self, samples):
        self.samples = samples   # when each one was recorded

    def matrix(self, query, start, step):
        values = []
        for t in range(int(start), int(time.time()) + HOUR, HOUR):
            count = sum(t - HOUR < s <= t for s in self.samples)
            if count or "or vector(0)" in query:
                values.append([t, str(count)])
        return [{"metric": {}, "values": values}] if values else []


def report(hours, answers, settings=None, times=()):
    """The report from a VictoriaMetrics that has only these {query: value or rows}, and
    samples at these times."""
    rows = {q: a if isinstance(a, list) else [({}, a)] for q, a in answers.items()}
    vm = mock.Mock(auth="Basic x")
    vm.vector.side_effect = lambda q: rows.get(q, [])
    vm.scalar.side_effect = lambda q: rows[q][0][1] if q in rows else None
    vm.matrix.return_value = []
    vm.times.return_value = list(times)
    nowhere = {"var": Path("/nonexistent"), "logs": Path("/nonexistent"), "settings": settings or {}, "port": "18428"}
    with mock.patch.object(hr, "VM", return_value=vm), mock.patch.object(hr, "locate", return_value=nowhere):
        return hr.build(hours)


class Unrecorded(unittest.TestCase):
    def setUp(self):
        self.now = int(time.time())
        self.hour = self.now // HOUR * HOUR   # when the current clock hour started

    def report(self, *recorded):
        """What the report says after recording in these (start, end) times."""
        samples = [t for start, end in recorded for t in range(int(start), int(end), INTERVAL)]
        return hr.unrecorded(FakeVM(samples), min(samples, default=None), INTERVAL)

    def span(self, start, end):
        return "%s to %s" % tuple(time.strftime("%a %d %H:%M", time.localtime(self.hour + h * HOUR)) for h in (start, end))

    def test_hours_without_any_sample_are_reported(self):
        got = self.report((self.hour - 20 * HOUR, self.hour - 9 * HOUR), (self.hour - 3 * HOUR, self.now))
        self.assertEqual(got, [self.span(-9, -3)])

    def test_an_hour_with_few_samples_joins_its_neighbours(self):
        wake = self.hour - 6 * HOUR   # ten minutes awake in the middle of the night
        got = self.report((self.hour - 20 * HOUR, self.hour - 9 * HOUR), (wake, wake + 600), (self.hour - 3 * HOUR, self.now))
        self.assertEqual(got, [self.span(-9, -3)])

    def test_two_gaps_stay_apart(self):
        got = self.report((self.hour - 20 * HOUR, self.hour - 15 * HOUR), (self.hour - 13 * HOUR, self.hour - 9 * HOUR),
                          (self.hour - 8 * HOUR, self.now))
        self.assertEqual(got, [self.span(-15, -13), self.span(-9, -8)])

    def test_time_before_the_first_sample_and_the_current_hour_are_no_gap(self):
        self.assertEqual(self.report((self.hour - 5 * HOUR + 2400, self.now)), [])
        self.assertEqual(self.report((self.now - 60, self.now)), [])
        self.assertEqual(self.report(), [])


class OwnCost(unittest.TestCase):
    def test_every_program_of_barograph_counts_and_no_other(self):
        for app in ("barograph", "barograph-usage", "barograph-exporter", "victoria-metrics", "grafana", "telegraf"):
            self.assertTrue(re.fullmatch(hr.BAROGRAPH_APPS, app), app)
        self.assertFalse(re.fullmatch(hr.BAROGRAPH_APPS, "barograph-something-else"))

    def test_memory_is_averaged_over_the_whole_period(self):
        # Grafana used 400 MB in a quarter of 1,000 samples: 100 MB on average, not 400.
        total = 'sum by (app) (sum_over_time(barograph_process_footprint_bytes{app=~"%s"}[24h]))' % hr.BAROGRAPH_APPS
        samples = "scalar(count_over_time(barograph_memory_available_percent[24h]))"
        cost = report(24, {"count(barograph_exporter_info)": 1.0,
                           "%s / %s" % (total, samples): [({"app": "grafana"}, 250 * 400e6 / 1000)]})["barograph_cost"]
        self.assertEqual(cost["memory_mb_avg_by_app"], [{"name": "grafana", "value": 100.0}])


class SamplingInterval(unittest.TestCase):
    def coverage(self, times, busiest_hour, setting="99"):
        """`busiest_hour` is the most samples that a full clock hour has."""
        metric = "barograph_memory_available_percent"
        answers = {"count(barograph_exporter_info)": 1.0, "count_over_time(%s[24h])" % metric: float(len(times))}
        if busiest_hour:
            answers["max_over_time(count_over_time(%s[1h])[24h:1h])" % metric] = float(busiest_hour)
        got = report(24, answers, {"BAROGRAPH_INTERVAL": setting} if setting else {}, times)["coverage"]
        return got["sampling_interval_s"], got["recorded_hours"]

    def test_the_first_hour_is_not_counted_as_a_full_one(self):
        # Ten minutes after the installation. An hour ended 20 seconds after the first sample.
        self.assertEqual(self.coverage(range(0, 601, 10), 3), (10, 0.2))

    def test_short_wakes_and_a_restart_do_not_change_it(self):
        wakes = [wake + t for wake in range(0, 20 * HOUR, 480) for t in range(0, 61, 10)]
        self.assertEqual(self.coverage(sorted(wakes + [13]), 56), (10, 2.9))

    def test_a_longer_interval_since_yesterday_does_not_change_the_busiest_hour(self):
        self.assertEqual(self.coverage(range(0, 10 * HOUR, 30), 360)[0], 10)

    def test_the_setting_counts_before_two_samples(self):
        self.assertEqual(self.coverage([0], 1, "30")[0], 30)
        self.assertEqual(self.coverage([0], None, None)[0], 10)


if __name__ == "__main__":
    unittest.main()
