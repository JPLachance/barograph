#!/usr/bin/env bash
# Installs and starts the barograph stack as per-user launchd agents:
#   VictoriaMetrics (storage), Telegraf (system metrics),
#   barograph-exporter (macOS + per-process metrics), Grafana (UI), and
#   barograph-usage (Claude Code usage, off until `barograph claude enable`), and
#   barograph-menubar (metrics in the menu bar, off until BAROGRAPH_MENUBAR=on; it
#   also feeds the desktop widgets, off until BAROGRAPH_WIDGETS=on).
# Safe to re-run: it rebuilds, rewrites the agents and restarts them.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

[[ "$(uname -s)" == "Darwin" ]] || die "barograph only runs on macOS."
command -v brew >/dev/null || die "Homebrew is required: https://brew.sh"
command -v swift >/dev/null || die "Swift is required: run 'xcode-select --install'."
[[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."
validate_settings
if [[ "$BAROGRAPH_WIDGETS" != off ]] && (( $(sw_vers -productVersion | cut -d. -f1) < 14 )); then
  warn "the desktop widgets need macOS 14 or later; they are left out"
  BAROGRAPH_WIDGETS=off
fi

BREW="$(brew --prefix)"

say "Installing VictoriaMetrics, Telegraf and Grafana (Homebrew)"
for formula in victoriametrics telegraf grafana; do
  brew list --formula "$formula" >/dev/null 2>&1 || brew install "$formula"
done

say "Building barograph-exporter, barograph-usage and barograph-menubar"
(cd "$BAROGRAPH_HOME/exporter" && swift build -c release 2>&1 | grep -Ev 'ld: warning: search path' | tail -3)

# From here on, everything barograph writes (metrics, secrets, plists, logs) is
# private to you. Set after `brew install`, which must keep its own permissions.
umask 077
# Mark the folders barograph creates (or finds empty), so that `uninstall --purge`
# deletes them and never a folder a setting merely points at.
for d in "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS"; do
  if [[ ! -e "$d" ]] || [[ -d "$d" && -z "$(ls -A "$d")" ]]; then
    mkdir -p "$d" && : > "$d/$BAROGRAPH_MARKER"
  fi
done
# First, before anything is written in them: files inherit their folder's ACL.
mkdir -p "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS"
chmod 700 "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS"   # before dropping ACLs, which may deny what the modes of older installs allow
drop_acls "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS"
mkdir -p "$BAROGRAPH_VAR"/{bin,victoriametrics,grafana,usage} "$BAROGRAPH_LOGS" "$AGENTS_DIR"
# Remember where the folders are for every later command (status, doctor,
# uninstall, the root installer); install.env lives inside BAROGRAPH_VAR.
mkdir -p "$(dirname "$BAROGRAPH_PATHS_FILE")"
rm -f "$BAROGRAPH_PATHS_FILE"
printf 'BAROGRAPH_VAR=%s\nBAROGRAPH_LOGS=%s\n' "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS" > "$BAROGRAPH_PATHS_FILE"
install -m 0700 "$BAROGRAPH_HOME/exporter/.build/release/barograph-exporter" "$BAROGRAPH_VAR/bin/barograph-exporter"
install -m 0700 "$BAROGRAPH_HOME/exporter/.build/release/barograph-usage" "$BAROGRAPH_VAR/bin/barograph-usage"
# The root exporter keeps its own copy of the password (see ensure_secrets).
# A data folder without a valid password (a new BAROGRAPH_VAR, for one) gets a new
# one, which that copy no longer matches: remember it for the check below.
new_vm_password=""
secret_file_ok "$VM_PASSWORD_FILE" || new_vm_password=1
ensure_secrets

cat > "$BAROGRAPH_VAR/install.env" <<EOF
BAROGRAPH_HOST=$BAROGRAPH_HOST
BAROGRAPH_VM_PORT=$BAROGRAPH_VM_PORT
BAROGRAPH_GRAFANA_PORT=$BAROGRAPH_GRAFANA_PORT
BAROGRAPH_RETENTION=$BAROGRAPH_RETENTION
BAROGRAPH_INTERVAL=$BAROGRAPH_INTERVAL
BAROGRAPH_GRAFANA_MODE=$BAROGRAPH_GRAFANA_MODE
BAROGRAPH_GRAFANA_IDLE_MINUTES=$BAROGRAPH_GRAFANA_IDLE_MINUTES
BAROGRAPH_MENUBAR=$BAROGRAPH_MENUBAR
BAROGRAPH_WIDGETS=$BAROGRAPH_WIDGETS
BAROGRAPH_OTLP_PORT=$BAROGRAPH_OTLP_PORT
BAROGRAPH_CLAUDE_DIR=$BAROGRAPH_CLAUDE_DIR
EOF

# write_plist <service> <log-name> <program> [args...]; environment comes from ENV_PAIRS.
# Optional per-call settings (reset after each call):
#   PLIST_ON_DEMAND=1       not started at login, not restarted when it exits
#   PLIST_QUITTABLE=1       started at login, restarted after a crash but not after a clean exit
#   PLIST_START_INTERVAL=N  run every N seconds (a periodic job, not a daemon)
#   PLIST_VM_PASSWORD=1     pass the VictoriaMetrics password in the environment
#                           (for Telegraf and Grafana, which cannot read it from a file)
#   PLIST_GRAFANA_METRICS=1 turn on Grafana's /metrics behind a password that
#                           Grafana reads from its file (on-demand mode only)
write_plist() {
  local service="$1" logname="$2"; shift 2
  local label="$LABEL_PREFIX.$service" path="$AGENTS_DIR/$LABEL_PREFIX.$service.plist"
  # Written in a private folder without ACL, then renamed: a file made in
  # LaunchAgents itself would inherit its ACL while the password goes into it. The
  # folder is in LaunchAgents so that the rename never becomes a copy to another disk.
  local drafts="$AGENTS_DIR/.$LABEL_PREFIX.new"
  local draft="$drafts/$service.plist"
  rm -rf "$drafts"; mkdir -m 700 "$drafts"
  drop_acls "$drafts"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0"><dict>'
    echo "  <key>Label</key><string>$label</string>"
    echo '  <key>ProgramArguments</key><array>'
    local a; for a in "$@"; do echo "    <string>$(xml_escape "$a")</string>"; done
    echo '  </array>'
    echo '  <key>EnvironmentVariables</key><dict>'
    local kv; for kv in "${ENV_PAIRS[@]}"; do
      echo "    <key>${kv%%=*}</key><string>$(xml_escape "${kv#*=}")</string>"
    done
    if [[ -n "${PLIST_VM_PASSWORD:-}" ]]; then
      echo "    <key>BAROGRAPH_VM_PASSWORD</key><string>$(<"$VM_PASSWORD_FILE")</string>"
    fi
    if [[ -n "${PLIST_GRAFANA_METRICS:-}" ]]; then
      echo '    <key>GF_METRICS_ENABLED</key><string>true</string>'
      echo "    <key>GF_METRICS_BASIC_AUTH_USERNAME</key><string>$GRAFANA_METRICS_USER</string>"
      echo "    <key>GF_METRICS_BASIC_AUTH_PASSWORD</key><string>\$__file{$(xml_escape "$GRAFANA_METRICS_PASSWORD_FILE")}</string>"
    fi
    echo '  </dict>'
    echo "  <key>WorkingDirectory</key><string>$(xml_escape "$BAROGRAPH_VAR")</string>"
    if [[ -n "${PLIST_START_INTERVAL:-}" ]]; then
      echo "  <key>StartInterval</key><integer>$PLIST_START_INTERVAL</integer>"
      echo '  <key>ProcessType</key><string>Background</string>'
    elif [[ -n "${PLIST_ON_DEMAND:-}" ]]; then
      echo '  <key>RunAtLoad</key><false/>'
      echo '  <key>KeepAlive</key><false/>'
    else
      echo '  <key>RunAtLoad</key><true/>'
      if [[ -n "${PLIST_QUITTABLE:-}" ]]; then
        echo '  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>'
      else
        echo '  <key>KeepAlive</key><true/>'
      fi
      echo '  <key>ThrottleInterval</key><integer>10</integer>'
    fi
    echo "  <key>StandardOutPath</key><string>$(xml_escape "$BAROGRAPH_LOGS/$logname.log")</string>"
    echo "  <key>StandardErrorPath</key><string>$(xml_escape "$BAROGRAPH_LOGS/$logname.log")</string>"
    echo '</dict></plist>'
  } > "$draft"
  mv -f "$draft" "$path"
  rmdir "$drafts"
  chmod 600 "$path"
  drop_acls "$path"
  plutil -lint -s "$path" || die "generated an invalid plist: $path"
  PLIST_ON_DEMAND="" PLIST_QUITTABLE="" PLIST_START_INTERVAL="" PLIST_VM_PASSWORD="" PLIST_GRAFANA_METRICS=""
}

ENV_PAIRS=(
  "HOME=$HOME"
  "PATH=$BREW/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  "BAROGRAPH_HOME=$BAROGRAPH_HOME"
  "BAROGRAPH_VAR=$BAROGRAPH_VAR"
  "BAROGRAPH_HOST=$BAROGRAPH_HOST"
  "BAROGRAPH_URL=$BAROGRAPH_URL"
  "BAROGRAPH_VM_PORT=$BAROGRAPH_VM_PORT"
  "BAROGRAPH_GRAFANA_PORT=$BAROGRAPH_GRAFANA_PORT"
  "BAROGRAPH_GRAFANA_IDLE_MINUTES=$BAROGRAPH_GRAFANA_IDLE_MINUTES"
)

say "Writing launchd agents to $AGENTS_DIR"
vm_args
write_plist victoriametrics victoriametrics "$BREW/opt/victoriametrics/bin/victoria-metrics" "${VM_ARGS[@]}"

PLIST_VM_PASSWORD=1
# Strict handling only substitutes environment variables into string settings.
write_plist telegraf telegraf \
  "$BREW/opt/telegraf/bin/telegraf" --strict-env-handling --config "$BAROGRAPH_HOME/config/telegraf.conf"

# Grafana's /metrics is off (grafana.ini). Only on-demand mode needs it, for
# grafana-idle.sh, and there it requires a password nothing else holds.
if [[ "$BAROGRAPH_GRAFANA_MODE" == on-demand ]]; then
  # Grafana expands $__file{...} and $__env{...} in its settings: a folder name
  # with $, { or } would break the password setting and stop Grafana starting.
  [[ "$GRAFANA_METRICS_PASSWORD_FILE" != *[\$\{\}]* ]] ||
    die "on-demand mode needs a BAROGRAPH_VAR without \$, { or }: $BAROGRAPH_VAR"
  PLIST_ON_DEMAND=1
  PLIST_GRAFANA_METRICS=1
fi
PLIST_VM_PASSWORD=1
write_plist grafana grafana \
  "$BREW/opt/grafana/bin/grafana" server \
  --config "$BAROGRAPH_HOME/config/grafana/grafana.ini" \
  --homepath "$BREW/opt/grafana/share/grafana"

if [[ "$BAROGRAPH_GRAFANA_MODE" == on-demand ]]; then
  # Stops Grafana after BAROGRAPH_GRAFANA_IDLE_MINUTES without dashboard activity.
  PLIST_START_INTERVAL=60
  write_plist grafana-idle grafana-idle "$BAROGRAPH_HOME/scripts/grafana-idle.sh"
else
  launchctl bootout "gui/$(id -u)/$LABEL_PREFIX.grafana-idle" 2>/dev/null || true
  rm -f "$AGENTS_DIR/$LABEL_PREFIX.grafana-idle.plist"
fi

if [[ -f "$ROOT_EXPORTER_PLIST" ]]; then
  say "Root exporter is installed; skipping the per-user exporter"
  if ! grep -q "127.0.0.1:$BAROGRAPH_VM_PORT/" "$ROOT_EXPORTER_PLIST"; then
    warn "the root exporter sends to another VictoriaMetrics port; update it with: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
  fi
  if ! grep -q -- "--push-password-file" "$ROOT_EXPORTER_PLIST"; then
    warn "VictoriaMetrics now requires a password and the root exporter has none: it records NOTHING until you run: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
  elif [[ -n "$new_vm_password" ]]; then
    warn "this install created a new VictoriaMetrics password in $BAROGRAPH_SECRETS and the root exporter still sends the old one: it records NOTHING until you run: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
  fi
  if ! cmp -s "$BAROGRAPH_VAR/bin/barograph-exporter" "$ROOT_EXPORTER_BIN"; then
    warn "the root exporter runs an older build; update it with: sudo $BAROGRAPH_HOME/scripts/install-root-exporter.sh"
  fi
  launchctl bootout "gui/$(id -u)/$LABEL_PREFIX.exporter" 2>/dev/null || true
  rm -f "$AGENTS_DIR/$LABEL_PREFIX.exporter.plist"
  SERVICES=(victoriametrics telegraf grafana)
else
  write_plist exporter exporter \
    "$BAROGRAPH_VAR/bin/barograph-exporter" \
    --interval "$BAROGRAPH_INTERVAL" \
    --push-url "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus" \
    --push-password-file "$VM_PASSWORD_FILE"
  SERVICES=(victoriametrics telegraf grafana exporter)
fi
[[ "$BAROGRAPH_GRAFANA_MODE" == on-demand ]] && SERVICES+=(grafana-idle)

# Claude Code usage: always written, started only once `barograph claude enable`
# chose a source. It runs as you, listens on 127.0.0.1 only (otlp source), and
# can only add Claude Code metrics: it has the VictoriaMetrics password file,
# Claude Code only has the OTLP token.
write_plist usage usage \
  "$BAROGRAPH_VAR/bin/barograph-usage" \
  --state-dir "$USAGE_DIR" \
  --claude-dir "$BAROGRAPH_CLAUDE_DIR" \
  --otlp-port "$BAROGRAPH_OTLP_PORT" \
  --otlp-token-file "$OTLP_TOKEN_FILE" \
  --interval "$BAROGRAPH_INTERVAL" \
  --push-url "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus" \
  --push-password-file "$VM_PASSWORD_FILE"
claude_source=""
[[ -f "$USAGE_SOURCE_FILE" && ! -L "$USAGE_SOURCE_FILE" ]] && claude_source="$(head -n 1 "$USAGE_SOURCE_FILE")"
claude_import=false
case "$claude_source" in
  # Past sessions are imported once, before the agent starts (see below): it then
  # goes on from where the import ended instead of catching up all at once.
  otlp|sessions)
    if [[ -e "$USAGE_DIR/import.json" ]]; then SERVICES+=(usage)
    else claude_import=true; launchctl bootout "gui/$(id -u)/$LABEL_PREFIX.usage" 2>/dev/null || true; fi ;;
  *) launchctl bootout "gui/$(id -u)/$LABEL_PREFIX.usage" 2>/dev/null || true ;;
esac

# The menu bar view: an app bundle, so that macOS can name it in System Settings >
# Menu Bar. Built and signed on this Mac, like the other programs.
menubar_app="$MENUBAR_APP"
launchctl bootout "gui/$(id -u)/$LABEL_PREFIX.menubar" 2>/dev/null || true
# Always: the last snapshot can hold names of apps that you no longer want in it.
if [[ "$BAROGRAPH_WIDGETS" == off ]]; then remove_widgets; else remove_snapshot; fi
# A widget process of the version before would go on with its old code.
pkill -x -U "$(id -u)" barograph-widget 2>/dev/null || true
rm -rf "$menubar_app"
if [[ "$BAROGRAPH_MENUBAR" == on ]]; then
  problem="$(BAROGRAPH_WIDGETS="$BAROGRAPH_WIDGETS" "$BAROGRAPH_HOME/scripts/build-app.sh" "$menubar_app" 2>&1)" ||
    { warn "the menu bar view is left out, it could not be built: $problem"; remove_widgets; rm -rf "$menubar_app"; }
fi
widgets_line="off  (turn them on: BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS=on barograph install)"
WIDGET_ARGS=()
if [[ -d "$menubar_app/Contents/PlugIns" ]]; then
  widgets_line="on  (right-click the desktop > Edit Widgets, then search for barograph)"
  WIDGET_ARGS=(--widgets-folder "$WIDGETS_DIR")
  [[ "$BAROGRAPH_WIDGETS" != names ]] || WIDGET_ARGS+=(--widget-names yes)
fi
menubar_line="off  (turn it on: BAROGRAPH_MENUBAR=on barograph install)"
if [[ -d "$menubar_app" ]]; then
  menubar_line="on"
  PLIST_QUITTABLE=1
  write_plist menubar menubar \
    "$menubar_app/Contents/MacOS/barograph-menubar" \
    --items-file "$BAROGRAPH_VAR/menubar.json" \
    --password-file "$VM_PASSWORD_FILE" \
    --port "$BAROGRAPH_VM_PORT" \
    --interval "$BAROGRAPH_INTERVAL" \
    --barograph "$BAROGRAPH_HOME/scripts/barograph" ${WIDGET_ARGS[@]+"${WIDGET_ARGS[@]}"}
  SERVICES+=(menubar)
else
  rm -f "$AGENTS_DIR/$LABEL_PREFIX.menubar.plist"
fi

say "(Re)starting services"
domain="gui/$(id -u)"
for s in "${SERVICES[@]}"; do
  launchctl bootout "$domain/$LABEL_PREFIX.$s" 2>/dev/null || true
done

# Grafana creates an admin account with the password "admin" on first start.
# barograph disables it (no login form, no HTTP basic auth, no initial admin on new
# installs); for installs that already have it, also give it a random password
# that nobody is told. Done once, while Grafana is stopped.
if [[ -f "$BAROGRAPH_VAR/grafana/grafana.db" && ! -f "$BAROGRAPH_SECRETS/.grafana-admin-locked" ]]; then
  for _ in $(seq 1 20); do launchctl print "$domain/$LABEL_PREFIX.grafana" >/dev/null 2>&1 || break; sleep 0.5; done
  if openssl rand -hex 24 | env BAROGRAPH_HOME="$BAROGRAPH_HOME" BAROGRAPH_VAR="$BAROGRAPH_VAR" BAROGRAPH_HOST="$BAROGRAPH_HOST" \
       BAROGRAPH_URL="$BAROGRAPH_URL" BAROGRAPH_GRAFANA_PORT="$BAROGRAPH_GRAFANA_PORT" BAROGRAPH_VM_PORT="$BAROGRAPH_VM_PORT" \
       "$BREW/opt/grafana/bin/grafana" cli --homepath "$BREW/opt/grafana/share/grafana" \
       --config "$BAROGRAPH_HOME/config/grafana/grafana.ini" admin reset-admin-password --password-from-stdin >/dev/null 2>&1; then
    : > "$BAROGRAPH_SECRETS/.grafana-admin-locked"
  else
    warn "could not randomize Grafana's admin password (it stays unusable: login and basic auth are off)"
  fi
elif [[ ! -f "$BAROGRAPH_VAR/grafana/grafana.db" ]]; then
  : > "$BAROGRAPH_SECRETS/.grafana-admin-locked"   # new install: Grafana never creates the admin account
fi
for s in "${SERVICES[@]}"; do
  # bootout is asynchronous; retry briefly while the old instance goes away.
  for _ in 1 2 3 4 5; do
    launchctl bootstrap "$domain" "$AGENTS_DIR/$LABEL_PREFIX.$s.plist" 2>/dev/null && break
    sleep 1
  done
done

# The `barograph` command, on PATH via Homebrew's bin. Never replace someone else's file.
link="$BREW/bin/barograph"
if [[ ! -e "$link" && ! -L "$link" ]] || [[ -L "$link" && "$(readlink "$link")" == */scripts/barograph ]]; then
  ln -sfn "$BAROGRAPH_HOME/scripts/barograph" "$link"
else
  warn "$link already exists and is not barograph; skipping the barograph command"
fi

say "Waiting for the services to answer"
for _ in $(seq 1 30); do
  if local_curl -fsS "http://127.0.0.1:$BAROGRAPH_VM_PORT/health" >/dev/null 2>&1; then
    [[ "$BAROGRAPH_GRAFANA_MODE" == on-demand ]] && break
    local_curl -fsS "http://127.0.0.1:$BAROGRAPH_GRAFANA_PORT/api/health" >/dev/null 2>&1 && break
  fi
  sleep 1
done

if [[ -d "$menubar_app/Contents/PlugIns" ]] && ! register_widgets; then
  warn "macOS did not accept the desktop widgets: check that barograph is in the menu bar, then install again"
fi

if $claude_import; then
  say "Importing past Claude Code sessions (once)"
  "$BAROGRAPH_HOME/scripts/claude.sh" import || warn "past sessions were not imported; try again with: barograph claude import"
fi

"$BAROGRAPH_HOME/scripts/status.sh" || true

# Claude Code reads its settings only at launch, and they name barograph's port.
if [[ "$claude_source" == otlp ]]; then
  claude_rc=0
  python3 -I "$BAROGRAPH_HOME/scripts/claude_settings.py" status --claude-dir "$BAROGRAPH_CLAUDE_DIR" --port "$BAROGRAPH_OTLP_PORT" >/dev/null 2>&1 || claude_rc=$?
  case "$claude_rc" in
    0) ;;
    6) warn "another setup now configures Claude Code's telemetry: run barograph claude enable (it switches to session files)" ;;
    *) warn "Claude Code does not send its usage to 127.0.0.1:$BAROGRAPH_OTLP_PORT: run barograph claude enable" ;;
  esac
fi

# Computed here: bash 3.2 (macOS) cannot parse a case statement inside $( ) in a heredoc.
case "$claude_source" in
  otlp) claude_line="recording (OpenTelemetry on 127.0.0.1:$BAROGRAPH_OTLP_PORT)" ;;
  sessions) claude_line="recording (session files)" ;;
  *) claude_line="off (see where your tokens go: barograph claude enable)" ;;
esac
cat <<EOF

Command:          barograph  (open | stop | status | logs | claude | help)
Grafana:          $BAROGRAPH_URL$(
  [[ "$BAROGRAPH_GRAFANA_MODE" == on-demand ]] &&
    printf '  (on demand: open it with: barograph; it stops after %s idle minutes)' "$BAROGRAPH_GRAFANA_IDLE_MINUTES")
VictoriaMetrics:  127.0.0.1:$BAROGRAPH_VM_PORT  (password protected; query it in Grafana's Explore view)
Data:             $BAROGRAPH_VAR  (retention $BAROGRAPH_RETENTION)
Logs:             $BAROGRAPH_LOGS
Claude Code:      $claude_line
Menu bar:         $menubar_line
Desktop widgets:  $widgets_line

EOF
if [[ ! -f "$ROOT_EXPORTER_PLIST" ]]; then
  cat <<EOF
Optional: to collect metrics for root/system processes too (kernel_task,
WindowServer, mds, ...) and CPU/GPU/ANE power from powermetrics, run:

  sudo "$BAROGRAPH_HOME/scripts/install-root-exporter.sh"

EOF
fi
