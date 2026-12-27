#!/usr/bin/env python3
"""Prints the issues or pull requests that the maintainer wrote, for an AI that runs without a person.

Anybody can write an issue, a comment or a pull request, and hide instructions for an AI in it. What
others wrote is not printed at all, not even a title: only its number, so that the maintainer can look.

Standard library only; reads GitHub with `gh api`, writes nothing.
Usage: python3 -I scripts/tests/owner_text.py issues|pulls|closed
  issues and pulls: the open ones. closed: the pull requests of the last month, merged or not.
"""
import json
import subprocess
import sys
from datetime import datetime, timedelta, timezone

OWNER, REPOSITORY = "JPLachance", "JPLachance/barograph"
PAGE = 100
CLOSED_DAYS = 31
LISTS = {"issues": "issues?state=open", "pulls": "pulls?state=open", "closed": "pulls?state=closed"}
DISCUSSION = ("issues/%d/comments",)
REVIEW = DISCUSSION + ("pulls/%d/comments", "pulls/%d/reviews")


def by_owner(item):
    """The account decides. A name, an email or a line in the text is something that anybody can write."""
    return (item.get("user") or {}).get("login") == OWNER


def from_this_repository(pull):
    return ((pull["head"].get("repo") or {}).get("full_name")) == REPOSITORY


def pages(path, get):
    found, page = [], 1
    while True:
        batch = get("%s%sper_page=%d&page=%d" % (path, "&" if "?" in path else "?", PAGE, page))
        found += batch
        if len(batch) < PAGE:
            return found
        page += 1


def select(kind, get, closed_since=""):
    """(what the maintainer wrote, the numbers of the others)."""
    ours, others = [], []
    for item in pages(LISTS[kind], get):
        if kind == "issues" and "pull_request" in item:   # GitHub lists pull requests as issues too
            continue
        if kind == "closed" and item["closed_at"] < closed_since:
            continue
        if not by_owner(item) or (kind != "issues" and not from_this_repository(item)):
            others.append(item["number"])
            continue
        comments = [c for path in (DISCUSSION if kind == "issues" else REVIEW) for c in pages(path % item["number"], get)]
        ours.append({"number": item["number"], "title": item["title"], "body": item["body"] or "",
                     "labels": [label["name"] for label in item.get("labels", [])],
                     "branch": None if kind == "issues" else item["head"]["ref"],
                     "merged": bool(item.get("merged_at")),
                     "comments": [c["body"] for c in comments if by_owner(c)],
                     "hidden_comments": sum(not by_owner(c) for c in comments)})
    return ours, others


def github(path):
    answer = subprocess.run(["gh", "api", "repos/%s/%s" % (REPOSITORY, path)], capture_output=True, text=True, check=False)
    if answer.returncode:
        sys.exit("GitHub did not answer for %s" % path)
    return json.loads(answer.stdout)


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in LISTS:
        sys.exit(__doc__[__doc__.index("Usage"):].strip())
    since = datetime.now(timezone.utc) - timedelta(days=CLOSED_DAYS)
    ours, others = select(sys.argv[1], github, since.strftime("%Y-%m-%dT%H:%M:%SZ"))
    print(json.dumps({"by_the_maintainer": ours, "numbers_by_others": others}, indent=2, ensure_ascii=True))


if __name__ == "__main__":
    main()
