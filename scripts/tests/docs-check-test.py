#!/usr/bin/env python3
"""Tests docs-check.py: each problem, put into a copy of the documentation, is reported.

Usage: python3 -I scripts/tests/docs-check-test.py
"""
import importlib.util
import shutil
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
spec = importlib.util.spec_from_file_location("docs_check", HERE / "docs-check.py")
docs_check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(docs_check)


class DocsCheck(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        cls.root = Path(temporary.name).resolve() / "repo"
        shutil.copytree(ROOT, cls.root, symlinks=True, ignore=shutil.ignore_patterns(".git", ".build", ".claude-security", "CLAUDE-SECURITY-*"))

    def problems_after(self, path, old, new):
        """The problems reported while `old` is `new` in one file of the copy."""
        file = self.root / path
        original = file.read_text(encoding="utf-8")
        self.assertIn(old, original, "update this test: %s changed" % path)
        file.write_text(original.replace(old, new, 1), encoding="utf-8")
        try:
            return "\n".join(docs_check.check(self.root))
        finally:
            file.write_text(original, encoding="utf-8")

    def test_the_documentation_has_no_problem(self):
        self.assertEqual(docs_check.check(self.root), [])

    def test_broken_link(self):
        self.assertIn("broken link", self.problems_after("README.md", "(docs/README.md)", "(docs/gone.md)"))

    def test_link_out_of_the_repository(self):
        self.assertIn("broken link", self.problems_after("README.md", "(docs/README.md)", "(../../etc)"))

    def test_missing_heading(self):
        self.assertIn("no such heading", self.problems_after("docs/explain/how-it-works.md", "## Limits", "## Bounds"))

    def test_links_in_code_are_examples(self):
        self.assertEqual(self.problems_after("README.md", "## Install", "`[a](gone.md)`\n\n```\n[b](gone.md)\n```\n\n## Install"), "")

    def test_page_outside_the_index(self):
        page = self.root / "docs/use/lost.md"
        page.write_text("# Lost\n", encoding="utf-8")
        self.addCleanup(page.unlink)
        self.assertEqual(docs_check.check(self.root), ["docs/use/lost.md: not reachable from docs/README.md"])

    def test_local_scan_reports_are_skipped(self):
        report = self.root / "CLAUDE-SECURITY-20260101/report.md"
        report.parent.mkdir()
        self.addCleanup(shutil.rmtree, report.parent)
        report.write_text("[gone](gone.md)\n", encoding="utf-8")
        self.assertEqual(docs_check.check(self.root), [])

    def test_command_added_or_removed(self):
        self.assertIn("missing command", self.problems_after("scripts/barograph", "  doctor) ", "  doctor|pause) "))
        self.assertIn("unknown command", self.problems_after("scripts/barograph", "  doctor) ", "  check) "))
        self.assertIn("missing barograph claude command", self.problems_after("scripts/claude.sh", "  import) ", "  import|pull) "))

    def test_setting_added(self):
        self.assertIn("missing setting BAROGRAPH_NEW", self.problems_after(
            "scripts/common.sh", 'BAROGRAPH_RETENTION="$', 'BAROGRAPH_NEW="${BAROGRAPH_NEW:-1}"\nBAROGRAPH_RETENTION="$'))

    def test_metric_renamed(self):
        collector = "exporter/Sources/barograph-exporter/SystemCollector.swift"
        problems = self.problems_after(collector, '"swap_used_bytes"', '"swap_in_use_bytes"')
        self.assertIn("missing metric swap_in_use_bytes", problems)
        self.assertIn("unknown metric swap_used_bytes", problems)

    def test_metric_families(self):
        page = "docs/reference/metrics.md"
        self.assertIn("missing metric vm_*_pages_total", self.problems_after(page, "| `barograph_vm_<event>_pages_total`", "| `x`"))
        self.assertIn("missing metric powermetrics_*_*",
                      self.problems_after(page, "| `barograph_powermetrics_<section>_<value>`", "| `x`"))

    def test_longer_fences(self):
        for block in ("````\n```\n[a](gone.md)\n```\n[b](gone.md)\n````", "```\n[a](gone.md)\n`````", "~~~\n~~~`\n[a](gone.md)\n~~~"):
            self.assertEqual(self.problems_after("README.md", "## Install", block + "\n\n## Install"), "")
        after = "```\nx\n```\n[a](gone.md)\n\n## Install"
        self.assertIn("broken link gone.md", self.problems_after("README.md", "## Install", after))

    def test_agents_file_too_long(self):
        self.assertIn("AGENTS.md: ", self.problems_after("AGENTS.md", "## Always", "## Always" + " more" * 800))

    def test_agents_page_without_a_route(self):
        self.assertIn("no link to .agents/ship.md", self.problems_after("AGENTS.md", "(.agents/ship.md)", "(README.md)"))

    def test_decision_status_differs_from_the_index(self):
        record = "docs/adr/0001-combine-proven-tools-with-a-native-exporter.md"
        self.assertIn("in the index", self.problems_after(record, "Accepted", "Proposed"))
        self.assertIn("no valid status", self.problems_after(record, "Accepted", "Maybe"))

    def test_decision_missing_from_the_index(self):
        self.assertIn("missing in the index", self.problems_after("docs/adr/README.md", "| 2 | [", "| two | ["))


if __name__ == "__main__":
    unittest.main()
