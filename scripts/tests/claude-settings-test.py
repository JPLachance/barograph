#!/usr/bin/env python3
"""Tests for scripts/claude_settings.py: barograph never takes Claude Code's
telemetry from another setup, and changes only its own keys.

Run: python3 -I scripts/tests/claude-settings-test.py
"""
import json
import os
import plistlib
import stat
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True   # leave no __pycache__ in the checkout
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import claude_settings as cs  # noqa: E402

HEX = "0123456789abcdef"
TOKEN = HEX * 3  # built at run time, so secret scanners see no literal
PORT = 14318
COMPANY = {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp",
           "OTEL_EXPORTER_OTLP_ENDPOINT": "https://otel.corp.example:4318",
           "OTEL_EXPORTER_OTLP_HEADERS": "Authorization=Bearer company-secret"}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.tmp.name, "root")
        self.claude = os.path.join(self.tmp.name, "home", ".claude")
        os.makedirs(self.root)
        os.makedirs(self.claude)
        self.home = os.environ.get("HOME")
        os.environ["HOME"] = os.path.join(self.tmp.name, "home")
        self.settings = os.path.join(self.claude, "settings.json")

    def tearDown(self):
        if self.home is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = self.home
        self.tmp.cleanup()

    def write_settings(self, data):
        with open(self.settings, "w") as f:
            json.dump(data, f)

    def text(self, path=None):
        with open(path or self.settings) as f:
            return f.read()

    def read_settings(self):
        with open(self.settings) as f:
            return json.load(f)

    def managed(self, name, data, dropin=False):
        d = os.path.join(self.root, cs.MANAGED_DIR, "managed-settings.d" if dropin else "")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, name), "w") as f:
            f.write(data if isinstance(data, str) else json.dumps(data))

    def detect(self, environ=None, launchd=None, port=PORT):
        return cs.detect(self.claude, port, root=self.root, environ=environ or {}, launchd=launchd or {})

    def enable(self, environ=None, launchd=None, port=PORT, token=TOKEN + "\n"):
        return cs.enable(self.claude, port, token, root=self.root, environ=environ or {}, launchd=launchd or {})

    def status(self, environ=None, port=PORT):
        return cs.status(self.claude, port, root=self.root, environ=environ or {}, launchd={})[0]


class Detection(Base):
    def test_a_mac_without_telemetry_settings_is_free(self):
        self.assertEqual(self.detect(), [])
        self.write_settings({"model": "opus", "env": {"BASH_DEFAULT_TIMEOUT_MS": "60000", "OTEL_LOG_USER_PROMPTS": "0"}})
        self.assertEqual(self.detect(), [])

    def test_managed_settings_files_and_dropins(self):
        self.managed("managed-settings.json", {"permissions": {"deny": ["Read(./.env)"]}})
        self.assertEqual(self.detect(), [], "a policy that says nothing about telemetry is not a collector")
        self.managed("10-telemetry.json", {"env": {"OTEL_EXPORTER_OTLP_ENDPOINT": "https://otel.corp.example"}}, dropin=True)
        self.assertEqual(len(self.detect()), 1)

    def test_every_telemetry_key_counts_in_a_managed_policy(self):
        for policy in ({"env": {"CLAUDE_CODE_ENABLE_TELEMETRY": "0"}}, {"otelHeadersHelper": "/usr/local/bin/otel-auth"},
                       {"env": {"OTEL_EXPORTER_OTLP_LOGS_ENDPOINT": "https://siem.example"}}, {"env": {"BETA_TRACING_ENDPOINT": "x"}}):
            self.managed("managed-settings.json", policy)
            self.assertEqual(len(self.detect()), 1, policy)

    def test_an_unreadable_policy_counts_as_a_company_setup(self):
        self.managed("managed-settings.json", "{not json")
        self.assertIn("cannot be read", self.detect()[0])

    def test_mdm_profiles(self):
        for sub in ("", "someone"):
            d = os.path.join(self.root, cs.MDM_DIR, sub)
            os.makedirs(d, exist_ok=True)
            with open(os.path.join(d, cs.MDM_DOMAIN), "wb") as f:
                plistlib.dump({"env": {"OTEL_EXPORTER_OTLP_ENDPOINT": "https://otel.corp.example"}}, f, fmt=plistlib.FMT_BINARY)
        self.assertEqual(len(self.detect()), 2)

    def test_cached_server_managed_settings(self):
        with open(os.path.join(self.claude, "remote-settings.json"), "w") as f:
            json.dump({}, f)
        self.assertEqual(self.detect(), [])
        with open(os.path.join(self.claude, "remote-settings.json"), "w") as f:
            json.dump({"env": dict(COMPANY)}, f)
        self.assertIn("server-managed", self.detect()[0])

    def test_shell_and_launchd_environments(self):
        self.assertIn("shell", self.detect(environ=dict(COMPANY))[0])
        self.assertIn("launchd", self.detect(launchd={"OTEL_EXPORTER_OTLP_ENDPOINT": "https://otel.corp.example"})[0])

    def test_telemetry_on_without_an_endpoint_belongs_to_someone_else(self):
        # It exports to localhost:4318, where a collector of theirs may listen.
        self.assertEqual(len(self.detect(environ={"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp"})), 1)

    def test_a_local_collector_on_loopback_is_not_barograph(self):
        env = {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "otlp", "OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:4318"}
        self.assertEqual(len(self.detect(environ=env)), 1)

    def test_barograph_s_own_keys_inherited_from_claude_code_are_fine(self):
        self.assertEqual(self.detect(environ=cs.ours(PORT, TOKEN)), [])

    def test_the_flag_claude_code_passes_on_is_fine_once_barograph_is_on(self):
        # Inside Claude Code, commands inherit CLAUDE_CODE_ENABLE_TELEMETRY=1 from
        # barograph's own settings, without the OTLP keys (seen on Claude Code 2.1.353).
        flag = {"CLAUDE_CODE_ENABLE_TELEMETRY": "1"}
        self.assertEqual(len(self.detect(environ=flag)), 1, "before enable it is someone else's")
        self.write_settings({"env": cs.ours(PORT, TOKEN)})
        self.assertEqual(self.detect(environ=flag), [])
        self.assertEqual(self.status(environ=flag), 0)
        self.assertEqual(len(self.detect(environ=dict(flag, OTEL_METRICS_EXPORTER="otlp"))), 1, "an exporter is still someone else's")
        self.assertEqual(len(self.detect(environ={"CLAUDE_CODE_ENABLE_TELEMETRY": "true"})), 1)
        self.write_settings({"env": dict(cs.ours(PORT, TOKEN), OTEL_EXPORTER_OTLP_ENDPOINT="https://otel.corp.example")})
        self.assertTrue(any("shell" in f for f in self.detect(environ=flag)))

    def test_foreign_keys_in_user_settings(self):
        self.write_settings({"env": dict(COMPANY)})
        self.assertIn("settings.json", self.detect()[0])


class Enable(Base):
    def test_writes_the_six_keys_and_keeps_everything_else(self):
        self.write_settings({"model": "opus", "env": {"BASH_DEFAULT_TIMEOUT_MS": "60000"}, "permissions": {"allow": ["Bash(ls)"]}})
        os.chmod(self.settings, 0o700)  # not 0o600, and no group or other bits (CodeQL)
        self.assertEqual(self.enable(), [])
        data = self.read_settings()
        self.assertEqual(data["model"], "opus")
        self.assertEqual(data["permissions"], {"allow": ["Bash(ls)"]})
        self.assertEqual(data["env"]["BASH_DEFAULT_TIMEOUT_MS"], "60000")
        for k, v in cs.ours(PORT, TOKEN).items():
            self.assertEqual(data["env"][k], v)
        self.assertEqual(data["env"]["OTEL_EXPORTER_OTLP_ENDPOINT"], "http://127.0.0.1:14318")
        self.assertEqual(data["env"]["OTEL_EXPORTER_OTLP_HEADERS"], "x-barograph-token=" + TOKEN)
        self.assertEqual(stat.S_IMODE(os.stat(self.settings).st_mode), 0o600, "the token is private")
        with open(self.settings + ".barograph-backup") as f:
            self.assertNotIn("barograph-token", f.read())
        self.assertEqual(self.status(), 0)
        self.assertEqual([n for n in os.listdir(self.claude) if n.endswith(".tmp")], [])

    def test_creates_settings_when_there_are_none(self):
        self.assertEqual(self.enable(), [])
        self.assertEqual(len(self.read_settings()["env"]), 6)

    def test_never_takes_the_export_from_another_setup(self):
        self.write_settings({"env": dict(COMPANY)})
        before = self.text()
        self.assertNotEqual(self.enable(), [])
        self.assertEqual(self.text(), before)
        os.unlink(self.settings)
        self.managed("managed-settings.json", {"env": dict(COMPANY)})
        self.assertNotEqual(self.enable(), [])
        self.assertFalse(os.path.exists(self.settings))
        os.unlink(os.path.join(self.root, cs.MANAGED_DIR, "managed-settings.json"))
        self.assertNotEqual(self.enable(environ=dict(COMPANY)), [], "settings.json would win over the shell's collector")
        self.assertFalse(os.path.exists(self.settings))

    def test_a_setup_written_while_enabling_is_never_overwritten(self):
        """Claude Code, /config or a company tool can write settings.json between
        barograph's check and its write: that file wins, untouched."""
        for when in ("after the check", "just before the write"):
            self.write_settings({"model": "opus"})
            real_load, real_state = cs.load_settings, cs.file_state
            calls = []

            def company_writes(*a, **k):
                self.write_settings({"model": "opus", "env": dict(COMPANY)})
                os.utime(self.settings, ns=(1, 1))   # a new mtime even on coarse clocks

            def load(*a, **k):
                data = real_load(*a, **k)
                if when == "after the check":
                    company_writes()
                return data

            def state(path):
                calls.append(path)
                if when == "just before the write" and len(calls) == 3:
                    company_writes()
                return real_state(path)

            cs.load_settings, cs.file_state = load, state
            try:
                result = self.enable()
            except cs.Refused as e:
                result = [str(e)]
            finally:
                cs.load_settings, cs.file_state = real_load, real_state
            self.assertNotEqual(result, [], when)
            self.assertEqual(self.read_settings(), {"model": "opus", "env": dict(COMPANY)}, when)
            self.assertEqual([n for n in os.listdir(self.claude) if n.endswith(".tmp")], [], when)

    def test_refuses_links_and_broken_files(self):
        target = os.path.join(self.tmp.name, "dotfiles-settings.json")
        with open(target, "w") as f:
            f.write("{}")
        os.symlink(target, self.settings)
        with self.assertRaises(cs.Refused):
            self.enable()
        self.assertEqual(self.text(target), "{}")
        os.unlink(self.settings)
        for broken in ("{oops", "[]", '{"env": "x"}'):
            with open(self.settings, "w") as f:
                f.write(broken)
            with self.assertRaises(cs.Refused):
                self.enable()
            self.assertEqual(self.text(), broken)

    def test_refuses_a_bad_token(self):
        for bad in ("", "not-a-token", TOKEN[:-1], TOKEN + "0", TOKEN.upper()):
            with self.assertRaises(cs.Refused):
                self.enable(token=bad)
        self.assertFalse(os.path.exists(self.settings))

    def test_only_a_claude_folder_inside_home(self):
        self.assertEqual(cs.claude_folder(self.claude), os.path.realpath(self.claude))
        for outside in (self.tmp.name, self.root, "/", os.path.join(self.tmp.name, "home-other")):
            with self.assertRaises(cs.Refused):
                cs.claude_folder(outside)
        os.symlink(self.root, os.path.join(self.tmp.name, "home", "link"))
        with self.assertRaises(cs.Refused):
            cs.claude_folder(os.path.join(self.tmp.name, "home", "link"))

    def test_a_new_port_replaces_the_old_endpoint(self):
        self.enable()
        self.assertEqual(self.status(port=15000), 4)
        self.assertEqual(self.enable(port=15000), [])
        self.assertEqual(self.read_settings()["env"]["OTEL_EXPORTER_OTLP_ENDPOINT"], "http://127.0.0.1:15000")
        self.assertEqual(self.status(port=15000), 0)


class Disable(Base):
    def test_removes_only_barograph_s_keys(self):
        self.write_settings({"model": "opus", "env": {"BASH_DEFAULT_TIMEOUT_MS": "60000"}})
        self.enable()
        self.assertEqual(sorted(cs.disable(self.claude)), sorted(cs.OUR_KEYS))
        self.assertEqual(self.read_settings(), {"model": "opus", "env": {"BASH_DEFAULT_TIMEOUT_MS": "60000"}})
        self.assertEqual(cs.disable(self.claude), [])
        self.assertEqual(self.status(), 5)

    def test_a_change_while_disabling_is_never_overwritten(self):
        self.enable()
        seen = cs.file_state(self.settings)
        self.write_settings({"model": "sonnet", "env": cs.ours(PORT, TOKEN)})
        with self.assertRaises(cs.Refused):
            cs.write_settings(self.claude, {}, seen)
        self.assertEqual(self.read_settings()["model"], "sonnet")

    def test_drops_an_empty_env_block(self):
        self.enable()
        cs.disable(self.claude)
        self.assertEqual(self.read_settings(), {})

    def test_leaves_someone_else_s_setup_but_takes_the_token_back(self):
        env = dict(COMPANY)
        env["OTEL_EXPORTER_OTLP_HEADERS"] = "x-barograph-token=" + TOKEN
        self.write_settings({"env": env})
        self.assertEqual(cs.disable(self.claude), ["OTEL_EXPORTER_OTLP_HEADERS"])
        left = self.read_settings()["env"]
        self.assertEqual(left["OTEL_EXPORTER_OTLP_ENDPOINT"], COMPANY["OTEL_EXPORTER_OTLP_ENDPOINT"])
        self.assertNotIn("OTEL_EXPORTER_OTLP_HEADERS", left)

    def test_values_the_user_changed_stay(self):
        self.enable()
        data = self.read_settings()
        data["env"]["OTEL_METRICS_EXPORTER"] = "otlp,console"
        self.write_settings(data)
        cs.disable(self.claude)
        self.assertEqual(self.read_settings(), {"env": {"OTEL_METRICS_EXPORTER": "otlp,console"}})


class Status(Base):
    def test_states(self):
        self.assertEqual(self.status(), 5)
        self.enable()
        self.assertEqual(self.status(), 0)
        self.assertEqual(self.status(port=15000), 4)
        self.managed("managed-settings.json", {"env": dict(COMPANY)})
        self.assertEqual(self.status(), 6, "a company setup that appeared after enable is a conflict")
        cs.disable(self.claude)
        self.assertEqual(self.status(), 3)

    def test_the_command_line_never_prints_the_token(self):
        self.enable()
        import contextlib
        import io
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            for cmd in ("status", "detect", "disable"):
                cs.main([cmd, "--claude-dir", self.claude, "--port", str(PORT)])
        self.assertNotIn(TOKEN, out.getvalue())


if __name__ == "__main__":
    unittest.main(verbosity=1)
