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

# GNU stat first: it can come before macOS's own in PATH, and its -f means something else.
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }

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
  [[ "$(code "$BAROGRAPH_URL/api/datasources/proxy/uid/barograph-vm/api/v1/query?query=1")" == 403 ]] &&
    pass "the raw data source proxy is closed" ||
    fail "the raw data source proxy is open: any local account can write fake metrics through Grafana; run: barograph install"
  # Explore's route adds the password too. Its plugin must refuse a write path (a GET without a body writes nothing).
  [[ "$(code "$BAROGRAPH_URL/api/datasources/uid/barograph-vm/resources/api/v1/import/prometheus")" == 403 ]] &&
    pass "the data source's resources route refuses a write path" ||
    fail "the data source's resources route did not refuse a write path: update Grafana (brew upgrade grafana), then run: barograph install"
  headers="$(local_curl -s -o /dev/null -D - --max-time 5 "$BAROGRAPH_URL/")"
  grep -qi '^content-security-policy:' <<<"$headers" &&
    pass "sends a Content-Security-Policy" || fail "sends no Content-Security-Policy"
fi

claude_source=""
[[ -f "$USAGE_SOURCE_FILE" && ! -L "$USAGE_SOURCE_FILE" ]] && claude_source="$(head -n 1 "$USAGE_SOURCE_FILE")"
if [[ "$claude_source" == otlp || "$claude_source" == sessions ]]; then
  echo "Claude Code usage ($claude_source)"
  claude_rc=0
  python3 -I "$BAROGRAPH_HOME/scripts/claude_settings.py" status --claude-dir "$BAROGRAPH_CLAUDE_DIR" --port "$BAROGRAPH_OTLP_PORT" >/dev/null 2>&1 || claude_rc=$?
fi
if [[ "$claude_source" == otlp ]]; then
  otlp="http://127.0.0.1:$BAROGRAPH_OTLP_PORT/v1/logs"
  host="Host: 127.0.0.1:$BAROGRAPH_OTLP_PORT"
  if [[ "$(code -X POST -H "$host" -H 'Content-Type: application/x-protobuf' --data-binary '' "$otlp")" == 000 ]]; then
    fail "the receiver does not answer on 127.0.0.1:$BAROGRAPH_OTLP_PORT; see $BAROGRAPH_LOGS/usage.log"
  else
    loopback_only "$BAROGRAPH_OTLP_PORT" && pass "the receiver listens on loopback only" || fail "the receiver listens on a non-loopback address (lsof -iTCP:$BAROGRAPH_OTLP_PORT)"
    [[ "$(code -X POST -H "Host: attacker.example:$BAROGRAPH_OTLP_PORT" -H 'Content-Type: application/x-protobuf' --data-binary '' "$otlp")" == 421 ]] &&
      pass "refuses foreign Host headers (DNS-rebinding protection)" || fail "accepts foreign Host headers: a web page could reach it through DNS rebinding"
    [[ "$(code -X POST -H "$host" -H 'Content-Type: text/plain' --data-binary 'x' "$otlp")" == 415 ]] &&
      pass "refuses form and text posts a web page can send without asking" || fail "accepts text/plain posts: any web page can write fake usage"
    [[ "$(code -X POST -H "$host" -H 'Content-Type: application/x-protobuf' --data-binary '' "$otlp")" == 401 ]] &&
      pass "refuses data without Claude Code's token" || fail "accepts data without the token: any program can write fake usage"
    headers="$(local_curl -s -o /dev/null -D - --max-time 5 -X OPTIONS -H "$host" -H 'Origin: https://attacker.example' \
                 -H 'Access-Control-Request-Method: POST' "$otlp")"
    [[ "$headers" == "HTTP/1.1 405"* ]] && ! grep -qi '^access-control-allow' <<<"$headers" &&
      pass "answers no CORS preflight" || fail "answers CORS preflights: web pages could send it data"
  fi
  case "$claude_rc" in
    0) pass "Claude Code sends its usage here, and nothing else configures its telemetry" ;;
    6) fail "another setup now configures Claude Code's telemetry while barograph's keys are in its settings; run: barograph claude enable" ;;
    4) note "Claude Code sends its usage to another port; run: barograph claude enable" ;;
    *) note "barograph's keys are not in Claude Code's settings; run: barograph claude enable" ;;
  esac
  settings_mode="$(mode_of "$BAROGRAPH_CLAUDE_DIR/settings.json")"
  if [[ -n "$settings_mode" ]] && (( (8#$settings_mode & 8#044) != 0 )); then
    note "$BAROGRAPH_CLAUDE_DIR/settings.json is mode $settings_mode: other accounts can read the token and write fake Claude Code usage; run: chmod 600 '$BAROGRAPH_CLAUDE_DIR/settings.json'"
  fi
elif [[ "$claude_source" == sessions ]]; then
  case "$claude_rc" in
    0|4|6) fail "barograph reads session files, but its keys are still in Claude Code's settings; run: barograph claude enable --sessions" ;;
    *) pass "no Claude Code setting points at barograph (it only reads the session files)" ;;
  esac
  if [[ "$(code "$vm/health")" == 200 && -f "$VM_NETRC" ]]; then
    odd="$(vm_curl -fsS --max-time 5 "$vm/api/v1/query" \
             --data-urlencode 'query=sum(increase(barograph_claude_reader_lines_total{result=~"unexpected|unparsed"}[1d]))' 2>/dev/null |
           python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(round(float(r[0]["value"][1])) if r else 0)' 2>/dev/null)"
    [[ "${odd:-0}" =~ ^[0-9]+$ ]] && (( odd > 0 )) &&
      note "$odd lines of Claude Code's session files did not match the format barograph knows (last 24 h): a Claude Code update may have changed it"
  fi
fi

echo "Files"
for d in "$BAROGRAPH_VAR" "$BAROGRAPH_SECRETS" "$BAROGRAPH_LOGS"; do
  [[ -d "$d" ]] || continue
  [[ "$(mode_of "$d")" == 700 ]] && pass "$d is private (700)" || fail "$d is mode $(mode_of "$d"); run: chmod 700 '$d'"
done
for f in "$VM_PASSWORD_FILE" "$VM_ADMIN_KEY_FILE" "$VM_CACHE_KEY_FILE" "$VM_NETRC" "$GRAFANA_METRICS_PASSWORD_FILE" "$GRAFANA_NETRC" "$OTLP_TOKEN_FILE" "$AGENTS_DIR/$LABEL_PREFIX.telegraf.plist" "$AGENTS_DIR/$LABEL_PREFIX.grafana.plist"; do
  [[ -f "$f" ]] || continue
  [[ "$(mode_of "$f")" == 600 ]] && pass "$(basename "$f") is private (600)" || fail "$f is mode $(mode_of "$f"); run: chmod 600 '$f'"
done
# Modes do not show ACLs: an inherited one can open a 600 file to another account.
opened=""
for p in "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS" "$BAROGRAPH_SECRETS" "$BAROGRAPH_SECRETS"/* "$AGENTS_DIR/$LABEL_PREFIX".*.plist; do
  [[ -e "$p" ]] || continue
  acl="$(acl_grants "$p")"
  [[ -z "$acl" ]] || { opened=1; fail "$p has an ACL that opens it to another account (${acl%%$'\n'*}); run: chmod -N '$p'"; }
done
[[ -n "$opened" ]] || pass "no ACL opens them to another account"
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
