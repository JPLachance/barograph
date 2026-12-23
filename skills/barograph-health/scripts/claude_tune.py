#!/usr/bin/env python3
"""barograph claude tune: which MCP servers, claude.ai connectors, plugins and
skills ride along in every request of each project without being used there,
which setting removes each one, and what that is worth per month. Also: would
the other prompt-cache lifetime (5 minutes or 1 hour) have cost less.

Read-only: it reads Claude Code's session files and configuration and prints a
report; it writes nothing, changes no setting and applies no recommendation.
It keeps names and sizes only (tool, server, skill, plugin and agent names,
project folder labels): no message text, commands, file paths or session ids.

Dollars are Claude Code's own estimates at each model's rate in the window,
read from barograph's VictoriaMetrics through claude_report (127.0.0.1, no
proxy, password from the netrc file). Without it, figures are priced tokens
(uncached-input equivalents). The switches are the ones measured to remove
each item: see references/claude-tune.md. Standard library only; Python 3.9+.

Usage: python3 -I claude_tune.py [--days 30] [--json]
"""
import argparse
import json
import math
import os
import re
import stat
import sys
import time
from datetime import datetime
from pathlib import Path

sys.dont_write_bytecode = True   # leave no __pycache__ in the skill folder
sys.path.insert(0, str(Path(__file__).resolve().parent))
import claude_report  # noqa: E402  (and through it health_report's VictoriaMetrics client)

# --- Limits (tests set them tiny) ------------------------------------------------------
MAX_FILES = 5000              # session files read
MAX_LINE_BYTES = 16 << 20     # longer lines are skipped and counted, as the reader does
MAX_NODES_PER_FILE = 100000   # lines kept to rebuild a request's context, as ContextTracker
MAX_MEMOS_PER_FILE = 256
MAX_SHAPES = 64
MAX_TOOLS_PER_SHAPE = 4096
MAX_PROJECTS = 200
MAX_ITEMS = 2000              # items (and uses) kept per project
MAX_REQUEST_KEYS = 2000000
MAX_CONFIG_BYTES = 4 << 20
MAX_LABEL = 128
MAX_BLOCKS = 500   # content blocks of one user line read for quality signals

# --- Rules ----------------------------------------------------------------------------
MIN_SESSIONS, MIN_DAYS, EVERYWHERE_DAYS = 10, 14, 30
DAY = 86400.0

# --- ContextTracker's constants and order of parts --------------------------------------
FIXED_TPC, HISTORY_TPC, SIGNATURE_TPC, IMAGE_TOKENS = 0.43, 0.39, 0.37, 1500.0
WEIGHTS = {"input": 1.0, "cache_write_5m": 1.25, "cache_write_1h": 2.0}
OUTPUT_WEIGHT = 5.0
read_weight = claude_report.cache_read_weight   # cache reads: by model
(SYSTEM_PROMPT, TOOLS_BUILTIN, TOOLS_MCP, LISTINGS, MEMORY, REMINDERS, FILES, SKILLS, USER_TEXT, ASSISTANT_TEXT,
 THINKING, TOOL_CALLS, TOOL_RESULTS, IMAGES, COMPACT_SUMMARY, OTHER, UNATTRIBUTED) = range(17)
N_CATEGORIES = 17
LATE = 10 ** 9   # skill and agent entries sort after tool-keyed ones (ContextTracker leaves them unkeyed)
KEEP = "keep: used here"
PINNED = "keep: pinned"
ALREADY_OFF = "already off in your settings"
MEASURE_DAYS = 7   # a change is judged after a week


def clean(s, default="none"):
    """UsageStore.clean: at most 128 characters, control characters replaced."""
    if not isinstance(s, str) or not s:
        return default
    out = []
    for c in s[:MAX_LABEL]:
        o = ord(c)
        out.append("_" if o < 0x20 or o == 0x7F or 0x80 <= o <= 0x9F or o in (0x2028, 0x2029) else c)
    return "".join(out)


def prefix_form(server):
    """A server name as Claude Code writes it in mcp__<server>__<tool>."""
    return "".join(c if c.isascii() and (c.isalnum() or c in "_-") else "_" for c in server)


def folder_name(path):
    """Claude Code's folder name for a path: every character but an ASCII letter or digit becomes '-'."""
    return "".join(c if c.isascii() and c.isalnum() else "-" for c in path)


def project_label(folder, home):
    """Projects.label(forFolder:): the folder name without the home folder's prefix."""
    prefix = folder_name(home)
    if folder == prefix:
        return "home"
    if folder.startswith(prefix + "-"):
        folder = folder[len(prefix) + 1:]
    return clean(folder, "unknown")


def server_of(name):
    if not name.startswith("mcp__"):
        return "builtin"
    rest = name[5:]
    i = rest.find("__")
    return clean(rest if i < 0 else rest[:i])


def text_length(s):
    return float(len(s)) if isinstance(s, str) else 0.0


def json_length(v):
    """ContextTracker.jsonLength: JSON with ', ' and ': ' and non-ASCII escaped."""
    try:
        return float(len(json.dumps(v, ensure_ascii=True)))
    except (TypeError, ValueError, RecursionError):
        return 4.0


def number(v):
    """A usage count: an int or float that is not a bool, finite and >= 0; else None."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    v = float(v)
    return v if math.isfinite(v) and v >= 0 else None


def timestamp(s):
    if not isinstance(s, str) or len(s) > 40:
        return None
    s = s.strip().replace("Z", "+00:00")
    for fmt in ("%Y-%m-%dT%H:%M:%S.%f%z", "%Y-%m-%dT%H:%M:%S%z"):
        try:
            return datetime.strptime(s, fmt).timestamp()
        except ValueError:
            pass
    return None


# --- Reading files: owned, never through a link, line by line ----------------------------

def owned_dir(path, follow):
    try:
        st = os.stat(path) if follow else os.lstat(path)
    except OSError:
        return False
    return stat.S_ISDIR(st.st_mode) and st.st_uid == os.geteuid()


def list_dir(path):
    try:
        return sorted(os.listdir(path))
    except OSError:
        return []


def written_since(path, since):
    """False only for a file last written before since (it holds no request of the
    window); a file that can't be checked is listed, and counted when it fails to open."""
    try:
        return os.lstat(path).st_mtime >= since
    except OSError:
        return True


def session_files(root, stats, since=None, over=None):
    """(project folder, session, relative path, is subagent) for every session file
    written since the start of the window: <project>/<session>.jsonl and
    <project>/<session>/subagents/*.jsonl. The projects folder may be a link
    (dotfiles) but must be owned; nothing under it is followed. Older files don't
    count toward MAX_FILES, so they can't crowd out the window's; over counts, per
    project folder, the files past it."""
    out = []
    if not owned_dir(root, follow=True):
        return out
    for project in list_dir(root):
        if not owned_dir(os.path.join(root, project), follow=False):
            continue
        for entry in list_dir(os.path.join(root, project)):
            if entry.endswith(".jsonl") and ".orphaned-" not in entry:
                found = [(project, entry[:-6], os.path.join(project, entry), False)]
            elif owned_dir(os.path.join(root, project, entry), False) and \
                    owned_dir(os.path.join(root, project, entry, "subagents"), False):
                found = [(project, entry, os.path.join(project, entry, "subagents", f), True)
                         for f in list_dir(os.path.join(root, project, entry, "subagents")) if f.endswith(".jsonl")]
            else:
                continue
            for x in found:
                if since is not None and not written_since(os.path.join(root, x[2]), since):
                    continue
                if len(out) >= MAX_FILES:
                    stats["files_over_cap"] += 1
                    if over is not None:
                        over[project] = over.get(project, 0) + 1
                else:
                    out.append(x)
    return out


def written_at(path):
    try:
        return os.lstat(path).st_mtime
    except OSError:
        return 0.0


def open_owned(path, follow=False):
    """(read-only file object, size, mtime) for a regular file this user owns, or
    None. Without follow, a link is refused (O_NOFOLLOW)."""
    flags = os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0) | (0 if follow else os.O_NOFOLLOW)
    try:
        fd = os.open(path, flags)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():
            os.close(fd)
            return None
        return os.fdopen(fd, "rb"), st.st_size, st.st_mtime
    except OSError:
        os.close(fd)
        return None


def lines(f, size, stats):
    """The file's complete JSON-object lines, up to the size it had when opened.
    Lines over MAX_LINE_BYTES, malformed lines and a last line without its newline
    (still being written, or the file was cut) are skipped and counted."""
    left = size
    while left > 0:
        raw = f.readline(min(MAX_LINE_BYTES + 1, left))
        if not raw:
            stats["lines_cut_short"] += 1   # the file shrank while it was read
            return
        left -= len(raw)
        if not raw.endswith(b"\n"):
            if len(raw) > MAX_LINE_BYTES:
                stats["lines_over_cap"] += 1
                while left > 0:   # skip to the end of the long line
                    rest = f.readline(min(1 << 20, left))
                    if not rest:
                        return
                    left -= len(rest)
                    if rest.endswith(b"\n"):
                        break
                continue
            stats["lines_half_written"] += 1
            return
        try:
            obj = json.loads(raw)
        except (ValueError, RecursionError):
            stats["lines_malformed"] += 1
            continue
        if isinstance(obj, dict):
            yield obj
        else:
            stats["lines_malformed"] += 1


def read_json(path):
    """A small configuration file as a JSON object, or None when missing, not this
    user's, too big or malformed."""
    opened = open_owned(path, follow=True)
    if not opened:
        return None
    f, size, _ = opened
    with f:
        if size > MAX_CONFIG_BYTES:
            return None
        try:
            v = json.loads(f.read(MAX_CONFIG_BYTES + 1))
        except (ValueError, RecursionError):
            return None
    return v if isinstance(v, dict) else None


# --- What rode along: a port of ContextTracker's ledger ------------------------------------

class Sums(object):
    __slots__ = ("cats", "keyed", "complete")

    def __init__(self):
        self.cats = [0.0] * N_CATEGORIES
        self.keyed = {}   # (category, key) -> history-equivalent characters
        self.complete = True

    def add_parts(self, parts):
        for c, key, chars in parts:
            self.cats[c] += chars
            if key is not None:
                self.keyed[(c, key)] = self.keyed.get((c, key), 0.0) + chars

    def add(self, o):
        for i in range(N_CATEGORIES):
            self.cats[i] += o.cats[i]
        for k, v in o.keyed.items():
            self.keyed[k] = self.keyed.get(k, 0.0) + v
        self.complete = self.complete and o.complete


class Node(object):
    __slots__ = ("parent", "is_request", "parts")

    def __init__(self, parent, is_request=False, parts=()):
        self.parent, self.is_request, self.parts = parent, is_request, parts


class Ledger(object):
    """One file's lines, as ContextTracker's FileLedger."""

    def __init__(self):
        self.nodes, self.memos, self.totals, self.memo_order = {}, {}, {}, []
        self.request_shapes, self.tool_uses, self.responses = {}, {}, set()

    def add(self, uid, node):
        if uid not in self.nodes and len(self.nodes) >= MAX_NODES_PER_FILE:
            self.nodes.clear()
            self.memos.clear()
            self.totals.clear()
            del self.memo_order[:]
        self.nodes[uid] = node

    def walk(self, start):
        """The context of a request whose parent line is start: (newer, older, the cached
        input of the request before)."""
        newer, older = Sums(), Sums()
        first, previous_total, q, steps = True, None, start, 0
        while q is not None:
            steps += 1
            node = self.nodes.get(q)
            if node is None or steps > MAX_NODES_PER_FILE:
                newer.complete = False
                break
            (newer if first else older).add_parts(node.parts)
            if node.is_request:
                if first:
                    previous_total = self.totals.get(q)
                first = False
                memo = self.memos.get(q)
                if memo is not None:
                    older.add(memo)
                    break
            q = node.parent
        return newer, older, previous_total

    def remember(self, uid, context):
        self.memos[uid] = context
        self.memo_order.append(uid)
        if len(self.memo_order) > MAX_MEMOS_PER_FILE:
            old = self.memo_order.pop(0)
            self.memos.pop(old, None)
            self.totals.pop(old, None)


def attachment_category(t):
    if t in ("deferred_tools_delta", "deferred_tools_record", "skill_listing", "agent_listing_delta",
             "mcp_instructions_delta", "advisor_tool"):
        return LISTINGS
    if t in ("instructions", "nested_memory"):
        return MEMORY
    if t in ("file", "edited_text_file", "compact_file_reference", "edited_image_file", "pdf_reference"):
        return FILES
    if t in ("invoked_skills", "skill_mention"):
        return SKILLS
    if t == "queued_command":
        return USER_TEXT
    return REMINDERS


def skill_entries(content, names):
    """Each skill's share of a skill_listing's text: an entry starts at a line
    '- <name>: ', '- <name> (' or '- <name>' alone, and runs to the next entry."""
    starts = []
    for n in names:
        if not isinstance(n, str) or not n:
            continue
        for pat in ("- " + n + ":", "- " + n + " (", "- " + n + "\n"):
            if content.startswith(pat):
                starts.append((0, n))
                break
            i = content.find("\n" + pat)
            if i >= 0:
                starts.append((i + 1, n))
                break
        else:
            if content == "- " + n or content.endswith("\n- " + n):
                starts.append((len(content) - len(n) - 2, n))
    starts.sort()
    return [(n, float((starts[k + 1][0] if k + 1 < len(starts) else len(content)) - i))
            for k, (i, n) in enumerate(starts)]


class Tracker(object):
    """Mirrors ContextTracker: the same parts, sizes, order and split of kinds, for
    the items tune prices (MCP servers, skills, plugin agents)."""

    def __init__(self):
        self.index = {}         # tool name (or "\x01" + server, for instructions) -> first-seen order
        self.shapes = {}
        self.definition_chars = {}
        self.item_of = {}       # key -> ("server", name) | ("skill", name) | ("agent", name)
        self.late = {}

    def tool_key(self, raw):
        name = clean(raw)
        if name not in self.index:
            self.index[name] = len(self.index) + 1
            if name.startswith("mcp__"):
                self.item_of[self.index[name]] = ("server", server_of(name))
        return self.index[name]

    def instructions_key(self, server):
        form = clean(prefix_form(server))
        k = "\x01" + form
        if k not in self.index:
            self.index[k] = len(self.index) + 1
            self.item_of[self.index[k]] = ("server", form)
        return self.index[k]

    def late_key(self, kind, name):
        k = (kind, clean(name))
        if k not in self.late:
            self.late[k] = LATE + len(self.late)
            self.item_of[self.late[k]] = k
        return self.late[k]

    def shape(self, obj):
        h, s = obj.get("shapeHash"), obj.get("shape")
        if not isinstance(h, str) or not isinstance(s, dict) or h in self.shapes:
            return
        system = sum(text_length(b.get("text")) for b in s.get("system") if isinstance(b, dict)) \
            if isinstance(s.get("system"), list) else 0.0
        defs = []
        for t in (s.get("tools") if isinstance(s.get("tools"), list) else [])[:MAX_TOOLS_PER_SHAPE]:
            if not isinstance(t, dict) or not isinstance(t.get("name"), str):
                continue
            key = self.tool_key(t["name"])
            chars = json_length(t)
            defs.append((clean(t["name"]), key, chars, t.get("defer_loading") is True))
            self.definition_chars[key] = chars
        if len(self.shapes) >= MAX_SHAPES:
            self.shapes.clear()
        self.shapes[h] = (system, defs)

    def user_parts(self, obj, led):
        msg = obj.get("message")
        if not isinstance(msg, dict):
            return []
        meta, summary = obj.get("isMeta") is True, obj.get("isCompactSummary") is True
        parts = []

        def text(s):
            if summary:
                c = COMPACT_SUMMARY
            elif s.startswith("<system-reminder>") or s.startswith("\n<system-reminder>"):
                c = REMINDERS
            elif meta:
                c = SKILLS if s.startswith("Base directory for this skill") else REMINDERS
            else:
                c = USER_TEXT
            parts.append((c, None, text_length(s)))
        content = msg.get("content")
        if isinstance(content, str):
            text(content)
            return parts
        for b in content if isinstance(content, list) else []:
            if not isinstance(b, dict):
                continue
            t = b.get("type")
            if t == "text":
                text(b.get("text") if isinstance(b.get("text"), str) else "")
            elif t == "tool_result":
                if not (isinstance(b.get("tool_use_id"), str) and b["tool_use_id"] in led.tool_uses):
                    self.tool_key("unknown")
                chars = 0.0
                c = b.get("content")
                if isinstance(c, str):
                    chars = text_length(c)
                else:
                    for z in c if isinstance(c, list) else []:
                        zt = z.get("type") if isinstance(z, dict) else None
                        if zt == "text":
                            chars += text_length(z.get("text"))
                        elif zt == "image":
                            parts.append((IMAGES, None, IMAGE_TOKENS / HISTORY_TPC))
                        elif zt == "tool_reference":
                            found = self.tool_key(z["tool_name"]) if isinstance(z.get("tool_name"), str) else None
                            chars += self.definition_chars.get(found, 300.0) * FIXED_TPC / HISTORY_TPC
                        else:
                            chars += json_length(z)
                parts.append((TOOL_RESULTS, None, chars))
            elif t == "image":
                parts.append((IMAGES, None, IMAGE_TOKENS / HISTORY_TPC))
            else:
                parts.append((OTHER, None, json_length(b)))
        return parts

    def attachment_parts(self, obj):
        a = obj.get("attachment") if isinstance(obj.get("attachment"), dict) else {}
        t = a.get("type") if isinstance(a.get("type"), str) else ""
        chars = 0.0
        for r in obj.get("rendered") if isinstance(obj.get("rendered"), list) else []:
            if isinstance(r, dict) and "content" in r:
                c = r["content"]
                chars += text_length(c) if isinstance(c, str) else json_length(c)
        if chars <= 0:
            return []
        category = attachment_category(t)
        entries = []
        if t == "deferred_tools_delta":
            for name, line in zip(a.get("addedNames") or [], a.get("addedLines") or []):
                if isinstance(name, str):
                    entries.append((LISTINGS, self.tool_key(name), text_length(line) + 1))
            for d in a.get("surfacedDefinitions") or []:
                if isinstance(d, dict) and isinstance(d.get("name"), str):
                    key = self.tool_key(d["name"])
                    mcp = d["name"].startswith("mcp__")
                    entries.append((TOOLS_MCP if mcp else TOOLS_BUILTIN, key if mcp else None,
                                    json_length(d.get("definition", "")) + text_length(d.get("listing"))))
        elif t == "mcp_instructions_delta":
            for name, block in zip(a.get("addedNames") or [], a.get("addedBlocks") or []):
                if isinstance(name, str):
                    entries.append((LISTINGS, self.instructions_key(name), text_length(block)))
        elif t == "skill_listing" and isinstance(a.get("content"), str) and isinstance(a.get("names"), list):
            # ContextTracker keeps the skill list whole: tune splits it per skill, in the same place.
            for name, size in skill_entries(a["content"], a["names"]):
                entries.append((LISTINGS, self.late_key("skill", name), size))
        elif t == "agent_listing_delta":
            for name, line in zip(a.get("addedTypes") or [], a.get("addedLines") or []):
                if isinstance(name, str) and ":" in name:   # a plugin's agent
                    entries.append((LISTINGS, self.late_key("agent", name), text_length(line)))
        named = sum(e[2] for e in entries)
        if named <= 0:
            return [(category, None, chars)]
        scale = min(1.0, chars / named)
        parts = [(c, k, size * scale) for c, k, size in entries]
        if chars > named:
            parts.append((category, None, chars - named))
        return parts

    def assistant_parts(self, msg, led):
        parts, uses = [], []
        for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
            if not isinstance(b, dict):
                continue
            t = b.get("type")
            if t == "text":
                parts.append((ASSISTANT_TEXT, None, text_length(b.get("text"))))
            elif t in ("thinking", "redacted_thinking"):
                sig = b.get("signature", b.get("data"))
                parts.append((THINKING, None, max(text_length(b.get("thinking")),
                                                  text_length(sig) * SIGNATURE_TPC / HISTORY_TPC)))
            elif t == "tool_use":
                name = b.get("name") if isinstance(b.get("name"), str) else None
                parts.append((TOOL_CALLS, None, text_length(name) + json_length(b.get("input", ""))))
                key = self.tool_key(name or "unknown")
                if isinstance(b.get("id"), str):
                    led.tool_uses[b["id"]] = key
                uses.append((name, b.get("input")))
            else:
                parts.append((OTHER, None, json_length(b)))
        return parts, uses

    def split(self, newer, older, shape, read, w1h, w5m, inp, previous_total, model=""):
        """ContextTracker.record: {item: (tokens, priced tokens)} in this request, and its coverage."""
        segments = []   # (category, key, estimate)
        complete = newer.complete and older.complete
        if shape is not None:
            system, defs = shape
            for name, key, chars, deferred in defs:
                if deferred:
                    continue
                mcp = name.startswith("mcp__")
                segments.append((TOOLS_MCP if mcp else TOOLS_BUILTIN, key if mcp else None, chars * FIXED_TPC))
            segments.append((SYSTEM_PROMPT, None, system * FIXED_TPC))
        gap_index = len(segments)
        for sums in (older, newer):
            for c in range(N_CATEGORIES):
                if sums.cats[c] <= 0:
                    continue
                untracked = sums.cats[c]
                for (_, key), chars in sorted((kv for kv in sums.keyed.items() if kv[0][0] == c),
                                              key=lambda kv: kv[0][1]):
                    segments.append((c, key, chars * HISTORY_TPC))
                    untracked -= chars
                if untracked > 0.5:
                    segments.append((c, None, untracked * HISTORY_TPC))
        total = read + w1h + w5m + inp
        estimate = sum(s[2] for s in segments)
        coverage = "no_shape" if shape is None else "full" if complete else "partial"
        scale = 1.0
        if coverage == "full" and estimate > 0:
            scale = total / estimate
        elif estimate > total:
            scale = total / estimate
        elif total - estimate > 0:
            segments.insert(0 if shape is None else gap_index, (UNATTRIBUTED, None, total - estimate))
        rewrite = max(0.0, min(w1h + w5m, (previous_total or 0.0) - read))
        bounds = [(read_weight(model), read)]
        for weight, size, start in ((WEIGHTS["cache_write_1h"], w1h, 0.0), (WEIGHTS["cache_write_5m"], w5m, w1h)):
            again = max(0.0, min(size, rewrite - start))
            bounds += [(weight, again), (weight, size - again)]
        bounds.append((WEIGHTS["input"], inp))
        items, position = {}, 0.0
        for c, key, est in segments:
            start = position
            end = position + est * (1.0 if c == UNATTRIBUTED else scale)
            kind_start, priced, counted = 0.0, 0.0, 0.0
            for weight, size in bounds:
                overlap = max(0.0, min(end, kind_start + size) - max(start, kind_start))
                if overlap > 0:
                    priced += overlap * weight
                    counted += overlap
                    start += overlap
                kind_start += size
            position = end
            item = self.item_of.get(key) if key is not None else None
            if item is not None:
                t, p = items.get(item, (0.0, 0.0))
                items[item] = (t + counted, p + priced)
        return items, coverage


# --- Reading every session file once --------------------------------------------------------

# Complete lines lines() could not read: a use in one would be missed. A last line
# still being written (half written, or cut short by a rewrite) is the newest and
# is read on the next run, so it doesn't count.
LINE_SKIPS = ("lines_malformed", "lines_over_cap")


class Scan(object):
    def __init__(self, claude_dir, now, days):
        self.root = os.path.join(claude_dir, "projects")
        self.now, self.start = now, now - days * DAY
        self.stats = {k: 0 for k in ("files", "files_unreadable", "files_over_cap", "lines_malformed",
                                     "lines_over_cap", "lines_half_written", "lines_cut_short",
                                     "requests_over_cap", "projects_over_cap", "items_over_cap")}
        self.tracker = Tracker()
        self.requests = {}        # response key -> request (each request counted once, in every file)
        self.projects = {}        # folder -> what its requests carried and used
        self.conversations = {}   # (folder, session) -> [(time, read, w1h, w5m, input, model)]
        self.subagents = {}       # (folder, session, file) -> the same, for each subagent's conversation
        self.boundaries = {}      # (folder, session) -> times of its compactions
        self.session_stats = {}   # (folder, session) -> counts for experiments (session_stat)
        self.counted = set()      # uuids of lines already counted: a resumed session's file repeats them
        self.instruction_names = set()   # MCP servers as configured, from their instructions
        self.unread_by_folder = {}
        self.session_first = {}   # (folder, session) -> its earliest line: when it started, even before the window       # folder -> files and lines of it that could not be read

    def project(self, folder):
        p = self.projects.get(folder)
        if p is None:
            if len(self.projects) >= MAX_PROJECTS:
                self.stats["projects_over_cap"] += 1
                return None
            p = self.projects[folder] = {"sessions": set(), "first": None, "requests": 0, "uses": {}, "cwd": None,
                                         "folder": folder, "ambiguous": False, "last_use": {}}
        return p

    def run(self):
        # Oldest-written first: a resumed session's file copies the lines before it, and
        # a line or request is counted for the file read first, so it stays the original's.
        files = session_files(self.root, self.stats, self.start, self.unread_by_folder)
        for folder, session, rel, sub in sorted(files, key=lambda x: (written_at(os.path.join(self.root, x[2])), x[2])):
            path = os.path.join(self.root, rel)
            opened = open_owned(path)
            if opened is None:
                self.stats["files_unreadable"] += 1   # gone since it was listed, a link, or not this user's
                self.unread(folder, 1)
                continue
            f, size, mtime = opened
            with f:
                if mtime < self.start:
                    continue   # last written before the window: no request of it is in the window
                self.stats["files"] += 1
                before = self.lines_skipped()
                try:
                    self.read_file(f, size, folder, session, rel if sub else False)   # rel: in memory only
                except (OSError, MemoryError):
                    self.stats["files_unreadable"] += 1
                    self.unread(folder, 1)
                self.unread(folder, self.lines_skipped() - before)
        return self

    def lines_skipped(self):
        return sum(self.stats[k] for k in LINE_SKIPS)

    def unread(self, folder, n):
        """A file or line of this project tune could not read: a use in it would be
        missed, so the project gets no advice."""
        if n > 0:
            self.unread_by_folder[folder] = self.unread_by_folder.get(folder, 0) + n

    def read_file(self, f, size, folder, session, sub):
        led, tr = Ledger(), self.tracker
        proj = self.project(folder)
        if proj is None:
            return
        conv = self.subagents.setdefault((folder, session, sub), []) if sub else \
            self.conversations.setdefault((folder, session), [])
        for obj in lines(f, size, self.stats):
            t = obj.get("type")
            cwd = obj.get("cwd")
            if isinstance(cwd, str) and cwd != proj["cwd"]:
                if proj["cwd"] is None:
                    proj["cwd"] = cwd
                elif folder_name(cwd) == folder:
                    if folder_name(proj["cwd"]) == folder:
                        # Claude Code names the folder after the project's path, and "/" and
                        # "-" both become "-": two projects share it, and advice for one
                        # could be written into the other.
                        proj["ambiguous"] = True
                    else:
                        proj["cwd"] = cwd   # the first was a subfolder: this is the project's own
            if not sub:
                ts = timestamp(obj.get("timestamp"))
                k = (folder, session)
                if ts is not None and (k not in self.session_first or ts < self.session_first[k]):
                    self.session_first[k] = ts
            if t == "api-request-shape":
                tr.shape(obj)
                continue
            if t == "api-request":
                if isinstance(obj.get("id"), str) and isinstance(obj.get("shapeHash"), str):
                    led.request_shapes[obj["id"]] = obj["shapeHash"]
                continue
            uid = obj.get("uuid")
            if not isinstance(uid, str):
                continue
            parent = obj.get("parentUuid") if isinstance(obj.get("parentUuid"), str) else None
            if t == "assistant":
                self.assistant(obj, led, uid, parent, proj, session, sub, conv)
            elif t == "user":
                led.add(uid, Node(parent, parts=tr.user_parts(obj, led)))
                self.typed(obj, proj)
                if self.in_window(obj) and self.first_time(uid):
                    self.user_signals(obj, self.session_stat(folder, session))
            elif t == "attachment":
                led.add(uid, Node(parent, parts=tr.attachment_parts(obj)))
                a = obj.get("attachment")
                if isinstance(a, dict) and a.get("type") == "mcp_instructions_delta":
                    for n in a.get("addedNames") or []:
                        if isinstance(n, str) and len(self.instruction_names) < MAX_ITEMS:
                            self.instruction_names.add(clean(n))
            elif t == "system" and obj.get("subtype") == "compact_boundary":
                led.add(uid, Node(None))   # a compaction starts a new context, whatever its parent
                ts = timestamp(obj.get("timestamp"))
                if not sub and ts is not None and self.in_window(obj) and self.first_time(uid):
                    b = self.boundaries.setdefault((folder, session), [])
                    if len(b) < MAX_MEMOS_PER_FILE:
                        b.append(ts)
                    self.session_stat(folder, session)["compactions"] += 1
            else:
                led.add(uid, Node(parent))

    def first_time(self, uid):
        """Whether a line is counted for the first time (by its uuid, kept to a cap)."""
        if uid in self.counted or len(self.counted) >= MAX_REQUEST_KEYS:
            return False
        self.counted.add(uid)
        return True

    def session_stat(self, folder, session):
        s = self.session_stats.get((folder, session))
        if s is None:
            s = self.session_stats[(folder, session)] = {"start": None, "requests": 0, "tool_calls": 0, "tool_errors": 0,
                                                         "rejects": 0, "interrupts": 0, "compactions": 0,
                                                         "effort": {}, "model": {}}
        return s

    def user_signals(self, obj, s):
        """Quality signals a user line carries: a tool's error, a rejected permission,
        an interruption. Counts only; nothing of the text is kept."""
        pd = obj.get("permissionDecision")
        if isinstance(pd, dict) and pd.get("decision") == "reject":
            s["rejects"] += 1
        msg = obj.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        blocks = content if isinstance(content, list) else [{"type": "text", "text": content}]
        for b in blocks[:MAX_BLOCKS]:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "tool_result":
                s["tool_calls"] += 1
                s["tool_errors"] += b.get("is_error") is True
            elif b.get("type") == "text" and isinstance(b.get("text"), str) \
                    and b["text"].startswith("[Request interrupted"):
                s["interrupts"] += 1

    def in_window(self, obj):
        ts = timestamp(obj.get("timestamp"))
        return ts is not None and self.start <= ts <= self.now + 300

    def use(self, proj, what, ts=None):
        if what in proj["uses"] or len(proj["uses"]) < MAX_ITEMS:
            proj["uses"][what] = proj["uses"].get(what, 0) + 1
            if ts is not None and ts > proj["last_use"].get(what, 0.0):
                proj["last_use"][what] = ts
        else:
            self.stats["items_over_cap"] += 1
            self.unread(proj["folder"], 1)

    def typed(self, obj, proj):
        """A /name the person typed: Claude Code writes <command-name>/name</command-name>.
        Counted wherever it is in a file tune reads, even before the window: an item
        used in a conversation still going on is not unused."""
        msg = obj.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if isinstance(content, str):
            texts = [content]
        elif isinstance(content, list):
            texts = [b["text"] for b in content if isinstance(b, dict) and isinstance(b.get("text"), str)]
        else:
            texts = []
        for s in texts:
            i = s.find("<command-name>/")
            j = s.find("</command-name>", i) if i >= 0 else -1
            name = s[i + 15:j] if i >= 0 and 0 < j - i - 15 <= MAX_LABEL else ""
            if name and " " not in name:
                self.use(proj, ("typed", clean(name)), timestamp(obj.get("timestamp")))

    def tool_use(self, proj, name, inp, ts=None):
        if not isinstance(name, str):
            return
        if name.startswith("mcp__"):
            self.use(proj, ("server", server_of(clean(name))), ts)
        elif name == "Skill" and isinstance(inp, dict) and isinstance(inp.get("skill"), str):
            self.use(proj, ("skill", clean(inp["skill"])), ts)
        elif name in ("Agent", "Task") and isinstance(inp, dict) and isinstance(inp.get("subagent_type"), str):
            self.use(proj, ("agent", clean(inp["subagent_type"])), ts)

    def assistant(self, obj, led, uid, parent, proj, session, sub, conv):
        tr = self.tracker
        msg = obj.get("message")
        if not isinstance(msg, dict):
            led.add(uid, Node(parent))
            return
        parts, uses = tr.assistant_parts(msg, led)
        for name, inp in uses:   # before the window too, as for typed()
            self.tool_use(proj, name, inp, timestamp(obj.get("timestamp")))
        in_window = self.in_window(obj)
        usage, model = msg.get("usage"), msg.get("model")
        key = obj.get("requestRef") if isinstance(obj.get("requestRef"), str) else msg.get("id")
        if not isinstance(usage, dict) or model == "<synthetic>" or obj.get("isApiErrorMessage") is True \
                or not isinstance(key, str):
            led.add(uid, Node(parent, parts=parts))
            return
        if key in led.responses or key in self.requests:
            # Another line of a response already seen (or a copy of it in a resumed
            # session): only its output grows.
            led.add(uid, Node(parent, parts=parts))
            r = self.requests.get(key)
            out = number(usage.get("output_tokens"))
            if r is not None and out is not None and out > r["output"]:
                r["output"] = out
            return
        led.responses.add(key)
        newer, older, previous_total = led.walk(parent)
        led.add(uid, Node(parent, True, parts))
        context = Sums()
        context.add(older)
        context.add(newer)
        led.remember(uid, context)

        def n(k):
            return number(usage.get(k)) or 0.0
        read, written, inp = n("cache_read_input_tokens"), n("cache_creation_input_tokens"), n("input_tokens")
        split = usage.get("cache_creation") if isinstance(usage.get("cache_creation"), dict) else {}
        w1h = min(written, number(split.get("ephemeral_1h_input_tokens")) or 0.0)
        led.totals[uid] = read + written   # what the cache held after it
        if not in_window or read + written + inp <= 0:
            return
        if len(self.requests) >= MAX_REQUEST_KEYS:
            self.stats["requests_over_cap"] += 1
            return
        shape_hash = led.request_shapes.get(key)
        model = clean(model)
        items, coverage = tr.split(newer, older, tr.shapes.get(shape_hash) if shape_hash else None,
                                   read, w1h, written - w1h, inp, previous_total, model)
        if coverage == "partial":
            self.unread(proj["folder"], 1)   # part of its context was not seen: a use in it could be missed
        ts = timestamp(obj.get("timestamp"))
        self.requests[key] = {
            "project": proj, "model": model, "items": items, "coverage": coverage, "time": ts, "session": session,
            "input_priced": read * read_weight(model) + w1h * WEIGHTS["cache_write_1h"]
            + (written - w1h) * WEIGHTS["cache_write_5m"] + inp * WEIGHTS["input"],
            "output": number(usage.get("output_tokens")) or 0.0}
        proj["requests"] += 1
        if not sub:
            proj["sessions"].add(session)
        proj["first"] = ts if proj["first"] is None else min(proj["first"], ts)
        s = self.session_stat(proj["folder"], session)
        s["requests"] += 1
        s["start"] = ts if s["start"] is None or (ts is not None and ts < s["start"]) else s["start"]
        if not sub and obj.get("isSidechain") is not True:   # the arm: what the main conversation ran with
            for k, v in (("effort", obj.get("effort")), ("model", obj.get("requestedModel") or model)):
                if isinstance(v, str) and len(v) <= MAX_LABEL and (v in s[k] or len(s[k]) < 8):
                    s[k][v] = s[k].get(v, 0) + 1
        if conv is not None and (sub or obj.get("isSidechain") is not True):
            conv.append((ts, read, w1h, written - w1h, inp, model))


# --- What is configured ------------------------------------------------------------------

def is_default_folder(as_set, home):
    """Whether Claude Code's folder, as configured, is the default ~/.claude. Compared
    as written, not resolved: a CLAUDE_CONFIG_DIR that is a link to ~/.claude is not
    the default to Claude Code."""
    def norm(p):
        return os.path.normpath(os.path.abspath(p))
    return norm(as_set) == norm(os.path.join(home, ".claude"))


def claude_json_path(claude_dir, home, default=None):
    """Where Claude Code keeps .claude.json: beside the default ~/.claude, inside any
    other folder (CLAUDE_CONFIG_DIR). default says which, for a claude_dir that is
    the resolved folder (claude_report.claude_dir); without it, claude_dir is taken
    as configured."""
    if default is None:
        default = is_default_folder(claude_dir, home)
    return os.path.join(home, ".claude.json") if default else os.path.join(claude_dir, ".claude.json")


def inventory(claude_dir, home, cwds, default=None):
    """Names only: personal skills, enabled plugins, MCP servers as configured."""
    skills = set(n for n in list_dir(os.path.join(claude_dir, "skills")) if not n.startswith("."))
    settings = read_json(os.path.join(claude_dir, "settings.json")) or {}
    enabled = settings.get("enabledPlugins") if isinstance(settings.get("enabledPlugins"), dict) else {}
    plugins = {}
    for k in enabled:
        if isinstance(k, str) and "@" in k:
            plugins.setdefault(k.split("@", 1)[0], k)
    servers = set()
    claude_json = read_json(claude_json_path(claude_dir, home, default)) or {}
    scopes = [claude_json]
    if isinstance(claude_json.get("projects"), dict):
        scopes += [p for p in claude_json["projects"].values() if isinstance(p, dict)]
    for cwd in cwds:
        scopes.append(read_json(os.path.join(cwd, ".mcp.json")) or {})
    for scope in scopes:
        if isinstance(scope.get("mcpServers"), dict):
            servers.update(n for n in scope["mcpServers"] if isinstance(n, str))
    return {"skills": skills, "plugins": plugins, "servers": servers}


# --- Items, rules and money ------------------------------------------------------------------

def plugins_of(inv, names):
    """Plugin names: enabled ones, and those whose MCP servers gave instructions
    (configured as plugin:<plugin>:<server>)."""
    found = set(inv["plugins"])
    found.update(n.split(":")[1] for n in names if n.startswith("plugin:") and n.count(":") >= 2)
    return found


def classify(item, plugins):
    """(name, kind) for a piece that rode along: a plugin's pieces count as the plugin."""
    kind, name = item
    if kind == "server":
        for p in sorted(plugins, key=len, reverse=True):
            if name.startswith("plugin_" + prefix_form(p) + "_"):
                return p, "plugin"
        if name.startswith("plugin_"):
            return name, "plugin server"   # its plugin is not named anywhere tune can read
        return name, "connector" if name.startswith("claude_ai_") else "MCP server"
    if ":" in name and name.split(":", 1)[0] in plugins:
        return name.split(":", 1)[0], "plugin"
    return name, kind


def used(uses, name, kind, typed=True):
    """How often an item was used: called by Claude, or (with typed) started by a /name."""
    if kind in ("connector", "MCP server", "plugin server"):
        return uses.get(("server", name), 0)
    if kind == "plugin":
        return sum(v for (k, n), v in uses.items()
                   if (k == "server" and n.startswith("plugin_" + prefix_form(name) + "_"))
                   or (k in ("skill", "agent", "typed") and ":" in n and n.split(":", 1)[0] == name))
    return uses.get((kind, name), 0) + (uses.get(("typed", name), 0) if typed else 0)


OWN_SKILLS = ("barograph-health", "barograph-optimize")   # barograph claude enable links them: never advised off


def decide(uses, name, kind, inv, names, pins=()):
    """(settings or None, words) for one item in one scope. A pinned item and any use
    keep it, except a personal skill only ever typed: user-invocable-only removes its
    description and keeps /name working (phase 0)."""
    if name in pins:
        return None, PINNED
    if used(uses, name, kind, typed=False) or (kind == "skill" and name in OWN_SKILLS):
        return None, KEEP
    if used(uses, name, kind) and not (kind == "skill" and name in inv["skills"]):
        return None, KEEP
    return switch_for(name, kind, inv, names, uses)


def configured_name(form, names):
    """The server's name as configured (deniedMcpServers wants it); None when unknown or ambiguous."""
    found = set(n for n in names if clean(prefix_form(n)) == form)
    return found.pop() if len(found) == 1 else None


def switch_for(name, kind, inv, names, uses):
    """(settings, words): the switch phase 0 measured to remove an unused item, or
    (None, words) when no tested switch removes it."""
    if kind in ("connector", "MCP server"):
        server = configured_name(name, names)
        if server is None and kind == "connector":
            server = "claude.ai " + name[len("claude_ai_"):].replace("_", " ")
        if server is None:
            return None, "turn it off in /mcp (its configured name is not known)"
        return {"deniedMcpServers": [{"serverName": server}]}, 'deniedMcpServers "%s"' % server
    if kind in ("plugin", "plugin server"):
        return None, "remove it through /plugin (no tested setting removes all of it)"
    if kind == "skill" and name in inv["skills"]:
        if uses.get(("typed", name)) and not uses.get(("skill", name)):
            return {"skillOverrides": {name: "user-invocable-only"}}, 'skillOverrides "user-invocable-only" (only ever typed)'
        return {"skillOverrides": {name: "off"}}, 'skillOverrides "off"'
    if kind == "skill":
        return None, "no tested setting removes it (not a personal skill)"
    return None, "no tested setting removes it"


def merge(a, b):
    for k, v in b.items():
        if isinstance(v, list):
            have = a.setdefault(k, [])
            have.extend(x for x in v if x not in have)
        elif isinstance(v, dict):
            a.setdefault(k, {}).update(v)
        else:
            a[k] = v
    return a


# --- Changes barograph claude tune apply made (read here, never written) -------------------

def state_list(state, key):
    v = state.get(key) if isinstance(state, dict) else None
    return [x for x in v if isinstance(x, dict)] if isinstance(v, list) else []


def same(a, b):
    """Equal and of the same JSON type: true is not 1 (Swift's is Bool, Python's ==)."""
    return type(a) is type(b) and a == b


def in_effect(data, op):
    """Whether one change apply made is in this settings object now."""
    if not isinstance(data, dict) or not isinstance(op, dict) or not isinstance(op.get("key"), str):
        return False
    v = data.get(op["key"])
    if "add" in op:
        return isinstance(v, list) and any(same(x, op["add"]) for x in v)
    if "name" in op:
        return isinstance(v, dict) and op["name"] in v and same(v[op["name"]], op.get("after"))
    return op["key"] in data and same(v, op.get("after"))


def project_files(cwd):
    """A project's own settings files, the one that wins first."""
    return [read_json(os.path.join(cwd, ".claude", f)) for f in ("settings.local.json", "settings.json")] if cwd else []


def experiment_overridden(key, files):
    """Why an experiment on this key would change nothing, or None: Claude Code takes the variable first."""
    name = {"effortLevel": "CLAUDE_CODE_EFFORT_LEVEL", "model": "ANTHROPIC_MODEL"}[key]
    if any(isinstance(f, dict) and isinstance(f.get("env"), dict) and f["env"].get(name) for f in files):
        return "env.%s in its settings, or yours, overrides %s: remove that key first" % (name, key)
    return None


def switched_off(files, name, kind):
    """Whether these settings files, the one that wins first, keep an item out of every
    request, however it got there. A skill follows the first file that names it; a server
    denied in any file is denied."""
    files = [f for f in files if isinstance(f, dict)]
    if kind == "skill":
        for f in files:
            if isinstance(f.get("skillOverrides"), dict) and name in f["skillOverrides"]:
                return f["skillOverrides"][name] in ("off", "user-invocable-only")
        return False
    if kind == "connector" and any(f.get("disableClaudeAiConnectors") is True for f in files):
        return True
    return any(isinstance(x, dict) and isinstance(x.get("serverName"), str) and clean(prefix_form(x["serverName"])) == name
               for f in files if isinstance(f.get("deniedMcpServers"), list) for x in f["deniedMcpServers"])


def verify(state, scan, plugins, now, unit):
    """Each change apply made and has not reverted: whether it is in its file, and
    what the requests of sessions started since show. Sessions running when it
    landed keep the tools they started with, so only newer sessions count."""
    first = scan.session_first   # (folder, session) -> its earliest line, even before the window
    out = []
    for c in state_list(state, "changes"):
        applied, ops = number(c.get("applied")), [op for op in c.get("ops") or [] if isinstance(op, dict)]
        items = [(x["item"], x["kind"]) for x in state_list(c, "items")
                 if isinstance(x.get("item"), str) and isinstance(x.get("kind"), str)]
        if c.get("reverted") is not None or applied is None or not ops or not isinstance(c.get("file"), str) \
                or c.get("experiment") is not None:   # experiments have their own section
            continue
        data = read_json(c["file"]) or {}
        live = sum(1 for op in ops if in_effect(data, op))
        scope = c.get("folder") if c.get("scope") == "project" else None
        wanted = set(items)
        new = [r for r in scan.requests.values()
               if (scope is None or r["project"]["folder"] == scope)
               and first.get((r["project"]["folder"], r["session"]), -1.0) >= applied]
        carrying = sum(1 for r in new if any(classify(i, plugins) in wanted for i in r["items"]))
        since = {}
        for p in scan.projects.values():
            if scope is None or p["folder"] == scope:
                for k, t in p["last_use"].items():
                    if t >= applied:
                        since[k] = 1
        used_since = [n for n, kind in items if used(since, n, kind, typed=False)]
        days = max(0.0, (now - applied) / DAY)
        measured_days = (now - max(applied, scan.start)) / DAY   # requests are read for the window only
        per_request = sum(number(x.get("per_request")) or 0.0 for x in state_list(c, "items"))
        row = {"id": c.get("id"), "scope": "project" if scope else "everywhere", "project": c.get("project"),
               "applied": time.strftime("%Y-%m-%d", time.localtime(applied)), "days": round(days, 1),
               "items": [n for n, _ in items], "predicted_per_30_days": number(c.get("predicted_per_30_days")) or 0.0,
               "in_effect": "yes" if live == len(ops) else ("partly" if live else "no"),
               "new_session_requests": len(new), "still_carrying": carrying}
        if c.get("unit") == unit and measured_days >= 1:
            row["measured_per_30_days"] = per_request * (len(new) - carrying) * 30.0 / measured_days
        if not live:
            row["verdict"] = "not in effect: reverted by hand, or never written"
        elif carrying:
            row["verdict"] = "propose revert: it still rode along in %d requests of sessions started since" % carrying
        elif used_since:
            row["verdict"] = "propose revert: used since (%s)" % ", ".join(used_since)
        elif days < MEASURE_DAYS:
            row["verdict"] = "measuring: %.1f of %d days" % (days, MEASURE_DAYS)
        else:
            row["verdict"] = "keep: removed as predicted"
        out.append(row)
    return out


def replay(conversations):
    """Priced input tokens per model: paid, and replayed with a 5-minute and a 1-hour
    cache. A gap longer than the lifetime makes the next request write its whole
    context again; within it, the request reads what the one before cached."""
    out = {}
    for reqs in conversations.values():
        reqs = sorted((r for r in reqs if r[0] is not None), key=lambda r: r[0])
        floor = reqs[0][1] if reqs else 0.0   # what even a new session reads (the shared system prompt)
        last = {}   # model -> (time, cached) of its previous request: each model has its own cache
        for ts, read, w1h, w5m, inp, model in reqs:
            d = out.setdefault(model, {"paid": 0.0, "5m": 0.0, "1h": 0.0, "gaps_over_5m": 0, "gaps_over_1h": 0})
            cached = read + w1h + w5m
            d["paid"] += read * read_weight(model) + w1h * WEIGHTS["cache_write_1h"] \
                + w5m * WEIGHTS["cache_write_5m"] + inp
            first = not last
            prev_t, prev_cached = last.get(model, (None, 0.0))
            gap = None if prev_t is None else ts - prev_t
            for label, life, weight in (("5m", 300.0, WEIGHTS["cache_write_5m"]), ("1h", 3600.0, WEIGHTS["cache_write_1h"])):
                if first:
                    r = read
                elif gap is None:
                    r = min(read, floor)   # this model's first request here: its cache starts over
                elif gap <= life:
                    r = max(read, min(prev_cached, cached))
                else:
                    r = min(read, floor)
                d[label] += r * read_weight(model) + (cached - r) * weight + inp
            if gap is not None:
                d["gaps_over_5m"] += gap > 300
                d["gaps_over_1h"] += gap > 3600
            last[model] = (ts, cached)
    return out


# --- Auto-compact window (modeled) ------------------------------------------------------------

# Claude Code compacts at about 367K of a 400K window (model-config docs): the same share of any.
TRIGGER = 367.0 / 400.0
WINDOWS = (100000, 150000, 200000, 300000, 400000, 600000, 800000, 1000000)
ASSUMED_AFTER = 40000   # tokens a conversation carries right after a compaction, when none was seen


def after_size(conversations, boundaries):
    """Median tokens the first request after a real compaction carried; None when
    no compaction was seen."""
    sizes = []
    for k, ts in boundaries.items():
        reqs = sorted((r for r in conversations.get(k, []) if r[0] is not None), key=lambda r: r[0])
        for b in ts:
            after = [r for r in reqs if r[0] > b]
            if after:
                sizes.append(sum(after[0][1:5]))
    sizes.sort()
    return sizes[len(sizes) // 2] if sizes else None


def replay_window(conversations, boundaries, window, after):
    """Priced input tokens per model, and per conversation (modeled compactions,
    reached the trigger), had Claude Code compacted at window.

    A modeled compaction removes the tokens above after: the offset. Every later
    request carries its real size less the offset, whatever its model, so a model
    switch keeps the conversation's size. A request smaller than the offset is not
    the compacted context and is priced as paid. A real compaction resets the
    offset and is not counted: it would have come later than a modeled one.
    The compaction request reads the context from the cache and writes the
    summary (after less the shared system prompt) as output. window None: as paid."""
    cost, counts = {}, []
    for k, reqs in conversations.items():
        reqs = sorted((r for r in reqs if r[0] is not None), key=lambda r: r[0])
        if not reqs:
            continue
        real = boundaries.get(k, [])
        floor = min(reqs[0][1], after)   # cached even right after a compaction: the shared system prompt
        weight, offset, n, reached, just, prev_t = WEIGHTS["cache_write_5m"], 0.0, 0, False, False, None
        for ts, read, w1h, w5m, inp, model in reqs:
            s = read + w1h + w5m + inp
            if w1h + w5m > 0:   # the write rate this conversation pays, kept for requests that write nothing
                weight = (w1h * WEIGHTS["cache_write_1h"] + w5m * WEIGHTS["cache_write_5m"]) / (w1h + w5m)
            if prev_t is not None and any(prev_t < b <= ts for b in real):
                offset, just = 0.0, False
            ours = offset == 0 or s > offset
            sim = s - offset if ours else s
            if just and ours:
                r = min(floor, sim)
                w = max(0.0, sim - r - inp)
            else:
                w = min(w1h + w5m, sim)
                r = max(0.0, sim - w - inp)
            cost[model] = cost.get(model, 0.0) + r * read_weight(model) + w * weight + inp
            just = just and not ours
            reached = reached or (window is not None and s > window * TRIGGER)
            if window is not None and ours and sim > window * TRIGGER:
                cost[model] += sim * read_weight(model) + max(0.0, after - floor) * OUTPUT_WEIGHT
                offset, just, n = s - after, True, n + 1
            prev_t = ts
        counts.append((n, reached))
    return cost, counts


def compaction_advice(conversations, boundaries, value, per30):
    """Each window's replayed cost against what was paid, and the cheapest one that
    keeps the median conversation reaching it at one modeled compaction or fewer."""
    seen = after_size(conversations, boundaries)
    after = seen if seen is not None else ASSUMED_AFTER
    paid = sum(value(m, v) for m, v in replay_window(conversations, boundaries, None, after)[0].items()) * per30
    rows, best = [], None
    for w in WINDOWS:
        cost, counts = replay_window(conversations, boundaries, w, after)
        hit = sorted(n for n, reached in counts if reached)
        row = {"window": w, "per_30_days": sum(value(m, v) for m, v in cost.items()) * per30,
               "compactions": sum(n for n, _ in counts), "conversations_reaching_it": len(hit),
               "median_per_conversation": hit[len(hit) // 2] if hit else 0}
        rows.append(row)
        if row["median_per_conversation"] <= 1 and row["per_30_days"] < paid and \
                (best is None or row["per_30_days"] < best["per_30_days"]):
            best = row
    out = {"class": "modeled", "paid_per_30_days": paid, "windows": rows, "after_tokens": after,
           "after_from": ("the median after %d compactions seen" % sum(len(v) for v in boundaries.values()))
           if seen is not None else "assumed (no compaction in the window; the docs give no rule)",
           "assumptions": ["compaction at %d%% of the window, as Claude Code's 367K of 400K" % round(TRIGGER * 100),
                           "a compaction reads the whole context from the cache and writes the summary as output",
                           "the conversation then grows as it really did, from the size it has after a compaction",
                           "what the summary drops, and re-reading it later, is not modeled"]}
    if best:
        out.update(best=best["window"], saving_per_30_days=paid - best["per_30_days"],
                   settings_not_applied={"autoCompactWindow": best["window"]})
    return out


# --- Experiments (barograph claude tune experiment) -------------------------------------------

EXPERIMENT_MIN = 10   # sessions per arm before any claim
SIGNALS = (("cost", "cost per session"), ("requests", "requests per session"),
           ("tool_error_rate", "tool error rate"), ("rejects", "rejected permissions per session"),
           ("interrupts", "interruptions per session"), ("compactions", "compactions per session"))
T95 = ((1, 12.71), (2, 4.30), (3, 3.18), (4, 2.78), (5, 2.57), (6, 2.45), (7, 2.36), (8, 2.31), (9, 2.26),
       (10, 2.23), (12, 2.18), (15, 2.13), (20, 2.09), (30, 2.04), (60, 2.00), (120, 1.98))


def mean_var(xs):
    m = sum(xs) / len(xs)
    return m, (sum((x - m) ** 2 for x in xs) / (len(xs) - 1) if len(xs) > 1 else 0.0)


def welch(a, b):
    """mean(b) - mean(a) and the half-width of its 95% interval (Welch's t)."""
    (ma, va), (mb, vb) = mean_var(a), mean_var(b)
    sa, sb = va / len(a), vb / len(b)
    se = (sa + sb) ** 0.5
    if se == 0:
        return mb - ma, 0.0
    den = (sa ** 2 / (len(a) - 1) if len(a) > 1 else 0.0) + (sb ** 2 / (len(b) - 1) if len(b) > 1 else 0.0)
    df = (sa + sb) ** 2 / den if den > 0 else 1.0
    t = 1.96 if df >= 1000 else next((v for d, v in reversed(T95) if df >= d), T95[0][1])
    return mb - ma, t * se


EXPERIMENT_KEYS = {"effortLevel": ("low", "medium", "high", "xhigh"), "model": None}
MODEL_ID = re.compile(r"^[a-z0-9][a-z0-9.\-\[\]]{0,63}$")


def experiment_value(key, v):
    """Whether v is a value an experiment may write for key."""
    if key not in EXPERIMENT_KEYS or not isinstance(v, str):
        return False
    return v in EXPERIMENT_KEYS[key] if EXPERIMENT_KEYS[key] else bool(MODEL_ID.match(v))


def has_hook(data, command):
    """Whether a settings object holds a SessionEnd hook running command."""
    hooks = data.get("hooks") if isinstance(data, dict) else None
    entries = hooks.get("SessionEnd") if isinstance(hooks, dict) else None
    return isinstance(command, str) and isinstance(entries, list) and any(
        isinstance(e, dict) and isinstance(e.get("hooks"), list)
        and any(isinstance(h, dict) and h.get("command") == command for h in e["hooks"]) for e in entries)


def arm_of(stat, key, a, b):
    """'a', 'b' or None: what the session's main conversation mostly ran with."""
    seen = stat["effort" if key == "effortLevel" else "model"]
    if not seen:
        return None
    v = max(sorted(seen), key=lambda k: seen[k])

    def match(value):
        return v == value or (key == "model" and value in re.split(r"[-\[\]]", v))
    return "b" if match(b) else ("a" if match(a) else None)


def experiments(state, scan, value, now, priced=None):
    """Each experiment barograph claude tune experiment started: sessions per arm,
    the 95% interval of each signal's difference (b - a), and a verdict. priced: the
    models with their own price; a model experiment gets no cost verdict without
    both (token counts don't compare across models)."""
    cost = {}
    for r in scan.requests.values():
        k = (r["project"]["folder"], r["session"])
        cost[k] = cost.get(k, 0.0) + value(r["model"], r["input_priced"] + r["output"] * OUTPUT_WEIGHT)
    out = []
    for c in state_list(state, "changes"):
        e = c.get("experiment")
        start = number(c.get("applied"))
        if not isinstance(e, dict) or start is None or e.get("key") not in ("effortLevel", "model") \
                or not isinstance(e.get("a"), str) or not isinstance(e.get("b"), str):
            continue
        end = number(c.get("reverted")) or now
        arms = {"a": [], "b": []}
        for (folder, session), s in scan.session_stats.items():
            began = scan.session_first.get((folder, session), s["start"])   # its earliest line, before the window too
            if folder != c.get("folder") or began is None or not start <= began <= end:
                continue
            arm = arm_of(s, e["key"], e["a"], e["b"])
            if arm:
                arms[arm].append(dict(s, cost=cost.get((folder, session), 0.0),
                                      tool_error_rate=s["tool_errors"] / float(max(s["tool_calls"], 1))))
        row = {"id": c.get("id"), "project": c.get("project"), "key": e["key"], "a": e["a"], "b": e["b"],
               "started": time.strftime("%Y-%m-%d", time.localtime(start)),
               "open": c.get("reverted") is None, "sessions": {"a": len(arms["a"]), "b": len(arms["b"])}}
        if row["open"] and isinstance(c.get("file"), str) and not has_hook(read_json(c["file"]) or {}, e.get("command")):
            row["hook_missing"] = True   # sessions no longer alternate
        if min(len(arms["a"]), len(arms["b"])) < EXPERIMENT_MIN:
            row["verdict"] = "measuring: %d and %d sessions; %d in each arm needed" % (
                len(arms["a"]), len(arms["b"]), EXPERIMENT_MIN)
            out.append(row)
            continue
        arms_priced = set(arm_of({"effort": {}, "model": {m: 1}}, "model", e["a"], e["b"]) for m in priced or ())
        if e["key"] == "model" and not {"a", "b"} <= arms_priced:
            row["verdict"] = "no cost verdict: a model experiment needs each model's own price (from VictoriaMetrics)"
            out.append(row)
            continue
        diffs = {}
        for k, _ in SIGNALS:
            d, h = welch([s[k] for s in arms["a"]], [s[k] for s in arms["b"]])
            diffs[k] = {"a": mean_var([s[k] for s in arms["a"]])[0], "b": mean_var([s[k] for s in arms["b"]])[0],
                        "diff": d, "low": d - h, "high": d + h}
        row["signals"] = diffs
        worse = [label for k, label in SIGNALS[1:] if diffs[k]["low"] > 0]
        c95 = diffs["cost"]
        if c95["high"] < 0 and not worse:
            row["verdict"] = "keep %s: %s per session cheaper, no quality signal worse" % (e["b"], "%.4g" % -c95["diff"])
            row["keep"] = "b"
        elif c95["high"] < 0:
            row["verdict"] = "keep %s: %s is cheaper, but worse on %s" % (e["a"], e["b"], ", ".join(worse))
            row["keep"] = "a"
        elif c95["low"] > 0:
            row["verdict"] = "keep %s: %s costs more" % (e["a"], e["b"])
            row["keep"] = "a"
        else:
            row["verdict"] = "no difference yet: the cost interval still includes zero"
        out.append(row)
    return out


def prices(days):
    """Each model's dollars per priced token, from claude_report: (rates, overall, None),
    or ({}, 0, why) when VictoriaMetrics can't give them."""
    try:
        loc = claude_report.locate()
        vm = claude_report.VM(loc["port"], loc["var"] / "secrets/vm.netrc")
    except (ValueError, OSError) as e:
        return {}, 0.0, "VictoriaMetrics is not set up (%s)" % e
    failures = []
    real = vm._get

    def counted(path, params):
        try:
            return real(path, params)
        except Exception as e:
            failures.append(type(e).__name__)
            raise
    vm._get = counted
    rate, overall, _ = claude_report.model_rates(claude_report.Q(vm, int(days * 24)))
    if failures:
        # health_report answers a failed query with no data: a missing cost would read as $0.
        return {}, 0.0, "%d VictoriaMetrics queries failed (%s)" % (len(failures), failures[0])
    rate = dict((m, r) for m, r in rate.items() if r > 0)   # no cost recorded is unknown, not free
    if not rate or overall <= 0:
        return {}, 0.0, "VictoriaMetrics has no Claude Code cost for this window"
    return rate, overall, None


def build(days, now=None, claude_dir=None, home=None, rates=None, state=None, paths=False):
    now = time.time() if now is None else now
    home = home or str(Path.home())
    # Only a yes or no leaves the configured path: files are read from the resolved
    # folder, which claude_dir() keeps inside your home folder.
    default = None if claude_dir else is_default_folder(claude_report.claude_dir_as_set(), home)
    claude_dir = claude_dir or claude_report.claude_dir()
    scan = Scan(claude_dir, now, days).run()
    rate, overall, why = prices(days) if rates is None else rates
    unit = "usd" if rate else "priced_tokens"

    def value(model, priced):
        return priced * (rate.get(model, overall) if rate else 1.0)

    inv = inventory(claude_dir, home, sorted(set(p["cwd"] for p in scan.projects.values() if p["cwd"])), default)
    names = scan.instruction_names | inv["servers"]
    plugins = plugins_of(inv, names)

    # Each request's value, and each item's share of it.
    spent_by = {}
    rows = {}   # id(project) -> {(name, kind): {...}}
    covered = 0.0
    whole_seen = 0
    for r in scan.requests.values():
        p = r["project"]
        whole = value(r["model"], r["input_priced"] + r["output"] * OUTPUT_WEIGHT)
        spent_by[id(p)] = spent_by.get(id(p), 0.0) + whole
        covered += whole
        whole_seen += r["coverage"] == "full"
        table = rows.setdefault(id(p), {})
        merged = {}
        for item, (tok, priced) in r["items"].items():
            k = classify(item, plugins)
            t0, p0 = merged.get(k, (0.0, 0.0))
            merged[k] = (t0 + tok, p0 + priced)
        left = whole
        for k, (tok, priced) in sorted(merged.items(), key=lambda kv: -kv[1][1]):
            v = min(value(r["model"], priced), left)   # never more than the request cost
            if v <= 0:
                continue
            left -= v
            if k not in table and len(table) >= MAX_ITEMS:
                scan.stats["items_over_cap"] += 1
                continue
            d = table.setdefault(k, {"value": 0.0, "requests": 0})
            d["value"] += v
            d["requests"] += 1
    firsts = [p["first"] for p in scan.projects.values() if p["first"] is not None]
    covered_days = min(days, (now - min(firsts)) / DAY) if firsts else 0.0

    # Off everywhere: unused in every project, with 30 days of data.
    all_uses = {}
    for p in scan.projects.values():
        for k, v in p["uses"].items():
            all_uses[k] = all_uses.get(k, 0) + v
    files_of = dict((id(p), project_files(p["cwd"])) for p in scan.projects.values())
    all_items = {}
    for pid, table in rows.items():
        for k, d in table.items():
            if switched_off(files_of[pid], *k):
                continue   # off there already: switching it off everywhere saves nothing there
            a = all_items.setdefault(k, {"value": 0.0, "requests": 0})
            a["value"] += d["value"]
            a["requests"] += d["requests"]
    # Advice says "unused", so it needs every use seen: none for a project with a file,
    # line or use tune dropped (its costs are still shown), and none everywhere when
    # any project has one or a whole project was dropped.
    unread = sum(scan.unread_by_folder.values())
    everywhere, everywhere_settings, everywhere_names = [], {}, set()
    pins = set(x["item"] for x in state_list(state, "pins") if isinstance(x.get("item"), str))
    if scan.stats["projects_over_cap"]:
        no_everywhere = "more than %d projects, so a use may have been missed" % MAX_PROJECTS
    elif unread:
        no_everywhere = "%d session files or lines could not be read, so a use may have been missed" % unread
    elif covered_days < EVERYWHERE_DAYS - 0.01:
        no_everywhere = "%.1f days of session files; off everywhere needs %d" % (covered_days, EVERYWHERE_DAYS)
    else:
        no_everywhere = None
    enough_everywhere = no_everywhere is None
    # What a settings file already switches off is not advice: the window still holds
    # requests from before that. A skill a project switches back on stays advice there.
    user = read_json(os.path.join(claude_dir, "settings.json"))
    if enough_everywhere:
        for (name, kind), a in sorted(all_items.items(), key=lambda kv: -kv[1]["value"]):
            settings, words = decide(all_uses, name, kind, inv, names, pins)
            if words in (KEEP, PINNED):
                continue
            everywhere.append({"item": name, "kind": kind, "uses": used(all_uses, name, kind), "requests": a["requests"],
                               "per_30_days": a["value"] * 30.0 / covered_days,
                               "per_request": a["value"] / a["requests"], "switch": words})
            if switched_off([user], name, kind):
                everywhere[-1]["switch"] = ALREADY_OFF
                continue
            everywhere_names.add((name, kind))
            if settings:
                merge(everywhere_settings, settings)
                everywhere[-1].update(applies=True, setting=settings)

    projects = []
    for folder, p in sorted(scan.projects.items(), key=lambda kv: -spent_by.get(id(kv[1]), 0.0)):
        if not p["requests"]:
            continue
        pdays = min(days, (now - p["first"]) / DAY) if p["first"] is not None else 0.0
        spend = spent_by.get(id(p), 0.0)
        per30 = 30.0 / max(pdays, 1.0)
        entry = {"project": project_label(folder, home), "sessions": len(p["sessions"]), "days": round(pdays, 1),
                 "requests": p["requests"], "spend": spend, "spend_per_30_days": spend * per30}
        if paths:   # for barograph claude tune apply only: the report shows labels
            entry.update(folder=folder, cwd=p["cwd"])
            # What the project runs with now: its latest sessions, since an older model
            # or effort level says nothing about the next one.
            # One vote each, so one long session at another level decides nothing. A
            # session an experiment on that key chose the value for has no vote; the
            # experiment's own usual value fills the votes other sessions leave. (start is its own first line: a resumed
            # session's file repeats older ones.)
            latest = sorted((s for (f, _), s in scan.session_stats.items() if f == folder and s["start"] is not None),
                            key=lambda s: -s["start"])
            entry["ran_with"] = {}
            for key, k in (("effortLevel", "effort"), ("model", "model")):
                tests = [(number(c.get("applied")) or 0.0, number(c.get("reverted")) or now, c["experiment"]["a"])
                         for c in state_list(state, "changes") if c.get("folder") == folder
                         and isinstance(c.get("experiment"), dict) and c["experiment"].get("key") == key
                         and isinstance(c["experiment"].get("a"), str)]
                votes, usual = [], []
                for s in latest:
                    if s[k]:
                        during = [x for a, b, x in tests if a <= s["start"] <= b]
                        usual += during[:1]
                        votes += [] if during else [max(sorted(s[k]), key=lambda v: s[k][v])]
                votes = votes[:3] + usual[:1] * (3 - len(votes[:3]))
                if votes:
                    entry["ran_with"][key] = max(votes, key=votes.count)   # a tie: the newest
        projects.append(entry)
        if p["ambiguous"]:
            entry["ambiguous"] = True
            entry["not_enough_data"] = "two project folders share its session folder's name, so advice could land in the wrong one"
            continue
        if len(p["sessions"]) < MIN_SESSIONS or pdays < MIN_DAYS:
            entry["not_enough_data"] = "%d sessions over %.1f days; advice needs %d sessions and %d days" % (
                len(p["sessions"]), pdays, MIN_SESSIONS, MIN_DAYS)
            continue
        if scan.unread_by_folder.get(folder):
            entry["not_enough_data"] = "%d of its session files or lines could not be read, so a use may have been missed" \
                % scan.unread_by_folder[folder]
            continue
        items, settings, saving = [], {}, 0.0
        files = files_of[id(p)] + [user]
        connectors_unused = connectors_all = 0
        for (name, kind), d in sorted(rows.get(id(p), {}).items(), key=lambda kv: -kv[1]["value"]):
            u = used(p["uses"], name, kind)
            connectors_all += kind == "connector"
            row = {"item": name, "kind": kind, "uses": u, "requests": d["requests"], "per_30_days": d["value"] * per30,
                   "per_request": d["value"] / d["requests"]}
            s, words = decide(p["uses"], name, kind, inv, names, pins)
            if words in (KEEP, PINNED):
                row["switch"] = words
            elif (name, kind) in everywhere_names:
                row["switch"] = "off everywhere (above)"
            elif s and switched_off(files, name, kind):
                row["switch"] = ALREADY_OFF
                connectors_unused += kind == "connector"
            else:
                row["switch"] = words
                if s:
                    merge(settings, s)
                    row.update(applies=True, setting=s)
                    saving += row["per_30_days"]
                    connectors_unused += kind == "connector"
            items.append(row)
        if connectors_unused == connectors_all and any(x["kind"] == "connector" and x.get("applies") for x in items):
            # Every connector that rode along is unused here: one switch removes them all.
            rest = [x for x in settings.pop("deniedMcpServers", []) if not x["serverName"].startswith("claude.ai ")]
            if rest:
                settings["deniedMcpServers"] = rest
            settings["disableClaudeAiConnectors"] = True
            for x in items:
                if x["kind"] == "connector" and x.get("applies"):
                    x["setting"] = {"disableClaudeAiConnectors": True}
        entry.update(items=items, settings_not_applied=settings, saving_per_30_days=min(saving, entry["spend_per_30_days"]))

    rep = {"window_days": days, "generated": time.strftime("%Y-%m-%d %H:%M %Z", time.localtime(now)), "unit": unit,
           "coverage": {"days_of_session_files": round(covered_days, 1), "projects": len(scan.projects),
                        "sessions": sum(len(p["sessions"]) for p in scan.projects.values()),
                        "files": scan.stats["files"], "requests": len(scan.requests), "requests_seen_whole": whole_seen,
                        "spend_covered": covered,
                        "skipped": {k: v for k, v in sorted(scan.stats.items()) if v and k != "files"}},
           "everywhere": {"items": everywhere, "settings_not_applied": everywhere_settings} if enough_everywhere else
           {"not_enough_data": no_everywhere},
           "projects": projects,
           "changes": verify(state, scan, plugins, now, unit)}
    if not rate:
        rep["prices"] = "%s: figures are priced tokens (uncached-input equivalents), not dollars" % why
    cache = {}
    for model, d in replay(scan.conversations).items():
        for k in ("paid", "5m", "1h"):
            cache[k] = cache.get(k, 0.0) + value(model, d[k])
        for k in ("gaps_over_5m", "gaps_over_1h"):
            cache[k] = cache.get(k, 0) + d[k]
    rep["cache_lifetime"] = cache
    sub = {}
    for model, d in replay(scan.subagents).items():
        for k in ("paid", "5m", "1h"):
            sub[k] = sub.get(k, 0.0) + value(model, d[k])
        for k in ("gaps_over_5m", "gaps_over_1h"):
            sub[k] = sub.get(k, 0) + d[k]
    rep["cache_lifetime_subagents"] = sub
    rep["experiments"] = experiments(state, scan, value, now, set(rate) if rate else None)
    per30 = 30.0 / max(covered_days, 1.0)
    rep["compaction"] = compaction_advice(scan.conversations, scan.boundaries, value, per30) if scan.conversations else {}
    return rep


# --- Output ------------------------------------------------------------------------------------

def amount(v, unit):
    return ("$%.2f" % v) if unit == "usd" else "{:,.0f}".format(v)


def to_markdown(r):
    u, c = r["unit"], r["coverage"]
    head = "$ per 30 days" if u == "usd" else "priced tokens per 30 days"
    out = ["# barograph claude tune: last %g days (generated %s)" % (r["window_days"], r["generated"]), "",
           "Read-only: nothing was changed. " + (
               "Dollars are Claude Code's estimates at each model's rate in the window (list price unless an "
               "organization set modelPricing); on a subscription they measure plan usage, not a bill."
               if u == "usd" else "**%s.**" % r["prices"]), ""]
    skipped = ", ".join("%s %d" % (k.replace("_", " "), v) for k, v in c["skipped"].items()) or "none"
    out += ["**Coverage:** %.1f days of session files (Claude Code deletes them after cleanupPeriodDays, 30 by "
            "default), %d sessions in %d projects, %d requests (%d seen whole), %s covered. Skipped: %s."
            % (c["days_of_session_files"], c["sessions"], c["projects"], c["requests"], c["requests_seen_whole"],
               amount(c["spend_covered"], u), skipped)]

    def table(items):
        return ["| item | kind | uses | requests it rode in | %s | switch |" % head, "|---|---|---|---|---|---|"] + [
            "| %s | %s | %d | %d | %s | %s |" % (x["item"], x["kind"], x["uses"], x["requests"],
                                                 amount(x["per_30_days"], u), x["switch"]) for x in items]

    def settings(s, where):
        if not s:
            return []
        return ["", "Not applied. To apply, merge into %s:" % where, "", "```json", json.dumps(s, indent=2, sort_keys=True), "```"]
    e = r["everywhere"]
    thin = [p for p in r["projects"] if "not_enough_data" in p]
    out += ["", "## Off everywhere (unused in every project)", ""]
    if "not_enough_data" in e:
        out.append("Not enough data: %s." % e["not_enough_data"])
    elif not e["items"]:
        out.append("Nothing: every item that rode along was used somewhere.")
    else:
        out += table(e["items"]) + settings(e["settings_not_applied"], "your user settings (settings.json in Claude Code's folder)")
    for p in r["projects"]:
        if "not_enough_data" in p:
            continue
        out += ["", "## " + p["project"], "", "%d sessions over %.1f days, %d requests, %s per 30 days." % (
            p["sessions"], p["days"], p["requests"], amount(p["spend_per_30_days"], u))]
        if not p["items"]:
            out += ["", "Nothing that tune prices rode along."]
        else:
            out += [""] + table(p["items"]) + settings(p["settings_not_applied"], "this project's .claude/settings.local.json")
            if p["settings_not_applied"]:
                out += ["", "Worth about %s per 30 days." % amount(p["saving_per_30_days"], u)]
    if thin:
        out += ["", "## No advice yet", "",
                "| project | sessions | days | requests | %s in the window | why |" % ("$" if u == "usd" else "priced tokens"),
                "|---|---|---|---|---|---|"]
        out += ["| %s | %d | %.1f | %d | %s | %s |" % (p["project"], p["sessions"], p["days"], p["requests"],
                                                       amount(p["spend"], u), p["not_enough_data"]) for p in thin]
    if r.get("changes"):
        out += ["", "## Changes barograph claude tune apply made", "",
                "| id | where | applied | items | predicted %s | in effect | requests of newer sessions | still carrying | measured | verdict |" % head,
                "|---|---|---|---|---|---|---|---|---|---|"]
        out += ["| %s | %s | %s | %s | %s | %s | %d | %d | %s | %s |" % (
            c["id"], c["project"] or c["scope"], c["applied"], ", ".join(c["items"]), amount(c["predicted_per_30_days"], u),
            c["in_effect"], c["new_session_requests"], c["still_carrying"],
            amount(c["measured_per_30_days"], u) if "measured_per_30_days" in c else "-", c["verdict"]) for c in r["changes"]]
        out += ["", "Undo one with `barograph claude tune revert <id>`."]
    k = r["cache_lifetime"]
    out += ["", "## Cache lifetime", ""]
    if k:
        unit = "$" if u == "usd" else "priced tokens"
        out += ["| input, main conversations | %s |" % unit, "|---|---|", "| paid | %s |" % amount(k["paid"], u),
                "| with a 5-minute cache | %s |" % amount(k["5m"], u), "| with a 1-hour cache | %s |" % amount(k["1h"], u), "",
                "%d gaps between requests were over 5 minutes, %d over an hour. A gap longer than the cache lifetime "
                "makes the next request write its whole context instead of reading it. On a subscription within plan "
                "usage, Claude Code already uses the 1-hour cache, and these figures are plan usage, not a bill."
                % (k["gaps_over_5m"], k["gaps_over_1h"])]
    else:
        out.append("No main-conversation requests in the window.")
    s = r.get("cache_lifetime_subagents")
    if s:
        out += ["", "| input, subagents | %s |" % ("$" if u == "usd" else "priced tokens"), "|---|---|",
                "| paid | %s |" % amount(s["paid"], u), "| with a 5-minute cache | %s |" % amount(s["5m"], u),
                "| with a 1-hour cache | %s |" % amount(s["1h"], u), "",
                "Subagents have their own setting, `subagentPromptCacheTtl` (`promptCacheTtl` is the main conversation's)."]
    m = r.get("compaction")
    if m:
        out += ["", "## Auto-compact window (modeled, not exact)", "",
                "What input would have cost had Claude Code compacted each conversation at a smaller window. "
                "Assumptions: %s. Size after a compaction: %s tokens, %s." % (
                    "; ".join(m["assumptions"]), "{:,.0f}".format(m["after_tokens"]), m["after_from"]), "",
                "| window | input %s | compactions modeled | conversations reaching it | compactions in each (median) |" % head,
                "|---|---|---|---|---|", "| as paid | %s | 0 | | |" % amount(m["paid_per_30_days"], u)]
        out += ["| %dK | %s | %d | %d | %d |" % (w["window"] // 1000, amount(w["per_30_days"], u), w["compactions"],
                                                w["conversations_reaching_it"], w["median_per_conversation"])
                for w in m["windows"]]
        if m.get("best"):
            out += ["", "Cheapest with at most one compaction in the median conversation that reaches it: %dK, about %s per 30 days less. "
                    "Not applied (`tune apply` writes only exact advice). To try it, merge into your user settings:"
                    % (m["best"] // 1000, amount(m["saving_per_30_days"], u)), "", "```json",
                    json.dumps(m["settings_not_applied"], indent=2), "```", "",
                    "Or `/autocompact %dk` in a session, which saves it for that model. A summary drops detail that "
                    "Claude may need to read again: watch whether sessions get longer." % (m["best"] // 1000)]
        else:
            out += ["", "No smaller window would have cost less within one compaction per conversation: keep the default."]
    ex = r.get("experiments")
    if ex:
        out += ["", "## Experiments", "",
                "Sessions alternate between two values of a setting; each session's arm is what its own file "
                "says it ran with. Intervals are 95%, b minus a.", "",
                "| id | project | setting | sessions (a / b) | cost per session, b - a | verdict |", "|---|---|---|---|---|---|"]
        for x in ex:
            c = (x.get("signals") or {}).get("cost")
            out.append("| %s | %s | %s: %s / %s | %d / %d | %s | %s |" % (
                x["id"], x["project"], x["key"], x["a"], x["b"], x["sessions"]["a"], x["sessions"]["b"],
                ("%s (%s to %s)" % (amount(c["diff"], u), amount(c["low"], u), amount(c["high"], u))) if c else "",
                ("its hook is gone, so sessions no longer alternate: " if x.get("hook_missing") else "")
                + x["verdict"] + ("" if x["open"] else " (stopped)")))
        out += ["", "Stop one with `barograph claude tune experiment stop <id>` (add `--keep a` or `--keep b` to keep "
                "a value)."]
    out += ["", "Not covered yet: tool output (later phases of barograph tune)."]
    return "\n".join(out)


def state_path(var):
    """The record of what barograph claude tune apply changed (claude_tune_apply.py)."""
    return os.path.join(str(var), "tune", "changes.json")


def load_state():
    try:
        return read_json(state_path(claude_report.locate()["var"]))
    except (OSError, ValueError):
        return None


def main():
    p = argparse.ArgumentParser(description="What to switch off in Claude Code, per project (read-only).")
    p.add_argument("--days", type=int, default=30, help="window in days (default 30)")
    p.add_argument("--json", action="store_true", help="print JSON instead of Markdown")
    a = p.parse_args()
    if not 1 <= a.days <= 400:
        p.error("--days must be between 1 and 400")
    try:
        rep = build(a.days, state=load_state())
    except ValueError as e:
        print("barograph claude tune: %s" % e, file=sys.stderr)
        return 1
    print(json.dumps(rep, indent=1, sort_keys=True) if a.json else to_markdown(rep))
    return 0


if __name__ == "__main__":
    sys.exit(main())
