#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2030,SC2031  # hostile inputs are literal on purpose; HOME is changed in a subshell on purpose
# Behaviour tests for the security helpers in scripts/common.sh: setting
# validation, saved folder locations, secret creation and checking, and the purge guard.
# Runs in a temporary HOME; touches nothing of yours. Works on macOS and Linux.
#
# Usage: scripts/tests/common-test.sh [repo-root]
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# The scripts under test: this repository's, or those of [repo-root] (the
# pre-commit hook passes the staged snapshot, and runs this file from its own copy).
scripts="$(cd "${1:-$here/../..}/scripts" && pwd)" || exit 2
tmp="$(mktemp -d)" || exit 2   # an empty tmp would run the tests on /
trap 'rm -rf "$tmp"' EXIT
failures=0
check() {   # <description> <command...>: the command must succeed
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then :; else echo "  ✘ $d"; failures=$((failures + 1)); fi
}
refuse() {  # <description> <command...>: the command must fail
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "  ✘ $d"; failures=$((failures + 1)); fi
}
# GNU stat first: on Linux, `stat -f` means "file system status" and succeeds with the wrong answer.
mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

# validate_settings, in a clean environment with one variable set.
settings() { env -i HOME="$tmp/home" PATH="$PATH" "$@" bash -c "source '$scripts/common.sh'; validate_settings"; }

check  "defaults are valid"                     settings
check  "BAROGRAPH_HOST=127.0.0.1 is valid"          settings BAROGRAPH_HOST=127.0.0.1
check  "BAROGRAPH_RETENTION=1y is valid"            settings BAROGRAPH_RETENTION=1y
# Values earlier versions accepted keep working after an upgrade.
for ok in 'dev.mac.localhost' 'Mac.localhost' 'a-b.c.localhost' 'my_mac.localhost' 'localhost'; do
  check "BAROGRAPH_HOST='$ok' is valid"             settings "BAROGRAPH_HOST=$ok"
done
for ok in '1' '2.5' '3600' '3600.0' '30'; do
  check "BAROGRAPH_INTERVAL='$ok' is valid"         settings "BAROGRAPH_INTERVAL=$ok"
done
[[ "$(env -i HOME="$tmp/home" PATH="$PATH" BAROGRAPH_HOST=Mac.LocalHost bash -c "source '$scripts/common.sh'; echo \$BAROGRAPH_URL")" == http://mac.localhost:* ]] ||
  { echo "  ✘ BAROGRAPH_HOST is not lowercased (Grafana's enforce_domain would redirect)"; failures=$((failures + 1)); }
for bad in '10</string><string>/bin/sh' '0' '3601' '3600.5' '0.5' '.5' '1.' '1.2345' '010' '10 ' '1e3' '-5' '$(id)'; do
  refuse "BAROGRAPH_INTERVAL='$bad' is refused"     settings "BAROGRAPH_INTERVAL=$bad"
done
for bad in '80' '1024' '65536' '018428' '18428</string>' '18428;id'; do
  refuse "BAROGRAPH_VM_PORT='$bad' is refused"      settings "BAROGRAPH_VM_PORT=$bad"
done
refuse "equal ports are refused"                 settings BAROGRAPH_VM_PORT=13000 BAROGRAPH_GRAFANA_PORT=13000
check  "BAROGRAPH_OTLP_PORT=24318 is valid"          settings BAROGRAPH_OTLP_PORT=24318
# A company's OpenTelemetry collector or agent may listen on its standard ports.
for bad in '4317' '4318' '9464' '18428' '13000' '80' '14318</string>' '14318;id'; do
  refuse "BAROGRAPH_OTLP_PORT='$bad' is refused"    settings "BAROGRAPH_OTLP_PORT=$bad"
done
refuse "a relative BAROGRAPH_CLAUDE_DIR is refused" settings BAROGRAPH_CLAUDE_DIR=.claude
refuse "BAROGRAPH_CLAUDE_DIR with a newline is refused" settings $'BAROGRAPH_CLAUDE_DIR=/tmp/a\nX'
[[ "$(env -i HOME="$tmp/home" PATH="$PATH" CLAUDE_CONFIG_DIR=/opt/claude bash -c "source '$scripts/common.sh'; echo \$BAROGRAPH_CLAUDE_DIR")" == /opt/claude ]] ||
  { echo "  ✘ BAROGRAPH_CLAUDE_DIR does not follow CLAUDE_CONFIG_DIR"; failures=$((failures + 1)); }
for bad in 'evil.com' 'mac.localhost.evil.com' 'a b.localhost' $'mac.localhost\nX' 'MAC.localhost<x>' '0.0.0.0' \
           '.localhost' 'a..localhost' '-a.localhost' 'a-.localhost' 'evil.com.localhost:1' "$(printf 'a%.0s' {1..64}).localhost"; do
  refuse "BAROGRAPH_HOST='$bad' is refused"         settings "BAROGRAPH_HOST=$bad"
done
for bad in '30d;id' '30d -httpListenAddr=0.0.0.0:1' 'forever'; do
  refuse "BAROGRAPH_RETENTION='$bad' is refused"    settings "BAROGRAPH_RETENTION=$bad"
done
# VictoriaMetrics refuses to start with less than a day (a launchd crash loop).
for bad in '1h' '12h' '23h'; do
  refuse "BAROGRAPH_RETENTION='$bad' (under a day) is refused" settings "BAROGRAPH_RETENTION=$bad"
done
for ok in '24h' '48h' '1d' '30d' '12w' '6'; do
  check "BAROGRAPH_RETENTION='$ok' is valid"        settings "BAROGRAPH_RETENTION=$ok"
done
refuse "a relative BAROGRAPH_VAR is refused"        settings BAROGRAPH_VAR=relative/barograph
refuse "a relative BAROGRAPH_LOGS is refused"       settings BAROGRAPH_LOGS=logs
refuse "BAROGRAPH_VAR with a newline is refused"    settings $'BAROGRAPH_VAR=/tmp/a\nBAROGRAPH_HOST=evil'
refuse "BAROGRAPH_GRAFANA_MODE=sometimes is refused" settings BAROGRAPH_GRAFANA_MODE=sometimes
check  "BAROGRAPH_MENUBAR=on is valid"               settings BAROGRAPH_MENUBAR=on
refuse "BAROGRAPH_MENUBAR=yes is refused"            settings BAROGRAPH_MENUBAR=yes
check  "BAROGRAPH_WIDGETS=names is valid with the menu bar" settings BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS=names
refuse "BAROGRAPH_WIDGETS=on without the menu bar is refused" settings BAROGRAPH_WIDGETS=on
refuse "BAROGRAPH_WIDGETS=yes is refused"            settings BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS=yes
refuse "BAROGRAPH_GRAFANA_IDLE_MINUTES=0 is refused" settings BAROGRAPH_GRAFANA_IDLE_MINUTES=0

# remove_widgets deletes the copy of the history and macOS's folder for the widgets, nothing else.
wv="$tmp/widgets-home/Library/Application Support/barograph" wc="$tmp/widgets-home/Library/Containers"
mkdir -p "$wv/widgets" "$wv/victoriametrics" "$wc/dev.barograph.menubar.widget/Data" "$wc/com.example.other"
: > "$wv/widgets/snapshot.json"
env -i HOME="$tmp/widgets-home" PATH="$PATH" bash -c "set -euo pipefail; source '$scripts/common.sh'; remove_widgets; remove_widgets"
[[ $? == 0 && ! -e "$wv/widgets" && ! -e "$wc/dev.barograph.menubar.widget" && -d "$wv/victoriametrics" && -d "$wc/com.example.other" ]] ||
  { echo "  ✘ remove_widgets leaves something of the widgets, or deletes something else"; failures=$((failures + 1)); }

mkdir -p "$wv/widgets"; : > "$wv/widgets/mine.txt"; : > "$wv/widgets/snapshot.json"
env -i HOME="$tmp/widgets-home" PATH="$PATH" bash -c "source '$scripts/common.sh'; remove_widgets"
[[ -e "$wv/widgets/mine.txt" && ! -e "$wv/widgets/snapshot.json" ]] ||
  { echo "  ✘ remove_widgets deletes files that are not barograph's"; failures=$((failures + 1)); }
# macOS drops the settings of the widgets when it hears of a build before that build started.
cat > "$tmp/register.sh" <<'EOF'
source "$1/common.sh"
polls="$2"; : > "$polls"
sleep() { :; }
after="$3"
lsappinfo() { echo x >> "$polls"; [[ "$(wc -l < "$polls")" -lt "$after" ]] || echo ASN; }
register() { echo "register after $(wc -l < "$polls" | tr -d ' ')"; }
pluginkit() { echo widgets; }
LSREGISTER=register
register_widgets
EOF
register() { env -i HOME="$tmp/widgets-home" PATH="$PATH" bash "$tmp/register.sh" "$scripts" "$tmp/polls" "$1" | tr '\n' ' '; }
[[ "$(register 3)" == "register after 3 widgets register after 3 " ]] ||
  { echo "  ✘ register_widgets does not wait until the app started"; failures=$((failures + 1)); }
[[ -z "$(register 1000)" ]] ||
  { echo "  ✘ register_widgets registers an app that never started"; failures=$((failures + 1)); }
awk '/launchctl bootstrap/ {started = 1} /register_widgets/ {found = 1; if (!started) exit 1} /lsregister|pluginkit -a/ {exit 1} END {if (!found) exit 1}' "$scripts/install.sh" ||
  { echo "  ✘ install.sh registers the widgets before it starts the app"; failures=$((failures + 1)); }
# Turning off the menu bar view works while an earlier install saved the widgets as on.
printf 'BAROGRAPH_MENUBAR=on\nBAROGRAPH_WIDGETS=names\n' > "$wv/install.env"
saved() { env -i HOME="$tmp/widgets-home" PATH="$PATH" "$@" bash -c "source '$scripts/common.sh'; validate_settings; echo \$BAROGRAPH_WIDGETS"; }
[[ "$(saved)" == names && "$(saved BAROGRAPH_MENUBAR=off)" == off ]] ||
  { echo "  ✘ BAROGRAPH_MENUBAR=off does not turn off the saved widgets"; failures=$((failures + 1)); }
refuse "widgets asked for without the menu bar are refused" saved BAROGRAPH_MENUBAR=off BAROGRAPH_WIDGETS=on

# install.env is read with an allow-list, never executed.
mkdir -p "$tmp/home/Library/Application Support/barograph"
printf 'PATH=/evil\nBAROGRAPH_VM_PORT=$(touch %s/pwned)\nBASH_ENV=/evil\n' "$tmp" > "$tmp/home/Library/Application Support/barograph/install.env"
env -i HOME="$tmp/home" PATH="$PATH" bash -c "source '$scripts/common.sh'; [[ \$PATH != /evil ]]" >/dev/null 2>&1 ||
  { echo "  ✘ install.env overrides variables outside the allow-list"; failures=$((failures + 1)); }
[[ ! -e "$tmp/pwned" ]] || { echo "  ✘ install.env content was executed"; failures=$((failures + 1)); }
refuse "a command substitution in install.env fails validation" \
  env -i HOME="$tmp/home" PATH="$PATH" bash -c "source '$scripts/common.sh'; validate_settings"
rm -f "$tmp/home/Library/Application Support/barograph/install.env"

# freshness_limit: three intervals, at least a minute; never evaluates a hostile value.
fresh() { env -i HOME="$tmp/home" PATH="$PATH" BAROGRAPH_INTERVAL="$1" bash -c "source '$scripts/common.sh'; freshness_limit"; }
for pair in '10:60' '1:60' '2.5:60' '20:60' '30:90' '120:360' '120.5:363' '3600:10800' '3600.0:10800' \
            'garbage:60' 'a[$(touch '"$tmp"'/pwned)]:60' '1e3:60'; do
  got="$(fresh "${pair%:*}")"
  [[ "$got" == "${pair##*:}" ]] || { echo "  ✘ freshness_limit for BAROGRAPH_INTERVAL='${pair%:*}' is '$got', expected ${pair##*:}"; failures=$((failures + 1)); }
done
[[ ! -e "$tmp/pwned" ]] || { echo "  ✘ freshness_limit evaluated BAROGRAPH_INTERVAL as code"; failures=$((failures + 1)); }

# paths.env: custom folders are remembered for every later command, read with
# an allow-list, never executed, and the environment still wins.
paths_file="$tmp/home/.config/barograph/paths.env"
var_of() { env -i HOME="$tmp/home" PATH="$PATH" "$@" bash -c "source '$scripts/common.sh'; printf '%s|%s|%s' \"\$BAROGRAPH_VAR\" \"\$BAROGRAPH_LOGS\" \"\$PATH\""; }
mkdir -p "$(dirname "$paths_file")"
printf 'BAROGRAPH_VAR=/Volumes/Data/barograph\nBAROGRAPH_LOGS=/Volumes/Data/barograph-logs\n' > "$paths_file"
[[ "$(var_of)" == "/Volumes/Data/barograph|/Volumes/Data/barograph-logs|"* ]] ||
  { echo "  ✘ custom BAROGRAPH_VAR/BAROGRAPH_LOGS are not read back from paths.env: $(var_of)"; failures=$((failures + 1)); }
[[ "$(var_of BAROGRAPH_VAR=/elsewhere)" == "/elsewhere|/Volumes/Data/barograph-logs|"* ]] ||
  { echo "  ✘ the environment does not take precedence over paths.env"; failures=$((failures + 1)); }
# Written exactly as install.sh writes it: paths with spaces (the default
# "Application Support") and "=" come back unchanged.
printf 'BAROGRAPH_VAR=%s\nBAROGRAPH_LOGS=%s\n' "/Users/me/Library/Application Support/barograph" "/Volumes/My Disk/a=b logs" > "$paths_file"
[[ "$(var_of)" == "/Users/me/Library/Application Support/barograph|/Volumes/My Disk/a=b logs|"* ]] ||
  { echo "  ✘ paths.env does not round-trip paths with spaces or '=': $(var_of)"; failures=$((failures + 1)); }
# install.env inside the custom folder is found too.
mkdir -p "$tmp/custom-var"
printf 'BAROGRAPH_VM_PORT=19999\n' > "$tmp/custom-var/install.env"
printf 'BAROGRAPH_VAR=%s\n' "$tmp/custom-var" > "$paths_file"
[[ "$(env -i HOME="$tmp/home" PATH="$PATH" bash -c "source '$scripts/common.sh'; echo \$BAROGRAPH_VM_PORT")" == 19999 ]] ||
  { echo "  ✘ install.env in a custom BAROGRAPH_VAR is not read"; failures=$((failures + 1)); }
printf 'PATH=/evil\nBAROGRAPH_VAR=$(touch %s/pwned)\nBAROGRAPH_LOGS=relative/logs\nBASH_ENV=/evil\n' "$tmp" > "$paths_file"
[[ "$(var_of)" == "$tmp/home/Library/Application Support/barograph|$tmp/home/Library/Logs/barograph|"* && "$(var_of)" != *"|/evil" ]] ||
  { echo "  ✘ paths.env accepted a non-absolute value or a variable outside the allow-list: $(var_of)"; failures=$((failures + 1)); }
[[ ! -e "$tmp/pwned" ]] || { echo "  ✘ paths.env content was executed"; failures=$((failures + 1)); }
rm -f "$paths_file"; printf 'BAROGRAPH_VAR=/linked\n' > "$tmp/elsewhere.env"; ln -s "$tmp/elsewhere.env" "$paths_file"
[[ "$(var_of)" == "$tmp/home/Library/Application Support/barograph|"* ]] ||
  { echo "  ✘ a symlinked paths.env is trusted"; failures=$((failures + 1)); }
rm -rf "$tmp/home/.config" "$tmp/custom-var" "$tmp/elsewhere.env"

# The purge guard: only a default barograph folder, or one install.sh created,
# strictly inside the (resolved) home folder.
(
  export HOME="$tmp/purge-home"
  mkdir -p "$HOME/Library/Logs/other-app" "$HOME/Library/Application Support/barograph" "$HOME/Library/Logs/barograph" \
           "$HOME/custom" "$HOME/unmarked" "$tmp/outside" "$HOME/Documents" "$HOME-other"
  # Marked folders outside the home folder, one sharing its name as a prefix.
  : > "$HOME/custom/.barograph-folder"; : > "$tmp/outside/.barograph-folder"; : > "$HOME-other/.barograph-folder"
  ln -s "$tmp/outside" "$HOME/link-out"; ln -s "$HOME/custom" "$HOME/link-in"
  ln -s "$tmp" "$HOME/parent-link"
  # shellcheck source=../common.sh disable=SC1091
  source "$scripts/common.sh"
  bad=0
  for d in "$HOME" "$HOME/" "$HOME//" "$HOME/." "$HOME/./" "$HOME/custom/.." "$HOME/Library/Logs" "$HOME/Library" \
           "$HOME/unmarked" "$HOME/Documents" "$tmp/outside" "$HOME/link-out" "$HOME/link-in" "$HOME/parent-link/outside" \
           "$HOME/../purge-home" "$HOME-other" "$HOME/missing" "" "/" "relative"; do
    if safe_to_purge "$d" >/dev/null 2>&1; then echo "  ✘ safe_to_purge allows '$d'"; bad=1; fi
  done
  for d in "$HOME/Library/Application Support/barograph" "$HOME/Library/Logs/barograph" "$HOME/custom" "$HOME/custom/"; do
    safe_to_purge "$d" >/dev/null 2>&1 || { echo "  ✘ safe_to_purge refuses '$d'"; bad=1; }
  done
  # It names the resolved folder, which is what gets deleted.
  [[ "$(safe_to_purge "$HOME/custom/")" == "$(cd -P "$HOME/custom" && pwd -P)" ]] ||
    { echo "  ✘ safe_to_purge does not print the resolved folder"; bad=1; }
  exit "$bad"
) || failures=$((failures + 1))

# Secrets: created private and random, never rotated, checked by content.
(
  export HOME="$tmp/home"
  # shellcheck source=../common.sh disable=SC1091
  source "$scripts/common.sh"
  ensure_secrets
  first="$(<"$VM_PASSWORD_FILE")"
  [[ "$(mode "$BAROGRAPH_SECRETS")" == 700 ]] || { echo "  ✘ secrets folder is not 700"; exit 1; }
  for f in "$VM_PASSWORD_FILE" "$VM_ADMIN_KEY_FILE" "$VM_CACHE_KEY_FILE" "$VM_NETRC" "$GRAFANA_METRICS_PASSWORD_FILE" "$GRAFANA_NETRC" "$OTLP_TOKEN_FILE"; do
    [[ "$(mode "$f")" == 600 ]] || { echo "  ✘ $(basename "$f") is not 600"; exit 1; }
  done
  # Claude Code's settings hold the OTLP token: it must never be the password.
  secret_file_ok "$OTLP_TOKEN_FILE" || { echo "  ✘ the OTLP token has the wrong form"; exit 1; }
  for f in "$VM_PASSWORD_FILE" "$VM_ADMIN_KEY_FILE" "$VM_CACHE_KEY_FILE" "$GRAFANA_METRICS_PASSWORD_FILE"; do
    [[ "$(<"$OTLP_TOKEN_FILE")" != "$(<"$f")" ]] || { echo "  ✘ the OTLP token reuses $(basename "$f")"; exit 1; }
  done
  secret_value_ok "$first" || { echo "  ✘ generated password has the wrong form"; exit 1; }
  [[ "$first" != "$(<"$VM_ADMIN_KEY_FILE")" ]] || { echo "  ✘ password and admin key are equal"; exit 1; }
  # The import sends the cache key: it must open nothing else.
  secret_file_ok "$VM_CACHE_KEY_FILE" && [[ "$(<"$VM_CACHE_KEY_FILE")" != "$(<"$VM_ADMIN_KEY_FILE")" && "$(<"$VM_CACHE_KEY_FILE")" != "$first" ]] ||
    { echo "  ✘ the cache-reset key reuses the admin key or the password"; exit 1; }
  vm_args
  for a in "${VM_ARGS[@]}"; do
    case "$a" in
      -search.resetCacheAuthKey=*) [[ "$a" == *"$VM_CACHE_KEY_FILE" ]] || { echo "  ✘ the cache reset does not use its own key"; exit 1; } ;;
      *AuthKey=*) [[ "$a" == *"$VM_ADMIN_KEY_FILE" ]] || { echo "  ✘ ${a%%=*} does not use the admin key"; exit 1; } ;;
    esac
  done
  grep -q "password $first" "$VM_NETRC" || { echo "  ✘ netrc does not hold the password"; exit 1; }
  secret_file_ok "$GRAFANA_METRICS_PASSWORD_FILE" || { echo "  ✘ Grafana /metrics password has the wrong form"; exit 1; }
  [[ "$(<"$GRAFANA_METRICS_PASSWORD_FILE")" != "$first" ]] || { echo "  ✘ Grafana /metrics reuses the VictoriaMetrics password"; exit 1; }
  grep -q "login $GRAFANA_METRICS_USER password $(<"$GRAFANA_METRICS_PASSWORD_FILE")" "$GRAFANA_NETRC" ||
    { echo "  ✘ grafana.netrc does not hold the /metrics password"; exit 1; }
  ensure_secrets
  [[ "$(<"$VM_PASSWORD_FILE")" == "$first" ]] || { echo "  ✘ a valid password was rotated (breaks the root exporter)"; exit 1; }
  # A planted symlink or a weak value is replaced, never trusted.
  rm -f "$VM_PASSWORD_FILE"; ln -s /etc/hosts "$VM_PASSWORD_FILE"
  secret_file_ok "$VM_PASSWORD_FILE" && { echo "  ✘ a symlink passes secret_file_ok"; exit 1; }
  ensure_secrets
  [[ ! -L "$VM_PASSWORD_FILE" ]] || { echo "  ✘ ensure_secrets kept a symlinked password"; exit 1; }
  echo "password" > "$VM_PASSWORD_FILE"
  secret_file_ok "$VM_PASSWORD_FILE" && { echo "  ✘ a weak password passes secret_file_ok"; exit 1; }
  exit 0
) || failures=$((failures + 1))

# An ACL a parent folder hands down opens no secret, new or already there (macOS).
if [[ "$(uname -s)" == Darwin ]]; then (
  export HOME="$tmp/acl-home"; mkdir -p "$HOME"
  # shellcheck source=../common.sh disable=SC1091
  source "$scripts/common.sh"
  grant="group:everyone allow read,execute,list,search,readattr,readextattr,readsecurity,file_inherit,directory_inherit"
  /bin/chmod +a "$grant" "$HOME"
  mkdir -p "$BAROGRAPH_SECRETS"
  openssl rand -hex 24 > "$VM_PASSWORD_FILE"; echo old > "$VM_NETRC"; chmod 600 "$VM_PASSWORD_FILE" "$VM_NETRC"
  [[ -n "$(acl_grants "$VM_PASSWORD_FILE")" ]] || { echo "  ✘ acl_grants misses an inherited ACL"; exit 1; }
  ensure_secrets
  for f in "$BAROGRAPH_SECRETS" "$BAROGRAPH_SECRETS"/*; do
    [[ -z "$(acl_grants "$f")" ]] || { echo "  ✘ $(basename "$f") keeps an ACL that opens it to others"; exit 1; }
  done
  exit 0
) || failures=$((failures + 1)); fi

# The hook installer takes main's branch, never a tag of that name fetched from someone else.
(
  export HOME="$tmp/git-home" GIT_CONFIG_NOSYSTEM=1; mkdir -p "$HOME"
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  g() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
  mkdir -p "$tmp/hooks" && cd "$tmp/hooks" && g init -q -b main . || exit 1
  mkdir -p .githooks scripts/tests
  echo GOOD > .githooks/pre-commit; echo GOOD > scripts/tests/security-invariants.sh
  g add -A && g commit -qm good && g update-ref refs/remotes/origin/main HEAD || exit 1
  g checkout -q -b evil; echo EVIL > .githooks/pre-commit; g commit -qam evil
  g tag main; g tag origin/main
  installs() {   # <expected> [args]
    local want="$1"; shift
    rm -rf .git/barograph-hooks
    bash "$scripts/install-hooks.sh" "$@" >/dev/null 2>&1
    [[ "$(cat .git/barograph-hooks/pre-commit 2>/dev/null)" == "$want" ]]
  }
  installs GOOD || { echo "  ✘ a tag named main replaces the hook"; exit 1; }
  installs GOOD main || { echo "  ✘ a tag named main replaces the hook (main given)"; exit 1; }
  installs GOOD origin/main || { echo "  ✘ a tag named origin/main replaces the hook (origin/main given)"; exit 1; }
  installs EVIL "$(g rev-parse HEAD)" || { echo "  ✘ a reviewed commit cannot be installed"; exit 1; }
  short="$(g rev-parse --short refs/heads/main)"; g tag "$short"
  for rev in main~1 main^0 "$short" no-such; do   # Git would read a tag into each
    installs "" "$rev" || { echo "  ✘ the hook is installed from the ambiguous '$rev'"; exit 1; }
  done
  installs GOOD refs/heads/main || { echo "  ✘ a full ref name is refused"; exit 1; }
  installs EVIL --staged || { echo "  ✘ the staged hook cannot be installed"; exit 1; }
  g update-ref -d refs/heads/main
  installs GOOD || { echo "  ✘ without a local main, a tag replaces the hook"; exit 1; }
  g update-ref -d refs/remotes/origin/main
  installs "" || { echo "  ✘ with no main branch, a tag is installed"; exit 1; }
  # The hook refuses a staged link before anything opens it.
  g reset -q --hard && ln -s /dev/zero link && g add link
  mkdir -p trusted && cp "$scripts/../.githooks/pre-commit" trusted/ && echo 'exit 0' > trusted/security-invariants.sh
  out="$(bash trusted/pre-commit 2>&1)" && { echo "  ✘ the hook accepts a staged link"; exit 1; }
  [[ "$out" == *"Refusing staged symbolic links: link"* ]] || { echo "  ✘ the hook misses a staged link: $out"; exit 1; }
  exit 0
) || failures=$((failures + 1))

# xml_escape neutralises everything that could break out of a plist string.
(
  # shellcheck source=../common.sh disable=SC1091
  source "$scripts/common.sh"
  out="$(xml_escape $'</string><key>x</key>&"\'')"
  [[ "$out" != *"<"* && "$out" != *">"* && "$out" != *'"'* && "$out" != *"'"* ]] || { echo "  ✘ xml_escape leaves markup: $out"; exit 1; }
) || failures=$((failures + 1))

# acl_writers finds the macOS ACL entries that let another account change a
# file, which mode bits do not show (ls -lde output; the parsing runs anywhere).
(
  # shellcheck source=../common.sh disable=SC1091
  source "$scripts/common.sh"
  head=$'-rwxr-xr-x+ 1 root  wheel  0 Dec 19 09:30 /usr/local/libexec/barograph/barograph-exporter\n'
  writers() { printf '%s%s\n' "$head" "$1" | acl_writers "${2:-}"; }
  for e in ' 0: group:staff allow write' ' 0: group:everyone allow add_file,delete_child,file_inherit' \
           ' 0: user:mallory allow read,append' ' 1: group:admin inherited allow writesecurity' \
           ' 0: user:mallory allow chown' ' 0: group:everyone allow delete'; do
    [[ -n "$(writers "$e")" ]] || { echo "  ✘ acl_writers misses '$e'"; exit 1; }
  done
  for e in ' 0: group:everyone deny delete' ' 0: group:staff allow read,execute' ' 0: user:root allow write' \
           ' 0: group:everyone deny write,append,delete'; do
    [[ -z "$(writers "$e")" ]] || { echo "  ✘ acl_writers flags harmless '$e'"; exit 1; }
  done
  [[ -z "$(writers ' 0: user:alice allow write' alice)" ]] || { echo "  ✘ acl_writers flags the allowed account"; exit 1; }
  [[ -n "$(writers ' 0: user:alicia allow write' alice)" ]] || { echo "  ✘ acl_writers lets a similar name through"; exit 1; }
  # On macOS, a real ACL that only mode bits would miss.
  if [[ "$(uname -s)" == Darwin ]]; then
    f="$tmp/acl-file"; : > "$f"; chmod 644 "$f"
    # shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e); acl_writers skips the line with the name
    [[ -z "$(/bin/ls -lde "$f" | acl_writers)" ]] || { echo "  ✘ a file without ACL is flagged"; exit 1; }
    /bin/chmod +a "group:everyone allow write" "$f"
    # shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e); acl_writers skips the line with the name
    [[ -n "$(/bin/ls -lde "$f" | acl_writers)" ]] || { echo "  ✘ a real write ACL is missed"; exit 1; }
  fi
  exit 0
) || failures=$((failures + 1))

# The scripts that run with sudo refuse a checkout that another account can change (macOS's
# stat and ACLs), and take no setting from the environment.
for s in install-root-exporter uninstall; do (
  # shellcheck disable=SC2034  # read by the functions under test
  SUDO_UID="$(id -u)" SUDO_USER="$(id -un)"
  line="$(grep -E '^ *unset ' "$scripts/$s.sh")"
  BAROGRAPH_CLAUDE_DIR=/evil BAROGRAPH_NEW=/evil CLAUDE_CONFIG_DIR=/evil
  eval "$line"
  [[ -z "${BAROGRAPH_CLAUDE_DIR:-}${BAROGRAPH_NEW:-}${CLAUDE_CONFIG_DIR:-}" ]] || { echo "  ✘ $s.sh keeps a setting from sudo's environment"; exit 1; }
  [[ "$(uname -s)" == Darwin ]] || exit 0
  for f in acl_writers others_cannot_write folders_safe_up_to unsafe; do
    eval "$(awk -v name="$f()" 'index($0, name) == 1, /^}/' "$scripts/$s.sh")"
  done
  d="$tmp/checkout-$s"; mkdir -p "$d/scripts"; : > "$d/scripts/common.sh"; chmod 755 "$d" "$d/scripts"; chmod 644 "$d/scripts/common.sh"
  safe() { folders_safe_up_to "$d/scripts" "$tmp" >/dev/null && [[ -z "$(unsafe "$d/scripts")" ]]; }
  safe || { echo "  ✘ $s.sh refuses a private checkout"; exit 1; }
  chmod g+w "$d/scripts/common.sh"; ! safe || { echo "  ✘ $s.sh accepts a script its group can write"; exit 1; }
  chmod 644 "$d/scripts/common.sh"; chmod o+w "$d"; ! safe || { echo "  ✘ $s.sh accepts a checkout everybody can write"; exit 1; }
  chmod 755 "$d"; /bin/chmod +a "group:everyone allow write" "$d/scripts/common.sh"
  ! safe || { echo "  ✘ $s.sh accepts a script that an ACL opens"; exit 1; }
  exit 0
) || failures=$((failures + 1)); done

# Requests to this Mac's services never go through a proxy from the environment:
# it would receive the VictoriaMetrics password.
(
  # shellcheck source=../common.sh disable=SC1091
  source "$scripts/common.sh"
  curl() { printf '%s\n' "$@"; }   # record the arguments instead of connecting
  args="$(vm_curl -fsS http://127.0.0.1:1/x)"
  grep -qx -- '--noproxy' <<<"$args" && grep -qx -- '\*' <<<"$args" ||
    { echo "  ✘ vm_curl does not bypass proxies"; exit 1; }
  grep -qx -- '--netrc-file' <<<"$args" || { echo "  ✘ vm_curl does not read the password from a file"; exit 1; }
  exit 0
) || failures=$((failures + 1))

# The Swift scan's only judge: a finding is red, and so is a scan that saw nothing.
(
  f="$tmp/scan.sarif"
  export GITHUB_ACTIONS=true GITHUB_EVENT_NAME=pull_request
  scan() {   # <rules> <files> <results>
    printf '{"runs": [{"tool": {"driver": {}, "extensions": [{"rules": [%s]}]}, "artifacts": [%s], "results": [%s]}]}' "$@" > "$f"
    "$scripts/tests/sarif-check.sh" "$f"
  }
  found='{"ruleId": "swift/x", "message": {"text": "a\n::error::b"}, "locations": [{"physicalLocation": {"artifactLocation": {"uri": "a.swift"}, "region": {"startLine": 3}}}]}'
  scan '{}' '{}' '' >/dev/null || { echo "  ✘ a clean scan is red"; exit 1; }
  if out="$(scan '{}' '{}' "$found")"; then echo "  ✘ a finding is green"; exit 1; fi
  [[ "$out" == '"swift/x in a.swift:3: a\n::error::b"' ]] || { echo "  ✘ a finding is not one quoted line: $out"; exit 1; }
  for event in schedule push ''; do
    if out="$(GITHUB_EVENT_NAME="$event" scan '{}' '{}' "$found")"; then echo "  ✘ a finding on main is green"; exit 1; fi
    [[ "$out" == "findings: 1. "* && "$out" != *swift* ]] || { echo "  ✘ the public log of main shows a weakness: $out"; exit 1; }
  done
  if scan '{}' '{}' '{"ruleId": "swift/x", "message": {}}' >/dev/null; then echo "  ✘ a finding without a place is green"; exit 1; fi
  if scan '' '{}' '' >/dev/null; then echo "  ✘ a scan without rules is green"; exit 1; fi
  if scan '{}' '' '' >/dev/null; then echo "  ✘ a scan that read no code is green"; exit 1; fi
  for text in '{"runs": []}' '{}' 'x' ''; do
    printf '%s' "$text" > "$f"
    if "$scripts/tests/sarif-check.sh" "$f" >/dev/null 2>&1; then echo "  ✘ green for: '$text'"; exit 1; fi
  done
  if "$scripts/tests/sarif-check.sh" "$tmp/missing" 2>/dev/null; then echo "  ✘ a missing result is green"; exit 1; fi
  exit 0
) || failures=$((failures + 1))

if (( failures )); then echo "common.sh tests: $failures failure(s)"; exit 1; fi
echo "common.sh tests: all passed"
