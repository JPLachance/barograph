#!/usr/bin/env python3
"""Tests for the skill's health report: the hours that it says were not recorded.

Run: python3 -I scripts/tests/health-report-test.py
"""
import os
import sys
import time
import unittest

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


if __name__ == "__main__":
    unittest.main()
