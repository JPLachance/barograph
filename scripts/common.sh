# shellcheck shell=bash disable=SC2034  # variables are used by the scripts that source this file
# Shared settings for barograph scripts. Sourced, not executed.
# Every value can be overridden from the environment at install time;
# the chosen values are saved to $BAROGRAPH_VAR/install.env for the other scripts.

BAROGRAPH_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BAROGRAPH_DEFAULT_VAR="$HOME/Library/Application Support/barograph"
BAROGRAPH_DEFAULT_LOGS="$HOME/Library/Logs/barograph"

# The data and log folders can be moved, so where they are cannot be saved
# inside them: install.sh records them in this file at a fixed place.
# Precedence: environment > this file > defaults. Read with an allow-list,
# never executed; only absolute paths without control characters are taken.
BAROGRAPH_PATHS_FILE="$HOME/.config/barograph/paths.env"
path_setting_ok() { [[ "$1" == /* && "$1" != *[[:cntrl:]]* ]]; }
if [[ -f "$BAROGRAPH_PATHS_FILE" && ! -L "$BAROGRAPH_PATHS_FILE" ]]; then
  while IFS='=' read -r key value; do
    case "$key" in
      BAROGRAPH_VAR|BAROGRAPH_LOGS)
        if [[ -z "${!key:-}" ]] && path_setting_ok "$value"; then printf -v "$key" '%s' "$value"; fi ;;
    esac
  done < "$BAROGRAPH_PATHS_FILE"
fi
BAROGRAPH_VAR="${BAROGRAPH_VAR:-$BAROGRAPH_DEFAULT_VAR}"
BAROGRAPH_LOGS="${BAROGRAPH_LOGS:-$BAROGRAPH_DEFAULT_LOGS}"
# install.sh puts this file in each folder it creates, so that --purge can tell
# a folder barograph made from one a setting merely points at (such as ~/Library/Logs).
BAROGRAPH_MARKER=".barograph-folder"

# Precedence: environment > values saved by a previous install > defaults.
if [[ -f "$BAROGRAPH_VAR/install.env" ]]; then
  while IFS='=' read -r key value; do
    case "$key" in
      BAROGRAPH_HOST|BAROGRAPH_VM_PORT|BAROGRAPH_GRAFANA_PORT|BAROGRAPH_RETENTION|BAROGRAPH_INTERVAL|BAROGRAPH_GRAFANA_MODE|BAROGRAPH_GRAFANA_IDLE_MINUTES|BAROGRAPH_MENUBAR|BAROGRAPH_WIDGETS|BAROGRAPH_OTLP_PORT|BAROGRAPH_CLAUDE_DIR)
        [[ -z "${!key:-}" ]] || continue
        printf -v "$key" '%s' "$value"
        [[ "$key" != BAROGRAPH_WIDGETS ]] || widgets_saved=1 ;;
    esac
  done < "$BAROGRAPH_VAR/install.env"
fi
# Turning off the menu bar view also turns off the widgets that an earlier install saved.
if [[ -n "${widgets_saved:-}" && "${BAROGRAPH_MENUBAR:-off}" == off ]]; then BAROGRAPH_WIDGETS=off; fi
unset widgets_saved

# Unprivileged ports above 10000, bound to 127.0.0.1 only.
BAROGRAPH_GRAFANA_PORT="${BAROGRAPH_GRAFANA_PORT:-13000}"
BAROGRAPH_VM_PORT="${BAROGRAPH_VM_PORT:-18428}"
BAROGRAPH_RETENTION="${BAROGRAPH_RETENTION:-30d}"
BAROGRAPH_INTERVAL="${BAROGRAPH_INTERVAL:-10}"
BAROGRAPH_GRAFANA_MODE="${BAROGRAPH_GRAFANA_MODE:-always}"        # always | on-demand
BAROGRAPH_GRAFANA_IDLE_MINUTES="${BAROGRAPH_GRAFANA_IDLE_MINUTES:-30}"
BAROGRAPH_MENUBAR="${BAROGRAPH_MENUBAR:-off}"                       # on | off
BAROGRAPH_WIDGETS="${BAROGRAPH_WIDGETS:-off}"                       # on | off | names
# Claude Code usage (barograph claude enable): the port Claude Code sends its
# OpenTelemetry export to, never an OpenTelemetry collector's own (4317, 4318,
# 9464), and Claude Code's folder (CLAUDE_CONFIG_DIR moves it).
BAROGRAPH_OTLP_PORT="${BAROGRAPH_OTLP_PORT:-14318}"
BAROGRAPH_CLAUDE_DIR="${BAROGRAPH_CLAUDE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"

# Friendly name for the UIs. Every *.localhost name resolves to this Mac in
# every browser (RFC 6761), so it needs no /etc/hosts entry.
BAROGRAPH_HOST="${BAROGRAPH_HOST:-mac.localhost}"
# Host names are case-insensitive, but Grafana compares its domain (enforce_domain)
# with the lowercase Host header browsers send: store and use the lowercase form.
BAROGRAPH_HOST="$(printf '%s' "$BAROGRAPH_HOST" | LC_ALL=C tr '[:upper:]' '[:lower:]')"

LABEL_PREFIX="dev.barograph"
AGENTS_DIR="$HOME/Library/LaunchAgents"
USER_SERVICES=(victoriametrics telegraf grafana exporter grafana-idle usage menubar)

ROOT_EXPORTER_BIN="/usr/local/libexec/barograph/barograph-exporter"
ROOT_EXPORTER_PLIST="/Library/LaunchDaemons/$LABEL_PREFIX.exporter.plist"

BAROGRAPH_URL="http://$BAROGRAPH_HOST:$BAROGRAPH_GRAFANA_PORT"

# Where install.sh links the `barograph` command (Homebrew's bin is on PATH).
# As root, PATH is fixed and has no brew: look in Homebrew's two standard places.
command_link() {
  local prefix
  prefix="$(brew --prefix 2>/dev/null)" ||
    for prefix in /opt/homebrew /usr/local ""; do [[ -n "$prefix" && -L "$prefix/bin/barograph" ]] && break; done
  [[ -n "$prefix" ]] || return 1
  echo "$prefix/bin/barograph"
}

# The app bundle of the menu bar view, and the desktop widgets inside it.
MENUBAR_APP="$BAROGRAPH_VAR/bin/barograph.app"
WIDGET_ID="$LABEL_PREFIX.menubar.widget"
WIDGETS_DIR="$BAROGRAPH_VAR/widgets"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# Deletes the widgets' copy of the history, and a half-written one that a crash left. Only
# our files: BAROGRAPH_VAR can be a folder that already had a "widgets" of its own.
remove_snapshot() {
  rm -f -- "$WIDGETS_DIR"/snapshot.json "$WIDGETS_DIR"/.dat.nosync*
  rmdir "$WIDGETS_DIR" 2>/dev/null || true
}

# Tells macOS about the widgets: it looks for new ones only in the Applications folders.
# Call it after the app started. macOS ignores the settings of the widgets, and shows
# none of them, for a build that never announced itself. Once accepted, a build stays so.
register_widgets() {
  local _ started=""
  for _ in $(seq 1 40); do
    started="$(lsappinfo find "bundleID=${WIDGET_ID%.widget}" 2>/dev/null || true)"
    [[ -z "$started" ]] || break
    sleep 0.5
  done
  [[ -n "$started" ]] || return 1
  # Twice: macOS reads the settings when it registers the app, and must know the widgets by then.
  "$LSREGISTER" -f "$MENUBAR_APP" && pluginkit -a "$MENUBAR_APP/Contents/PlugIns/barograph-widget.appex" &&
    "$LSREGISTER" -f "$MENUBAR_APP"
}

# Makes macOS forget the widgets, then deletes what they leave: the snapshot, and the
# folder that macOS made for their sandbox. Run it as the user, before deleting the app.
remove_widgets() {
  local appex="$MENUBAR_APP/Contents/PlugIns/barograph-widget.appex"
  local container="$HOME/Library/Containers/$WIDGET_ID"
  if [[ -d "$appex" ]]; then pluginkit -r "$appex" 2>/dev/null || true; fi
  remove_snapshot
  if [[ -d "$container" ]]; then
    rm -rf -- "$container" 2>/dev/null || warn "macOS kept the widgets' empty folder; delete it in Finder: $container"
  fi
}

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

xml_escape() (
  # Bash 5.2+ treats "&" in a replacement as "the matched text" (patsub_replacement),
  # which silently broke this escaping. Turn it off; bash 3.2 has no such option.
  # The ( ) body is a subshell, so the setting never leaks into the caller.
  shopt -u patsub_replacement 2>/dev/null || true
  local s="$1"
  s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; s="${s//\"/&quot;}"; s="${s//\'/&apos;}"
  printf '%s' "$s"
)

# Every setting is checked before it reaches a plist, a command line or
# install.env. Values come from the environment or from install.env, which any
# process running as this user can edit, and the root installer reads them too.
validate_settings() {
  local p
  for p in "$BAROGRAPH_GRAFANA_PORT" "$BAROGRAPH_VM_PORT" "$BAROGRAPH_OTLP_PORT"; do
    if ! [[ "$p" =~ ^[1-9][0-9]{3,4}$ ]] || (( p <= 1024 || p > 65535 )); then
      die "ports must be numbers between 1025 and 65535 (got '$p')"
    fi
  done
  [[ "$BAROGRAPH_GRAFANA_PORT" != "$BAROGRAPH_VM_PORT" ]] || die "Grafana and VictoriaMetrics need different ports"
  [[ "$BAROGRAPH_OTLP_PORT" != "$BAROGRAPH_VM_PORT" && "$BAROGRAPH_OTLP_PORT" != "$BAROGRAPH_GRAFANA_PORT" ]] ||
    die "BAROGRAPH_OTLP_PORT needs a port of its own (got '$BAROGRAPH_OTLP_PORT')"
  # A company's OpenTelemetry collector or agent may listen there.
  case "$BAROGRAPH_OTLP_PORT" in
    4317|4318|9464) die "BAROGRAPH_OTLP_PORT must not be an OpenTelemetry collector's port, 4317, 4318 or 9464 (got '$BAROGRAPH_OTLP_PORT')" ;;
  esac
  # Whole or decimal seconds (the exporter accepts 2.5), from 1 to 3600.
  if ! [[ "$BAROGRAPH_INTERVAL" =~ ^([1-9][0-9]{0,3})(\.([0-9]{1,3}))?$ ]] || (( BASH_REMATCH[1] > 3600 )) ||
     { (( BASH_REMATCH[1] == 3600 )) && [[ "${BASH_REMATCH[3]}" =~ [1-9] ]]; }; then
    die "BAROGRAPH_INTERVAL must be 1 to 3600 seconds (got '$BAROGRAPH_INTERVAL')"
  fi
  [[ "$BAROGRAPH_GRAFANA_IDLE_MINUTES" =~ ^[1-9][0-9]{0,4}$ ]] ||
    die "BAROGRAPH_GRAFANA_IDLE_MINUTES must be a positive number (got '$BAROGRAPH_GRAFANA_IDLE_MINUTES')"
  # VictoriaMetrics: a number with h, d, w or y, or a bare number of months,
  # and at least a day (it refuses to start with less).
  [[ "$BAROGRAPH_RETENTION" =~ ^[1-9][0-9]{0,4}[hdwy]?$ ]] ||
    die "BAROGRAPH_RETENTION must look like 30d, 12w or 1y (got '$BAROGRAPH_RETENTION')"
  if [[ "$BAROGRAPH_RETENTION" =~ ^([0-9]+)h$ ]] && (( BASH_REMATCH[1] < 24 )); then
    die "BAROGRAPH_RETENTION must be at least a day, 24h or 1d (got '$BAROGRAPH_RETENTION')"
  fi
  local d
  for d in "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS"; do
    path_setting_ok "$d" || die "BAROGRAPH_VAR and BAROGRAPH_LOGS must be absolute paths (got '$d')"
  done
  path_setting_ok "$BAROGRAPH_CLAUDE_DIR" || die "BAROGRAPH_CLAUDE_DIR must be an absolute path (got '$BAROGRAPH_CLAUDE_DIR')"
  case "$BAROGRAPH_GRAFANA_MODE" in
    always|on-demand) ;;
    *) die "BAROGRAPH_GRAFANA_MODE must be 'always' or 'on-demand' (got '$BAROGRAPH_GRAFANA_MODE')" ;;
  esac
  case "$BAROGRAPH_MENUBAR" in
    on|off) ;;
    *) die "BAROGRAPH_MENUBAR must be 'on' or 'off' (got '$BAROGRAPH_MENUBAR')" ;;
  esac
  case "$BAROGRAPH_WIDGETS" in
    off) ;;
    on|names) [[ "$BAROGRAPH_MENUBAR" == on ]] || die "the desktop widgets get their data from the menu bar view: add BAROGRAPH_MENUBAR=on, or set BAROGRAPH_WIDGETS=off" ;;
    *) die "BAROGRAPH_WIDGETS must be 'on', 'names' or 'off' (got '$BAROGRAPH_WIDGETS')" ;;
  esac
  # One or more labels before .localhost (earlier versions accepted any *.localhost,
  # such as dev.mac.localhost or my_mac.localhost).
  [[ ${#BAROGRAPH_HOST} -le 253 && "$BAROGRAPH_HOST" =~ ^(localhost|127\.0\.0\.1|([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)+localhost)$ ]] ||
    die "BAROGRAPH_HOST must be a name ending in .localhost, or 127.0.0.1 (got '$BAROGRAPH_HOST'; set it in the environment or in $BAROGRAPH_VAR/install.env)"
}

# Seconds after which the newest sample counts as stale: three collection
# intervals, and never less than a minute. BAROGRAPH_INTERVAL may be decimal (2.5)
# and may come unvalidated from install.env, so it never reaches $(( )) as is.
freshness_limit() {
  local s=60
  if [[ "$BAROGRAPH_INTERVAL" =~ ^([0-9]{1,4})(\.([0-9]+))?$ ]]; then
    s=$(( 10#${BASH_REMATCH[1]} ))
    [[ "${BASH_REMATCH[3]}" =~ [1-9] ]] && s=$(( s + 1 ))   # round up
    s=$(( s * 3 ))
    (( s < 60 )) && s=60
  fi
  echo "$s"
}

# safe_to_purge <dir>: whether --purge may delete <dir>. Prints the folder's real
# path and succeeds, or prints the reason and fails. Only a folder strictly inside
# the home folder, once every link is resolved, that is either a default barograph
# folder or one install.sh created (it holds $BAROGRAPH_MARKER). BAROGRAPH_VAR and
# BAROGRAPH_LOGS come from the environment or a user-writable file, so a value such
# as "$HOME/" or ~/Library/Logs must never get the folder deleted.
safe_to_purge() {
  local d="$1" real home def
  [[ -n "$d" ]] || { echo "the path is empty"; return 1; }
  [[ ! -L "$d" ]] || { echo "it is a symbolic link"; return 1; }
  real="$(cd -P -- "$d" 2>/dev/null && pwd -P)" || { echo "it is not a folder barograph can open"; return 1; }
  home="$(cd -P -- "$HOME" 2>/dev/null && pwd -P)" || { echo "the home folder cannot be found"; return 1; }
  [[ "$home" != / && "$real" == "$home"/?* ]] || { echo "it is not a folder inside $HOME"; return 1; }
  for def in "$BAROGRAPH_DEFAULT_VAR" "$BAROGRAPH_DEFAULT_LOGS"; do
    if [[ "$real" == "$(cd -P -- "$def" 2>/dev/null && pwd -P)" ]]; then echo "$real"; return 0; fi
  done
  [[ -f "$real/$BAROGRAPH_MARKER" && ! -L "$real/$BAROGRAPH_MARKER" ]] ||
    { echo "barograph did not create it (no $BAROGRAPH_MARKER file in it)"; return 1; }
  echo "$real"
}

# The entries of a macOS ACL (`ls -lde` output on stdin) that let an account
# other than root or <ok-user> change a file: write, append, delete, add files
# or folders, or change its attributes, permissions or owner. Mode bits do not
# show ACLs, so a file can look root-only and still be replaceable.
# shellcheck disable=SC2120  # ok-user is optional; install-root-exporter.sh's copy is called with it
acl_writers() {   # [ok-user]
  awk -v ok="${1:-}" '
    NR == 1 || !/ allow / { next }
    { who = $2; if (who == "user:root" || (ok != "" && who == "user:" ok)) next
      rights = $0; sub(/.* allow /, "", rights); gsub(/[[:space:]]/, "", rights)
      n = split(rights, r, ",")
      for (i = 1; i <= n; i++)
        if (r[i] ~ /^(write|append|delete|add_file|add_subdirectory|delete_child|writeattr|writeextattr|writesecurity|chown)$/) { print; next } }'
}

# Every directory from / down to <path> (each one that exists) is owned by root
# and writable by no one else, by mode bits or by ACL.
root_owned_chain() {   # <path>
  local p="$1" owner perm acl
  while [[ "$p" != "/" && -n "$p" ]]; do
    if [[ ! -e "$p" ]]; then p="$(dirname "$p")"; continue; fi
    read -r owner perm < <(stat -f '%Su %Lp' "$p") || return 1
    [[ "$owner" == root ]] || { echo "$p is owned by $owner"; return 1; }
    (( (8#$perm & 8#022) == 0 )) || { echo "$p is writable by group or others ($perm)"; return 1; }
    # shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e); acl_writers skips the line with the name
    acl="$(/bin/ls -lde -- "$p" 2>/dev/null | acl_writers | head -n 1)"
    [[ -z "$acl" ]] || { echo "$p has an ACL that lets another account change it (${acl# })"; return 1; }
    p="$(dirname "$p")"
  done
}

# --- Secrets ------------------------------------------------------------------
# VictoriaMetrics requires a password, so that web pages (CORS, DNS rebinding),
# other local accounts and other programs cannot read, forge or delete the
# recorded history. Admin endpoints (delete, snapshot, pprof, flags...) need a
# second key that no client is ever given. The import of past sessions resets the
# query cache with a third key, which can do nothing else.
# Secrets live in 0600 files and never appear on a command line, where `ps`
# shows them to every account on the Mac.
BAROGRAPH_SECRETS="$BAROGRAPH_VAR/secrets"
VM_USER="barograph"
VM_PASSWORD_FILE="$BAROGRAPH_SECRETS/vm-password"
VM_ADMIN_KEY_FILE="$BAROGRAPH_SECRETS/vm-admin-key"
VM_CACHE_KEY_FILE="$BAROGRAPH_SECRETS/vm-cache-key"
VM_NETRC="$BAROGRAPH_SECRETS/vm.netrc"
# Grafana's own /metrics endpoint (on-demand mode only, read by grafana-idle.sh).
GRAFANA_METRICS_USER="barograph-idle"
GRAFANA_METRICS_PASSWORD_FILE="$BAROGRAPH_SECRETS/grafana-metrics-password"
GRAFANA_NETRC="$BAROGRAPH_SECRETS/grafana.netrc"
# The token Claude Code sends with its OpenTelemetry export (x-barograph-token).
# It can only add Claude Code usage: it reads nothing, and VictoriaMetrics never sees it.
OTLP_TOKEN_FILE="$BAROGRAPH_SECRETS/otlp-token"
# barograph-usage's folder: the source `barograph claude enable` chose, reader offsets.
USAGE_DIR="$BAROGRAPH_VAR/usage"
USAGE_SOURCE_FILE="$USAGE_DIR/source"
ROOT_DATA_DIR="/Library/Application Support/barograph"
ROOT_VM_PASSWORD_FILE="$ROOT_DATA_DIR/vm-password"

# A secret file is valid if it is a regular file (not a link) holding exactly
# one 48-hex-digit value. Checking the content, not just the path, means a
# swapped-in file can never make us read or send anything else.
secret_value_ok() { [[ "$1" =~ ^[0-9a-f]{48}$ ]]; }
secret_file_ok() { [[ -f "$1" && ! -L "$1" ]] && secret_value_ok "$(<"$1")"; }

# A macOS ACL inherited from a parent folder survives umask and chmod, and can let
# another account read a file whose mode is 600. Elsewhere (CI on Linux) there is none.
# A volume that keeps no ACLs may refuse the change: only one that remains is an error.
drop_acls() {
  local p
  [[ "$(uname -s)" == Darwin ]] || return 0
  /bin/chmod -N "$@" 2>/dev/null && return 0
  for p in "$@"; do
    [[ -z "$(acl_grants "$p")" ]] || { warn "could not remove the ACL that opens $p to another account; run: chmod -N '$p'"; return 1; }
  done
}
# The ACL entries of <path> that allow an account other than yours anything.
acl_grants() {   # <path>
  # shellcheck disable=SC2012  # only ls -e shows ACLs
  /bin/ls -lde -- "$1" 2>/dev/null | awk -v me="user:$(id -un)" 'NR > 1 && / allow / && $2 != me'
}

# Creates missing secrets. Never rotates a valid one: the root exporter holds a
# copy that only `sudo install-root-exporter.sh` can refresh, and Claude Code's
# settings hold the OTLP token.
ensure_secrets() {
  (umask 077; mkdir -p "$BAROGRAPH_SECRETS")
  chmod 700 "$BAROGRAPH_SECRETS"
  drop_acls "$BAROGRAPH_SECRETS"   # before a secret is written: new files inherit it
  local f
  for f in "$VM_PASSWORD_FILE" "$VM_ADMIN_KEY_FILE" "$VM_CACHE_KEY_FILE" "$GRAFANA_METRICS_PASSWORD_FILE" "$OTLP_TOKEN_FILE"; do
    if ! secret_file_ok "$f"; then
      rm -f "$f"
      (umask 077; openssl rand -hex 24 > "$f")
    fi
    chmod 600 "$f"
    drop_acls "$f"
  done
  rm -f "$VM_NETRC" "$GRAFANA_NETRC"   # new files: an old one could keep its ACL
  (umask 077; printf 'machine 127.0.0.1 login %s password %s\n' "$VM_USER" "$(<"$VM_PASSWORD_FILE")" > "$VM_NETRC")
  (umask 077; printf 'machine 127.0.0.1 login %s password %s\n' "$GRAFANA_METRICS_USER" "$(<"$GRAFANA_METRICS_PASSWORD_FILE")" > "$GRAFANA_NETRC")
}

# curl to this Mac's own services. --noproxy: an http_proxy or ALL_PROXY in the
# environment (set by anything running as you) must never receive these requests,
# and with them the VictoriaMetrics password.
local_curl() { curl --noproxy '*' "$@"; }
# curl to VictoriaMetrics with the password from a file, never from argv.
vm_curl() { local_curl --netrc-file "$VM_NETRC" "$@"; }

# The VictoriaMetrics command line, shared by install.sh and the self-check.
vm_args() {
  local key="file://$VM_ADMIN_KEY_FILE" k
  VM_ARGS=(
    "-httpListenAddr=127.0.0.1:$BAROGRAPH_VM_PORT"
    "-storageDataPath=$BAROGRAPH_VAR/victoriametrics"
    "-retentionPeriod=$BAROGRAPH_RETENTION"
    "-search.latencyOffset=5s"
    "-memory.allowedBytes=512MiB"
    "-loggerLevel=WARN"
    # Web pages must not read the API (VictoriaMetrics sends
    # Access-Control-Allow-Origin: * by default).
    "-http.disableCORS"
    "-http.header.frameOptions=DENY"
    "-httpAuth.username=$VM_USER"
    "-httpAuth.password=file://$VM_PASSWORD_FILE"
    # Its own key: the import sends it, and it must not open the admin endpoints.
    "-search.resetCacheAuthKey=file://$VM_CACHE_KEY_FILE"
    # Bound the damage of a flood of fake process names (each becomes series).
    "-storage.maxHourlySeries=100000"
    "-storage.maxDailySeries=500000"
  )
  for k in delete snapshot forceMerge pprof flags metrics reload config; do
    VM_ARGS+=("-${k}AuthKey=$key")
  done
}
