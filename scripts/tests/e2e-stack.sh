#!/usr/bin/env bash
# End-to-end security test: starts VictoriaMetrics, Grafana and Telegraf (Homebrew) with
# the exact flags and config barograph installs, on spare ports, in a temporary
# HOME; pushes data with the exporter; then runs `barograph doctor` against them.
# Never touches your installed services or data. Needs: brew install
# victoriametrics grafana telegraf, and a built exporter (swift build -c release).
#
# Usage: scripts/tests/e2e-stack.sh
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
BREW="$(brew --prefix)"
tmp="$(mktemp -d)"
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; rm -rf "$tmp"; }
trap cleanup EXIT

export HOME="$tmp/home" BAROGRAPH_VM_PORT=28428 BAROGRAPH_GRAFANA_PORT=23000 BAROGRAPH_HOST=mac.localhost
mkdir -p "$HOME"
# shellcheck source=../common.sh
source "$repo/scripts/common.sh"
umask 077
mkdir -p "$BAROGRAPH_VAR"/{victoriametrics,grafana,log} "$BAROGRAPH_LOGS"
ensure_secrets

vm_args
"$BREW/opt/victoriametrics/bin/victoria-metrics" "${VM_ARGS[@]}" -search.latencyOffset=0s >"$tmp/vm.log" 2>&1 &
pids+=($!)

# The same environment the launchd agent gives Grafana in on-demand mode
# (scripts/install.sh: ENV_PAIRS and PLIST_GRAFANA_METRICS). Always mode is the
# same without the GF_METRICS_* variables: /metrics stays off (grafana.ini).
BAROGRAPH_HOME="$repo" BAROGRAPH_VAR="$BAROGRAPH_VAR" BAROGRAPH_URL="$BAROGRAPH_URL" BAROGRAPH_HOST="$BAROGRAPH_HOST" \
  BAROGRAPH_VM_PORT="$BAROGRAPH_VM_PORT" BAROGRAPH_GRAFANA_PORT="$BAROGRAPH_GRAFANA_PORT" BAROGRAPH_VM_PASSWORD="$(<"$VM_PASSWORD_FILE")" \
  GF_METRICS_ENABLED=true GF_METRICS_BASIC_AUTH_USERNAME="$GRAFANA_METRICS_USER" \
  GF_METRICS_BASIC_AUTH_PASSWORD="\$__file{$GRAFANA_METRICS_PASSWORD_FILE}" \
  "$BREW/opt/grafana/bin/grafana" server --config "$repo/config/grafana/grafana.ini" \
  --homepath "$BREW/opt/grafana/share/grafana" >"$tmp/grafana.log" 2>&1 &
pids+=($!)

for _ in $(seq 1 120); do
  for p in "${pids[@]}"; do kill -0 "$p" 2>/dev/null || { tail -20 "$tmp/grafana.log" "$tmp/vm.log"; echo "a service exited"; exit 1; }; done
  curl -fs -o /dev/null "http://127.0.0.1:$BAROGRAPH_VM_PORT/health" &&
    curl -fs -o /dev/null "$BAROGRAPH_URL/api/health" && break
  sleep 1
done
curl -fs -o /dev/null "$BAROGRAPH_URL/api/health" || { tail -20 "$tmp/grafana.log" "$tmp/vm.log"; echo "stack did not start"; exit 1; }

# The exporter must be able to write with the password, and only with it.
exporter="$repo/exporter/.build/release/barograph-exporter"
"$exporter" --interval 1 --push-url "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus" \
  --push-password-file "$VM_PASSWORD_FILE" >"$tmp/exporter.log" 2>&1 &
pids+=($!)
seen=""
for _ in $(seq 1 30); do
  seen="$(vm_curl -fs "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/series?match[]=barograph_exporter_info" || true)"
  [[ "$seen" == *barograph_exporter_info* ]] && break
  sleep 1
done
[[ "$seen" == *barograph_exporter_info* ]] || { cat "$tmp/exporter.log"; echo "exporter data never arrived"; exit 1; }
echo "exporter: authenticated push works"

# Telegraf must write with the password from its environment (the shipped telegraf.conf).
BAROGRAPH_VM_PORT="$BAROGRAPH_VM_PORT" BAROGRAPH_VM_PASSWORD="$(<"$VM_PASSWORD_FILE")" \
  "$BREW/opt/telegraf/bin/telegraf" --strict-env-handling --config "$repo/config/telegraf.conf" >"$tmp/telegraf.log" 2>&1 &
pids+=($!)
seen=""
for _ in $(seq 1 60); do
  seen="$(vm_curl -fs "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/series?match[]=cpu_usage_active" || true)"
  [[ "$seen" == *cpu_usage_active* ]] && break
  sleep 1
done
[[ "$seen" == *cpu_usage_active* ]] || { tail -20 "$tmp/telegraf.log"; echo "Telegraf data never arrived"; exit 1; }
echo "telegraf: authenticated write works"

# A Homebrew upgrade can deprecate an option we use; Telegraf later refuses to start
# on removed options, so fail here while it is still only a warning.
if grep -E 'W! .*([Dd]eprecat|will change|Strict environment)' "$tmp/telegraf.log"; then
  echo "Telegraf logs deprecation warnings: update config/telegraf.conf or the flags in install.sh"; exit 1
fi
echo "telegraf: no deprecation warnings"

# Grafana must reach VictoriaMetrics through its provisioned, authenticated data source.
q="$(curl -fs "$BAROGRAPH_URL/api/datasources/proxy/uid/barograph-vm/api/v1/query?query=count(barograph_exporter_info)")"
[[ "$q" == *'"status":"success"'* ]] || { echo "Grafana cannot query VictoriaMetrics: $q"; exit 1; }
echo "grafana: data source authenticates"

# Grafana's /metrics: grafana-idle.sh reads it with its password; nobody reads it without.
BAROGRAPH_VAR="$BAROGRAPH_VAR" BAROGRAPH_GRAFANA_PORT="$BAROGRAPH_GRAFANA_PORT" BAROGRAPH_GRAFANA_IDLE_MINUTES=30 \
  "$repo/scripts/grafana-idle.sh"
[[ -f "$BAROGRAPH_VAR/grafana-idle.state" ]] || { echo "grafana-idle.sh cannot read /metrics with its password"; exit 1; }
open_code="$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $BAROGRAPH_HOST:$BAROGRAPH_GRAFANA_PORT" \
  "http://127.0.0.1:$BAROGRAPH_GRAFANA_PORT/metrics")"
[[ "$open_code" == 401 ]] || { echo "/metrics without a password answered $open_code, not 401"; exit 1; }
echo "grafana: /metrics needs its password"

BAROGRAPH_DOCTOR_SKIP_HOST=1 "$repo/scripts/doctor.sh"
