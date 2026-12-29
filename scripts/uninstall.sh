#!/bin/bash
# Stops and removes the barograph launchd services.
#
#   scripts/uninstall.sh               remove the per-user services, keep recorded data
#   scripts/uninstall.sh --purge       also delete recorded metrics, Grafana state and logs
#   sudo scripts/uninstall.sh --root-only   remove only the root exporter daemon
#   sudo scripts/uninstall.sh --purge  remove everything, root exporter included, and delete the data
#
# --root-only cannot be combined with --purge.
#
# Homebrew packages (victoriametrics, telegraf, grafana) are left installed.
set -euo pipefail
# Under sudo this runs as root: see install-root-exporter.sh for why PATH is fixed.
if [[ $EUID -eq 0 ]]; then PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH; fi

purge=false root_only=false
for arg in "$@"; do
  case "$arg" in
    --purge) purge=true ;;
    --root-only) root_only=true ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
# --root-only stops after the root exporter, so --purge would be silently dropped.
# Checked before the EUID check so the pair is rejected with or without sudo.
if $purge && $root_only; then
  echo "--purge and --root-only cannot be combined: --root-only removes only the root exporter and deletes no data." >&2
  echo "To remove everything, root exporter included, and delete the recorded data: sudo $0 --purge" >&2
  exit 2
fi

# The checks of install-root-exporter.sh, copied: they run before root reads another file of
# the checkout. security-invariants.sh compares the copies.
fail() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
acl_writers() {   # [ok-user]
  awk -v ok="${1:-}" '
    NR == 1 || !/ allow / { next }
    { who = $2; if (who == "user:root" || (ok != "" && who == "user:" ok)) next
      rights = $0; sub(/.* allow /, "", rights); gsub(/[[:space:]]/, "", rights)
      n = split(rights, r, ",")
      for (i = 1; i <= n; i++)
        if (r[i] ~ /^(write|append|delete|add_file|add_subdirectory|delete_child|writeattr|writeextattr|writesecurity|chown)$/) { print; next } }'
}
others_cannot_write() {   # <path>: owned by you or root, and writable by no one else (mode bits or ACL)
  local owner perm acl
  read -r owner perm < <(stat -f '%u %Lp' "$1") || { echo "cannot check $1"; return 1; }
  [[ "$owner" == "$SUDO_UID" || "$owner" == 0 ]] || { echo "$1 belongs to another account (uid $owner)"; return 1; }
  (( (8#$perm & 8#022) == 0 )) || { echo "$1 is writable by group or others ($perm)"; return 1; }
  # shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e); acl_writers skips the line with the name
  acl="$(/bin/ls -lde -- "$1" 2>/dev/null | acl_writers "$SUDO_USER" | head -n 1)"
  [[ -z "$acl" ]] || { echo "$1 has an ACL that lets another account change it (${acl# })"; return 1; }
}
folders_safe_up_to() {   # <dir> <top>
  local p="$1" why
  while [[ "$p" != "$2" ]]; do
    why="$(others_cannot_write "$p")" || { echo "$why"; return 1; }
    [[ "$p" != / ]] || { [[ -z "$2" ]] && return 0; echo "$1 is not inside $2"; return 1; }
    p="$(dirname "$p")"
  done
}
unsafe() {
  local hit f
  hit="$(find "$@" \( -perm -g+w -o -perm -o+w -o \( ! -user "$SUDO_UID" ! -user 0 \) \) -print -quit 2>/dev/null)" || hit="$1"
  [[ -z "$hit" ]] || { echo "$hit"; return; }
  while IFS= read -r -d '' f; do   # find -perm does not see ACLs
    # shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e); acl_writers skips the line with the name
    [[ -z "$(/bin/ls -lde -- "$f" 2>/dev/null | acl_writers "$SUDO_USER")" ]] || { echo "$f (by an ACL)"; return; }
  done < <(find "$@" -print0 2>/dev/null)
}

script_dir="$(dirname "$0")"
if [[ $EUID -eq 0 ]]; then
  [[ -n "${SUDO_USER:-}" && "${SUDO_UID:-}" =~ ^[0-9]+$ ]] || { echo "Run via sudo from your normal account." >&2; exit 1; }
  HOME="$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory | awk '{print $2}')"
  [[ "$HOME" == /* && -d "$HOME" ]] || { echo "Cannot find the home folder of $SUDO_USER." >&2; exit 1; }
  # As root, never take paths to delete, or any other setting, from the environment.
  unset "${!BAROGRAPH_@}" CLAUDE_CONFIG_DIR
  # Refuse a checkout that another account could have changed: root would run its code.
  script_dir="$(cd -P "$script_dir" && pwd -P)" || fail "cannot find the scripts folder"
  why="$(folders_safe_up_to "$script_dir" "")" ||
    fail "$why: another account could change the scripts root runs. Fix it (chmod go-w), then run this again."
  writable="$(unsafe "$script_dir")"
  [[ -z "$writable" ]] || fail "$writable is writable by (or belongs to) another account; fix permissions (chmod go-w), then run this again."
fi
# shellcheck source=common.sh
source "$script_dir/common.sh"

remove_root_exporter() {
  if [[ -f "$ROOT_EXPORTER_PLIST" ]]; then
    say "Removing the root exporter daemon"
    launchctl bootout "system/$LABEL_PREFIX.exporter" 2>/dev/null || true
    rm -f "$ROOT_EXPORTER_PLIST" "$ROOT_EXPORTER_BIN" "$ROOT_VM_PASSWORD_FILE"
    rmdir "$(dirname "$ROOT_EXPORTER_BIN")" "$ROOT_DATA_DIR" 2>/dev/null || true
    rm -rf /Library/Logs/barograph
  fi
}

if $root_only; then
  [[ $EUID -eq 0 ]] || die "--root-only needs sudo."
  remove_root_exporter
  exit 0
fi

if [[ -f "$ROOT_EXPORTER_PLIST" ]]; then
  if [[ $EUID -eq 0 ]]; then
    remove_root_exporter
  else
    warn "The root exporter is installed. Remove it with: sudo $0 --root-only"
  fi
fi

uid="${SUDO_UID:-$(id -u)}"
say "Stopping per-user services"
for s in "${USER_SERVICES[@]}"; do
  launchctl bootout "gui/$uid/$LABEL_PREFIX.$s" 2>/dev/null || true
  rm -f "$AGENTS_DIR/$LABEL_PREFIX.$s.plist"
done
# bootout returns before the processes exit; wait so data files are closed.
for s in "${USER_SERVICES[@]}"; do
  for _ in $(seq 1 20); do
    launchctl print "gui/$uid/$LABEL_PREFIX.$s" >/dev/null 2>&1 || break
    sleep 0.5
  done
  if launchctl print "gui/$uid/$LABEL_PREFIX.$s" >/dev/null 2>&1; then warn "$s is still shutting down"; fi
done

# Claude Code would keep sending its usage to a port nobody listens on: take
# barograph's keys out of its settings, as you (never as root).
as_user=(); [[ $EUID -eq 0 ]] && as_user=(sudo -u "$SUDO_USER")
if [[ -f "$BAROGRAPH_CLAUDE_DIR/settings.json" ]]; then
  ${as_user[@]+"${as_user[@]}"} python3 -I "$BAROGRAPH_HOME/scripts/claude_settings.py" disable --claude-dir "$BAROGRAPH_CLAUDE_DIR" ||
    warn "could not take barograph's keys out of $BAROGRAPH_CLAUDE_DIR/settings.json; remove its OTEL_ and CLAUDE_CODE_ENABLE_TELEMETRY keys yourself"
fi
${as_user[@]+"${as_user[@]}"} env BAROGRAPH_CLAUDE_DIR="$BAROGRAPH_CLAUDE_DIR" "$BAROGRAPH_HOME/scripts/skills.sh" remove ||
  warn "could not remove barograph's skill links from $BAROGRAPH_CLAUDE_DIR/skills"
# Claude Code usage is opt-in: a later install must not turn it back on (install.sh
# starts barograph-usage when this marker names a source), as `barograph claude
# disable` does.
${as_user[@]+"${as_user[@]}"} rm -f -- "$USAGE_SOURCE_FILE" "$USAGE_DIR/reader-state.json"

# The widgets' snapshot is a copy of the history: it goes, also when the data stays.
if [[ $EUID -eq 0 ]]; then
  sudo -u "$SUDO_USER" env HOME="$HOME" BAROGRAPH_VAR="$BAROGRAPH_VAR" /bin/bash -c 'source "$1"; remove_widgets; rm -rf -- "$MENUBAR_APP"' - "$BAROGRAPH_HOME/scripts/common.sh" ||
    warn "could not remove the desktop widgets"
else
  remove_widgets
  rm -rf -- "$MENUBAR_APP"
fi

if link="$(command_link)" && [[ -L "$link" && "$(readlink "$link")" == */scripts/barograph ]]; then
  rm -f "$link"
fi

# --purge deletes only what safe_to_purge (common.sh) allows, and always as you:
# under sudo, a folder path that your account controls never gets root's rights.
purge_dir() {
  if [[ $EUID -eq 0 ]]; then sudo -u "$SUDO_USER" rm -rf -- "$1"; else rm -rf -- "$1"; fi
}

if $purge; then
  say "Deleting recorded data and logs"
  for d in "$BAROGRAPH_VAR" "$BAROGRAPH_LOGS"; do
    [[ -e "$d" || -L "$d" ]] || continue
    if target="$(safe_to_purge "$d")"; then purge_dir "$target"; else warn "not deleting '$d': $target. Remove it yourself if it is only barograph data."; fi
  done
  purge_dir "$BAROGRAPH_PATHS_FILE"
  rmdir "$(dirname "$BAROGRAPH_PATHS_FILE")" 2>/dev/null || true
else
  say "Recorded data kept in: $BAROGRAPH_VAR (use --purge to delete)"
fi
