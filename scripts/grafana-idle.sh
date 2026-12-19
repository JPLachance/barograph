#!/usr/bin/env bash
# On-demand mode: run by launchd every minute. Stops Grafana once nobody has
# used it for BAROGRAPH_GRAFANA_IDLE_MINUTES.
#
# "Used" means any HTTP request other than /metrics and health checks, read
# from Grafana's own request counters. An open dashboard refreshes every 30s,
# so it keeps Grafana alive; a closed (or long-hidden) tab lets it stop.
set -uo pipefail
umask 077

port="${BAROGRAPH_GRAFANA_PORT:-13000}"
idle_minutes="${BAROGRAPH_GRAFANA_IDLE_MINUTES:-30}"
state="${BAROGRAPH_VAR:?}/grafana-idle.state"
label="dev.barograph.grafana"

# /metrics needs a password (install.sh); read it from a file, never from argv.
metrics="$(curl --noproxy '*' --netrc-file "$BAROGRAPH_VAR/secrets/grafana.netrc" -fsS --max-time 5 \
  "http://127.0.0.1:$port/metrics" 2>/dev/null)" || {
  rm -f "$state"   # not running: nothing to do
  exit 0
}

# Total requests, excluding our own polling and health checks.
requests="$(printf '%s\n' "$metrics" |
  awk '/^grafana_http_request_duration_seconds_count\{/ && !/handler="\/(metrics|api\/health)"/ {s += $NF} END {printf "%d", s}')"
now="$(date +%s)"

last_requests=-1
last_change="$now"
# Read the two numbers back; never execute the state file.
if [[ -f "$state" && ! -L "$state" ]]; then
  while IFS='=' read -r k v; do
    [[ "$v" =~ ^-?[0-9]{1,15}$ ]] || continue
    case "$k" in
      last_requests) last_requests="$v" ;;
      last_change)   last_change="$v" ;;
    esac
  done < "$state"
fi

# Counter moved, or Grafana restarted (counter went down): it is in use.
if [[ "$requests" != "$last_requests" ]]; then
  last_change="$now"
fi
printf 'last_requests=%s\nlast_change=%s\n' "$requests" "$last_change" > "$state"

idle=$(( (now - last_change) / 60 ))
if (( idle >= idle_minutes )); then
  echo "$(date -u +%FT%TZ) grafana idle for ${idle} min; stopping it"
  launchctl kill SIGTERM "gui/$(id -u)/$label"
  rm -f "$state"
fi
