#!/usr/bin/env python3
"""barograph claude tune apply, revert, pin and unpin: the only part of barograph
tune that changes anything.

  claude_tune_apply.py apply [--project LABEL]... [--everywhere] [--days N] [--yes [--plan CODE]]
  claude_tune_apply.py revert (ID | --all) [--yes]
  claude_tune_apply.py pin ITEM
  claude_tune_apply.py unpin ITEM

apply writes the settings barograph claude tune recommends (claude_tune.py, which
stays read-only): a project's into its .claude/settings.local.json, "off
everywhere" into settings.json in Claude Code's folder. Without --yes it only
prints what it would change, and a code: with --plan CODE nothing is written
unless the edits are still the ones that preview printed. Every change goes into one record,
$BAROGRAPH_VAR/tune/changes.json, before the settings file is written, with what
each key held before; revert undoes a change from it. Whether a change is in effect
is read from the settings file each time, never stored, so a crash between the two
writes leaves a record of a change that is simply not in effect.

What it refuses (and says why):
- a project with a Claude Code session running in it, and "off everywhere" while
  any session runs: a session keeps the tools it started with, and changing them
  under it rebuilds its whole cache;
- a settings file or .claude folder that is a link, another account's, or not a
  JSON object (claude_settings.load_object), and a file that changed while it was
  being updated (claude_settings.write_json);
- a project outside your home folder, or whose session files name another folder;
- a project in a git work tree that does not ignore .claude/settings.local.json:
  the file would be committed;
- a record it cannot read: it never overwrites what it doesn't understand.

revert removes the entries apply added and restores the values it replaced, but
only where a value is still the one apply wrote: anything changed since is left as
it is and listed. Pinned items are never switched off.

Standard library only; run it with python3 -I. Exit status: 0 done (or nothing to
do), 1 error, 2 usage, 3 refused for some target (the others were done).
"""
import argparse
import fcntl
import hashlib
import json
import os
import shlex
import stat
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "skills", "barograph-health", "scripts"))
import claude_settings as cs  # noqa: E402
import claude_tune as ct  # noqa: E402

# The only files apply and revert write.
TARGETS = ("settings.local.json", "settings.json", "changes.json")
RECENT = 300   # a session file written in the last 5 minutes: a session may be running
VERSION = 1


class Refused(cs.Refused):
    pass


# --- Files ------------------------------------------------------------------------------------

def write(path, data, expect):
    if os.path.basename(path) not in TARGETS:
        raise Refused("%s is not a file barograph claude tune writes" % path)
    cs.write_json(path, data, expect)


def own_dir(path, create, mode):
    """A folder this account owns that is not a link; made (mode) if create and missing."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        if not create:
            raise Refused("%s does not exist" % path)
        os.mkdir(path, mode)
        st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise Refused("%s is a link or not a folder" % path)
    if st.st_uid != os.geteuid():
        raise Refused("%s belongs to another account" % path)
    if st.st_mode & 0o022:
        raise Refused("%s can be written by other accounts, which could swap what is in it" % path)
    return path


class Record(object):
    """$BAROGRAPH_VAR/tune/changes.json. A run that writes holds an exclusive lock on
    tune/lock for its whole length; a dry run reads it and creates nothing."""

    def __init__(self, var, writing):
        self.var, self.writing, self.fd = str(var), writing, None
        self.path = ct.state_path(var)

    def __enter__(self):
        tune = os.path.join(self.var, "tune")
        if self.writing:
            own_dir(self.var, False, 0o700)
            own_dir(tune, True, 0o700)
            fd = os.open(os.path.join(tune, "lock"), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                os.close(fd)
                raise Refused("another barograph claude tune apply, revert or pin is running")
            self.fd = fd
        elif os.path.lexists(tune):
            own_dir(tune, False, 0o700)
        self.seen = cs.file_state(self.path)
        data = cs.load_object(self.path)
        if not data:
            data = {"version": VERSION, "changes": [], "pins": []}
        if data.get("version") != VERSION or not isinstance(data.get("changes"), list) \
                or not isinstance(data.get("pins"), list):
            raise Refused("%s is not a record this version understands: move it away to start a new one" % self.path)
        self.data = data
        if self.writing:
            self.reconcile()
        return self

    def reconcile(self):
        """Each change keeps only its ops still in their file: one never written (a
        crash between the two writes) or undone by hand belongs to no one. apply
        records only ops not in effect, so no two changes then hold the same one."""
        changed = False
        for c in self.data["changes"]:
            if c.get("reverted") is not None or not isinstance(c.get("file"), str) or c.get("experiment") is not None:
                continue   # an experiment ends only through stop: its key must be restored
            try:
                data = cs.load_object(c["file"])
            except cs.Refused:
                continue   # revert says why
            ops = [op for op in c.get("ops") or [] if isinstance(op, dict)]
            live = [op for op in ops if ct.in_effect(data, op)]
            if len(live) != len(ops):
                c["ops"], changed = live, True
                c.setdefault("gone", []).extend(describe(op) for op in ops if op not in live)
                if not live:
                    c["reverted"] = time.time()
        if changed:
            self.save()

    def save(self):
        if not self.writing:
            raise Refused("a dry run writes nothing")
        write(self.path, self.data, self.seen)
        self.seen = cs.file_state(self.path)

    def __exit__(self, *exc):
        if self.fd is not None:
            os.close(self.fd)
        return False


# --- Where a change may land ----------------------------------------------------------------------

def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        return True   # someone else's process: alive
    return True


def running_here(claude_dir, folder, cwd, now):
    """Why a Claude Code session may be running in this project (or, with folder
    None, anywhere), or None. Claude Code lists its sessions in sessions/<pid>.json;
    a session file written in the last few minutes counts too, in case it doesn't."""
    sessions = os.path.join(claude_dir, "sessions")
    for n in ct.list_dir(sessions):
        s = ct.read_json(os.path.join(sessions, n)) if n.endswith(".json") else None
        pid = s.get("pid") if s else None
        if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0 or not alive(pid):
            continue
        if folder is None or (isinstance(s.get("cwd"), str) and os.path.realpath(s["cwd"]) == os.path.realpath(cwd)):
            return "a Claude Code session (process %d) is running%s" % (pid, " here" if folder else "")
    root = os.path.join(claude_dir, "projects")
    for f in ct.list_dir(root) if folder is None else [folder]:
        for path in [os.path.join(root, f, n) for n in ct.list_dir(os.path.join(root, f)) if n.endswith(".jsonl")]:
            try:
                if os.lstat(path).st_mtime > now - RECENT:
                    return "a session wrote its file in the last %d minutes" % (RECENT // 60)
            except OSError:
                continue
    return None


def ignored_by_git(cwd):
    """True unless cwd is in a git work tree that would commit .claude/settings.local.json.
    core.fsmonitor is off: a repository's own config must not run a program here."""
    git = ["git", "-c", "core.fsmonitor=false", "-C", cwd]
    try:
        inside = subprocess.run(git + ["rev-parse", "--is-inside-work-tree"], capture_output=True, text=True,
                                timeout=10, check=False)
        if inside.returncode != 0 or inside.stdout.strip() != "true":
            return True
        r = subprocess.run(git + ["check-ignore", "-q", ".claude/settings.local.json"], capture_output=True,
                           timeout=10, check=False)
    except (OSError, subprocess.SubprocessError):
        return True   # no git: nothing commits the file
    return r.returncode == 0


def own_chain(real, home_real):
    """Every folder from your home to the project: none another account can change."""
    parent = real
    while parent != home_real:
        own_dir(parent, False, 0o755)
        parent = os.path.dirname(parent)


def own_claude(project, create):
    """The project's .claude folder, never a link; made if create, and may be missing otherwise."""
    claude = os.path.join(project, ".claude")
    if create or os.path.lexists(claude):
        own_dir(claude, create, 0o755)
    return claude


def project_file(entry, home, create):
    """<project>/.claude/settings.local.json for a report entry (paths=True); create
    makes its .claude folder when missing (never on a dry run)."""
    cwd, folder = entry.get("cwd"), entry.get("folder")
    if not isinstance(cwd, str) or not os.path.isabs(cwd) or not isinstance(folder, str):
        raise Refused("its session files name no project folder")
    if entry.get("ambiguous"):
        raise Refused("two project folders share its session folder's name")
    if ct.folder_name(cwd) != folder:
        raise Refused("its session files name another folder (%s)" % cwd)
    real, home_real = os.path.realpath(cwd), os.path.realpath(home)
    if not real.startswith(home_real + os.sep):
        raise Refused("%s is not inside your home folder" % cwd)
    own_chain(real, home_real)
    if not ignored_by_git(cwd):
        raise Refused("git does not ignore %s/.claude/settings.local.json, so it would be committed: "
                      "add it to .gitignore first" % cwd)
    return os.path.join(own_claude(cwd, create), "settings.local.json")


# --- Changes ------------------------------------------------------------------------------------

def ops_for(data, settings):
    """The changes that bring settings into data, as ops: entries added to a list, or
    values set (with what they replaced). Nothing already in effect."""
    ops = []
    for key, value in sorted(settings.items()):
        current = data.get(key)
        if isinstance(value, list):
            if key in data and not isinstance(current, list):
                raise Refused("%s is not a list in this file" % key)
            for x in value:
                op = {"key": key, "add": x, "created": key not in data}
                if not ct.in_effect(data, op) and not any(ct.same(o.get("add"), x) for o in ops if o["key"] == key):
                    ops.append(op)
        elif isinstance(value, dict):
            if key in data and not isinstance(current, dict):
                raise Refused("%s is not an object in this file" % key)
            for name, v in sorted(value.items()):
                op = {"key": key, "name": name, "after": v, "created": key not in data}
                if isinstance(current, dict) and name in current:
                    op.update(had=True, before=current[name])
                else:
                    op.update(had=False)
                if not ct.in_effect(data, op):
                    ops.append(op)
        else:
            op = {"key": key, "after": value, "had": key in data, "before": current}
            if not ct.in_effect(data, op):
                ops.append(op)
    return ops


def with_ops(data, ops):
    data = json.loads(json.dumps(data))
    for op in ops:
        if "add" in op:
            data.setdefault(op["key"], []).append(op["add"])
        elif "name" in op:
            data.setdefault(op["key"], {})[op["name"]] = op["after"]
        else:
            data[op["key"]] = op["after"]
    return data


def undo(data, ops):
    """data without ops, and the ops left because their value changed since."""
    data, left = json.loads(json.dumps(data)), []
    for op in ops:
        key, current = op["key"], data.get(op["key"])
        if "add" in op:
            if isinstance(current, list):
                at = [i for i, x in enumerate(current) if ct.same(x, op["add"])]
                if at:
                    del current[at[-1]]   # one: an equal entry added again since is someone else's
                if not current and op.get("created"):
                    del data[key]
            continue
        if not ct.in_effect(data, op):
            if (op["name"] in current if "name" in op and isinstance(current, dict) else "name" not in op and key in data):
                left.append(op)   # someone set another value since: theirs now
            continue   # or it is gone already: nothing to undo
        if "name" in op:
            if op.get("had"):
                current[op["name"]] = op.get("before")
            else:
                del current[op["name"]]
                if not current and op.get("created"):
                    del data[key]
        elif op.get("had"):
            data[key] = op.get("before")
        else:
            del data[key]
    return data, left


def describe(op):
    if "add" in op:
        return "%s += %s" % (op["key"], json.dumps(op["add"], sort_keys=True))
    if "name" in op:
        return "%s.%s = %s" % (op["key"], op["name"], json.dumps(op["after"]))
    return "%s = %s" % (op["key"], json.dumps(op["after"]))


def plan(rep, projects, everywhere):
    """[(scope, report entry, settings, items)] that apply would act on."""
    out = []
    labels = set(projects or ())
    for p in rep["projects"]:
        if (projects is None or p["project"] in labels) and p.get("settings_not_applied"):
            items = [x for x in p["items"] if x.get("applies")]
            out.append(("project", p, p["settings_not_applied"], items))
        labels.discard(p["project"])
    if everywhere and rep["everywhere"].get("settings_not_applied"):
        items = [x for x in rep["everywhere"]["items"] if x.get("applies")]
        out.append(("everywhere", None, rep["everywhere"]["settings_not_applied"], items))
    return out, sorted(labels)


def plan_code(targets):
    """A short code for exactly these edits, [(file, ops)], each op with what it replaces."""
    # Sorted: the report's order follows spend, which any new request can change.
    text = json.dumps(sorted([path, sorted(json.dumps(op, sort_keys=True) for op in ops)]
                             for path, ops in targets))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:12]


def apply(claude_dir, home, var, days, projects, everywhere, yes, now=None, rates=None, say=print, expected=None):
    """Every edit is worked out before the first write. With expected (the code a
    preview printed), nothing is written unless the edits are the ones it showed."""
    now = time.time() if now is None else now
    claude_dir = cs.claude_folder(claude_dir)
    refused = 0
    with Record(var, yes) as rec:
        rep = ct.build(days, now=now, claude_dir=claude_dir, home=home, rates=rates, state=rec.data, paths=True)
        todo, unknown = plan(rep, projects, everywhere)
        for label in unknown:
            say("%s: no project by that name in the report, or no advice for it" % label)
            refused += 1
        if not todo:
            say("Nothing to apply.")
        ready = []
        for scope, entry, settings, items in todo:
            name = entry["project"] if entry else "everywhere (your user settings)"
            try:
                if entry:
                    path = project_file(entry, home, False)
                    busy = running_here(claude_dir, entry["folder"], entry["cwd"], now)
                else:
                    path = os.path.join(claude_dir, "settings.json")
                    busy = running_here(claude_dir, None, None, now)
                if busy:
                    raise Refused(busy + ": run apply again when it has ended")
                seen = cs.file_state(path)
                data = cs.load_object(path)
                ops = ops_for(data, settings)
                items = [x for x in items if ops_for(data, x["setting"])]   # not those already off
            except cs.Refused as e:
                say("%s: refused, %s" % (name, e))
                refused += 1
                continue
            if not ops:
                say("%s: already applied" % name)
                continue
            ready.append((scope, entry, name, path, seen, data, ops, items))
        code = plan_code([(r[3], r[6]) for r in ready])
        write_now = yes and (expected is None or expected == code)
        for scope, entry, name, path, seen, data, ops, items in ready:
            say("%s: %s %s" % (name, "changing" if write_now else "would change", path))
            for op in ops:
                say("    " + describe(op))
            if not write_now:
                continue
            busy = running_here(claude_dir, entry and entry["folder"], entry and entry["cwd"], now)
            if busy:   # one that started while the other targets were checked
                say("%s: refused, %s: run apply again when it has ended" % (name, busy))
                refused += 1
                continue
            change = {"id": "c%d" % (1 + max([int(c["id"][1:]) for c in rec.data["changes"]
                                                if isinstance(c.get("id"), str) and c["id"][1:].isdigit()] or [0])),
                      "applied": now, "scope": scope, "project": entry["project"] if entry else None,
                      "folder": entry["folder"] if entry else None, "file": path, "ops": ops, "unit": rep["unit"],
                      "items": [{"item": x["item"], "kind": x["kind"], "per_request": x["per_request"]} for x in items],
                      "predicted_per_30_days": min(sum(x["per_30_days"] for x in items),
                                                   entry["spend_per_30_days"] if entry else float("inf")),
                      "reverted": None}
            rec.data["changes"].append(change)
            rec.save()   # the record first: a crash after it leaves a change that is not in effect
            try:
                if entry:
                    project_file(entry, home, True)   # makes its .claude folder when missing
                write(path, with_ops(data, ops), seen)
            except (cs.Refused, OSError) as e:
                rec.data["changes"].remove(change)
                rec.save()
                say("%s: refused, %s" % (name, e))
                refused += 1
                continue
            say("    done: change %s. Undo it with barograph claude tune revert %s" % (change["id"], change["id"]))
        if ready and yes and not write_now:
            say("No setting was changed: this is not what preview %s showed. Check it, then use --yes --plan %s." % (expected, code))
            return 3
        if ready and not yes:
            say("Nothing was changed. Run it again with --yes --plan %s to apply exactly this." % code)
    return 3 if refused else 0


# --- Experiments --------------------------------------------------------------------------------

PYTHON = "/usr/bin/python3"   # macOS's own, at a path no upgrade moves
MAX_HOOK_INPUT = 65536


def hook_entry():
    """The SessionEnd hook an experiment adds: this script's flip, and nothing taken
    from data. Both paths are quoted for the shell."""
    return {"hooks": [{"type": "command", "timeout": 30,
                       "command": "%s -I %s flip" % (shlex.quote(PYTHON), shlex.quote(os.path.abspath(__file__)))}]}


def without_hook(data, command):
    """data without the SessionEnd hooks that run command, and without what that empties."""
    data = json.loads(json.dumps(data))
    hooks = data.get("hooks")
    entries = hooks.get("SessionEnd") if isinstance(hooks, dict) else None
    if not isinstance(entries, list):
        return data
    kept = []
    for e in entries:
        if isinstance(e, dict) and isinstance(e.get("hooks"), list):
            e["hooks"] = [h for h in e["hooks"] if not (isinstance(h, dict) and h.get("command") == command)]
            if not e["hooks"]:
                continue
        kept.append(e)
    if kept:
        hooks["SessionEnd"] = kept
    else:
        del hooks["SessionEnd"]
        if not hooks:
            del data["hooks"]
    return data


def experiment_start(claude_dir, home, var, label, key, value, yes, days=30, now=None, rates=None, say=print,
                     expected=None):
    now = time.time() if now is None else now
    claude_dir = cs.claude_folder(claude_dir)
    if not ct.experiment_value(key, value):
        raise Refused("an experiment sets effortLevel (%s) or model (a model id)" % ", ".join(ct.EXPERIMENT_KEYS["effortLevel"]))
    with Record(var, yes) as rec:
        rep = ct.build(days, now=now, claude_dir=claude_dir, home=home, rates=rates, state=rec.data, paths=True)
        entry = next((p for p in rep["projects"] if p["project"] == label), None)
        if entry is None:
            say("%s: no project by that name in the report" % label)
            return 3
        a = (entry.get("ran_with") or {}).get(key)
        try:
            if not ct.experiment_value(key, a):   # the other arm is written too: the same checks
                raise Refused("its sessions ran with no %s an experiment can set (%s)" % (key, json.dumps(a)))
            if ct.arm_of({"effort": {a: 1}, "model": {a: 1}}, key, a, value) == "b":
                raise Refused("its sessions already run with %s" % value)
            if any(c.get("reverted") is None and c.get("experiment") is not None and c.get("folder") == entry["folder"]
                   for c in rec.data["changes"]):
                raise Refused("an experiment already runs here: stop it first")
            path = project_file(entry, home, False)
            busy = running_here(claude_dir, entry["folder"], entry["cwd"], now)
            if busy:
                raise Refused(busy + ": start it when it has ended")
            seen = cs.file_state(path)
            data = cs.load_object(path)
            blocked = ct.experiment_overridden(key, ct.project_files(entry["cwd"]) + [
                ct.read_json(os.path.join(claude_dir, "settings.json"))])
            if blocked:
                raise Refused(blocked)
            if key in data:
                raise Refused("%s is set in %s already: an experiment needs it unset" % (key, path))
            hooks = data.get("hooks", {})
            if not isinstance(hooks, dict) or not isinstance(hooks.get("SessionEnd", []), list):
                raise Refused("hooks in this file is not what Claude Code reads")
        except cs.Refused as e:
            say("%s: refused, %s" % (label, e))
            return 3
        hook = hook_entry()
        # The usual value and the project come from the report, which new sessions can change.
        code = plan_code([(path, [{"key": key, "a": a, "b": value, "hook": hook}])])
        other = yes and expected is not None and expected != code
        say("%s: %s %s" % (label, "changing" if yes and not other else "would change", path))
        say("    %s = %s (then each session's end switches it between %s and %s)" % (key, json.dumps(value), a, value))
        say("    hooks.SessionEnd += %s" % json.dumps(hook, sort_keys=True))
        if other:
            say("No setting was changed: this is not what preview %s showed. Check it, then use --yes --plan %s." % (expected, code))
            return 3
        if not yes:
            say("Nothing was changed. Run it again with --yes --plan %s to start exactly this." % code)
            return 0
        change = {"id": "c%d" % (1 + max([int(c["id"][1:]) for c in rec.data["changes"]
                                            if isinstance(c.get("id"), str) and c["id"][1:].isdigit()] or [0])),
                  "applied": now, "scope": "project", "project": label, "folder": entry["folder"], "file": path,
                  "ops": [], "items": [], "unit": rep["unit"], "predicted_per_30_days": 0.0, "reverted": None,
                  "experiment": {"key": key, "a": a, "b": value, "command": hook["hooks"][0]["command"]}}
        rec.data["changes"].append(change)
        rec.save()   # the record first, as apply
        new = json.loads(json.dumps(data))
        new.setdefault("hooks", {}).setdefault("SessionEnd", []).append(hook)
        new[key] = value
        try:
            project_file(entry, home, True)   # makes its .claude folder when missing
            write(path, new, seen)
        except (cs.Refused, OSError) as e:
            rec.data["changes"].remove(change)
            rec.save()
            say("%s: refused, %s" % (label, e))
            return 3
        say("    done: experiment %s. Stop it with barograph claude tune experiment stop %s" % (change["id"], change["id"]))
    return 0


def flip(claude_dir, var, raw, say=None):
    """The SessionEnd hook: switch this project's experiment to its other value for
    the next session. effortLevel and model are read once, when a session starts, so
    sessions running here keep theirs; a write of Claude Code's own in between is
    caught by write_json, and this flip is then skipped. It never fails the
    session's end: anything wrong, it skips."""
    say = say or (lambda m: print("barograph claude tune: " + m, file=sys.stderr))
    try:
        inp = json.loads(raw) if raw and len(raw) <= MAX_HOOK_INPUT else {}
    except ValueError:
        inp = {}
    cwd = inp.get("cwd") if isinstance(inp, dict) and isinstance(inp.get("cwd"), str) else os.getcwd()
    try:
        cs.claude_folder(claude_dir)
        with Record(var, True) as rec:
            for c in rec.data["changes"]:
                e = c.get("experiment")
                if c.get("reverted") is not None or not isinstance(e, dict) or c.get("scope") != "project":
                    continue
                try:
                    path = recorded_file(c, claude_dir, os.path.expanduser("~"))   # one apply would write
                except Refused:
                    continue
                project = os.path.realpath(os.path.dirname(os.path.dirname(path)))
                here = os.path.realpath(cwd)
                if here != project and not here.startswith(project + os.sep):
                    continue   # a session may end in a subfolder it went into
                seen = cs.file_state(path)
                data = cs.load_object(path)
                key, cur = e.get("key"), data.get(e.get("key"))
                if not ct.has_hook(data, e.get("command")):
                    continue   # its hook was removed by hand: tune says so, stop cleans up
                if not (ct.experiment_value(key, e.get("a")) and ct.experiment_value(key, e.get("b"))) \
                        or cur not in (e["a"], e["b"]):
                    continue   # set by hand since: theirs now
                data[key] = e["a"] if cur == e["b"] else e["b"]
                write(path, data, seen)
    except (cs.Refused, OSError, ValueError) as e:
        say(str(e))
    return 0


def recorded_file(c, claude_dir, home):
    """The settings file a change in the record names, if it is one apply writes: the
    user settings in Claude Code's folder, or a project's .claude/settings.local.json
    inside your home folder whose session folder is the one recorded."""
    path = c.get("file")
    if not isinstance(path, str) or not os.path.isabs(path):
        raise Refused("the record names no settings file for it")
    if c.get("scope") == "everywhere":
        if os.path.realpath(path) != os.path.realpath(os.path.join(claude_dir, "settings.json")):
            raise Refused("the record names a file that is not your user settings: %s" % path)
        return path
    project = os.path.dirname(os.path.dirname(path))
    if c.get("scope") != "project" or os.path.basename(path) != "settings.local.json" \
            or os.path.basename(os.path.dirname(path)) != ".claude" or ct.folder_name(project) != c.get("folder") \
            or not os.path.realpath(project).startswith(os.path.realpath(home) + os.sep):
        raise Refused("the record names a file apply does not write: %s" % path)
    if os.path.exists(project):   # a deleted project has nothing left to write: its change can be closed
        own_chain(os.path.realpath(project), os.path.realpath(home))   # as apply
    own_claude(project, False)   # as apply
    return path


def revert(claude_dir, var, which, yes, say=print, keep=None, home=None):
    home = home or os.path.expanduser("~")
    refused = 0
    with Record(var, yes) as rec:
        changes = [c for c in rec.data["changes"] if c.get("reverted") is None and (which is None or c.get("id") == which)]
        if not changes:
            if which is not None and not any(c.get("id") == which for c in rec.data["changes"]):
                say("%s: no change by that id" % which)
                return 3
            say("Nothing to revert: %s." % ("every change is reverted, or no longer in its file" if which is None
                                            else "%s is reverted, or no longer in its file" % which))
            return 0
        for c in reversed(changes):
            ops = [op for op in c.get("ops") or [] if isinstance(op, dict)]
            try:
                path = recorded_file(c, claude_dir, home)
                busy = running_here(claude_dir, c.get("folder"), os.path.dirname(os.path.dirname(path)), time.time()) \
                    if c.get("scope") == "project" else running_here(claude_dir, None, None, time.time())
                if busy:  # revert waits for sessions too
                    raise Refused(busy + ": run revert again when it has ended")
                seen = cs.file_state(path)
                data = cs.load_object(path)
                new, left = undo(data, ops)
                e = c.get("experiment")
                if isinstance(e, dict) and e.get("key") in ct.EXPERIMENT_KEYS:
                    new = without_hook(new, e.get("command"))
                    k = e["key"]
                    if k in new and new[k] not in (e.get("a"), e.get("b")):
                        say("    left as it is (changed since): %s = %s" % (k, json.dumps(new[k])))
                    elif keep in ("a", "b"):
                        if not ct.experiment_value(k, e.get(keep)):
                            raise Refused("the record holds no %s value an experiment can set for arm %s" % (k, keep))
                        new[k] = e[keep]
                    else:
                        new.pop(k, None)
            except cs.Refused as e:
                say("%s: refused, %s" % (c.get("id"), e))
                refused += 1
                continue
            say("%s: %s %s" % (c["id"], "reverting" if yes else "would revert", path))
            for g in c.get("gone") or []:
                say("    left as it is (changed since): " + str(g))
            for op in left:
                say("    left as it is (changed since): " + describe(op))
            if not yes:
                continue
            if json.dumps(new, sort_keys=True) != json.dumps(data, sort_keys=True):   # true and 1 differ
                try:
                    write(path, new, seen)
                except (cs.Refused, OSError) as e:
                    say("%s: refused, %s" % (c["id"], e))
                    refused += 1
                    continue
            c["reverted"] = time.time()   # after the settings: a crash before this is redone harmlessly
            if left:
                c["left"] = [describe(op) for op in left]
            rec.save()
            say("    done")
        if not yes:
            say("Nothing was changed. Run it again with --yes to revert.")
    return 3 if refused else 0


def pin(var, item, on, say=print):
    with Record(var, True) as rec:
        pins = [p for p in rec.data["pins"] if not (isinstance(p, dict) and p.get("item") == item)]
        if on:
            pins.append({"item": item, "since": time.time()})
        rec.data["pins"] = pins
        rec.save()
    say("%s %s: barograph claude tune %s." % ("Pinned" if on else "Unpinned", item,
                                                "always keeps it" if on else "may advise switching it off again"))
    return 0


def main():
    p = argparse.ArgumentParser(description="Apply or revert what barograph claude tune recommends.")
    sub = p.add_subparsers(dest="cmd")
    a = sub.add_parser("apply")
    a.add_argument("--project", action="append", help="a project label from the report (repeatable); default: every project")
    a.add_argument("--everywhere", action="store_true", help="also apply the off-everywhere settings to your user settings")
    a.add_argument("--days", type=int, default=30)
    a.add_argument("--yes", action="store_true", help="write; without it, only show what would change")
    a.add_argument("--plan", metavar="CODE", help="with --yes: write only if the edits are the ones the preview with this code showed")
    r = sub.add_parser("revert")
    r.add_argument("id", nargs="?")
    r.add_argument("--all", action="store_true")
    r.add_argument("--yes", action="store_true")
    for name in ("pin", "unpin"):
        sub.add_parser(name).add_argument("item")
    x = sub.add_parser("experiment").add_subparsers(dest="action")
    s = x.add_parser("start")
    s.add_argument("--project", required=True, help="a project label from the report")
    s.add_argument("setting", help="effortLevel=VALUE or model=VALUE")
    s.add_argument("--days", type=int, default=30)
    s.add_argument("--yes", action="store_true")
    s.add_argument("--plan", metavar="CODE", help="with --yes: start only what the preview with this code showed")
    t = x.add_parser("stop")
    t.add_argument("id")
    t.add_argument("--keep", choices=("a", "b"), help="keep this arm's value instead of unsetting it")
    t.add_argument("--yes", action="store_true")
    sub.add_parser("flip", help=argparse.SUPPRESS)
    args = p.parse_args()
    claude_dir = ct.claude_report.claude_dir()
    try:
        var = ct.claude_report.locate()["var"]
        if args.cmd == "apply":
            if args.plan is not None and not args.yes:
                p.error("--plan goes with --yes")
            if not 1 <= args.days <= 400:
                p.error("--days must be between 1 and 400")
            return apply(claude_dir, os.path.expanduser("~"), var, args.days, args.project, args.everywhere, args.yes,
                         expected=args.plan)
        if args.cmd == "revert":
            if bool(args.id) == args.all:
                p.error("give a change id, or --all")
            return revert(claude_dir, var, args.id, args.yes)
        if args.cmd == "flip":
            return flip(claude_dir, var, sys.stdin.read(MAX_HOOK_INPUT + 1))
        if args.cmd == "experiment" and args.action == "start":
            key, eq, value = args.setting.partition("=")
            if args.plan is not None and not args.yes:
                p.error("--plan goes with --yes")
            if not eq or not 1 <= args.days <= 400:
                p.error("give effortLevel=VALUE or model=VALUE, and --days between 1 and 400")
            return experiment_start(claude_dir, os.path.expanduser("~"), var, args.project, key, value, args.yes,
                                    days=args.days, expected=args.plan)
        if args.cmd == "experiment" and args.action == "stop":
            return revert(claude_dir, var, args.id, args.yes, keep=args.keep)
        if args.cmd in ("pin", "unpin"):
            if not args.item or len(args.item) > ct.MAX_LABEL:
                p.error("give an item name from the report")
            return pin(var, args.item, args.cmd == "pin")
        p.print_help()
        return 2
    except (cs.Refused, ValueError) as e:   # ValueError: Claude Code's folder is outside your home folder
        print("barograph claude tune: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
