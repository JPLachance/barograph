#!/usr/bin/env bash
# Shows whether each barograph service is running and whether data is arriving.
set -uo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

ok()  { printf '  \033[32m●\033[0m %-18s %s\n' "$1" "$2"; }
bad() { printf '  \033[31m●\033[0m %-18s %s\n' "$1" "$2"; }

service_state() {   # <domain> <label>
  launchctl print "$1/$2" 2>/dev/null | awk -F' = ' '/^\tstate = /{s=$2} /^\tpid = /{p=$2} END{if(s) print s (p? " (pid " p ")" : "")}'
}

echo "Services:"
for s in victoriametrics telegraf grafana exporter; do
  label="$LABEL_PREFIX.$s"
  state="$(service_state "gui/$(id -u)" "$label")"
  where="user agent"
  if [[ -z "$state" && "$s" == exporter && -f "$ROOT_EXPORTER_PLIST" ]]; then
    state="$(service_state system "$label")"; where="root daemon"
    [[ -z "$state" ]] && state="installed (state visible with sudo)"
  fi
  if [[ "$s" == grafana && "$BAROGRAPH_GRAFANA_MODE" == on-demand ]]; then
    where="on demand, stops after $BAROGRAPH_GRAFANA_IDLE_MINUTES idle min"
    if [[ -z "$state" ]]; then bad "$s" "not loaded"
    elif [[ "$state" == running* ]]; then ok "$s" "$where, $state"
    else ok "$s" "$where, stopped (open with: barograph)"; fi
    continue
  fi
  if [[ "$state" == running* || "$state" == installed* ]]; then ok "$s" "$where, $state"; else bad "$s" "${state:-not loaded}"; fi
done

claude_source=""
[[ -f "$USAGE_SOURCE_FILE" && ! -L "$USAGE_SOURCE_FILE" ]] && claude_source="$(head -n 1 "$USAGE_SOURCE_FILE")"
case "$claude_source" in
  otlp|sessions)
    state="$(service_state "gui/$(id -u)" "$LABEL_PREFIX.usage")"
    if [[ "$state" == running* ]]; then ok "claude code" "user agent, $claude_source, $state"; else bad "claude code" "${state:-not loaded} (source: $claude_source)"; fi ;;
  *) ok "claude code" "off (barograph claude enable)" ;;
esac

if [[ "$BAROGRAPH_MENUBAR" == on ]]; then
  state="$(service_state "gui/$(id -u)" "$LABEL_PREFIX.menubar")"
  if [[ "$state" == running* ]]; then ok "menu bar" "user agent, $state (not visible? allow it in System Settings > Menu Bar)"
  elif [[ "$state" == "not running"* ]]; then ok "menu bar" "quit; starts again at login, or now with: launchctl kickstart gui/$(id -u)/$LABEL_PREFIX.menubar"
  else bad "menu bar" "${state:-not loaded}; see $BAROGRAPH_LOGS/menubar.log"; fi
fi

if [[ "$BAROGRAPH_WIDGETS" != off ]]; then
  if ! grep -qF "$WIDGET_ID" <<<"$(pluginkit -m -p com.apple.widgetkit-extension 2>/dev/null)"; then
    bad "widgets" "macOS does not know them; run: barograph install"
  elif [[ -f "$WIDGETS_DIR/snapshot.json" ]]; then
    age=$(( ($(date +%s) - $(stat -f %m "$WIDGETS_DIR/snapshot.json")) / 60 ))
    if (( age < 5 )); then ok "widgets" "last data $age min ago"
    else bad "widgets" "old data ($age min); is the menu bar view running? See $BAROGRAPH_LOGS/menubar.log"; fi
  else ok "widgets" "no data yet; the menu bar view writes it when it starts"; fi
fi

built="$BAROGRAPH_HOME/exporter/.build/release/barograph-exporter"
if [[ -f "$ROOT_EXPORTER_PLIST" && -f "$built" ]] && ! cmp -s "$built" "$ROOT_EXPORTER_BIN"; then
  bad "exporter" "root daemon runs an older build; update it: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
fi
if [[ -f "$ROOT_EXPORTER_PLIST" ]] && ! grep -q "127.0.0.1:$BAROGRAPH_VM_PORT/" "$ROOT_EXPORTER_PLIST"; then
  bad "exporter" "root daemon sends to another port; update it: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
fi
if [[ -f "$ROOT_EXPORTER_PLIST" ]] && ! grep -q -- "--push-password-file" "$ROOT_EXPORTER_PLIST"; then
  bad "exporter" "root daemon has no VictoriaMetrics password and records nothing; update it: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
fi

echo "Data:"
vm="http://127.0.0.1:$BAROGRAPH_VM_PORT"
latest() {   # <metric selector> -> seconds since the newest sample
  vm_curl -fsS "$vm/api/v1/query" --data-urlencode "query=time() - max(timestamp($1))" 2>/dev/null |
    python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(round(float(r[0]["value"][1])) if r else "")' 2>/dev/null
}
# Samples arrive every BAROGRAPH_INTERVAL seconds: allow three intervals (at least a minute).
fresh="$(freshness_limit)"
if local_curl -fsS "$vm/health" >/dev/null 2>&1; then
  pairs=("telegraf:cpu_usage_active" "exporter:barograph_exporter_info" "process metrics:barograph_process_cpu_percent")
  [[ "$claude_source" == otlp || "$claude_source" == sessions ]] && pairs+=("claude code:barograph_claude_collector_info")
  for pair in "${pairs[@]}"; do
    name="${pair%%:*}"; metric="${pair#*:}"
    age="$(latest "$metric")"
    if [[ -n "$age" && "$age" -lt "$fresh" ]]; then ok "$name" "last sample ${age}s ago"
    elif [[ -n "$age" ]]; then bad "$name" "stale: last sample ${age}s ago"
    else bad "$name" "no data yet"; fi
  done
  root="$(vm_curl -fsS "$vm/api/v1/query" --data-urlencode "query=last_over_time(barograph_exporter_running_as_root[${fresh}s])" 2>/dev/null |
          python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(r[0]["value"][1] if r else "")' 2>/dev/null)"
  if [[ "$root" == 1 ]]; then
    ok "coverage" "all processes + powermetrics (root)"
  else
    ok "coverage" "your processes only (run install-root-exporter.sh for all)"
  fi
  du -sh "$BAROGRAPH_VAR/victoriametrics" 2>/dev/null | awk '{printf "  storage            %s on disk\n", $1}'
  echo "Security: run 'barograph doctor' for a full check."
else
  bad "victoriametrics" "not answering on $vm"
fi
