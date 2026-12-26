#!/usr/bin/env bash
# Every Python script compiles, and the Python tests and the dashboard generator
# pass, under the given interpreter: macOS's own python3 (3.9) in CI and on a Mac,
# which rejects syntax newer interpreters accept.
# Usage: scripts/tests/python-compat.sh [python3]
set -euo pipefail
cd "$(dirname "$0")/../.."
py="${1:-python3}"
"$py" --version
git ls-files -z '*.py' | xargs -0 "$py" -I -c '
import sys
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as f:
        compile(f.read(), path, "exec")
'
"$py" -I scripts/tests/claude-settings-test.py
"$py" -I scripts/tests/claude-report-test.py
"$py" -I scripts/tests/claude-tune-test.py
"$py" -I scripts/tests/claude-tune-apply-test.py
"$py" -I scripts/tests/claude-optimize-test.py
"$py" -I scripts/tests/claude-tune-trim-test.py
"$py" -I scripts/tests/claude-statusline-test.py
"$py" -I scripts/tests/sbom-audit-test.py
"$py" -I scripts/tests/docs-check-test.py
"$py" -I scripts/tests/scorecard-test.py
"$py" dashboards/generate.py > /dev/null
git diff --exit-code dashboards/
echo "python compatibility: all passed under $("$py" --version 2>&1)"
