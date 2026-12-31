#!/usr/bin/env python3
"""Tests for the skill's health report: the hours that it says were not recorded, and
what it says that barograph itself costs, which apps' memory grew, and the time between two samples.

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


class MemoryVM:
    """Calculates the growth query from what the query says, over the samples of each process, one per minute.
    It knows two forms: an average of each process that is then summed, and an average of the app's total. It
    refuses any other one, so a mistake in the query cannot pass."""

    FOOTPRINT = "barograph_process_footprint_bytes"
    EACH_PROCESS = r"\(sum by \(app\) \(avg_over_time\(%s\[(\d+)h\]\)\) - sum by \(app\) \(avg_over_time\(%s\[(\d+)h\] offset (\d+)h\)\)\) > (\S+)"
    TOTAL = (r"\(avg_over_time\(\(sum by \(app\) \(%s\)\)\[(\d+)h:1m\]\) - "
             r"avg_over_time\(\(sum by \(app\) \(%s\)\)\[(\d+)h:1m\] offset (\d+)h\)\) > (\S+)")

    def __init__(self, processes):
        self.processes = processes   # one {minute before now: bytes} for each process of the app

    def vector(self, query):
        for form, average in ((self.EACH_PROCESS, self.each_process), (self.TOTAL, self.total)):
            found = re.fullmatch(form % (self.FOOTPRINT, self.FOOTPRINT), query)
            if found:
                last, first, offset = (int(hours) * 60 for hours in found.groups()[:3])
                growth = average(range(last)) - average(range(offset, offset + first))
                return [({"app": "app"}, growth)] if growth > float(found[4]) else []
        raise AssertionError("a query that this test does not know: " + query)

    def each_process(self, minutes):
        alive = [[p[m] for m in minutes if m in p] for p in self.processes]
        return sum(sum(v) / len(v) for v in alive if v)

    def total(self, minutes):
        totals = [sum(p.get(m, 0) for p in self.processes) for m in minutes if any(m in p for p in self.processes)]
        return sum(totals) / len(totals)


class MemoryGrowth(unittest.TestCase):
    def growth(self, *processes):
        """What the report says, in GB, after 24 hours of these processes."""
        recorded, asked = {"count(barograph_exporter_info)": 1.0}, []
        with mock.patch.object(hr, "top", side_effect=lambda vm, q, *a, **k: asked.append(q) or []):
            report(24, recorded)
        query, = [q for q in asked if MemoryVM.FOOTPRINT in q and "offset" in q]
        return report(24, {**recorded, query: MemoryVM(processes).vector(query)})["processes"]["memory_growth_gb"]

    def grows_by(self, size):
        """300 MB in the first 2 hours, then 300 MB and `size` in the last 2. The 2 GB between and before them must not count."""
        return self.growth({m: 300e6 + size if m < 120 else 300e6 if 22 * 60 <= m < 24 * 60 else 2e9 for m in range(48 * 60)})

    def test_short_processes_with_a_flat_total_are_no_growth(self):
        # 300 MB all day: one process at first, then a new one each minute in the last 2 hours.
        first = {m: 300e6 for m in range(120, 24 * 60)}
        self.assertEqual(self.growth(first, *({m: 300e6} for m in range(120))), [])

    def test_an_app_that_grows_is_still_reported(self):
        self.assertEqual(self.grows_by(500e6), [{"name": "app", "value": 0.5}])

    def test_only_a_growth_of_more_than_200_mb_is_reported(self):
        self.assertEqual(self.grows_by(200e6), [])
        self.assertEqual(self.grows_by(201e6), [{"name": "app", "value": 0.201}])


class FanVM:
    """Answers with the highest sample of each step, and with the samples of one step, as VictoriaMetrics does."""

    def __init__(self, *samples):
        self.recorded = samples   # (time, speed)

    def step(self, end, seconds):
        return [(t, v) for t, v in self.recorded if end - seconds < t <= end]

    def matrix(self, query, start, step, end=None):
        """Rounds the start down to a step, and keeps the number of steps: the last ones can be missing."""
        seconds = int(step[:-1]) * 60
        first, steps = int(start) // seconds * seconds, int(((end or time.time()) - start) // seconds)
        ends = range(first, first + steps * seconds + 1, seconds)
        return [{"metric": {}, "values": [[end, str(max(v for _, v in self.step(end, seconds)))]
                                          for end in ends if self.step(end, seconds)]}]

    def samples(self, selector, at):
        return self.step(at, int(re.search(r"\[(\d+)m\]", selector).group(1)) * 60)


class Fans(unittest.TestCase):
    def thermal(self, **answers):
        named = {"count": "max(max_over_time(barograph_fan_count[24h]))", "fastest": "max(max_over_time(barograph_fan_speed_rpm[24h]))"}
        rows = {named[name]: value for name, value in answers.items()}
        return report(24, {"count(barograph_exporter_info)": 1.0, **rows})["thermal"]

    def test_the_fastest_speed_has_a_time(self):
        at = 1_800_000_000
        with mock.patch.object(hr, "first_time", return_value=at) as asked:
            got = self.thermal(count=2.0, fastest=5200.0)
        self.assertEqual(asked.call_args.args[1:], ("barograph_fan_speed_rpm", 5200.0, 24, "1m"))
        self.assertEqual((got["fans"], got["fan_rpm_max"]), (2.0, 5200.0))
        self.assertEqual(got["fan_fastest_at"], time.strftime("%a %d %H:%M", time.localtime(at)))

    def first_time(self, *samples, value=5300.0, hours=168):
        return hr.first_time(FanVM(*samples), "barograph_fan_speed_rpm", value, hours, "6m")

    def test_the_time_is_the_start_of_the_loud_period(self):
        loud = int(time.time()) - 50 * HOUR
        self.assertEqual(self.first_time((loud - 60, 1500.0), *((loud + 10 * i, 5300.0) for i in range(360))), loud)

    def test_a_short_peak_between_two_steps_is_found(self):
        peak = (int(time.time()) - 120 * HOUR) // 360 * 360 + 90
        later = peak + 96 * HOUR
        self.assertEqual(self.first_time((peak, 5300.0), (peak + 60, 0.0), *((later + 10 * i, 4000.0) for i in range(360))), peak)

    def test_a_peak_of_now_is_found(self):
        now = int(time.time())
        for hours, step in ((24, "1m"), (168, "6m"), (720, "28m")):
            with self.subTest(hours=hours):
                self.assertEqual(hr.first_time(FanVM((now - 600, 1500.0), (now, 5300.0)), "barograph_fan_speed_rpm", 5300.0, hours, step), now)

    def test_a_peak_before_the_period_does_not_count(self):
        start = int(time.time()) - 24 * HOUR
        self.assertEqual(self.first_time((start - 20, 5300.0), (start + 20, 5300.0), hours=24), start + 20)
        self.assertIsNone(self.first_time())

    def test_no_fan_and_no_reading_are_not_the_same(self):
        self.assertEqual(self.thermal(count=0.0)["fans"], 0.0)
        self.assertNotIn("fan_rpm_max", self.thermal(count=0.0))
        self.assertNotIn("fans", self.thermal())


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
