#!/usr/bin/env bash
# Runs a command next to a barograph full of made-up data: VictoriaMetrics and Grafana, with
# barograph's own settings and dashboards, in containers, on spare ports and in a temporary
# home folder. The skills' scripts find this data by themselves. When the command ends,
# everything is deleted. The data ends one hour after the start. Use it to see a dashboard or
# a report without a Mac.
# Needs Docker on Linux. Never touches an installed barograph.
#
# Usage: scripts/tests/demo-stack.sh COMMAND [ARGUMENT...]
#   scripts/tests/demo-stack.sh python3 -I skills/barograph-health/scripts/health_report.py --hours 6
#   scripts/tests/demo-stack.sh bash      (BAROGRAPH_URL is the address of the dashboards)
# BAROGRAPH_DEMO_HOURS is how much history it has: 6 if not set. BAROGRAPH_DEMO_DATA is a program to
# use in place of docs/images/demo_data.py, for example a changed copy with a gap in the data.
set -euo pipefail
(( $# )) || { sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2; }
repo="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ "$(uname)" != Linux ]] || ! docker info >/dev/null 2>&1; then echo "needs Docker on Linux" >&2; exit 1; fi

ports=(28428 23000)   # VictoriaMetrics, Grafana
for port in "${ports[@]}"; do
  if (: <"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then echo "port $port is in use: does another demo run?" >&2; exit 1; fi
done

tmp="$(mktemp -d)"
containers=()
cleanup() { (( ${#containers[@]} )) && docker rm -f "${containers[@]}" >/dev/null 2>&1; rm -rf "$tmp"; }
trap cleanup EXIT

real_home="$HOME"
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"   # Docker finds its server there
export HOME="$tmp/home" BAROGRAPH_VM_PORT="${ports[0]}" BAROGRAPH_GRAFANA_PORT="${ports[1]}" BAROGRAPH_HOST=mac.localhost
unset BAROGRAPH_VAR BAROGRAPH_LOGS
mkdir -p "$HOME"
# shellcheck source=../common.sh
source "$repo/scripts/common.sh"
umask 077
mkdir -p "$BAROGRAPH_VAR"/{victoriametrics,grafana/plugins} "$BAROGRAPH_LOGS"
ensure_secrets
BAROGRAPH_VM_PASSWORD="$(<"$VM_PASSWORD_FILE")"

# start <name> <image> <docker run option...> -- <argument...>: as you, on this machine's network.
start() {
  local name="barograph-demo-$1-$$" image="$2" options=(); shift 2
  while [[ "$1" != -- ]]; do options+=("$1"); shift; done; shift
  containers+=("$name")
  docker run --detach --name "$name" --network host --user "$(id -u):$(id -g)" \
    --volume "$tmp:$tmp" "${options[@]}" "$image" "$@" >/dev/null
}
# The latest versions, as Homebrew gives them to users.
vm_args
start vm victoriametrics/victoria-metrics:latest -- "${VM_ARGS[@]}" -search.latencyOffset=0s
export BAROGRAPH_HOME="$repo" BAROGRAPH_VAR BAROGRAPH_URL BAROGRAPH_VM_PASSWORD   # by name: not in docker's arguments
# The image points Grafana at folders of its own; grafana.ini's must win.
image_paths=(--env GF_PATHS_PROVISIONING= --env GF_PATHS_DATA= --env GF_PATHS_LOGS= --env GF_PATHS_PLUGINS=)
start grafana grafana/grafana:latest --volume "$repo:$repo:ro" --entrypoint grafana "${image_paths[@]}" \
  --env HOME --env BAROGRAPH_HOME --env BAROGRAPH_VAR --env BAROGRAPH_URL --env BAROGRAPH_HOST \
  --env BAROGRAPH_VM_PORT --env BAROGRAPH_GRAFANA_PORT --env BAROGRAPH_VM_PASSWORD \
  -- server --config "$repo/config/grafana/grafana.ini" --homepath /usr/share/grafana
unset BAROGRAPH_VM_PASSWORD

vm="http://127.0.0.1:$BAROGRAPH_VM_PORT" ready=false
for _ in $(seq 1 60); do
  local_curl -fs -o /dev/null "$vm/health" && local_curl -fs -o /dev/null "$BAROGRAPH_URL/api/dashboards/uid/barograph-overview" 2>/dev/null &&
    { ready=true; break; }
  sleep 1
done
$ready || { for c in "${containers[@]}"; do docker logs --tail 20 "$c"; done; echo "the demo stack did not start" >&2; exit 1; }
python3 -I "${BAROGRAPH_DEMO_DATA:-$repo/docs/images/demo_data.py}" "$(date +%s)" "${BAROGRAPH_DEMO_HOURS:-6}" | vm_curl -fsS --data-binary @- "$vm/api/v1/import/prometheus"
# VictoriaMetrics shows new data after a moment.
for _ in $(seq 1 30); do
  [[ "$(vm_curl -fs "$vm/api/v1/query?query=count(barograph_process_count)" || true)" == *'"value"'* ]] && break
  sleep 1
done

# The command keeps the real home folder: tools find their settings there.
BAROGRAPH_VAR="$BAROGRAPH_VAR" BAROGRAPH_LOGS="$BAROGRAPH_LOGS" BAROGRAPH_URL="$BAROGRAPH_URL" HOME="$real_home" "$@"
