#!/usr/bin/env python3
"""Checks that the documentation is complete and matches the code.

  - Every relative link and heading link in a Markdown page leads somewhere.
  - Every page under docs/ can be reached from docs/README.md.
  - The reference pages list exactly the commands, settings and exporter metrics
    that the code has.
  - AGENTS.md, which every AI session loads, stays short and links every .agents/ page.
  - Every decision record has a valid status and a matching row in the index.

Standard library only; reads files, writes nothing.
Usage: python3 -I scripts/tests/docs-check.py
"""
import re
import sys
from pathlib import Path

LINK = re.compile(r"\]\(<?([^)\s>]+)>?\)")
# A block ends at a fence of the same type that is at least as long.
FENCE = re.compile(r"^ *(`{3,}|~{3,})(?![`~]).*?^ *\1[`~]*[ \t]*$", re.M | re.S)
MAX_AGENTS_CHARACTERS = 4000
STATUS = re.compile(r"^- \*\*Status:\*\* (Accepted|Proposed|Superseded)\b", re.M)
# Not part of the repository: build output, and the reports of local security scans.
SKIPPED_FOLDERS = re.compile(r"\.build|\.git|\.claude-security|CLAUDE-SECURITY-.*")


def links(text):
    """The link targets in a page. Code blocks and inline code are examples, not links."""
    return LINK.findall(re.sub(r"`[^`\n]*`", "", FENCE.sub("", text)))


def anchors(text):
    """The heading anchors GitHub generates for a page."""
    seen, found = {}, set()
    for heading in re.findall(r"^#{1,6}[ \t]+(.+?)[ \t]*#*$", FENCE.sub("", text), flags=re.M):
        heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading)
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        found.add("%s-%d" % (slug, count) if count else slug)
    return found


def markdown_files(root):
    return sorted(p for p in root.rglob("*.md")
                  if not p.is_symlink()
                  and not any(SKIPPED_FOLDERS.fullmatch(part) for part in p.relative_to(root).parts))


def check_links(root):
    """Returns the problems, and for each page the files that it links to."""
    problems, graph = [], {}
    for page in markdown_files(root):
        name, targets = page.relative_to(root), set()
        for link in links(page.read_text(encoding="utf-8")):
            if re.match(r"[a-z][a-z0-9+.-]*:", link, re.I):
                continue
            path, _, anchor = link.partition("#")
            target = (page.parent / path).resolve() if path else page
            if root not in (target, *target.parents) or not target.exists():
                problems.append("%s: broken link %s" % (name, link))
                continue
            targets.add(target)
            if anchor and target.suffix == ".md" and anchor not in anchors(target.read_text(encoding="utf-8")):
                problems.append("%s: no such heading %s" % (name, link))
        graph[page] = targets
    return problems, graph


def check_reachable(root, graph):
    index = root / "docs/README.md"
    reached, queue = {index}, [index]
    while queue:
        for target in graph.get(queue.pop(), ()):
            if target not in reached:
                reached.add(target)
                queue.append(target)
    return ["%s: not reachable from docs/README.md" % page.relative_to(root)
            for page in sorted(graph) if root / "docs" in page.parents and page not in reached]


def compare(page, what, in_code, in_page):
    if not in_code:
        return ["%s: found no %s in the code; update docs-check.py" % (page, what)]
    return (["%s: missing %s %s" % (page, what, name) for name in sorted(in_code - in_page)]
            + ["%s: unknown %s %s" % (page, what, name) for name in sorted(in_page - in_code)])


def case_names(script):
    """The words that a script's last top-level `case` accepts, without options."""
    labels = re.findall(r"^  ([a-z|-]+)\)", script.rsplit("\ncase ", 1)[-1], flags=re.M)
    return {name for label in labels for name in label.split("|") if not name.startswith("-")}


def check_commands(root):
    page = "docs/reference/commands.md"
    text = (root / page).read_text(encoding="utf-8")
    main = case_names((root / "scripts/barograph").read_text(encoding="utf-8"))
    claude = case_names((root / "scripts/claude.sh").read_text(encoding="utf-8"))
    # `open` and `ui` are other names for `barograph`; `vmui` only says that it was removed.
    return (compare(page, "command", main - {"open", "ui", "vmui"},
                    set(re.findall(r"^\| `barograph ([a-z]+)", text, flags=re.M)))
            + compare(page, "barograph claude command", claude - {"help"},
                      set(re.findall(r"^\| `barograph claude ([a-z]+)", text, flags=re.M))))


def check_settings(root):
    page = "docs/reference/configuration.md"
    code = (root / "scripts/common.sh").read_text(encoding="utf-8")
    settings = set(re.findall(r'^(BAROGRAPH_[A-Z_]+)="\$\{\1:-', code, flags=re.M))
    text = (root / page).read_text(encoding="utf-8")
    return compare(page, "setting", settings, set(re.findall(r"^\| `(BAROGRAPH_[A-Z_]+)` \|", text, flags=re.M)))


def check_metrics(root):
    page = "docs/reference/metrics.md"
    code = "\n".join(p.read_text(encoding="utf-8")
                     for p in sorted((root / "exporter/Sources/barograph-exporter").glob("*.swift")))
    # Names given to the sink directly, and the disk and GPU names that a loop gives to it.
    # A part that changes is <name> in the page and \(name) in Swift: * stands for both.
    names = set(re.sub(r"\\\(\w+\)", "*", name) for name in re.findall(r'sink\.add\("((?:[a-z_]|\\\(\w+\))+)"', code))
    if 'prefix: "powermetrics_\\(section)"' in code:
        names.add("powermetrics_*_*")
    names |= set(re.findall(r'"((?:disk|gpu)_[a-z_]+_(?:total|percent|bytes))"', code))
    text = (root / page).read_text(encoding="utf-8")
    listed = re.findall(r"^\| `barograph_((?:[a-z_]|<\w+>)+)` \|", text, flags=re.M)
    return compare(page, "metric", names, set(re.sub(r"<\w+>", "*", name) for name in listed))


def check_agents(root, graph):
    main = root / "AGENTS.md"
    size = len(main.read_text(encoding="utf-8"))
    problems = ["AGENTS.md: no link to %s" % page.relative_to(root)
                for page in sorted(graph) if root / ".agents" in page.parents and page not in graph[main]]
    if size > MAX_AGENTS_CHARACTERS:
        problems.append("AGENTS.md: %d characters, the maximum is %d; move details to a page that it links to"
                        % (size, MAX_AGENTS_CHARACTERS))
    return problems


def check_decisions(root):
    folder, problems = root / "docs/adr", []
    index = (folder / "README.md").read_text(encoding="utf-8")
    rows = dict(re.findall(r"^\| \d+ \| \[[^\]]+\]\(([^)]+)\) \| (\w+)", index, flags=re.M))
    for number, record in enumerate(sorted(folder.glob("[0-9]*.md")), 1):
        text = record.read_text(encoding="utf-8")
        if not record.name.startswith("%04d-" % number) or not text.startswith("# %d. " % number):
            problems.append("docs/adr/%s: expected number %d in the file name and the title" % (record.name, number))
        status = STATUS.search(text)
        if not status:
            problems.append("docs/adr/%s: no valid status" % record.name)
        elif rows.get(record.name) != status.group(1):
            problems.append("docs/adr/README.md: %s is %s in its record, %s in the index"
                            % (record.name, status.group(1), rows.get(record.name, "missing")))
    return problems


def check(root):
    problems, graph = check_links(root)
    return (problems + check_reachable(root, graph) + check_agents(root, graph) + check_commands(root)
            + check_settings(root) + check_metrics(root) + check_decisions(root))


def main():
    root = Path(__file__).resolve().parents[2]
    problems = check(root)
    for problem in problems:
        print("  ✘ " + problem)
    if problems:
        print("documentation: %d problems" % len(problems))
        return 1
    print("documentation: the links, the index and the reference pages are correct")
    return 0


if __name__ == "__main__":
    sys.exit(main())
