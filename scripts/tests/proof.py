#!/usr/bin/env python3
"""Proves that the tests of a change notice what it corrects: they must fail on the old code.

It runs each Python test that the change touches in two copies of the repository: one with the new code, where the test
must pass, and one with the old code. If no test fails there, they prove nothing. For the factory's "bugs" task that is
an error. For another change it is only information: a cleanup must pass on both.

Standard library and Git only.
Usage: python3 -I scripts/tests/proof.py BASE    (BASE: the commit before the change)
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

MUST_PROVE = "factory/bugs-"   # the gate's name for a branch of this task
TESTS = ("scripts/tests/", "exporter/Tests/")
SECONDS = 300


def git(root, *arguments):
    return subprocess.run(("git", "-C", str(root)) + arguments, capture_output=True, check=True).stdout


def changed(root, base):
    return git(root, "diff", "--name-only", "--no-renames", "-z", base, "HEAD").decode().split("\0")[:-1]


def copy(root, folder, commit):
    git(folder, "clone", "-q", "--no-hardlinks", str(root), ".")
    git(folder, "checkout", "-q", "--detach", commit)


def put_the_new_tests_in(folder, new, paths):
    tests = [path for path in paths if path.startswith(TESTS)]
    after = set(git(folder, "ls-tree", "-r", "-z", "--name-only", new).decode().split("\0"))
    for path in tests:
        git(folder, "--literal-pathspecs", "rm", "-rq", "--ignore-unmatch", "--", path)
    for path in tests:
        if path in after:
            git(folder, "--literal-pathspecs", "checkout", new, "--", path)


def fails(folder, test):
    try:
        return subprocess.run([sys.executable, "-I", test], cwd=folder, capture_output=True, timeout=SECONDS).returncode != 0
    except subprocess.TimeoutExpired:
        return True


def prove(root, base, branch):
    """(what to say, True if the change may continue)"""
    paths = changed(root, base)
    tests = [path for path in paths if path.startswith("scripts/tests/") and path.endswith("-test.py") and Path(root, path).exists()]
    if not any(path.endswith(".py") and not path.startswith(TESTS) for path in paths):
        return ["proof: no Python code changed, so there is nothing to prove here"], True
    old, new = git(root, "rev-parse", base, "HEAD").decode().split()
    said, proven = [], False
    # Two copies: what Python keeps from the new code (__pycache__) must not reach the old code.
    with tempfile.TemporaryDirectory() as new_code, tempfile.TemporaryDirectory() as old_code:
        copy(root, new_code, new)
        copy(root, old_code, old)
        put_the_new_tests_in(old_code, new, paths)
        for test in tests:
            if fails(new_code, test):
                said.append("proof: %s fails on the new code too, so it proves nothing" % test)
                continue
            noticed = fails(old_code, test)
            proven = proven or noticed
            said.append("proof: %s %s on the old code" % (test, "fails" if noticed else "passes"))
    if proven:
        return said + ["proof: the tests notice this change"], True
    said.append("proof: no test notices this change")
    return said, not branch.startswith(MUST_PROVE)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__[__doc__.index("Usage"):].strip())
    said, well = prove(Path(__file__).resolve().parents[2], sys.argv[1], os.environ.get("GITHUB_HEAD_REF", ""))
    print("\n".join(said))
    sys.exit(0 if well else "A bug fix needs a test that fails without it.")


if __name__ == "__main__":
    main()
