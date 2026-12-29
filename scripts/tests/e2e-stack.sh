#!/usr/bin/env bash
# End-to-end security test: starts VictoriaMetrics, Grafana and Telegraf with
# the exact flags and config barograph installs, on spare ports, in a temporary
# HOME; pushes data with the exporter (on a Mac), and Claude Code usage through barograph-usage;
# then runs `barograph doctor` against them.
# Never touches your installed services or data.
# On a Mac, it needs: brew install victoriametrics grafana telegraf, and a built exporter
# (swift build -c release). On Linux, it needs Docker, a user other than root, and glibc 2.38
# or later (Ubuntu 24.04, Debian 13). It runs everything but the exporter there.
#
# Usage: scripts/tests/e2e-stack.sh
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
pids=()
mac=true; [[ "$(uname)" == Darwin ]] || mac=false
container_name() { echo "barograph-e2e-$1-$$"; }
cleanup() {
  for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2>/dev/null || true; done
  # Stopping docker's client does not prove that its container stopped.
  $mac || for name in victoriametrics grafana telegraf; do docker rm -f "$(container_name "$name")" >/dev/null 2>&1 || true; done
  wait 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

if $mac; then
  opt="$(brew --prefix)/opt"
  programs="$repo/exporter/.build/release" grafana_home="$opt/grafana/share/grafana"
else
  # shellcheck source=containers.sh
  source "$repo/scripts/tests/containers.sh"
  need_docker
  (( $(id -u) )) || { echo "barograph-usage refuses to run as root: run this test as another user" >&2; exit 1; }
  get_images
  mkdir "$tmp/programs"
  programs="$tmp/programs" grafana_home=/usr/share/grafana
  "$repo/scripts/tests/linux-swift.sh" "$programs"
fi

export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"   # Docker finds its server there
# Your own settings of barograph and Grafana must not reach the test: it would use your data, or another address.
unset CLAUDE_CONFIG_DIR "${!BAROGRAPH_@}" "${!GF_@}"
export HOME="$tmp/home" BAROGRAPH_VM_PORT=28428 BAROGRAPH_GRAFANA_PORT=23000 BAROGRAPH_OTLP_PORT=24318 BAROGRAPH_HOST=mac.localhost
mkdir -p "$HOME"
# shellcheck source=../common.sh
source "$repo/scripts/common.sh"
umask 077
mkdir -p "$BAROGRAPH_VAR"/{victoriametrics,grafana,log} "$BAROGRAPH_LOGS"
ensure_secrets

# service <victoriametrics|grafana|telegraf> <argument...>: becomes it, so start it with &.
service() {
  local name="$1"; shift
  $mac || container "$name" --rm --name "$(container_name "$name")" -- "$@"
  case "$name" in
    victoriametrics) exec "$opt/victoriametrics/bin/victoria-metrics" "$@" ;;
    *) exec "$opt/$name/bin/$name" "$@" ;;
  esac
}

vm_args
service victoriametrics "${VM_ARGS[@]}" -search.latencyOffset=0s >"$tmp/vm.log" 2>&1 &
pids+=($!)

# The same environment the launchd agent gives Grafana in on-demand mode
# (scripts/install.sh: ENV_PAIRS and PLIST_GRAFANA_METRICS). Always mode is the
# same without the GF_METRICS_* variables: /metrics stays off (grafana.ini).
BAROGRAPH_HOME="$repo" BAROGRAPH_VAR="$BAROGRAPH_VAR" BAROGRAPH_URL="$BAROGRAPH_URL" BAROGRAPH_HOST="$BAROGRAPH_HOST" \
  BAROGRAPH_VM_PORT="$BAROGRAPH_VM_PORT" BAROGRAPH_GRAFANA_PORT="$BAROGRAPH_GRAFANA_PORT" BAROGRAPH_VM_PASSWORD="$(<"$VM_PASSWORD_FILE")" \
  GF_METRICS_ENABLED=true GF_METRICS_BASIC_AUTH_USERNAME="$GRAFANA_METRICS_USER" \
  GF_METRICS_BASIC_AUTH_PASSWORD="\$__file{$GRAFANA_METRICS_PASSWORD_FILE}" \
  service grafana server --config "$repo/config/grafana/grafana.ini" \
  --homepath "$grafana_home" >"$tmp/grafana.log" 2>&1 &
pids+=($!)

for _ in $(seq 1 120); do
  for p in "${pids[@]}"; do kill -0 "$p" 2>/dev/null || { tail -20 "$tmp/grafana.log" "$tmp/vm.log"; echo "a service exited"; exit 1; }; done
  curl -fs -o /dev/null "http://127.0.0.1:$BAROGRAPH_VM_PORT/health" &&
    curl -fs -o /dev/null "$BAROGRAPH_URL/api/health" && break
  sleep 1
done
curl -fs -o /dev/null "$BAROGRAPH_URL/api/health" || { tail -20 "$tmp/grafana.log" "$tmp/vm.log"; echo "stack did not start"; exit 1; }

# The exporter must be able to write with the password, and only with it.
if $mac; then
  exporter="$programs/barograph-exporter"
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
fi

# The import's key resets the query cache and opens no admin endpoint; the admin key
# is not needed for it. The keys reach curl on standard input, never argv.
keyed() {   # <key file> <path>: the status of a POST with that key
  printf 'url = "http://127.0.0.1:%s%sauthKey=%s"\n' "$BAROGRAPH_VM_PORT" "$2" "$(<"$1")" |
    vm_curl -s -o /dev/null -w '%{http_code}' -X POST -K -
}
reset="/internal/resetRollupResultCache?" delete="/api/v1/admin/tsdb/delete_series?match[]=barograph_e2e_none&"
[[ "$(keyed "$VM_CACHE_KEY_FILE" "$reset")" == 200 ]] || { echo "the cache-reset key does not reset the cache"; exit 1; }
[[ "$(keyed "$VM_ADMIN_KEY_FILE" "$reset")" == 401 ]] || { echo "the cache reset takes another key than its own"; exit 1; }
[[ "$(keyed "$VM_CACHE_KEY_FILE" "$delete")" == 401 ]] || { echo "the cache-reset key can delete the history"; exit 1; }
[[ "$(keyed "$VM_ADMIN_KEY_FILE" "$delete")" == 204 ]] || { echo "the admin key no longer opens the delete endpoint"; exit 1; }
echo "victoriametrics: the cache-reset key resets the cache and nothing else"

# Telegraf must write with the password from its environment (the shipped telegraf.conf).
BAROGRAPH_VM_PORT="$BAROGRAPH_VM_PORT" BAROGRAPH_VM_PASSWORD="$(<"$VM_PASSWORD_FILE")" \
  service telegraf --strict-env-handling --config "$repo/config/telegraf.conf" >"$tmp/telegraf.log" 2>&1 &
pids+=($!)
seen=""
for _ in $(seq 1 60); do
  seen="$(vm_curl -fs "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/series?match[]=cpu_usage_active" || true)"
  [[ "$seen" == *cpu_usage_active* ]] && break
  sleep 1
done
[[ "$seen" == *cpu_usage_active* ]] || { tail -20 "$tmp/telegraf.log"; echo "Telegraf data never arrived"; exit 1; }
echo "telegraf: authenticated write works"

if $mac; then   # Linux has no exporter and no widgets
  # The desktop widgets' queries: the app's own code, on this VictoriaMetrics, with two hours of
  # history that ends a minute ago. 40 % available is a memory pressure of 60 %.
  python3 -I -c 'import time
now = int(time.time())
for t in range(now - 7200, now - 60, 10): print("barograph_memory_available_percent 40 %d" % (t * 1000))' |
    vm_curl -fs --data-binary @- "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus"
  history=""
  for _ in $(seq 1 30); do
    history="$(vm_curl -fs "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/query" --data-urlencode 'query=count_over_time(barograph_memory_available_percent[2h]) > 600' || true)"
    [[ "$history" == *'"value"'* ]] && break
    sleep 1
  done
  [[ "$history" == *'"value"'* ]] || { echo "the made-up history does not show: $history"; exit 1; }
  plugin_args=() plugins="$(dirname "$(xcrun -f swiftc)")/../lib/swift/host/plugins/testing"
  [[ -d "$plugins" ]] && plugin_args=(-Xswiftc -plugin-path -Xswiftc "$plugins")   # as in local-ci.sh
  (cd "$repo/exporter" && BAROGRAPH_TEST_VM_PORT="$BAROGRAPH_VM_PORT" BAROGRAPH_TEST_VM_PASSWORD_FILE="$VM_PASSWORD_FILE" \
    swift test --filter LiveQueries ${plugin_args[@]+"${plugin_args[@]}"}) >"$tmp/widgets.log" 2>&1 || true
  grep -q 'everyQueryIsValid() passed' "$tmp/widgets.log" || { tail -40 "$tmp/widgets.log"; echo "the desktop widgets' queries fail"; exit 1; }
  echo "desktop widgets: every query is valid"
  "$repo/scripts/tests/widget-app-test.sh"
fi

# A Homebrew upgrade can deprecate an option we use; Telegraf later refuses to start
# on removed options, so fail here while it is still only a warning.
if grep -E 'W! .*([Dd]eprecat|will change|Strict environment)' "$tmp/telegraf.log"; then
  echo "Telegraf logs deprecation warnings: update config/telegraf.conf or the flags in install.sh"; exit 1
fi
echo "telegraf: no deprecation warnings"

# Grafana must reach VictoriaMetrics through its provisioned, authenticated data source.
# As a dashboard does. Grafana answers before it has loaded its data source plugin, so try again.
q=""
for _ in $(seq 1 60); do
  q="$(curl -s "$BAROGRAPH_URL/api/ds/query" -H 'Content-Type: application/json' -d '{"from":"now-5m","to":"now","queries":[
        {"refId":"A","datasource":{"uid":"barograph-vm","type":"prometheus"},"expr":"count(cpu_usage_active)","instant":true}]}' || true)"
  [[ "$q" == *'"values":[['* ]] && break
  sleep 1
done
[[ "$q" == *'"values":[['* ]] || { echo "Grafana cannot query VictoriaMetrics: $q"; exit 1; }
labels="$(curl -s "$BAROGRAPH_URL/api/datasources/uid/barograph-vm/resources/api/v1/labels")"
[[ "$labels" == *'"status":"success"'* ]] || { echo "Grafana's Explore cannot list labels: $labels"; exit 1; }
echo "grafana: data source authenticates"

# Without a login, Grafana must not pass a write on with its password. A GET with a body is
# what its own checks let through.
for method in GET POST PUT; do
  for route in proxy/uid/barograph-vm uid/barograph-vm/resources; do
    for write in 'api/v1/import/prometheus|barograph_e2e_forged 1' 'write|barograph_e2e_forged value=1'; do
      refused="$(curl -s -o /dev/null -w '%{http_code}' -X "$method" --data-binary "${write#*|}" "$BAROGRAPH_URL/api/datasources/$route/${write%%|*}" || true)"
      [[ "$refused" == 403 ]] || { echo "an anonymous $method to $route/${write%%|*} answered $refused, not 403"; exit 1; }
    done
  done
done
# A write with the password, after the others: once it shows, a forged one would show too.
vm_curl -fs --data-binary 'barograph_e2e_control 1' "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus"
control=""
for _ in $(seq 1 30); do
  control="$(vm_curl -fs -g "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/series?match[]=barograph_e2e_control" || true)"
  [[ "$control" == *barograph_e2e_control* ]] && break
  sleep 1
done
[[ "$control" == *barograph_e2e_control* ]] || { echo "a write with the password does not show: $control"; exit 1; }
forged="$(vm_curl -fs -g "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/series?match[]={__name__=~\"barograph_e2e_forged.*\"}")"
[[ "$forged" == *'"data":[]'* ]] || { echo "an anonymous visitor wrote metrics through Grafana: $forged"; exit 1; }
echo "grafana: anonymous visitors cannot write metrics"

# Grafana's /metrics: grafana-idle.sh reads it with its password; nobody reads it without.
BAROGRAPH_VAR="$BAROGRAPH_VAR" BAROGRAPH_GRAFANA_PORT="$BAROGRAPH_GRAFANA_PORT" BAROGRAPH_GRAFANA_IDLE_MINUTES=30 \
  "$repo/scripts/grafana-idle.sh"
[[ -f "$BAROGRAPH_VAR/grafana-idle.state" ]] || { echo "grafana-idle.sh cannot read /metrics with its password"; exit 1; }
open_code="$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $BAROGRAPH_HOST:$BAROGRAPH_GRAFANA_PORT" \
  "http://127.0.0.1:$BAROGRAPH_GRAFANA_PORT/metrics")"
[[ "$open_code" == 401 ]] || { echo "/metrics without a password answered $open_code, not 401"; exit 1; }
echo "grafana: /metrics needs its password"

# barograph-usage: Claude Code's OpenTelemetry export arrives with the token, and only with it.
mkdir -p "$USAGE_DIR" "$BAROGRAPH_CLAUDE_DIR/projects"
echo otlp > "$USAGE_SOURCE_FILE"
"$programs/barograph-usage" --state-dir "$USAGE_DIR" --claude-dir "$BAROGRAPH_CLAUDE_DIR" \
  --otlp-port "$BAROGRAPH_OTLP_PORT" --otlp-token-file "$OTLP_TOKEN_FILE" --interval 1 \
  --push-url "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus" --push-password-file "$VM_PASSWORD_FILE" >"$tmp/usage.log" 2>&1 &
pids+=($!)
# One OTLP counter as Claude Code sends it: claude_code.token.usage, 42 output tokens.
python3 -I - "$tmp/otlp.bin" <<'PY'
import struct, sys
def varint(n):
    out = b""
    while True:
        b, n = n & 0x7F, n >> 7
        out += bytes([b | (0x80 if n else 0)])
        if not n:
            return out
def field(num, payload): return varint(num << 3 | 2) + varint(len(payload)) + payload
def kv(k, v): return field(1, k.encode()) + field(2, field(1, v.encode()))
point = field(7, kv("type", "output")) + field(7, kv("model", "claude-e2e")) + varint(4 << 3 | 1) + struct.pack("<d", 42.0)
metric = field(1, b"claude_code.token.usage") + field(7, field(1, point) + varint(2 << 3) + varint(1) + varint(3 << 3) + varint(1))
resource = field(1, kv("service.name", "claude-code"))
with open(sys.argv[1], "wb") as f:
    f.write(field(1, field(1, resource) + field(2, field(2, metric))))
PY
(umask 077; printf 'x-barograph-token: %s\n' "$(<"$OTLP_TOKEN_FILE")" > "$tmp/otlp-headers")
otlp="http://127.0.0.1:$BAROGRAPH_OTLP_PORT/v1/metrics"
for _ in $(seq 1 20); do local_curl -s -o /dev/null "$otlp" && break; sleep 0.5; done
no_token="$(local_curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/x-protobuf' --data-binary @"$tmp/otlp.bin" "$otlp")"
[[ "$no_token" == 401 ]] || { cat "$tmp/usage.log"; echo "barograph-usage answered $no_token without the token, not 401"; exit 1; }
sent="$(local_curl -s -o /dev/null -w '%{http_code}' -H @"$tmp/otlp-headers" -H 'Content-Type: application/x-protobuf' \
          --data-binary @"$tmp/otlp.bin" "$otlp")"
[[ "$sent" == 200 ]] || { cat "$tmp/usage.log"; echo "barograph-usage answered $sent to Claude Code's export, not 200"; exit 1; }
seen=""
for _ in $(seq 1 30); do
  seen="$(vm_curl -fs "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/query" \
            --data-urlencode 'query=sum(barograph_claude_tokens_total{model="claude-e2e",type="output"})' || true)"
  [[ "$seen" == *'"42"'* ]] && break
  sleep 1
done
[[ "$seen" == *'"42"'* ]] || { cat "$tmp/usage.log"; echo "Claude Code usage never arrived: $seen"; exit 1; }
# The dashboards read increase(), which drops a new series' first sample when it
# is large: barograph-usage writes a new series as 0 first, so all 42 count.
grew="$(vm_curl -fs "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/query" \
          --data-urlencode 'query=sum(increase(barograph_claude_tokens_total{model="claude-e2e",type="output"}[10m]))' || true)"
[[ "$grew" == *'"42"'* ]] || { echo "increase() misses the first value of a new Claude Code series: $grew"; exit 1; }
# The skill's usage report finds the same 42 tokens through its read-only client.
report="$(BAROGRAPH_VAR="$BAROGRAPH_VAR" python3 -I "$repo/skills/barograph-health/scripts/claude_report.py" --hours 1 --json)" \
  || { echo "claude_report.py failed: $report"; exit 1; }
python3 -I -c 'import json, sys; assert json.load(sys.stdin)["totals"]["tokens"]["output"] == 42' <<<"$report" \
  || { echo "claude_report.py does not see the 42 output tokens: $report"; exit 1; }
echo "barograph-usage: Claude Code's export is recorded, and refused without the token"

BAROGRAPH_DOCTOR_SKIP_HOST=1 "$repo/scripts/doctor.sh"
