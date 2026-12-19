#!/usr/bin/env python3
"""License audit over the CycloneDX SBOMs in sbom/.

Each package is classified by the MOST restrictive license detected in it.
syft reports every license file it finds in a module (including vendored code
and NOTICE files), so one package can carry several detections:

  permissive         only well-known permissive licenses
  permissive+notice  permissive license(s) plus license-like text syft could not
                     name (in practice: Apache NOTICE files, public-domain
                     dedications, files named notice.go). Sampled, not reviewed
                     one by one; see LICENSE-AUDIT.md.
  weak-copyleft      MPL / EPL / LGPL / CDDL
  share-alike        CC-BY-SA
  unidentified       no license detected, or only unrecognised text
  strong-copyleft    GPL / AGPL

SPDX expressions are honoured: "A OR B" takes the least restrictive option,
"A AND B" the most restrictive.

Everything outside permissive / permissive+notice must have a verdict in
sbom/reviewed.json (package name, or prefix ending in *). The script exits
non-zero if any does not, so it can gate CI.

Usage: python3 scripts/sbom_audit.py [sbom-dir] > sbom/LICENSE-AUDIT-DATA.md
"""
from __future__ import annotations

import glob
import json
import os
import re
import sys
from collections import Counter, defaultdict

PERMISSIVE = {
    "MIT", "MIT-0", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "BSD-2-Clause-Views",
    "ISC", "0BSD", "Unlicense", "CC0-1.0", "BSL-1.0", "Zlib", "Unicode-DFS-2016",
    "Unicode-3.0", "HPND", "NCSA", "OpenSSL", "CC-BY-3.0", "CC-BY-4.0", "Python-2.0",
    "PostgreSQL", "X11", "BlueOak-1.0.0", "WTFPL", "MIT-CMU", "Artistic-2.0",
}
WEAK_COPYLEFT = {"MPL-1.1", "MPL-2.0", "EPL-1.0", "EPL-2.0", "LGPL-2.1-only", "LGPL-2.1-or-later",
                 "LGPL-3.0-only", "LGPL-3.0-or-later", "CDDL-1.0", "CDDL-1.1"}
SHARE_ALIKE = {"CC-BY-SA-3.0", "CC-BY-SA-4.0"}
STRONG_COPYLEFT_PREFIXES = ("GPL-", "AGPL-")

CLASSES = ["permissive", "permissive+notice", "weak-copyleft", "share-alike", "unidentified", "strong-copyleft"]
RANK = {c: i for i, c in enumerate(CLASSES)}
NEEDS_REVIEW = {"weak-copyleft", "share-alike", "unidentified", "strong-copyleft"}

HERE = os.path.dirname(os.path.abspath(__file__))
REVIEWED_FILE = os.path.join(HERE, "..", "sbom", "reviewed.json")
REVIEWED: dict = json.load(open(REVIEWED_FILE)) if os.path.exists(REVIEWED_FILE) else {}


def classify_id(lic: str) -> str:
    lic = lic.strip().strip("()").rstrip("*").strip()
    if lic in PERMISSIVE:
        return "permissive"
    if lic in WEAK_COPYLEFT:
        return "weak-copyleft"
    if lic in SHARE_ALIKE:
        return "share-alike"
    if lic.startswith(STRONG_COPYLEFT_PREFIXES):
        return "strong-copyleft"
    return "unidentified"


def classify_expr(expr: str) -> str:
    """Classifies an SPDX license expression with SPDX precedence: WITH binds
    tightest, then AND, then OR; parentheses group. "A OR B" takes the least
    restrictive option, "A AND B" the most restrictive. Keywords are matched
    case-insensitively (syft reports names such as "MIT and ISC"). A malformed
    expression is "unidentified", so it needs review rather than passing."""
    tokens = re.findall(r"\(|\)|[^\s()]+", expr)
    pos = 0

    def peek() -> str | None:
        return tokens[pos] if pos < len(tokens) else None

    def is_kw(tok: str | None, kw: str) -> bool:
        return tok is not None and tok.upper() == kw

    def take() -> str:
        nonlocal pos
        pos += 1
        return tokens[pos - 1]

    def leaf() -> str:
        words = []
        while peek() is not None and peek() not in ("(", ")") and not any(is_kw(peek(), k) for k in ("AND", "OR", "WITH")):
            words.append(take())
        if not words:
            raise ValueError("license expected")
        if is_kw(peek(), "WITH"):   # an exception adds permissions; the license decides
            take()
            if peek() is None or peek() in ("(", ")"):
                raise ValueError("exception expected")
            while peek() is not None and peek() not in ("(", ")") and not any(is_kw(peek(), k) for k in ("AND", "OR")):
                take()
        return classify_id(" ".join(words))

    def atom() -> str:
        if peek() == "(":
            take()
            cls = or_expr()
            if take() != ")":
                raise ValueError(") expected")
            return cls
        return leaf()

    def and_expr() -> str:
        parts = [atom()]
        while is_kw(peek(), "AND"):
            take()
            parts.append(atom())
        return max(parts, key=RANK.get)

    def or_expr() -> str:
        parts = [and_expr()]
        while is_kw(peek(), "OR"):
            take()
            parts.append(and_expr())
        return min(parts, key=RANK.get)

    try:
        cls = or_expr()
        if pos != len(tokens):
            raise ValueError("unexpected token")
        return cls
    except (ValueError, IndexError):
        return "unidentified"


def detections(component) -> list[str]:
    out = []
    for entry in component.get("licenses") or []:
        if "license" in entry:
            lic = entry["license"].get("id") or entry["license"].get("name") or "?"
            out.append("unrecognised-text" if lic.startswith("sha256:") else lic)
        elif "expression" in entry:
            out.append(entry["expression"])
    return sorted(set(out))


def classify(lics: list[str]) -> str:
    if not lics:
        return "unidentified"
    named = [l for l in lics if l != "unrecognised-text"]
    if not named:
        return "unidentified"
    worst = max((classify_expr(l) for l in named), key=RANK.get)
    if worst == "permissive" and len(named) < len(lics):
        return "permissive+notice"
    return worst


def reviewed_key_matches(key: str, name: str) -> bool:
    """A key is an exact name, or a prefix ending in "*". "ns/*" covers every
    package under ns/; "root*" covers root and what is below it (root/...), never
    a sibling that merely starts the same (root-extra is another package)."""
    if not key.endswith("*"):
        return name == key
    root = key[:-1]
    if root.endswith("/"):
        return name.startswith(root)
    return name == root or name.startswith(root + "/")


def verdict_for(name: str) -> str | None:
    best = None
    for key, text in REVIEWED.items():
        hit = reviewed_key_matches(key, name)
        if hit and (best is None or len(key) > len(best[0])):
            best = (key, text)
    return best[1] if best else None


def main(sbom_dir: str) -> int:
    files = sorted(glob.glob(os.path.join(sbom_dir, "*.cdx.json")))
    summary, flagged, notice_examples = [], defaultdict(list), defaultdict(list)

    for path in files:
        name = os.path.basename(path)[: -len(".cdx.json")]
        counts = Counter()
        seen = set()
        for c in json.load(open(path)).get("components", []):
            if c.get("type") == "file" or not c.get("name"):
                continue
            if (c.get("purl") or "").startswith("pkg:brew/"):
                continue  # the Homebrew formula itself; see the component table
            key = (c["name"], c.get("version", ""))
            if key in seen:
                continue
            seen.add(key)
            lics = detections(c)
            cls = classify(lics)
            counts[cls] += 1
            if cls in NEEDS_REVIEW:
                flagged[name].append((cls, c["name"], c.get("version", ""), lics))
            elif cls == "permissive+notice" and len(notice_examples[name]) < 5:
                notice_examples[name].append(c["name"])
        summary.append((name, counts))

    print("# License audit data\n")
    print("Generated by `scripts/sbom_audit.py` from the CycloneDX SBOMs in this folder. Do not edit by hand.\n")
    print("## Packages by most restrictive detected license\n")
    print("| SBOM | " + " | ".join(CLASSES) + " | total |")
    print("|---|" + "---:|" * (len(CLASSES) + 1))
    totals = Counter()
    for name, counts in summary:
        totals.update(counts)
        print(f"| {name} | " + " | ".join(str(counts.get(c, 0)) for c in CLASSES) + f" | {sum(counts.values())} |")
    print("| **all** | " + " | ".join(f"**{totals.get(c, 0)}**" for c in CLASSES) + f" | **{sum(totals.values())}** |")

    unresolved = 0
    print("\n## Packages needing review\n")
    for name, items in flagged.items():
        print(f"### {name}\n")
        print("| class | package | version | detected | verdict |")
        print("|---|---|---|---|---|")
        for cls, pkg, ver, lics in sorted(items, key=lambda x: (-RANK[x[0]], x[1])):
            v = verdict_for(pkg)
            unresolved += v is None
            print(f"| {cls} | `{pkg}` | {ver} | {', '.join(lics) or 'none'} | {v or '**UNREVIEWED**'} |")
        print()
    print(f"**Unreviewed items: {unresolved}**")
    return 1 if unresolved else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "sbom")))
