#!/usr/bin/env bash
# Regenerates the CycloneDX SBOMs in sbom/ for the versions installed on this
# machine, then runs the license audit.
#
# Needs: syft (brew install syft). License lookups query the public Go module
# proxy and npm registry by package name; nothing about this machine is sent.
#
# Usage: scripts/sbom.sh
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

command -v syft >/dev/null || die "syft is required: brew install syft"
out="$BAROGRAPH_HOME/sbom"
mkdir -p "$out"
export SYFT_CHECK_FOR_APP_UPDATE=false
export SYFT_GOLANG_SEARCH_REMOTE_LICENSES=true
export SYFT_JAVASCRIPT_SEARCH_REMOTE_LICENSES=true

scan() {   # <name> <target>
  say "SBOM: $1"
  syft scan "$2" --source-name "$1" -q -o cyclonedx-json="$out/$1.cdx.json"
}

for formula in victoriametrics telegraf grafana; do
  scan "$formula" "$(brew --prefix "$formula")/"
done

plugin="$BAROGRAPH_VAR/grafana/plugins/prometheus"
[[ -d "$plugin" ]] && scan grafana-prometheus-plugin "$plugin"

(cd "$BAROGRAPH_HOME/exporter" && swift build -c release 2>&1 | grep -Ev 'ld: warning: search path' | tail -1)
scan barograph-exporter "$BAROGRAPH_HOME/exporter/.build/release/barograph-exporter"

# Grafana's browser bundle compiles its npm dependencies into minified JS, which
# no binary scanner can see. Scan the lockfile of the exact Grafana release instead.
# The linked (active) keg, without Homebrew's revision suffix (12.0.2_1 -> 12.0.2):
# `brew list --versions` can list several kegs and keeps the suffix, which is no Grafana tag.
version="$(brew info --json=v2 grafana | python3 -c '
import json, sys
f = json.load(sys.stdin)["formulae"][0]
v = f.get("linked_keg") or (f.get("installed") or [{}])[-1].get("version") or ""
print(v.rsplit("_", 1)[0] if "_" in v else v)')"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || die "cannot tell which Grafana version is installed (got '$version')"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
say "SBOM: grafana-frontend (pnpm-lock.yaml of Grafana v$version)"
curl -fsSL -o "$tmp/pnpm-lock.yaml" "https://raw.githubusercontent.com/grafana/grafana/v$version/pnpm-lock.yaml"
curl -fsSL -o "$tmp/package.json" "https://raw.githubusercontent.com/grafana/grafana/v$version/package.json"
syft scan "dir:$tmp" --source-name grafana-frontend -q -o cyclonedx-json="$out/grafana-frontend.cdx.json"

say "License audit"
python3 "$BAROGRAPH_HOME/scripts/sbom_audit.py" "$out" > "$out/LICENSE-AUDIT-DATA.md" && status=0 || status=$?
grep -E '^\*\*Unreviewed' "$out/LICENSE-AUDIT-DATA.md"
echo "Report: $out/LICENSE-AUDIT-DATA.md (summary and conclusions: $out/LICENSE-AUDIT.md)"
exit "$status"
