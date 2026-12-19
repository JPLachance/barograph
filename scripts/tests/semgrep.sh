#!/bin/sh
# Semgrep CE with the registry's community rules, shared by CI (semgrep job) and
# local-ci.sh. The rules are fetched at run time, so new ones apply without a
# change here. --metrics=off: nothing about this code leaves the machine.
# POSIX sh: CI runs it in the Semgrep container, which has no bash.
set -eu
cd "$(dirname "$0")/../.."
# Excluded, with the reason:
#  detect-insecure-websocket: Grafana's CSP allows ws://$ROOT_PATH. Grafana serves
#    plain HTTP on 127.0.0.1, so its live updates cannot use wss://.
exec semgrep scan --metrics=off --error \
  --config p/default --config p/security-audit --config p/command-injection \
  --config p/python --config p/swift --config p/github-actions --config p/ci --config p/secrets \
  --exclude-rule javascript.lang.security.detect-insecure-websocket.detect-insecure-websocket \
  --exclude sbom --exclude 'CLAUDE-SECURITY-*' --exclude .claude-security \
  "$@"
