#!/usr/bin/env bash
# shellcheck disable=SC2015  # `check && pass || fail` is intended: pass and fail always succeed
# `barograph doctor`: checks the security settings of the running stack by probing
# it the way a hostile web page, another local account or another program would.
# Read-only: it never changes or deletes anything. Exit status 1 if a check fails.
set -uo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

fails=0 warns=0
pass() { printf '  \033[32m✔\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$*"; fails=$((fails + 1)); }
note() { printf '  \033[33m!\033[0m %s\n' "$*"; warns=$((warns + 1)); }
code() { local_curl -s -o /dev/null --max-time 5 -w '%{http_code}' "$@"; }

# Every listening socket of the process on <port> is bound to loopback.
loopback_only() {   # <port>
  local addrs
  addrs="$(lsof -nP -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | awk 'NR>1 {print $9}' | sort -u)"
  [[ -n "$addrs" ]] && ! grep -qvE '^(127\.0\.0\.1|\[::1\]):' <<<"$addrs"
}

mode_of() { stat -f '%Lp' "$1" 2>/dev/null; }

echo "VictoriaMetrics (127.0.0.1:$BAROGRAPH_VM_PORT)"
vm="http://127.0.0.1:$BAROGRAPH_VM_PORT"
if [[ "$(code "$vm/health")" != 200 ]]; then
  note "not running; VictoriaMetrics checks skipped"
else
  loopback_only "$BAROGRAPH_VM_PORT" && pass "listens on loopback only" || fail "listens on a non-loopback address (lsof -iTCP:$BAROGRAPH_VM_PORT)"
  [[ "$(code "$vm/api/v1/query?query=1")" == 401 ]] && pass "refuses queries without the password" ||
    fail "answers queries without a password: any web page or local account can read your history"
  [[ "$(code -X POST --data-binary 'barograph_doctor 1' "$vm/api/v1/import/prometheus")" == 401 ]] &&
    pass "refuses writes without the password" || fail "accepts writes without a password: anyone can forge metrics"
  # The query API is where VictoriaMetrics adds CORS headers; ask with and without the password.
  headers="$(local_curl -s -o /dev/null -D - --max-time 5 -H 'Origin: https://attacker.example' "$vm/api/v1/query?query=1")"
  [[ -f "$VM_NETRC" ]] && headers+="$(vm_curl -s -o /dev/null -D - --max-time 5 -H 'Origin: https://attacker.example' "$vm/api/v1/query?query=1")"
  if grep -qi '^access-control-allow-origin' <<<"$headers"; then
    fail "sends CORS headers: web pages can read its answers"
  else
    pass "sends no CORS headers to other origins"
  fi
  if [[ -f "$VM_NETRC" ]]; then
    [[ "$(vm_curl -s -o /dev/null --max-time 5 -w '%{http_code}' "$vm/flags")" == 401 &&
       "$(vm_curl -s -o /dev/null --max-time 5 -w '%{http_code}' "$vm/debug/pprof/")" == 401 ]] &&
      pass "admin endpoints (delete, snapshot, pprof, flags) need a key no client holds" ||
      fail "admin endpoints are open to anyone with the password"
  fi
fi

echo "Grafana ($BAROGRAPH_URL)"
if [[ "$(code "$BAROGRAPH_URL/api/health")" != 200 ]]; then
  if [[ "$BAROGRAPH_GRAFANA_MODE" == on-demand ]]; then note "not running (on-demand mode); start it with 'barograph start' and re-run"
  else note "not running; Grafana checks skipped"; fi
else
  loopback_only "$BAROGRAPH_GRAFANA_PORT" && pass "listens on loopback only" || fail "listens on a non-loopback address"
  [[ "$(code -H "Host: attacker.example:$BAROGRAPH_GRAFANA_PORT" "http://127.0.0.1:$BAROGRAPH_GRAFANA_PORT/api/search")" =~ ^30[1278]$ ]] &&
    pass "redirects foreign Host headers (DNS-rebinding protection)" ||
    fail "serves requests for foreign Host names: a web page can read your dashboards through DNS rebinding"
  # /metrics answers before the Host check, so ask with a foreign Host, as a
  # rebinding web page would. Off in always mode, password-only in on-demand mode.
  gmetrics="$(local_curl -s --max-time 5 -H "Host: attacker.example:$BAROGRAPH_GRAFANA_PORT" \
    "http://127.0.0.1:$BAROGRAPH_GRAFANA_PORT/metrics")"
  if grep -q '^grafana_' <<<"$gmetrics"; then
    fail "/metrics is open: any account or web page can read Grafana's version and when you use it; run: barograph install"
  else
    pass "/metrics is closed to other accounts and web pages"
  fi
  [[ "$(code -u admin:admin "$BAROGRAPH_URL/api/user")" == 401 ]] && pass "default admin:admin login is refused" ||
    fail "admin:admin works: any program can take over Grafana"
  opts="$(local_curl -s --max-time 5 "$BAROGRAPH_URL/api/snapshot/shared-options")"
  [[ "$opts" == *'"externalEnabled":false'* && "$opts" == *'"snapshotEnabled":false'* ]] &&
    pass "snapshots (local and to snapshots.raintank.io) are off" || fail "snapshots are on: dashboards can be published outside this Mac"
  [[ "$(code -X POST -H 'Content-Type: application/json' \
        -d '{"name":"barograph-doctor","type":"prometheus","url":"http://127.0.0.1:1","access":"proxy"}' \
        "$BAROGRAPH_URL/api/datasources")" =~ ^40[134]$ ]] &&
    pass "anonymous visitors cannot add data sources" || fail "anonymous visitors can add data sources"
  headers="$(local_curl -s -o /dev/null -D - --max-time 5 "$BAROGRAPH_URL/")"
  grep -qi '^content-security-policy:' <<<"$headers" &&
    pass "sends a Content-Security-Policy" || fail "sends no Content-Security-Policy"
fi

echo "Files"
for d in "$BAROGRAPH_VAR" "$BAROGRAPH_SECRETS" "$BAROGRAPH_LOGS"; do
  [[ -d "$d" ]] || continue
  [[ "$(mode_of "$d")" == 700 ]] && pass "$d is private (700)" || fail "$d is mode $(mode_of "$d"); run: chmod 700 '$d'"
done
for f in "$VM_PASSWORD_FILE" "$VM_ADMIN_KEY_FILE" "$VM_NETRC" "$GRAFANA_METRICS_PASSWORD_FILE" "$GRAFANA_NETRC" "$AGENTS_DIR/$LABEL_PREFIX.telegraf.plist" "$AGENTS_DIR/$LABEL_PREFIX.grafana.plist"; do
  [[ -f "$f" ]] || continue
  [[ "$(mode_of "$f")" == 600 ]] && pass "$(basename "$f") is private (600)" || fail "$f is mode $(mode_of "$f"); run: chmod 600 '$f'"
done
writable="$(find "$BAROGRAPH_HOME/scripts" "$BAROGRAPH_HOME/config" "$BAROGRAPH_HOME/dashboards" \( -perm -g+w -o -perm -o+w \) -print -quit 2>/dev/null)"
[[ -z "$writable" ]] && pass "the checkout is writable only by you" || fail "$writable is writable by other accounts"

# BAROGRAPH_DOCTOR_SKIP_HOST=1 (used by tests): check only the services and files
# of this BAROGRAPH_VAR, not the root daemon or Homebrew of the machine.
if [[ -f "$ROOT_EXPORTER_PLIST" && -z "${BAROGRAPH_DOCTOR_SKIP_HOST:-}" ]]; then
  echo "Root exporter"
  why="$(root_owned_chain "$ROOT_EXPORTER_BIN")" && pass "$ROOT_EXPORTER_BIN and every folder above it are root-only" ||
    fail "$why: a non-root program could replace what root runs"
  why="$(root_owned_chain "$ROOT_EXPORTER_PLIST")" && pass "its launchd plist is root-only" || fail "$why"
  # The root daemon sends its own root-owned copy of the password, which we
  # cannot read: check end to end that its samples arrive, rather than trusting
  # the plist. A stale copy (new BAROGRAPH_VAR, replaced password) or a wrong port
  # makes VictoriaMetrics refuse every push.
  fix="run: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
  if ! grep -q -- "--push-password-file" "$ROOT_EXPORTER_PLIST"; then
    fail "it has no VictoriaMetrics password; $fix"
  elif [[ "$(code "$vm/health")" != 200 || ! -f "$VM_NETRC" ]]; then
    note "VictoriaMetrics is not running; cannot check that the root exporter's samples arrive"
  else
    fresh="$(freshness_limit)"
    # timestamp() of the series itself, then the == 1 filter: VictoriaMetrics
    # gives timestamp(x == 1) a stale time after a restart, which failed this check.
    age="$(vm_curl -fsS --max-time 5 "$vm/api/v1/query" \
             --data-urlencode "query=time() - max(timestamp(barograph_exporter_running_as_root) and barograph_exporter_running_as_root == 1)" 2>/dev/null |
           python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(round(float(r[0]["value"][1])) if r else "")' 2>/dev/null)"
    if [[ "$age" =~ ^-?[0-9]+$ ]] && (( age < fresh )); then
      pass "its samples arrive in VictoriaMetrics (it authenticates)"
    else
      fail "no recent root-exporter samples in VictoriaMetrics (pushes refused or not sent); if you changed BAROGRAPH_VAR or the password, $fix"
    fi
  fi
fi

if [[ -z "${BAROGRAPH_DOCTOR_SKIP_HOST:-}" ]] && command -v brew >/dev/null; then
  echo "Components"
  outdated="$(HOMEBREW_NO_AUTO_UPDATE=1 brew outdated --formula victoriametrics telegraf grafana 2>/dev/null)"
  if [[ -n "$outdated" ]]; then
    note "security updates may be waiting: $(tr '\n' ' ' <<<"$outdated")— run: brew upgrade victoriametrics telegraf grafana && barograph install"
  else
    pass "VictoriaMetrics, Telegraf and Grafana are the newest versions Homebrew knows of (run 'brew update' to refresh)"
  fi
fi

echo
if (( fails )); then echo "$fails check(s) failed, $warns warning(s)."; exit 1; fi
if (( warns )); then echo "All checks passed, $warns warning(s)."; else echo "All checks passed."; fi
