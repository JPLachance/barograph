#!/usr/bin/env python3
"""Proves that the tests of a change notice what it corrects: they must fail on the old code.

It runs each Python test that the change touches in two copies of the repository: one with the new code, where the test
must pass, and one with the old code. If no test fails there, they prove nothing. For the factory's "bugs" task that is
an error. For another change it is only information: a cleanup must pass on both.

Then it makes mistakes on purpose in the lines that the change adds, one at a time: "-" becomes "+", "<" becomes ">=",
also inside a query of VictoriaMetrics. A test with a stand-in that does not read the query passes with a wrong query too.
For the factory's "bugs" and "build" tasks, an operator that no test notices is an error, and so is one that there was no time to try. A number is only information.

Standard library and Git only.
Usage: python3 -I scripts/tests/proof.py BASE    (BASE: the commit before the change)
"""
import io
import keyword
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import tokenize
from pathlib import Path

MUST_PROVE = "factory/bugs-"   # the gate's name for a branch of this task
MUST_NOTICE = (MUST_PROVE, "factory/build-")
TESTS = ("scripts/tests/", "exporter/Tests/")
SECONDS = 300
MISTAKE_SECONDS = 240   # for all the mistakes together: CI's job has 10 minutes
SWAP = {"+": "-", "-": "+", "*": "/", "/": "*", "<": ">=", ">=": "<", ">": "<=", "<=": ">", "==": "!=", "!=": "==", "and": "or", "or": "and",
        "+=": "-=", "-=": "+=", "*=": "/=", "/=": "*="}
QUERY = re.compile(r"_over_time\(|\b(?:rate|increase)\(|\bby \(|\bbarograph_[a-z]")
WORD = r"\b(?!(?:and|or|unless|by|without|on|ignoring|offset|bool|group_left|group_right)\b)[a-z_]+\b"
PROSE = re.compile(WORD + " " + WORD)   # two words that no query has side by side
IN_BRACES = re.compile(r"\{[^{}]*\}")   # labels, or a value of an f-string
IN_QUERY = re.compile(r"[=!<>]=(?!~)|[+*/<>]|(?<![a-z])-|-(?![a-z])|\b(?:and|or)\b|(?<![\w.%])\d+(?:\.\d+)?(?:e-?\d+)?")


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


def fails(folder, test, seconds=SECONDS, home=None):
    environment = dict(os.environ, HOME=str(home)) if home else None
    # In its own group: what the test started must stop with it.
    run = subprocess.Popen([sys.executable, "-I", "-B", test], cwd=folder, env=environment, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        return run.wait(seconds) != 0
    except subprocess.TimeoutExpired:
        return True
    finally:
        try:
            os.killpg(run.pid, signal.SIGKILL)
        except OSError:   # nothing is left. macOS says "not permitted" for a group that has only ended programs.
            pass
        run.wait()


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


def added_lines(root, base, path):
    found = set()
    for start, count in re.findall(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@", git(root, "diff", "-U0", "--no-renames", base, "HEAD", "--", path).decode("utf-8", "replace"), re.M):
        found.update(range(int(start), int(start) + int(count or 1)))
    return found


def places(text):
    """(offset, old, new) of each operator and number in the code and in its queries, not in other text."""
    starts = [0]
    for line in text.split("\n"):
        starts.append(starts[-1] + len(line) + 1)
    names = tokenize.tok_name
    before, first, strings, depth = None, "", [], 0   # strings: the pieces that Python joins to one text. depth: in an f-string
    for token in tokenize.generate_tokens(io.StringIO(text).readline):
        kind, at = names[token.type], starts[token.start[0] - 1] + token.start[1]
        if kind in ("COMMENT", "NL"):
            continue
        if kind in ("STRING", "FSTRING_START", "FSTRING_MIDDLE", "FSTRING_END"):
            if not strings:
                first = names[before.type] if before else "NEWLINE"
            strings.append((at, token.string if kind in ("STRING", "FSTRING_MIDDLE") else ""))
            depth += (kind == "FSTRING_START") - (kind == "FSTRING_END")
        elif strings and not depth:
            if kind != "NEWLINE" or first not in ("NEWLINE", "INDENT", "DEDENT"):   # if not, it is a docstring
                yield from places_in_query(strings)
            strings = []
        if kind == "NUMBER":
            yield at, token.string, "1" + token.string
        elif token.string in SWAP and kind in ("OP", "NAME") and ends_a_value(before, names):
            yield at, token.string, SWAP[token.string]
        before = token


def places_in_query(strings):
    hidden = [IN_BRACES.sub(lambda found: "_" * len(found[0]), string) for _, string in strings]
    # Without the quotes, as Python joins them.
    joined = "".join(re.sub(r"^[a-zA-Z]*[\"']+|[\"']+$", "", string) for string in hidden)
    if QUERY.search("".join(string for _, string in strings)) and not PROSE.search(joined):
        for (at, _), string in zip(strings, hidden):
            for found in IN_QUERY.finditer(string):
                yield at + found.start(), found[0], SWAP.get(found[0], "1" + found[0])


def ends_a_value(token, names):
    """If not, the "-" or "*" after it has only one side, as in -1 or *names."""
    if token is None:
        return False
    if names[token.type] == "NAME":
        return not keyword.iskeyword(token.string) or token.string in ("None", "True", "False")
    return names[token.type] in ("NUMBER", "STRING", "FSTRING_END") or token.string in (")", "]", "}")


def mistakes(text, lines):
    """(line, old, new, the text with this mistake), the operators first."""
    found = []
    for at, old, new in places(text):
        line = text.count("\n", 0, at) + 1
        wrong = text[:at] + new + text[at + len(old):]
        if line in lines:
            try:
                compile(wrong, "x", "exec")
            except (SyntaxError, ValueError):
                continue
            found.append((line, old, new, wrong))
    return sorted(found, key=lambda mistake: mistake[1] not in SWAP)


def notice(root, base, branch):
    """(what to say, True if the change may continue)"""
    said, well, end = [], True, time.monotonic() + MISTAKE_SECONDS
    touched = changed(root, base)
    paths = [path for path in touched if path.endswith(".py") and not path.endswith("-test.py") and Path(root, path).exists()]
    # An empty home folder: a wrong program must not reach the files of the person who runs this.
    with tempfile.TemporaryDirectory() as folder, tempfile.TemporaryDirectory() as home:
        copy(root, folder, git(root, "rev-parse", "HEAD").decode().strip())

        def noticed(file, text, test, seconds=SECONDS):
            """If the test fails with this text in the file. None: there was no time to know."""
            right = file.read_bytes()
            file.write_text(text, encoding="utf-8")
            # Python takes its copy for the same file if the size and the second are the same.
            shutil.rmtree(file.parent / "__pycache__", ignore_errors=True)
            try:
                failed = fails(folder, test, max(0, min(seconds, end - time.monotonic())), home)
                return None if time.monotonic() >= end else failed
            finally:
                file.write_bytes(right)
                shutil.rmtree(file.parent / "__pycache__", ignore_errors=True)

        for path in paths:
            file = Path(folder, path)
            text = file.read_text(encoding="utf-8")
            wrong = mistakes(text, added_lines(root, base, path))
            if not wrong:
                continue
            tests, broken = [], False
            candidates = [test.relative_to(folder).as_posix() for test in Path(folder, "scripts/tests").glob("*-test.py")
                          if re.search(r"\b%s\b" % re.escape(file.stem), test.read_text(encoding="utf-8"))]
            for test in sorted(candidates, key=lambda test: (test not in touched, test)):
                # A name can be only data. A test that uses the file fails when the file only stops.
                if noticed(file, "raise SystemExit('broken on purpose')\n", test) is False:
                    continue
                began = time.monotonic()
                if noticed(file, text, test) is False:
                    tests.append((test, 10 + 3 * (time.monotonic() - began)))
                else:
                    broken = True
                    said.append("proof: %s fails, or has no time, before a mistake is made in %s" % (test, path))
            if not tests and not broken:
                said.append("proof: no Python test uses %s, so nothing notices a mistake in it" % path)
                continue
            seen = operators = late = 0
            for line, old, new, mistake in wrong:
                results = []
                for test, seconds in tests:
                    results.append(noticed(file, mistake, test, seconds))
                    if results[-1] is not False:
                        break
                if True in results:
                    seen += 1
                    continue
                operators += old in SWAP
                if None in results or not results:
                    late += 1
                else:
                    said.append("proof: no test notices %s in place of %s: %s:%d%s" % (new, old, path, line, "" if old in SWAP else " (a number)"))
            if late:
                said.append("proof: could not try %d of the %d mistakes in %s" % (late, len(wrong), path))
            said.append("proof: the tests notice %d mistakes made on purpose in %s" % (seen, path))
            well = well and not operators
    return said, well or not branch.startswith(MUST_NOTICE)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__[__doc__.index("Usage"):].strip())
    where = (Path(__file__).resolve().parents[2], sys.argv[1], os.environ.get("GITHUB_HEAD_REF", ""))
    said, proven = prove(*where)
    print("\n".join(said), flush=True)
    said, noticed = notice(*where)
    print("\n".join(said))
    sys.exit("A bug fix needs a test that fails without it." if not proven else
             "A test must fail for each wrong operator above. A stand-in must calculate from the query, or refuse it." if not noticed else 0)


if __name__ == "__main__":
    main()
