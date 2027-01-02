"""Reads a change that a scheduled task proposes, and refuses what the factory may not publish.

A proposal is hostile: a web page can mislead the task that wrote it. So this never checks it out, runs it
or prints a part of it. Git reads it as data, in a throwaway repository, with an empty environment.
"""
import hashlib
import os
import re
import resource
import subprocess
import sys
from collections import Counter
from fnmatch import fnmatchcase

MAX_BUNDLE = 1 << 20
MAX_FILE = 1 << 20
MAX_FILES = 30
MAX_LINES = 400   # what a person can review in ten minutes
MAX_LINE = 600     # a longer one hides its end from a person
MAX_ADDED = 40000  # characters
GIT_SECONDS = 60
GIT_MEMORY = 1 << 30   # a bundle of a few kilobytes can unpack to gigabytes
GIT_FILE = 1 << 28
MODES = ("100644", "100755")   # no links and no submodules
SAFE_PATH = re.compile(r"[A-Za-z0-9_+-][A-Za-z0-9._+-]*(/[A-Za-z0-9_+-][A-Za-z0-9._+-]*)*")   # no name starts with a dot

NONE = "000000"

# What judges a change or instructs an AI. Only a person proposes these. In lower case. CodeRabbit may not
# approve them either: factory-test.py compares this with its list, in both directions.
JUDGES = ("agents.md", "agent.md", "claude.md", "gemini.md", "review.md", "*/agents.md", "*/agent.md", "*/claude.md",
          "*/gemini.md", "*/review.md", "skill.md", "*/skill.md", "contributing.md", "security.md", "docs/security/*", "scripts/factory/*",
          "scripts/install-hooks.sh", "scripts/sbom_audit.py", "sbom/reviewed.json", "*package.swift", "package.resolved",
          "*/package.resolved", "scripts/tests/*.sh", "scripts/tests/owner_text.py", "scripts/tests/owner-text-test.py",
          "scripts/tests/factory-test.py", "scripts/tests/docs-check.py", "scripts/tests/dashboard-check.py",
          "scripts/tests/scorecard.py", "scripts/tests/proof.py", "scripts/tests/proof-test.py", "scripts/tests/docs-check-test.py", "scripts/tests/scorecard-test.py",
          "scripts/tests/sbom-audit-test.py", "scripts/tests/claude-settings-test.py", "*securitytests.swift")


class Refused(Exception):
    """The reason is ours, never the proposal's text: the log of the gate is public."""


def limit():
    if sys.platform == "linux":   # as on GitHub. macOS, where only the tests run, refuses the first one.
        resource.setrlimit(resource.RLIMIT_AS, (GIT_MEMORY, GIT_MEMORY))
        resource.setrlimit(resource.RLIMIT_FSIZE, (GIT_FILE, GIT_FILE))


def git(folder, *arguments):
    environment = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": "/nonexistent", "LC_ALL": "C",
                   "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0"}
    # No maintenance: it goes on after the command, in a folder that is deleted by then.
    return subprocess.run(("git", "-c", "maintenance.auto=false", "-c", "gc.auto=0", "-C", str(folder)) + arguments, env=environment, stdin=subprocess.DEVNULL,
                          capture_output=True, timeout=GIT_SECONDS, check=True, preexec_fn=limit).stdout


def is_judge(path):
    return any(fnmatchcase(path.lower(), pattern) for pattern in JUDGES)


def plain(text, limit):
    """Text for a public page: visible ASCII, and nothing that GitHub acts on (a mention, a link, "[skip ci]")."""
    text = "".join(c if " " <= c <= "~" or c == "\n" else " " for c in text.replace("\r", ""))
    return text.translate(str.maketrans({"@": "(at)", "#": "no. ", "`": "'", "[": "(", "]": ")", "<": "(", ">": ")"}))[:limit].strip()


class Proposal:
    """repository: a bare clone of ours, which this fills with the proposal's objects. after: a commit that it must contain."""

    def __init__(self, bundle, repository, main, after=None):
        if len(bundle) > MAX_BUNDLE:
            raise Refused("the bundle is too big")
        self.repository = repository
        try:
            self._read(bundle, main, after)
        except (subprocess.SubprocessError, ValueError):
            raise Refused("Git cannot read the bundle, or it does not start from main") from None

    def _read(self, bundle, main, after):
        path = os.path.join(str(self.repository), "proposal.bundle")
        with open(path, "wb") as f:
            f.write(bundle)
        heads = [line.split() for line in git(self.repository, "bundle", "list-heads", path).splitlines()]
        if len({commit for commit, _ in heads}) != 1:
            raise Refused("the bundle has no version, or more than one")
        self.head = head = heads[0][0].decode()
        git(self.repository, "-c", "transfer.fsckObjects=true", "fetch", "-q", "--no-tags", path,
            "+%s:refs/proposal" % heads[0][1].decode())
        if after and after.encode() not in git(self.repository, "rev-list", head, "^" + main).split():
            raise Refused("it does not start from the pull request")
        self.base = git(self.repository, "merge-base", main, head).decode().strip()
        self.base_tree, self.tree = self._tree(self.base), self._tree(head)
        self.files = self._files(head)
        message = git(self.repository, "log", "-1", "--format=%B", head).decode("utf-8", "replace")
        first, _, rest = message.strip().partition("\n")
        self.title = plain(first, 100) or "Improve barograph"
        self.text = plain(rest, 2000)
        # The same change has the same ID from another commit of main, and after a new commit message.
        self.id = hashlib.sha256(repr(sorted(self.files)).encode()).hexdigest()

    def _tree(self, commit):
        return git(self.repository, "rev-parse", commit + "^{tree}").decode().strip()

    def move_to(self, main):
        """The same change on the newest main, checked again. On an older one, GitHub refuses the robot's branch as soon as
        main changed a workflow since: the branch would bring the old workflow back."""
        try:
            tree = git(self.repository, "-c", "merge.renames=false", "merge-tree", "--write-tree", main, self.head).decode().split("\n")[0]
        except subprocess.CalledProcessError as error:
            if error.returncode != 1 or not error.stdout:   # no tree: Git itself failed, which must not look like a conflict
                raise
            raise Refused("it conflicts with main") from None
        self.base, self.base_tree, self.tree = main, self._tree(main), tree
        self.files = self._files(tree)

    def _files(self, head):
        """[(path, mode, blob)], with None for the mode and blob of a file that the proposal deletes."""
        fields = git(self.repository, "diff-tree", "-r", "-z", "--no-renames", self.base, head).decode("utf-8", "replace").split("\0")[:-1]
        if not fields:
            raise Refused("it changes nothing")
        files, texts = [], []
        for info, path in zip(fields[::2], fields[1::2]):
            old_mode, mode, old_blob, blob, status = info.lstrip(":").split()
            if not SAFE_PATH.fullmatch(path):
                raise Refused("a hidden file, or a name with unusual characters")
            if is_judge(path):
                raise Refused("it changes a file that judges changes")
            if not {old_mode, mode} <= set(MODES + (NONE,)):
                raise Refused("a link, or something else that is not a plain file")
            if NONE not in (old_mode, mode) and old_mode != mode:
                raise Refused("a file that starts or stops being a program")
            files.append((path, None, None) if status == "D" else (path, mode, blob))
            texts.append((None if old_mode == NONE else old_blob, None if status == "D" else blob))
        if len(files) > MAX_FILES:
            raise Refused("too many files")
        for path, _, blob in files:
            if blob and int(git(self.repository, "cat-file", "-s", blob)) > MAX_FILE:
                raise Refused("a file is too big")
        self._count(head)
        self._read_all(texts)
        return files

    def _read_all(self, texts):
        """Each file is text to its end, and a person can see all that it adds."""
        added = []
        for old, new in texts:
            if new:
                added += (Counter(self._lines(new)) - Counter(self._lines(old) if old else ())).elements()
        if any(len(line) > MAX_LINE for line in added) or sum(map(len, added)) > MAX_ADDED:
            raise Refused("lines that are too long to review")

    def _lines(self, blob):
        try:
            text = self.content(blob).decode("utf-8")
        except UnicodeDecodeError:
            raise Refused("a file that is not text") from None
        if any(c < " " and c not in "\n\t" for c in set(text)):
            raise Refused("a file that is not text")
        return text.split("\n")

    def _count(self, head):
        lines = 0
        for row in git(self.repository, "diff-tree", "-r", "-z", "--no-renames", "--no-textconv", "--numstat", self.base, head).decode().split("\0")[:-1]:
            added, deleted, _ = row.split("\t", 2)
            if added == "-":
                raise Refused("a file that is not text")
            lines += int(added) + int(deleted)
        if lines > MAX_LINES:
            raise Refused("too many lines")

    def content(self, blob):
        return git(self.repository, "cat-file", "blob", blob)
