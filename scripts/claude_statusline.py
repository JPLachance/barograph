#!/usr/bin/env python3
"""barograph claude statusline: a Claude Code status line showing the context size,
the prompt cache's minutes left, and, once the cache has gone cold, how many tokens
the next turn re-writes. It costs no tokens.

  claude_statusline.py                  read Claude Code's status line JSON on stdin, print one line
  claude_statusline.py --print-setting  print the statusLine setting to add to your settings

Everything comes from the JSON Claude Code gives it (context_window, prompt_cache):
it reads no file, writes nothing, reaches no network, imports nothing of barograph's
and never fails. It shows no price: Claude Code's session cost and the requests a
transcript holds differ after a resume, so a rate from them can be far off; the
re-write's size is exact, and barograph claude tune prices cache lifetimes.
Standard library only; run it with python3 -I.
"""
import json
import os
import shlex
import sys
import time

sys.dont_write_bytecode = True

MAX_INPUT = 1048576
TTL = ("5m", "1h")


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0 else None


def tokens(n):
    return "%.0fk" % (n / 1000.0) if n < 999500 else "%.1fM" % (n / 1e6)


def line(data, now):
    parts = []
    cw = data.get("context_window") if isinstance(data.get("context_window"), dict) else {}
    # total_input_tokens: the most recent request's input, cache reads and writes included.
    used, size = num(cw.get("total_input_tokens")), num(cw.get("context_window_size"))
    if used is not None:
        parts.append("context %s%s" % (tokens(used), " of %s" % tokens(size) if size else ""))
    pc = data.get("prompt_cache") if isinstance(data.get("prompt_cache"), dict) else {}
    ttl = pc.get("ttl") if pc.get("ttl") in TTL else None
    expires = num(pc.get("expires_at"))
    if pc.get("warm") is True and expires is not None:
        left = max(0, int((expires - now) // 60))
        parts.append("cache%s: %d min left" % (" " + ttl if ttl else "", left))
    elif pc.get("warm") is False and pc.get("caching_observed") is True:
        # Null right after a compaction or a clearing, until the next request: then the
        # size is unknown, and the context size above is the old one.
        again = num(pc.get("recache_tokens_if_cold"))
        parts.append("cache cold: next turn re-writes %s tokens" % tokens(again) if again else "cache cold")
    return " · ".join(parts)


def setting():
    return {"statusLine": {"type": "command", "command": "%s -I %s" % (
        shlex.quote("/usr/bin/python3"), shlex.quote(os.path.abspath(__file__)))}}


def main():
    if sys.argv[1:] == ["--print-setting"]:
        print("Add this to ~/.claude/settings.json (barograph does not write it):")
        print(json.dumps(setting(), indent=2))
        return 0
    try:
        raw = sys.stdin.read(MAX_INPUT + 1)
        data = json.loads(raw) if len(raw) <= MAX_INPUT else {}
        print(line(data if isinstance(data, dict) else {}, time.time()) or "barograph")
    except Exception:   # a status line never fails: Claude Code would show nothing
        print("barograph")
    return 0


if __name__ == "__main__":
    sys.exit(main())
