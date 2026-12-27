#!/usr/bin/env python3
"""Prints the open issues or pull requests that the maintainer wrote, for an AI that runs without a person.

Anybody can write an issue, a comment or a pull request, and hide instructions for an AI in it. What
others wrote is not printed at all, not even a title: only its number, so that the maintainer can look.

Standard library only; reads GitHub with `gh api`, writes nothing.
Usage: python3 -I scripts/tests/owner_text.py issues|pulls
"""
import json
import subprocess
import sys

OWNER, REPOSITORY = "JPLachance", "JPLachance/barograph"
PAGE = 100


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


def select(kind, get):
    """(what the maintainer wrote, the numbers of the others)."""
    ours, others = [], []
    for item in pages("%s?state=open" % kind, get):
        if kind == "issues" and "pull_request" in item:   # GitHub lists pull requests as issues too
            continue
        if not by_owner(item) or (kind == "pulls" and not from_this_repository(item)):
            others.append(item["number"])
            continue
        comments = pages("issues/%d/comments" % item["number"], get)
        ours.append({"number": item["number"], "title": item["title"], "body": item["body"] or "",
                     "labels": [label["name"] for label in item.get("labels", [])],
                     "branch": item["head"]["ref"] if kind == "pulls" else None,
                     "comments": [c["body"] for c in comments if by_owner(c)],
                     "hidden_comments": sum(not by_owner(c) for c in comments)})
    return ours, others


def github(path):
    answer = subprocess.run(["gh", "api", "repos/%s/%s" % (REPOSITORY, path)], capture_output=True, text=True, check=False)
    if answer.returncode:
        sys.exit("GitHub did not answer for %s" % path)
    return json.loads(answer.stdout)


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("issues", "pulls"):
        sys.exit(__doc__.strip().splitlines()[-1])
    ours, others = select(sys.argv[1], github)
    print(json.dumps({"by_the_maintainer": ours, "numbers_by_others": others}, indent=2, ensure_ascii=True))


if __name__ == "__main__":
    main()
