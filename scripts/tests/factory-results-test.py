#!/usr/bin/env python3
"""Tests the count of what the factory delivers, with made-up answers from GitHub.

Usage: python3 -I scripts/tests/factory-results-test.py
"""
import contextlib
import importlib.util
import io
import unittest
import unittest.mock
import urllib.error
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("results", ROOT / "scripts/tests/factory-results.py")
results = importlib.util.module_from_spec(spec)
with unittest.mock.patch("urllib.request.OpenerDirector.open", side_effect=AssertionError("asked GitHub")):
    spec.loader.exec_module(results)   # a test never counts real pull requests


def pull(task, created, merged=None, closed=None, user="Bot", repository="JPLachance/barograph", branch=None):
    return {"title": "SECRET-TITLE", "body": "SECRET-TEXT", "user": {"type": user, "login": "SECRET-LOGIN"},
            "head": {"ref": branch or "factory/%s-0123456789ab" % task, "repo": {"full_name": repository}},
            "created_at": created, "merged_at": merged, "closed_at": merged or closed}


def github(pulls):
    """Answers page by page, as GitHub does, and refuses any other question."""
    def get(path):
        start = "/repos/JPLachance/barograph/pulls?state=all&sort=created&direction=asc&per_page=100&page="
        if not path.startswith(start):
            raise AssertionError(path)
        page = int(path[len(start):])
        return pulls[(page - 1) * 100:page * 100]
    return get


def printed(pulls):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        results.main(github(pulls))
    return [line.split() for line in out.getvalue().splitlines()]


HEADER = ["month", "task", "opened", "merged", "closed", "median_days"]


class Results(unittest.TestCase):
    def test_each_month_and_task(self):
        self.assertEqual(printed([
            pull("bugs", "2026-11-30T00:00:00Z", merged="2026-12-02T00:00:00Z"),
            pull("bugs", "2026-12-01T00:00:00Z", merged="2026-12-02T00:00:00Z"),
            pull("bugs", "2026-12-03T00:00:00Z", merged="2026-12-08T00:00:00Z"),
            pull("bugs", "2026-12-04T00:00:00Z", closed="2027-01-01T00:00:00Z"),
            pull("docs", "2026-12-05T00:00:00Z"),
            pull("docs", "2026-12-06T00:00:00Z", merged="2026-12-06T12:00:00Z"),
        ]), [HEADER,
             ["2026-11", "bugs", "1", "0", "0", "-"],
             ["2026-12", "bugs", "3", "3", "0", "2.0"],   # 2, 1 and 5 days
             ["2026-12", "docs", "2", "1", "0", "0.5"],
             ["2027-01", "bugs", "0", "0", "1", "-"]])

    def test_the_median_of_two_is_between_them(self):
        self.assertEqual(printed([
            pull("build", "2026-12-01T00:00:00Z", merged="2026-12-02T00:00:00Z"),
            pull("build", "2026-12-01T00:00:00Z", merged="2026-12-05T00:00:00Z"),
        ])[1], ["2026-12", "build", "2", "2", "0", "2.5"])

    def test_only_the_factory_counts(self):
        day = "2026-12-01T00:00:00Z"
        gone = pull("bugs", day)
        gone["head"]["repo"] = None   # a fork that was deleted
        self.assertEqual(printed([
            pull("bugs", day, merged=day, repository="stranger/barograph"),   # a stranger's factory/bugs-... branch
            pull("bugs", day, user="User"),
            pull("bugs", day, branch="claude/bugs-0123456789ab"),
            pull("unknown", day),
            gone,
        ]), [HEADER])

    def test_every_page_is_read(self):
        day = "2026-12-01T00:00:00Z"
        self.assertEqual(printed([pull("docs", day)] * 201)[1][2], "201")

    def test_nothing_from_github_is_printed(self):
        out = printed([pull("bugs", "2026-12-01T00:00:00Z", merged="2026-12-02T00:00:00Z")])
        self.assertNotIn("SECRET", str(out))


class Reading(unittest.TestCase):
    def test_asks_github_without_a_key(self):
        with unittest.mock.patch.object(results.gate.HTTPS_ONLY, "open", return_value=io.BytesIO(b"[1]")) as asked:
            self.assertEqual(results.github("/repos/x"), [1])
        request = asked.call_args[0][0]
        self.assertEqual(request.full_url, "https://api.github.com/repos/x")
        self.assertIsNone(request.get_header("Authorization"))
        self.assertEqual(asked.call_args[1]["timeout"], 30)

    def test_a_refusal_ends_with_one_sentence(self):
        for error, said in ((urllib.error.HTTPError("u", 403, "SECRET", {}, None), "GitHub answered 403"),
                            (OSError("SECRET"), "GitHub did not answer")):
            with unittest.mock.patch.object(results.gate.HTTPS_ONLY, "open", side_effect=error):
                with self.assertRaises(SystemExit) as end:
                    results.github("/repos/x")
            self.assertEqual(end.exception.code, said)


if __name__ == "__main__":
    unittest.main()
