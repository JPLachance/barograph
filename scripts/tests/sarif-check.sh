#!/usr/bin/env bash
# Fails if a CodeQL result file has a finding, or if the scan proves nothing: no rules, or no code read.
# Usage: scripts/tests/sarif-check.sh <file.sarif>
set -euo pipefail

[[ $# -eq 1 && -f "$1" ]] || { echo "usage: $0 <file.sarif>" >&2; exit 2; }

# At least one run, and each one with rules and files.
jq -e '(.runs | length > 0) and all(.runs[];
    ([.tool | .driver, .extensions[]? | .rules[]?] | length > 0) and (.artifacts | length > 0))' "$1" >/dev/null ||
  { echo "the scan had no rules or read no code, so it proves nothing"; exit 1; }
# As JSON strings: a name from a pull request cannot then start a line that GitHub obeys.
findings="$(jq '.runs[].results[] | "\(.ruleId) in "
  + ([.locations[]?.physicalLocation | "\(.artifactLocation.uri):\(.region.startLine)"] | join(", "))
  + ": \(.message.text)"' "$1")"
[[ -z "$findings" ]] || { printf '%s\n' "$findings"; exit 1; }
echo "no findings"
