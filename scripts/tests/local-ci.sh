#!/usr/bin/env bash
# Every check CI runs, run on this Mac, plus free scanners that CI runs less
# often (macOS runners are slow and busy, so CI runs them only when a pull
# request needs them). Run it before you push or tag a release.
# Exits non-zero if any check fails, after running them all.
#
# Needs: brew install shellcheck gitleaks zizmor actionlint semgrep
#        brew install victoriametrics grafana telegraf   (end-to-end test)
# Touches nothing of yours: the end-to-end test uses spare ports and a temporary HOME.
#
# On Linux (a cloud session), it runs what does not need a Mac. That needs Docker.
#
# Usage: scripts/tests/local-ci.sh [--quick]   (--quick skips the end-to-end test)
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
mac=true; [[ "$(uname)" == Darwin ]] || mac=false
quick=false; [[ "${1:-}" == --quick ]] && quick=true

failed=() missing=()
step() {   # <name> <command...>
  local name="$1"; shift
  printf '\n\033[1;34m==>\033[0m %s\n' "$name"
  "$@" || failed+=("$name")
}
have() { command -v "$1" >/dev/null || { missing+=("$1"); echo "skipped: $1 is not installed (brew install $1)"; return 1; }; }

dashboards() { python3 dashboards/generate.py && git diff --exit-code dashboards/; }
exporter() {
  # With the Command Line Tools, SwiftPM can miss the swift-testing macro plugin
  # ("plugin for module 'TestingMacros' not found"): name its folder (as the hook does).
  local plugin_args=() plugins
  plugins="$(dirname "$(xcrun -f swiftc 2>/dev/null || command -v swiftc)")/../lib/swift/host/plugins/testing"
  [[ -d "$plugins" ]] && plugin_args=(-Xswiftc -plugin-path -Xswiftc "$plugins")
  (cd exporter && swift build -c release -Xswiftc -warnings-as-errors && swift test ${plugin_args[@]+"${plugin_args[@]}"})
}
smoke() {
  local out; out="$(exporter/.build/release/barograph-exporter --once)" || return 1
  grep -q '^barograph_process_footprint_bytes{' <<<"$out" && grep -q '^barograph_memory_used_bytes ' <<<"$out"
}
lint() { have shellcheck || return 0; shellcheck -x scripts/*.sh scripts/barograph scripts/tests/*.sh .githooks/pre-commit; }
secrets() { have gitleaks || return 0; gitleaks git --no-banner --redact; }
# Online audits (known-vulnerable or impostor actions) read public GitHub data.
workflows() {
  have zizmor || return 0
  $mac || { zizmor --offline --persona pedantic .github/workflows; return; }   # a cloud session cannot reach the actions
  GH_TOKEN="${GH_TOKEN:-$(gh auth token 2>/dev/null)}" zizmor --persona pedantic .github/workflows
}
actions_syntax() { have actionlint || return 0; actionlint; }
semgrep_scan() { have semgrep || return 0; scripts/tests/semgrep.sh --quiet; }
e2e() { have victoria-metrics && have grafana && have telegraf || return 0; scripts/tests/e2e-stack.sh; }

step "Security invariants" scripts/tests/security-invariants.sh
step "Mutation test (the invariants catch each removal)" scripts/tests/mutation-test.sh
bash5="$(brew --prefix 2>/dev/null)/bin/bash"
if [[ -x "$bash5" ]]; then step "Security helper tests (Homebrew's bash)" "$bash5" scripts/tests/common-test.sh
else echo "skipped: bash 5 tests (brew install bash); CI runs them on Linux"; fi
step "Security helper tests (macOS's bash 3.2)" env PATH="/bin:/usr/bin:$PATH" /bin/bash scripts/tests/common-test.sh
step "Claude Code settings tests" python3 -I scripts/tests/claude-settings-test.py
step "Claude Code usage report tests" python3 -I scripts/tests/claude-report-test.py
step "barograph claude tune tests" python3 -I scripts/tests/claude-tune-test.py
step "barograph claude tune apply tests" python3 -I scripts/tests/claude-tune-apply-test.py
step "barograph-optimize tests" python3 -I scripts/tests/claude-optimize-test.py
step "barograph claude tune trim tests" python3 -I scripts/tests/claude-tune-trim-test.py
step "barograph claude status line tests" python3 -I scripts/tests/claude-statusline-test.py
step "Python scripts under macOS's own python3 (3.9)" scripts/tests/python-compat.sh /usr/bin/python3
step "Shellcheck" lint
step "Dashboards are up to date" dashboards
step "Documentation check tests" python3 -I scripts/tests/docs-check-test.py
step "Documentation matches the code" python3 -I scripts/tests/docs-check.py
step "License classifier tests" python3 -I scripts/tests/sbom-audit-test.py
step "Scorecard tests" python3 -I scripts/tests/scorecard-test.py
step "License audit (committed SBOMs)" sh -c 'python3 scripts/sbom_audit.py > /dev/null'
if $mac; then
  step "Exporter build (warnings are errors) and unit tests" exporter
  step "Exporter smoke test" smoke
else
  step "Swift on Linux" scripts/tests/linux-swift.sh
  step "Dashboards (every query is valid)" scripts/tests/demo-stack.sh python3 -I scripts/tests/dashboard-check.py
fi
step "Secret scan, full history (gitleaks)" secrets
step "Workflow security (zizmor, online audits)" workflows
step "Workflow syntax (actionlint)" actions_syntax
step "Static analysis (Semgrep community rules)" semgrep_scan
if $mac && ! $quick; then step "End-to-end security test" e2e; fi

echo
(( ${#missing[@]} )) && echo "Not installed, so not run: ${missing[*]}"
if (( ${#failed[@]} )); then
  printf '\033[31mFailed:\033[0m\n'; printf '  - %s\n' "${failed[@]}"; exit 1
fi
$mac || echo "Not run without a Mac: barograph-exporter, barograph-menubar and the end-to-end test"
echo "local CI: all checks passed"
