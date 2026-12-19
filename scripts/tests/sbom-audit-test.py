#!/usr/bin/env python3
"""Tests for the SPDX expression classifier in scripts/sbom_audit.py, which
gates CI: a copyleft license must never be classified as permissive.

Usage: python3 scripts/tests/sbom-audit-test.py
"""
import importlib.util
import os
import sys

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("sbom_audit", os.path.join(here, "..", "sbom_audit.py"))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

CASES = [
    # Single licenses and the forms already in the committed SBOMs.
    ("MIT", "permissive"),
    ("GPL-3.0-only", "strong-copyleft"),
    ("Apache-2.0 OR MIT", "permissive"),
    ("Apache-2.0 AND MIT", "permissive"),
    ("BSD-3-Clause OR GPL-2.0", "permissive"),
    ("Apache-2.0 OR MPL-1.1", "permissive"),
    ("MIT and ISC", "permissive"),
    ("MIT or GPL-2.0-only", "permissive"),
    # AND binds tighter than OR; parentheses group.
    ("GPL-2.0-only AND (MIT OR Apache-2.0)", "strong-copyleft"),
    ("(MIT OR Apache-2.0) AND (GPL-3.0-only)", "strong-copyleft"),
    ("(MIT OR Apache-2.0) AND (GPL-3.0-only OR MPL-2.0)", "weak-copyleft"),
    ("MIT OR GPL-2.0-only AND LGPL-2.1-only", "permissive"),
    ("GPL-2.0-only AND LGPL-2.1-only OR MPL-2.0", "weak-copyleft"),
    ("((GPL-3.0-only))", "strong-copyleft"),
    ("(MIT OR GPL-3.0-only) AND MPL-2.0", "weak-copyleft"),
    # WITH attaches an exception to one license.
    ("GPL-2.0-only WITH Classpath-exception-2.0", "strong-copyleft"),
    ("GPL-2.0-only WITH Classpath-exception-2.0 OR MIT", "permissive"),
    ("Apache-2.0 WITH LLVM-exception AND GPL-3.0-only", "strong-copyleft"),
    # Malformed expressions need review; they never pass as permissive.
    ("MIT AND", "unidentified"),
    ("(MIT OR Apache-2.0", "unidentified"),
    ("MIT OR Apache-2.0)", "unidentified"),
    ("OR MIT", "unidentified"),
    ("MIT WITH", "unidentified"),
    ("", "unidentified"),
    ("()", "unidentified"),
]

failures = 0
for expr, want in CASES:
    got = audit.classify_expr(expr)
    if got != want:
        print(f"  ✘ classify_expr({expr!r}) is {got}, expected {want}")
        failures += 1
# Reviewed prefixes ("root*", "ns/*") cover a package and what is below it, never
# a sibling that merely starts the same: that would mark an unrelated package reviewed.
MATCHES = [
    ("github.com/grafana/grafana*", "github.com/grafana/grafana", True),
    ("github.com/grafana/grafana*", "github.com/grafana/grafana/pkg/apimachinery", True),
    ("github.com/grafana/grafana*", "github.com/grafana/grafana-extra", False),
    ("github.com/grafana/grafana*", "github.com/grafana/grafanax", False),
    ("github.com/grafana/alerting*", "github.com/grafana/alerting-evil", False),
    ("@grafana/*", "@grafana/ui", True),
    ("@grafana/*", "@grafana-evil/ui", False),
    ("github.com/hashicorp/*", "github.com/hashicorp/go-plugin", True),
    ("MIT-pkg", "MIT-pkg", True),
    ("MIT-pkg", "MIT-pkg2", False),
]
for key, name, want in MATCHES:
    got = audit.reviewed_key_matches(key, name)
    if got != want:
        print(f"  ✘ reviewed_key_matches({key!r}, {name!r}) is {got}, expected {want}")
        failures += 1

if failures:
    print(f"sbom_audit tests: {failures} failure(s)")
    sys.exit(1)
print(f"sbom_audit tests: all {len(CASES) + len(MATCHES)} passed")
