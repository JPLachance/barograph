#!/usr/bin/env python3
"""Proves that the tests of a change notice what it corrects: they must fail on the old code.

It runs each Python test that the change touches in two copies of the repository: one with the new code, where the test
must pass, and one with the old code. If no test fails there, they prove nothing. For the factory's "bugs" task that is
an error. For another change it is only information: a cleanup must pass on both.

Then it makes mistakes on purpose in the lines that the change adds, one at a time: "-" becomes "+", "<" becomes ">=",
also inside a query of VictoriaMetrics. A test with a stand-in that does not read the query passes with a wrong query too.
For the factory's "bugs" and "build" tasks, an operator that no test notices is an error, and so is one that there was no time to try. A number is only information.

Standard library and Git only. Python 3.12 or newer also tries the operators in an f-string. An older one names the lines.
Usage: python3 -I scripts/tests/proof.py BASE    (BASE: the commit before the change)
"""
import io
import keyword
import os
import re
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
        "in": "not in", "not in": "in",
        "+=": "-=", "-=": "+=", "*=": "/=", "/=": "*=", "//": "*", "%": "*", "**": "*", "//=": "*=", "%=": "*=", "**=": "*="}
QUERY = re.compile(r"_over_time\(|\b(?:rate|increase)\(|\bby \(|\bbarograph_[a-z]")
WORD = r"\b(?!(?:and|or|unless|default|if|ifnot|by|without|on|ignoring|offset|bool|group_left|group_right)\b)[a-z_]+\b"
PROSE = re.compile(WORD + " " + WORD)   # two words that no query has side by side
IN_BRACES = re.compile(r"\{[^{}]*\}")   # labels, or a value of an f-string
IN_QUERY = re.compile(r"[=!<>]=(?!~)|[+*/%<>]|(?<![a-z])-|-(?![a-z])|\b(?:and|or)\b|(?<![\w.%])\d+(?:\.\d+)?(?:[eE][+-]?\d+)?")
PERCENT_FORMAT = re.compile(r"%(?:%|(?:\([^)]*\))?[#0 +\-]*(?:\d+|\*)?(?:\.(?:\d+|\*))?[hlL]?[diouxXeEfFgGcrsa])")
F_STRING = re.compile(r"[rR]?[fF][rR]?[\"']")
OPERATOR = re.compile(r"[-+*/%<>]|[=!]=|\b(?:and|or|in)\b")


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
    tests = [path for path in paths if is_test(path) and Path(root, path).is_file()]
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
    not_at = None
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
                yield from places_in_query(strings, token.string == "%")
            strings = []
        if kind == "NUMBER":
            prefix = 2 if token.string[:2].lower() in ("0x", "0b", "0o") else 0
            yield at, token.string, token.string[:prefix] + "1" + token.string[prefix:]
        elif token.string == "in" and not_at is not None:
            yield not_at, text[not_at:at + len(token.string)], SWAP["not in"]
        elif token.string == "%" and before and names[before.type] in ("STRING", "FSTRING_END"):
            pass   # it puts values in a text
        elif token.string in SWAP and kind in ("OP", "NAME") and ends_a_value(before, names):
            yield at, token.string, SWAP[token.string]
        not_at = at if token.string == "not" and ends_a_value(before, names) else None
        before = token


def places_in_query(strings, percent_format=False):
    hidden = [IN_BRACES.sub(lambda found: "_" * len(found[0]), string) for _, string in strings]
    # Without the quotes, as Python joins them.
    joined = "".join(re.sub(r"^[a-zA-Z]*[\"']+|[\"']+$", "", string) for string in hidden)
    if QUERY.search("".join(string for _, string in strings)) and not PROSE.search(joined):
        for (at, _), string in zip(strings, hidden):
            if percent_format:
                string = PERCENT_FORMAT.sub(lambda found: " " * len(found[0]), string)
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
            found.append((line, "not in" if new == "in" else old, new, wrong))
    return sorted(found, key=lambda mistake: mistake[1] not in SWAP)


def not_visible(text, lines):
    """The lines with an f-string that calculates, if this Python is older than 3.12: it does not split an f-string."""
    return [token.start[0] for token in tokenize.generate_tokens(io.StringIO(text).readline)
            if token.type == tokenize.STRING and F_STRING.match(token.string) and lines.intersection(range(token.start[0], token.end[0] + 1))
            and any(OPERATOR.search(value) for value in IN_BRACES.findall(token.string))]


def is_test(name):
    return name.startswith("scripts/tests/") and name.endswith("-test.py")


def tests_of(folder, path):
    """(the tests that name this file, the tests that only name a file that leads to it)"""
    texts = {name: Path(folder, name).read_text(encoding="utf-8", errors="replace")
             for name in git(folder, "ls-files", "-z", "--", "*.py").decode().split("\0")[:-1] if Path(folder, name).is_file()}
    found, new, direct = {path}, {path}, None
    while new:
        words = re.compile(r"\b(?:%s)\b" % "|".join(re.escape(Path(name).stem) for name in sorted(new)))
        new = {name for name, text in texts.items() if name not in found and words.search(text)}
        found |= new
        new = {name for name in new if not name.endswith("-test.py")}
        if direct is None:
            direct = {name for name in found if is_test(name)}
    return direct, {name for name in found if is_test(name)} - direct


def notice(root, base, branch):
    """(what to say, True if the change may continue)"""
    said, well, end = [], True, time.monotonic() + MISTAKE_SECONDS
    touched = changed(root, base)
    paths = [path for path in touched if path.endswith(".py") and not path.endswith("-test.py") and Path(root, path).is_file() and not Path(root, path).is_symlink()]
    tip = git(root, "rev-parse", "HEAD").decode().strip()
    with tempfile.TemporaryDirectory() as folder:
        copy(root, folder, tip)

        def noticed(file, text, test, seconds=SECONDS):
            """If the test fails with this text in the file. None: there was no time to know."""
            if time.monotonic() >= end:
                return None
            # What an earlier run left, also in __pycache__, must not decide this one.
            git(folder, "reset", "-q", "--hard", tip)
            git(folder, "clean", "-ffdxq")
            file.write_text(text, encoding="utf-8")
            # An empty home folder: a wrong program must not reach the files of the person who runs this.
            with tempfile.TemporaryDirectory() as home:
                remaining = end - time.monotonic()
                if remaining <= 0:
                    return None
                failed = fails(folder, test, min(seconds, remaining), home)
            return None if time.monotonic() >= end else failed

        for path in paths:
            file = Path(folder, path)
            git(folder, "reset", "-q", "--hard", tip)
            text, lines = file.read_text(encoding="utf-8"), added_lines(root, base, path)
            said += ["proof: this Python cannot try the operators in the f-string at %s:%d. Python 3.12 or newer can" % (path, line) for line in not_visible(text, lines)]
            wrong = mistakes(text, lines)
            if not wrong:
                continue
            tests, broken = [], False
            direct, indirect = tests_of(folder, path)
            for test in sorted(direct | indirect, key=lambda test: (test in indirect, test not in touched, test)):
                if test in indirect and (tests or broken):
                    break   # the time is for the tests of the file itself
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
