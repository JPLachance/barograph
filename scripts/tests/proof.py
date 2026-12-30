#!/usr/bin/env python3
"""Proves that the tests of a change notice what it corrects: they must fail on the old code.

In a copy of the repository, it runs each Python test that the change touches: first with the new code, where the test
must pass, then with the old code. If no test fails there, they prove nothing. For the factory's "bugs" task that is an error. For another
change it is only information: a cleanup must pass on both.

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


def put_the_old_code_back(root, base, paths, folder):
    before = set(git(root, "ls-tree", "-r", "-z", "--name-only", base).decode().split("\0"))
    for path in paths:
        if path.startswith(TESTS):
            continue
        file = Path(folder, path)
        if path in before:
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(git(root, "show", "%s:%s" % (base, path)))
        else:
            file.unlink()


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
    said, proven = [], False
    with tempfile.TemporaryDirectory() as folder:
        git(folder, "clone", "-q", "--no-hardlinks", str(root), ".")
        broken = [test for test in tests if fails(folder, test)]
        put_the_old_code_back(root, base, paths, folder)
        for test in tests:
            if test in broken:
                said.append("proof: %s fails on the new code too, so it proves nothing" % test)
                continue
            noticed = fails(folder, test)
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
