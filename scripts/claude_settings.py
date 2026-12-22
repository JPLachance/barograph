#!/usr/bin/env python3
"""Claude Code's settings, as `barograph claude` reads and changes them.

  claude_settings.py detect  --claude-dir DIR --port N
  claude_settings.py enable  --claude-dir DIR --port N < token-file
  claude_settings.py disable --claude-dir DIR
  claude_settings.py status  --claude-dir DIR --port N

DIR must be inside your home folder: barograph only changes your own Claude
Code's settings. enable reads the token on standard input, never from argv.

detect lists every other setup that configures Claude Code's OpenTelemetry
export: a company's managed settings (file, drop-ins, MDM profile, the cached
server-managed settings), the environment of your shell or of launchd, or keys in
~/.claude/settings.json that barograph did not write. barograph never takes the
export from any of them. Claude Code sends it to one destination, and a value in
settings.json wins over the shell, so writing barograph's endpoint there would
silently cut that setup off. `barograph claude enable` reads the session files
instead.

enable writes barograph's six keys into the env block of settings.json, and
disable removes the ones that still hold barograph's values. Both refuse a file
that is a link (a dotfiles repository could publish the token), that someone
else owns, or that is not a JSON object, and write it atomically, mode 600.

Standard library only; run it with python3 -I. Exit status: 0 ok, 1 error,
3 another setup configures Claude Code's telemetry (detect, enable). status
exits 0 (barograph's keys, this port), 3 (another setup), 4 (barograph's keys,
another port), 5 (off) or 6 (barograph's keys and another setup).
"""
import argparse
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys

TOKEN_HEADER = "x-barograph-token"
# The six keys barograph writes, in this order. Nothing else.
OUR_KEYS = ("CLAUDE_CODE_ENABLE_TELEMETRY", "OTEL_METRICS_EXPORTER", "OTEL_LOGS_EXPORTER", "OTEL_EXPORTER_OTLP_PROTOCOL", "OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_HEADERS")
FIXED = {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_METRICS_EXPORTER": "otlp",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "http/protobuf",
}
OUR_HEADER = re.compile(TOKEN_HEADER + r"=[0-9a-f]{48}")
LOOPBACK_ENDPOINT = re.compile(r"http://127\.0\.0\.1:[0-9]{4,5}")
# Variables that decide whether and where Claude Code exports telemetry.
ROUTING = ("CLAUDE_CODE_ENABLE_TELEMETRY", "OTEL_METRICS_EXPORTER", "OTEL_LOGS_EXPORTER", "OTEL_TRACES_EXPORTER",
           "BETA_TRACING_ENDPOINT", "ENABLE_BETA_TRACING_DETAILED", "CLAUDE_CODE_ENHANCED_TELEMETRY_BETA")
# launchctl cannot list variables: ask for each of these.
LAUNCHD_KEYS = ROUTING + ("OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_HEADERS", "OTEL_EXPORTER_OTLP_PROTOCOL",
                          "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT",
                          "OTEL_EXPORTER_OTLP_METRICS_HEADERS", "OTEL_EXPORTER_OTLP_LOGS_HEADERS",
                          "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "OTEL_EXPORTER_OTLP_LOGS_PROTOCOL")
# Where a company puts managed settings on macOS (Claude Code's documentation).
MANAGED_DIR = "Library/Application Support/ClaudeCode"
MDM_DIR = "Library/Managed Preferences"
MDM_DOMAIN = "com.anthropic.claudecode.plist"
MAX_BYTES = 4 << 20


class Refused(Exception):
    pass


def routes(key):
    return key in ROUTING or key.startswith("OTEL_EXPORTER_")


def mentions_telemetry(value):
    """Whether a managed policy says anything about OpenTelemetry. Broad on purpose:
    a false alarm only makes barograph read session files."""
    if isinstance(value, dict):
        for k, v in value.items():
            k = str(k)
            if routes(k) or "otel" in k.lower() or "otlp" in k.lower() or mentions_telemetry(v):
                return True
    elif isinstance(value, list):
        return any(mentions_telemetry(v) for v in value)
    return False


def ours(port, token):
    keys = dict(FIXED)
    keys["OTEL_EXPORTER_OTLP_ENDPOINT"] = "http://127.0.0.1:%d" % port
    keys["OTEL_EXPORTER_OTLP_HEADERS"] = "%s=%s" % (TOKEN_HEADER, token)
    return {k: keys[k] for k in OUR_KEYS}


def is_ours(key, value, port, any_port=False):
    if not isinstance(value, str):
        return False
    if key == "OTEL_EXPORTER_OTLP_HEADERS":
        return OUR_HEADER.fullmatch(value) is not None
    if key == "OTEL_EXPORTER_OTLP_ENDPOINT":
        return value == "http://127.0.0.1:%d" % port or (any_port and LOOPBACK_ENDPOINT.fullmatch(value) is not None)
    return FIXED.get(key) == value


def foreign_keys(env, port):
    """The routing keys of one environment that are not barograph's. barograph
    always writes its endpoint and its token header together, so an environment
    that routes telemetry without both is someone else's as a whole: without an
    endpoint, Claude Code exports to the OpenTelemetry default, localhost:4318,
    where another collector may listen."""
    keys = sorted(k for k in env if routes(k))
    if not keys:
        return []
    mine = has_our_keys(env)
    bad = [k for k in keys if not is_ours(k, env[k], port, any_port=mine)]
    if bad:
        return bad
    if not mine or "OTEL_EXPORTER_OTLP_ENDPOINT" not in env:
        return keys
    return []


def read_json_file(path):
    with open(path, "rb") as f:
        data = f.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError("larger than 4 MiB")
    return json.loads(data.decode("utf-8"))


def managed_findings(root):
    found = []
    base = os.path.join(root, MANAGED_DIR)
    files = [os.path.join(base, "managed-settings.json")]
    dropins = os.path.join(base, "managed-settings.d")
    if os.path.isdir(dropins):
        files += [os.path.join(dropins, n) for n in sorted(os.listdir(dropins)) if n.endswith(".json") and not n.startswith(".")]
    for path in files:
        if not os.path.exists(path):
            continue
        try:
            policy = read_json_file(path)
        except (OSError, ValueError):
            found.append("%s exists and cannot be read: assuming it configures telemetry" % path)
            continue
        if mentions_telemetry(policy):
            found.append("your organization's managed settings (%s) configure telemetry" % path)
    mdm = os.path.join(root, MDM_DIR)
    plists = [os.path.join(mdm, MDM_DOMAIN)]
    if os.path.isdir(mdm):
        plists += [os.path.join(mdm, d, MDM_DOMAIN) for d in sorted(os.listdir(mdm)) if os.path.isdir(os.path.join(mdm, d))]
    for path in plists:
        if not os.path.exists(path):
            continue
        try:
            with open(path, "rb") as f:
                policy = plistlib.load(f)
        except Exception:  # noqa: BLE001 - any unreadable profile counts as a company setup
            found.append("%s exists and cannot be read: assuming it configures telemetry" % path)
            continue
        if mentions_telemetry(policy):
            found.append("your organization's device profile (%s) configures telemetry" % path)
    return found


def launchd_env():
    if not shutil.which("launchctl"):
        return {}
    env = {}
    for key in LAUNCHD_KEYS:
        try:
            out = subprocess.run(["launchctl", "getenv", key], capture_output=True, text=True, timeout=5, check=False).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            continue
        if out:
            env[key] = out
    return env


def claude_folder(path):
    """Claude Code's folder, resolved; it must be inside your home folder."""
    home = os.path.realpath(os.path.expanduser("~"))
    real = os.path.realpath(path)
    if not real.startswith(home + os.sep):
        raise Refused("%s is not inside your home folder (%s): barograph only changes your own Claude Code's settings" % (path, home))
    return real


def settings_path(claude_dir):
    return os.path.join(claude_dir, "settings.json")


def load_settings(claude_dir, must_exist=False):
    """settings.json as a dict ({} if missing), after the checks above."""
    data = load_object(settings_path(claude_dir), must_exist)
    if not isinstance(data.get("env", {}), dict):
        raise Refused("the env entry of %s is not an object" % settings_path(claude_dir))
    return data


def load_object(path, must_exist=False):
    """A settings file as a dict ({} if missing): refused if it is a link, not a
    regular file, another account's, or not a JSON object. barograph claude tune
    apply loads every file it changes through this."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        if must_exist:
            raise Refused("%s does not exist" % path)
        return {}
    if stat.S_ISLNK(st.st_mode):
        raise Refused("%s is a link (to a dotfiles folder?): barograph does not write through links" % path)
    if not stat.S_ISREG(st.st_mode):
        raise Refused("%s is not a regular file" % path)
    if st.st_uid != os.geteuid():
        raise Refused("%s belongs to another account" % path)
    try:
        data = read_json_file(path)
    except (OSError, ValueError) as e:
        raise Refused("%s is not valid JSON (%s): fix it in Claude Code first" % (path, e))
    if not isinstance(data, dict):
        raise Refused("%s does not hold a JSON object" % path)
    return data


def settings_env(data):
    return data.get("env", {}) if isinstance(data.get("env", {}), dict) else {}


def has_our_keys(env):
    return is_ours("OTEL_EXPORTER_OTLP_HEADERS", env.get("OTEL_EXPORTER_OTLP_HEADERS"), 0)


def passed_on_by_claude_code(shell, env):
    """Whether the only routing key in the environment is CLAUDE_CODE_ENABLE_TELEMETRY=1
    while settings.json already points at barograph. Claude Code passes that key from
    its settings to the commands it runs (without the OTLP keys), so `barograph doctor`
    or `claude enable` run inside Claude Code sees it. On its own it names no exporter
    and no endpoint, so it cannot send telemetry anywhere."""
    return (set(shell) == {"CLAUDE_CODE_ENABLE_TELEMETRY"} and is_ours("CLAUDE_CODE_ENABLE_TELEMETRY", shell["CLAUDE_CODE_ENABLE_TELEMETRY"], 0)
            and has_our_keys(env) and is_ours("OTEL_EXPORTER_OTLP_ENDPOINT", env.get("OTEL_EXPORTER_OTLP_ENDPOINT"), 0, any_port=True))


def detect(claude_dir, port, root="/", environ=None, launchd=None):
    """Everything else that configures Claude Code's telemetry, as sentences."""
    found = managed_findings(root)
    remote = os.path.join(claude_dir, "remote-settings.json")
    if os.path.exists(remote):
        try:
            if mentions_telemetry(read_json_file(remote)):
                found.append("your organization's server-managed settings (cached in %s) configure telemetry" % remote)
        except (OSError, ValueError):
            pass   # Claude Code re-fetches it; an unreadable cache sets nothing
    env = settings_env(load_settings(claude_dir))   # Refused: the caller says why
    environ = os.environ if environ is None else environ
    shell = {k: v for k, v in environ.items() if routes(k)}
    if passed_on_by_claude_code(shell, env):
        shell = {}
    keys = foreign_keys(shell, port)
    if keys:
        found.append("your shell environment sets %s" % ", ".join(keys))
    keys = foreign_keys(launchd_env() if launchd is None else launchd, port)
    if keys:
        found.append("launchd's environment (launchctl setenv) sets %s" % ", ".join(keys))
    keys = foreign_keys(env, port)
    if keys:
        found.append("%s sets %s, which do not point at barograph" % (settings_path(claude_dir), ", ".join(keys)))
    return found


def file_state(path):
    """What settings.json is right now (None if missing): Claude Code, /config or a
    company tool can rewrite it while barograph reads, checks and rewrites it."""
    try:
        with open(path, "rb") as f:
            st = os.fstat(f.fileno())
            return (st.st_ino, st.st_size, st.st_mtime_ns, f.read(MAX_BYTES + 1))
    except FileNotFoundError:
        return None


def write_settings(claude_dir, data, expect):
    write_json(settings_path(claude_dir), data, expect)


def write_json(path, data, expect):
    """Replaces the file at path with data, unless it changed since `expect`
    (file_state), so another writer's endpoint or keys are not overwritten. A write
    that lands between this last check and the rename (well under a millisecond)
    can still be lost: POSIX has no compare-and-swap rename, and Claude Code and
    other tools take no lock on the file (THREAT-MODEL.md, O9)."""
    tmp = "%s.barograph-%d.tmp" % (path, os.getpid())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o600)
        if file_state(path) != expect:
            raise Refused("%s changed while barograph was updating it: nothing was written, run the command again" % path)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def backup(claude_dir):
    """A copy of settings.json as it was before barograph first changed it."""
    path = settings_path(claude_dir)
    copy = path + ".barograph-backup"
    if not os.path.exists(path) or os.path.lexists(copy):
        return
    with open(path, "rb") as f:
        data = f.read(MAX_BYTES)
    fd = os.open(copy, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)


def check_token(text):
    token = text.strip()
    if not re.fullmatch(r"[0-9a-f]{48}", token):
        raise Refused("the token is not 48 hex digits (run barograph install)")
    return token


def enable(claude_dir, port, token, root="/", environ=None, launchd=None):
    if not os.path.isdir(claude_dir):
        raise Refused("%s does not exist: run Claude Code once first" % claude_dir)
    found = detect(claude_dir, port, root, environ, launchd)  # never take the export from another setup
    if found:
        return found
    token = check_token(token)
    seen = file_state(settings_path(claude_dir))
    data = load_settings(claude_dir)
    env = dict(settings_env(data))
    # The file read here is the one that gets rewritten: check it, not only the
    # one detect() read a moment ago.
    keys = foreign_keys(env, port)
    if keys or file_state(settings_path(claude_dir)) != seen:
        return detect(claude_dir, port, root, environ, launchd) or [
            "%s changed while barograph was reading it: run the command again" % settings_path(claude_dir)]
    want = ours(port, token)
    if all(env.get(k) == v for k, v in want.items()):
        return []
    backup(claude_dir)
    env.update(want)
    data["env"] = env
    write_settings(claude_dir, data, seen)
    return []


def disable(claude_dir):
    """Removes the keys that still hold barograph's values. Returns their names."""
    seen = file_state(settings_path(claude_dir))
    data = load_settings(claude_dir)
    env = settings_env(data)
    if not env:
        return []
    if has_our_keys(env) and is_ours("OTEL_EXPORTER_OTLP_ENDPOINT", env.get("OTEL_EXPORTER_OTLP_ENDPOINT"), 0, any_port=True):
        drop = [k for k in OUR_KEYS if is_ours(k, env.get(k), 0, any_port=True)]
    else:
        # The endpoint is someone else's: leave their setup alone, but never
        # leave barograph's token where it would be sent to their collector.
        drop = [k for k in ("OTEL_EXPORTER_OTLP_HEADERS",) if is_ours(k, env.get(k), 0)]
    if not drop:
        return []
    env = {k: v for k, v in env.items() if k not in drop}
    if env:
        data["env"] = env
    else:
        data.pop("env", None)
    write_settings(claude_dir, data, seen)
    return drop


def status(claude_dir, port, root="/", environ=None, launchd=None):
    try:
        env = settings_env(load_settings(claude_dir))
    except Refused as e:
        return 3, [str(e)]
    mine = has_our_keys(env)
    found = detect(claude_dir, port, root, environ, launchd)
    if mine and found:
        return 6, ["barograph's keys are in %s, but another setup now configures telemetry:" % settings_path(claude_dir)] + found
    if found:
        return 3, found
    if mine and env.get("OTEL_EXPORTER_OTLP_ENDPOINT") != "http://127.0.0.1:%d" % port:
        return 4, ["Claude Code sends to %s, not to port %d" % (env.get("OTEL_EXPORTER_OTLP_ENDPOINT"), port)]
    if mine:
        return 0, ["Claude Code sends its usage to barograph on 127.0.0.1:%d" % port]
    return 5, ["barograph's keys are not in %s" % settings_path(claude_dir)]


def main(argv):
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("command", choices=("detect", "enable", "disable", "status"))
    p.add_argument("--claude-dir", required=True)
    p.add_argument("--port", type=int, default=14318)
    a = p.parse_args(argv)
    if not 1024 < a.port < 65536:
        print("error: --port must be 1025 to 65535", file=sys.stderr)
        return 1
    try:
        claude_dir = claude_folder(a.claude_dir)
        if a.command == "detect":
            found = detect(claude_dir, a.port)
            for line in found:
                print(line)
            return 3 if found else 0
        if a.command == "enable":
            found = enable(claude_dir, a.port, sys.stdin.read(100))
            for line in found:
                print(line)
            return 3 if found else 0
        if a.command == "disable":
            dropped = disable(claude_dir)
            if dropped:
                print("removed %s from %s" % (", ".join(dropped), settings_path(claude_dir)))
            return 0
        code, lines = status(claude_dir, a.port)
        for line in lines:
            print(line)
        return code
    except Refused as e:
        print("error: %s" % e, file=sys.stderr)
        return 1
    except OSError as e:
        print("error: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
