#!/usr/bin/env python3
"""The factory's gate: publishes the scheduled tasks' proposals as pull requests, and calls the maintainer when one is ready.

It runs in .github/workflows/factory.yml, from main only. It holds the key of a GitHub App that can write branches and
pull requests, and that main's rules keep from merging. No AI runs here, and nothing here runs a proposal's code.

GitHub is the only memory: the gate looks at the open pull requests each time, so a run that stopped half-way is
finished by the next one. Its log is public: it names a task and one of our own reasons, never a proposal's text.

Standard library, Git and OpenSSL only.
Usage: python3 -I scripts/factory/gate.py             (needs FACTORY_APP_ID, FACTORY_APP_KEY and WORKFLOW_TOKEN)
       python3 -I scripts/factory/gate.py --restart   (needs WORKFLOW_TOKEN: starts the jobs again that never got a Mac)
"""
import base64
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("proposal", Path(__file__).resolve().parent / "proposal.py")
proposal = importlib.util.module_from_spec(spec)
spec.loader.exec_module(proposal)

OWNER, PUBLIC, MAILBOX = "JPLachance", "barograph", "barograph-upkeep"
API = "https://api.github.com"
HERE = "/repos/%s/%s" % (OWNER, PUBLIC)
# Not "security", whose fix would show the hole to everybody, and not "next", which changes nothing.
TASKS = ("bugs", "docs", "simplify", "skills", "targets", "learn")
MAX_OPEN = 4
MAX_UPDATES = 2     # new versions of an open pull request
MAX_ATTEMPTS = 6    # of a job that never got a Mac
MAX_HOURS = 24      # without a result, a person looks
MAX_CLOSED = 20     # of one task, to recognize a change that was merged or refused
PAGE = 100
GOOD = ("success", "neutral", "skipped")
MARK = re.compile(r"^Factory-Change: ([0-9a-f]{64})\nFactory-Update: ([0-9])$", re.M)
# Where a green check proves less than usual: no GitHub machine tests these for real.
NEEDS_A_REAL_MAC = ("exporter/Sources/", "scripts/install", "scripts/uninstall", "scripts/barograph", "scripts/ui.sh")

READ_CLOSELY = (
    (("docs/maintain/", "skills/"), "an AI follows a page that this changes."),
    (("scripts/", "skills/", "config/", "exporter/"), "it changes what runs on a Mac after an installation."),
)

# Python's own opener also reads files, and sends the token along when an answer points to another server.
HTTPS_ONLY = urllib.request.OpenerDirector()
for handler in (urllib.request.HTTPSHandler, urllib.request.HTTPErrorProcessor, urllib.request.HTTPDefaultErrorHandler, urllib.request.UnknownHandler):
    HTTPS_ONLY.add_handler(handler())


class GitHub:
    """One token, one kind of access."""

    def __init__(self, token):
        self.token = token

    def __call__(self, method, path, body=None):
        request = urllib.request.Request(API + path, method=method, data=None if body is None else json.dumps(body).encode(), headers={
            "Authorization": "Bearer " + self.token, "Accept": "application/vnd.github+json", "User-Agent": "barograph-factory",
            "X-GitHub-Api-Version": "2022-11-28"})
        try:
            with HTTPS_ONLY.open(request, timeout=30) as answer:
                return json.loads(answer.read() or b"null")
        except urllib.error.HTTPError as error:
            raise Failure("GitHub answered %d" % error.code, error.code) from None
        except (OSError, ValueError):
            raise Failure("GitHub did not answer") from None

    def pages(self, path, key=None):
        found, page = [], 1
        while True:
            batch = self("GET", "%s%sper_page=%d&page=%d" % (path, "&" if "?" in path else "?", PAGE, page))
            batch = batch[key] if key else batch
            found += batch
            if len(batch) < PAGE:
                return found
            page += 1


class Failure(Exception):
    def __init__(self, message, code=0):
        super().__init__(message)
        self.code = code


def app_token(app, key):
    """Signs the App's one-minute pass with OpenSSL: Python has no RSA of its own."""
    encode = lambda data: base64.urlsafe_b64encode(data).rstrip(b"=")
    now = int(time.time())
    claims = {"iat": now - 60, "exp": now + 300, "iss": app}
    text = b".".join(encode(json.dumps(part).encode()) for part in ({"alg": "RS256", "typ": "JWT"}, claims))
    with tempfile.NamedTemporaryFile("w") as file:   # only this account can read it
        file.write(key.strip() + "\n")
        file.flush()
        signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", file.name], input=text, capture_output=True, check=False)
    if signature.returncode:
        raise Failure("FACTORY_APP_KEY is not a private key")
    return (text + b"." + encode(signature.stdout)).decode()


def narrow_token(app, repository, permissions):
    """A one-hour token for one repository, with only these rights."""
    installation = app("GET", "/repos/%s/%s/installation" % (OWNER, repository))["id"]
    answer = app("POST", "/app/installations/%d/access_tokens" % installation, {"repositories": [repository], "permissions": permissions})
    return GitHub(answer["token"])


def ours(pulls, login=None):
    """The robot's own pull requests, by task. Anybody can use its branch names in a fork, but only there."""
    found = {}
    for pull in pulls:
        repository = (pull["head"].get("repo") or {}).get("full_name")
        prefix, _, name = pull["head"]["ref"].partition("/")
        user = pull["user"] or {}
        if user.get("type") == "Bot" and login in (None, user["login"]) and repository == "%s/%s" % (OWNER, PUBLIC) and prefix == "factory" and name in TASKS:
            found.setdefault(name, []).append(pull)
    return found


def starved_runs(workflow, sha):
    """The finished runs in which each bad job was cancelled before it got a machine."""
    for run in workflow.pages("%s/actions/runs?head_sha=%s" % (HERE, sha), "workflow_runs"):
        if run["status"] == "completed" and run["conclusion"] not in GOOD:
            jobs = workflow.pages("%s/actions/runs/%d/jobs" % (HERE, run["id"]), "jobs")
            bad = [job for job in jobs if job["conclusion"] not in GOOD]
            if bad and all(job["conclusion"] == "cancelled" and not job["runner_name"] for job in bad):
                yield run


def restart(workflow):
    """In its own job, which has no key: the right to start a job again could also approve a stranger's run."""
    well = True
    for name, pulls in ours(workflow.pages(HERE + "/pulls?state=open")).items():
        for run in starved_runs(workflow, pulls[0]["head"]["sha"]):
            if run["run_attempt"] < MAX_ATTEMPTS:
                try:
                    workflow("POST", "%s/actions/runs/%d/rerun-failed-jobs" % (HERE, run["id"]), {})
                    print("%s: a job without a machine starts again" % name)
                except Failure as failure:
                    print("%s: failed: %s" % (name, failure))
                    well = False
    return well


class Gate:
    """robot writes barograph. mailbox reads the proposals. workflow reads the checks."""

    def __init__(self, robot, mailbox, workflow, login, repository, main, required, now=None):
        self.robot, self.mailbox, self.workflow, self.login = robot, mailbox, workflow, login
        self.repository, self.main, self.required = repository, main, required
        self.now = now or datetime.now(timezone.utc)

    # --- what GitHub knows --------------------------------------------------

    def mark(self, pull):
        """(the ID of the published change, how often it was updated), or None if another account changed the branch."""
        commit = self.robot("GET", "%s/commits/%s" % (HERE, pull["head"]["sha"]))
        found = MARK.search(commit["commit"]["message"])
        # GitHub takes the author from an email that anybody can type. Its signature is what proves the robot.
        theirs = (commit["author"] or {}).get("login") != self.login or not commit["commit"]["verification"]["verified"]
        return None if theirs or not found else (found[1], int(found[2]))

    def waiting(self, name):
        """The proposal of a task, or None."""
        path = "/repos/%s/%s/contents/improve/%s.bundle" % (OWNER, MAILBOX, name)
        try:
            file = self.mailbox("GET", path)
        except Failure as failure:
            if failure.code == 404:
                return None
            raise
        if not isinstance(file, dict) or file.get("type") != "file" or file["size"] > proposal.MAX_BUNDLE:
            raise proposal.Refused("the bundle is too big, or not a file")
        return proposal.Proposal(base64.b64decode(file["content"]), self.repository, self.main)

    # --- publish ------------------------------------------------------------

    def commit(self, change, updates):
        """Builds the commit through GitHub, which then signs it for the robot: main accepts only signed commits."""
        tree = []
        for path, mode, blob in change.files:
            if blob:
                content = base64.b64encode(change.content(blob)).decode()
                self.robot("POST", HERE + "/git/blobs", {"content": content, "encoding": "base64"})
            tree.append({"path": path, "mode": mode or "100644", "type": "blob", "sha": blob})
        made = self.robot("POST", HERE + "/git/trees", {"base_tree": change.base_tree, "tree": tree})
        if made["sha"] != change.tree:
            raise Failure("GitHub built another change than the one that was checked")
        message = "%s\n\nFactory-Change: %s\nFactory-Update: %d" % (change.title, change.id, updates)
        commit = self.robot("POST", HERE + "/git/commits", {"message": message, "tree": change.tree, "parents": [change.base]})
        if not commit["verification"]["verified"]:
            raise Failure("GitHub did not sign the commit")
        return commit["sha"]

    def push(self, name, commit):
        """The branch can exist already: from a run that stopped here, or a pull request that was closed."""
        try:
            self.robot("PATCH", "%s/git/refs/heads/factory/%s" % (HERE, name), {"sha": commit, "force": True})
        except Failure as failure:
            if failure.code not in (404, 422):
                raise
            self.robot("POST", HERE + "/git/refs", {"ref": "refs/heads/factory/" + name, "sha": commit})

    def page(self, name, change):
        """The title and text of the pull request. They always describe the change that the branch has."""
        body = "Improvement task: %s\n\nA scheduled task proposed this change, and a program published it. No person has read it yet.\n" % name
        for paths, warning in READ_CLOSELY:
            if any(path.startswith(paths) for path, _, _ in change.files):
                body += "\n**Read closely:** %s\n" % warning
        if any(path.startswith(NEEDS_A_REAL_MAC) for path, _, _ in change.files):
            body += "\n**Not tested on a real Mac:** GitHub's Macs do not show the menu bar, the installer, the battery or the heat.\n"
        if change.text:
            body += "\nThe task's own words, not checked by anybody:\n\n```text\n%s\n```\n" % change.text
        return {"title": change.title, "body": body}

    def publish(self, name, change):
        self.push(name, self.commit(change, 0))
        self.robot("POST", HERE + "/pulls", dict(self.page(name, change), head="factory/" + name, base="main", draft=True))

    def update(self, name, pull, change, updates):
        """The page first: if the gate stops between the two, the next run still sees the old branch and does both again."""
        commit = self.commit(change, updates)
        self.robot("PATCH", "%s/pulls/%d" % (HERE, pull["number"]), self.page(name, change))
        self.push(name, commit)

    # --- follow -------------------------------------------------------------

    def verdict(self, sha):
        """"waiting", "failed", "no Mac" or "green"."""
        starved = [run["run_attempt"] for run in starved_runs(self.workflow, sha)]
        if starved:
            return "no Mac" if max(starved) >= MAX_ATTEMPTS else "waiting"   # restart() starts it again
        checks = self.workflow.pages("%s/commits/%s/check-runs?filter=latest" % (HERE, sha), "check_runs")
        if any(check["status"] == "completed" and check["conclusion"] not in GOOD for check in checks):
            return "failed"
        names = {check["name"] for check in checks}
        return "green" if self.required <= names and all(check["status"] == "completed" for check in checks) else "waiting"

    def ask_review(self, pull):
        number = pull["number"]
        reviews = self.robot.pages("%s/pulls/%d/reviews" % (HERE, number))
        people = [person["login"] for person in pull["requested_reviewers"]]
        if OWNER not in people + [(review["user"] or {}).get("login") for review in reviews]:
            self.robot("POST", "%s/pulls/%d/requested_reviewers" % (HERE, number), {"reviewers": [OWNER]})

    def hand_over(self, pull, reason):
        """Once for each version: says why, and calls the maintainer. The pull request stays a draft."""
        path = "%s/issues/%d/comments" % (HERE, pull["number"])
        text = "The factory stopped at %s: %s. This one needs you." % (pull["head"]["sha"][:12], reason)
        if not any(c["body"] == text and (c["user"] or {}).get("login") == self.login for c in self.robot.pages(path)):
            self.robot("POST", path, {"body": text})
        self.ask_review(pull)
        return "needs you: " + reason

    def follow(self, pull):
        pull = self.robot("GET", "%s/pulls/%d" % (HERE, pull["number"]))
        sha = pull["head"]["sha"]
        if pull["mergeable"] is False:
            return self.hand_over(pull, "it conflicts with main")
        verdict = self.verdict(sha)
        if verdict == "failed":
            return self.hand_over(pull, "a check failed")
        if verdict == "no Mac":
            return self.hand_over(pull, "GitHub gave it no Mac")
        if verdict == "waiting":
            made = self.robot("GET", "%s/commits/%s" % (HERE, sha))["commit"]["committer"]["date"]
            age = self.now - datetime.fromisoformat(made.replace("Z", "+00:00"))
            if age.total_seconds() > MAX_HOURS * 3600:
                return self.hand_over(pull, "its checks have no result after a day")
            return "waits for its checks"
        if pull["draft"]:
            answer = self.robot("POST", "/graphql", {
                "query": "mutation($id: ID!) { markPullRequestReadyForReview(input: {pullRequestId: $id}) { pullRequest { isDraft } } }",
                "variables": {"id": pull["node_id"]}})
            if answer.get("errors"):
                raise Failure("GitHub did not take it out of draft")
        self.ask_review(pull)
        return "ready to review"

    # --- one task -----------------------------------------------------------

    def tend(self, name, pull, closed, slots):
        """What the task's proposal and pull request need now, in a few words of ours. closed: its finished ones."""
        mark = self.mark(pull) if pull else None
        if pull and not mark:
            return "a person changed the branch, so it is theirs"
        if pull and not pull["draft"]:
            return self.follow(pull)   # what the maintainer reads does not change while they read
        try:
            change = self.waiting(name)
        except proposal.Refused as refused:
            if not pull:
                return "refused: %s" % refused
            change = None
        if pull:
            if not change or change.id == mark[0]:
                return self.follow(pull)
            if mark[1] >= MAX_UPDATES:
                return self.hand_over(pull, "it changed too often")
            self.update(name, pull, change, mark[1] + 1)
            return "updated"
        if not change:
            return "nothing waits"
        if any((self.mark(old) or ("",))[0] == change.id for old in closed[:MAX_CLOSED]):
            return "already merged or closed"
        if slots < 1:
            return "waits: %d pull requests are open" % MAX_OPEN
        self.publish(name, change)
        return "published"

    def run(self):
        """True if every task went well. One that fails does not stop the others."""
        opened, closed = (ours(self.robot.pages("%s/pulls?state=%s&sort=created&direction=desc" % (HERE, state)), self.login) for state in ("open", "closed"))
        well = True
        slots = MAX_OPEN - len(opened)
        for name in TASKS:
            try:
                said = self.tend(name, opened.get(name, [None])[0], closed.get(name, []), slots)
                slots -= said == "published"
            except Failure as failure:
                said, well = "failed: %s" % failure, False
            except Exception as error:  # noqa: BLE001 (its text could be the proposal's, so only its kind is public)
                said, well = "failed: %s in the gate" % type(error).__name__, False
            print("%s: %s" % (name, said))
        return well


def main():
    if sys.argv[1:] not in ([], ["--restart"]):
        sys.exit(__doc__[__doc__.index("Usage"):].strip())
    if sys.argv[1:]:
        try:
            sys.exit(0 if restart(GitHub(os.environ["WORKFLOW_TOKEN"])) else 1)
        except Failure as failure:
            sys.exit(str(failure))
    needed = {name: os.environ.pop(name, "") for name in ("FACTORY_APP_ID", "FACTORY_APP_KEY", "WORKFLOW_TOKEN")}
    missing = [name for name, value in needed.items() if not value]
    if missing:
        sys.exit("Not set: %s. See docs/maintain/improve.md." % ", ".join(missing))
    rules = json.loads((ROOT / ".github/rulesets/main-checks.json").read_text())["rules"]
    required = {check["context"] for rule in rules for check in rule["parameters"]["required_status_checks"]}
    with tempfile.TemporaryDirectory() as folder:
        try:
            proposal.git(ROOT, "clone", "-q", "--bare", "--no-hardlinks", str(ROOT), folder)
            app = GitHub(app_token(needed["FACTORY_APP_ID"], needed["FACTORY_APP_KEY"]))
            login = app("GET", "/app")["slug"] + "[bot]"
            gate = Gate(narrow_token(app, PUBLIC, {"contents": "write", "pull_requests": "write"}),
                        narrow_token(app, MAILBOX, {"contents": "read"}), GitHub(needed["WORKFLOW_TOKEN"]),
                        login, folder, proposal.git(folder, "rev-parse", "HEAD").decode().strip(), required)
            well = gate.run()
        except Failure as failure:
            sys.exit(str(failure))
    sys.exit(0 if well else 1)


if __name__ == "__main__":
    main()
