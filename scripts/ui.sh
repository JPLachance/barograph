#!/usr/bin/env bash
# Opens the barograph dashboards, starting Grafana first if it is not running
# (needed in on-demand mode; harmless in always mode).
#
#   scripts/ui.sh           start Grafana if needed and open it in the browser
#   scripts/ui.sh open <overview|processes|claude> [6h|24h|7d|30d]   open one dashboard
#   scripts/ui.sh start     start Grafana if needed, don't open the browser
#   scripts/ui.sh stop      stop Grafana now (recording continues)
#   scripts/ui.sh status    say whether Grafana is running
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

label="$LABEL_PREFIX.grafana"
target="gui/$(id -u)/$label"
url="$BAROGRAPH_URL"

healthy() { local_curl -fsS "http://127.0.0.1:$BAROGRAPH_GRAFANA_PORT/api/health" >/dev/null 2>&1; }

start() {
  healthy && return 0
  launchctl print "$target" >/dev/null 2>&1 || die "Grafana is not installed; run scripts/install.sh"
  say "Starting Grafana"
  launchctl kickstart "$target"
  for _ in $(seq 1 60); do
    healthy && return 0
    sleep 0.5
  done
  die "Grafana did not become ready; see $BAROGRAPH_LOGS/grafana.log"
}

case "${1:-open}" in
  open)
    if [[ $# -gt 1 ]]; then
      case "$2" in
        overview|processes|claude) ;;
        *) die "unknown dashboard '$2' (overview, processes or claude)" ;;
      esac
      case "${3:-24h}" in
        6h|24h|7d|30d) url="$url/d/barograph-$2?from=now-${3:-24h}&to=now" ;;
        *) die "unknown range '$3' (6h, 24h, 7d or 30d)" ;;
      esac
    fi
    start
    open "$url"
    ;;
  start)
    start
    echo "$url"
    ;;
  stop)
    if [[ "$BAROGRAPH_GRAFANA_MODE" != on-demand ]]; then
      die "Grafana runs in 'always' mode, so launchd would restart it. Switch with: BAROGRAPH_GRAFANA_MODE=on-demand scripts/install.sh"
    fi
    if healthy; then
      launchctl kill SIGTERM "$target"
      say "Grafana stopped. Metrics are still being recorded."
    else
      say "Grafana is not running."
    fi
    ;;
  status)
    if healthy; then echo "running: $url"; else echo "stopped"; fi
    ;;
  *)
    echo "usage: $0 [open|start|stop|status]" >&2
    exit 2
    ;;
esac
