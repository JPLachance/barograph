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

if [[ $EUID -eq 0 ]]; then
  [[ -n "${SUDO_USER:-}" ]] || { echo "Run via sudo from your normal account." >&2; exit 1; }
  HOME="$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory | awk '{print $2}')"
  [[ "$HOME" == /* && -d "$HOME" ]] || { echo "Cannot find the home folder of $SUDO_USER." >&2; exit 1; }
  # As root, never take paths to delete from the environment.
  unset BAROGRAPH_VAR BAROGRAPH_LOGS
fi
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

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
