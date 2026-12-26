#!/bin/bash
# Moves barograph-exporter from a per-user agent to a root launch daemon, which adds:
#   - CPU, memory, disk and energy metrics for every process (not just your own)
#   - powermetrics: CPU/GPU/ANE power, cluster frequencies, thermal pressure
#
# The binary is copied to a root-owned location so the root daemon never runs
# a file your user account (or anything running as you) could modify.
#
# Trust note: this script runs as root but lives in your checkout, and installs
# the exporter that your account built. Anything running as you before you type
# `sudo` could have changed them. Run it only from a checkout you trust, and
# compare the SHA-256 it prints with a release you verified (see SECURITY.md).
#
# Usage: sudo scripts/install-root-exporter.sh
# Runs as root: nothing it runs may be found through the caller's PATH, which
# any program running as you can change (sudo keeps it unless sudoers sets
# secure_path, which macOS does not by default). Hence the
# absolute interpreter above and this fixed list of root-owned folders.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
set -euo pipefail
umask 077
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0" >&2; exit 1; }
[[ -n "${SUDO_USER:-}" && "${SUDO_UID:-}" =~ ^[0-9]+$ ]] || { echo "Run via sudo from your normal account." >&2; exit 1; }

USER_HOME="$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory | awk '{print $2}')"
[[ "$USER_HOME" == /* && -d "$USER_HOME" ]] || { echo "Cannot find the home folder of $SUDO_USER." >&2; exit 1; }
HOME="$USER_HOME"
# Settings come from the user's own files; nothing from sudo's environment.
unset BAROGRAPH_VAR BAROGRAPH_LOGS BAROGRAPH_HOST BAROGRAPH_VM_PORT BAROGRAPH_GRAFANA_PORT BAROGRAPH_RETENTION \
      BAROGRAPH_INTERVAL BAROGRAPH_GRAFANA_MODE BAROGRAPH_GRAFANA_IDLE_MINUTES

# Refuse a checkout that another account could have changed (shared folders,
# group-writable clones or parent folders): root would run their code. Checked
# before root reads anything from it, on physical paths (symlinks resolved).
# A folder that another account can write lets it rename what is inside and
# put its own files in place, so every folder above counts, not just the files.
fail() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
# A copy of acl_writers in common.sh: these checks run before root reads common.sh.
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
# Every folder from <dir> up to <top> (exclusive), or up to / when <top> is empty.
folders_safe_up_to() {   # <dir> <top>
  local p="$1" why
  while [[ "$p" != "$2" ]]; do
    why="$(others_cannot_write "$p")" || { echo "$why"; return 1; }
    [[ "$p" != / ]] || { [[ -z "$2" ]] && return 0; echo "$1 is not inside $2"; return 1; }
    p="$(dirname "$p")"
  done
}
script_dir="$(cd -P "$(dirname "$0")" && pwd -P)" || fail "cannot find the scripts folder"
checkout="$(dirname "$script_dir")"
why="$(folders_safe_up_to "$script_dir" "")" ||
  fail "$why: another account could change the scripts root runs. Fix it (chmod go-w), or use a checkout in your home folder."
# Each file root sources or runs: yours or root's, and not writable by anyone else.
unsafe() {
  local hit f
  hit="$(find "$@" \( -perm -g+w -o -perm -o+w -o \( ! -user "$SUDO_UID" ! -user 0 \) \) -print -quit 2>/dev/null)" || hit="$1"
  [[ -z "$hit" ]] || { echo "$hit"; return; }
  while IFS= read -r -d '' f; do   # find -perm does not see ACLs
    # shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e); acl_writers skips the line with the name
    [[ -z "$(/bin/ls -lde -- "$f" 2>/dev/null | acl_writers "$SUDO_USER")" ]] || { echo "$f (by an ACL)"; return; }
  done < <(find "$@" -print0 2>/dev/null)
}
writable="$(unsafe "$script_dir")"
[[ -z "$writable" ]] || fail "$writable is writable by (or belongs to) another account; fix permissions (chmod go-w) before installing as root."

# shellcheck source=common.sh
source "$script_dir/common.sh"
validate_settings

built_dir="$(cd -P "$checkout/exporter/.build/release" 2>/dev/null && pwd -P)" || built_dir=""
built="$built_dir/barograph-exporter"
[[ -n "$built_dir" && -f "$built" && ! -L "$built" && -x "$built" ]] || die "Build the exporter first: run scripts/install.sh as your normal user."
# The build output (e.g. exporter/.build/out/Products/Release) and every folder
# between it and the checkout, which was checked above.
why="$(folders_safe_up_to "$built_dir" "$checkout")" || die "$why: another account could swap the exporter root installs."
writable="$(unsafe "$built")"
[[ -z "$writable" ]] || die "$writable is writable by (or belongs to) another account; fix permissions (chmod go-w) before installing as root."

# Copy the VictoriaMetrics password by value, after checking it: a link or a
# swapped file can never make root copy (and send) the contents of another file.
secret_file_ok "$VM_PASSWORD_FILE" || die "No valid VictoriaMetrics password in $VM_PASSWORD_FILE: run scripts/install.sh first."
[[ "$(stat -f %u "$VM_PASSWORD_FILE")" == "$SUDO_UID" ]] || die "$VM_PASSWORD_FILE is not owned by $SUDO_USER."
password="$(<"$VM_PASSWORD_FILE")"
secret_value_ok "$password" || die "invalid VictoriaMetrics password file"

# Root must not run a file that a non-root account could swap: every folder
# above it must belong to root (on Intel Macs, Homebrew owns parts of /usr/local).
why="$(root_owned_chain "$ROOT_EXPORTER_BIN")" || die "$why: root would run a file another account can replace."
why="$(root_owned_chain "$ROOT_DATA_DIR")" || die "$why"
why="$(root_owned_chain "$(dirname "$ROOT_EXPORTER_PLIST")")" || die "$why: another account could replace the root exporter's launchd plist."
# A system folder barograph does not own, so refuse rather than change it: any ACL
# entry for another account there (even read, or one that new files inherit)
# would reach the plist root writes.
# shellcheck disable=SC2012  # only ls -e shows ACLs (/bin/ls: GNU ls has no -e)
others_acl="$(/bin/ls -lde "$(dirname "$ROOT_EXPORTER_PLIST")" 2>/dev/null | awk 'NR > 1 && / allow / && $2 != "user:root"')"
[[ -z "$others_acl" ]] || die "$(dirname "$ROOT_EXPORTER_PLIST") has an ACL entry for another account (${others_acl# }); remove it first."

say "Installing $ROOT_EXPORTER_BIN (root-owned)"
install -d -o root -g wheel -m 0755 "$(dirname "$ROOT_EXPORTER_BIN")"
install -d -o root -g wheel -m 0755 /Library/Logs/barograph   # readable: docs/use/root-exporter.md points users here
install -d -o root -g wheel -m 0700 "$ROOT_DATA_DIR"
# install -d keeps the ACL of a folder that already exists, and new files inherit
# from it: drop any before writing, so only the mode bits decide who gets in.
chmod -N "$(dirname "$ROOT_EXPORTER_BIN")" "$ROOT_DATA_DIR"
# New files (new inodes), never rewrites: an account that had the old file open
# keeps its access through that descriptor, whatever its permissions become.
rm -f "$ROOT_EXPORTER_BIN" "$ROOT_VM_PASSWORD_FILE" "$ROOT_EXPORTER_PLIST"
install -o root -g wheel -m 0755 "$built" "$ROOT_EXPORTER_BIN"
say "SHA-256 of the installed exporter: $(shasum -a 256 "$ROOT_EXPORTER_BIN" | awk '{print $1}')"
printf '%s\n' "$password" > "$ROOT_VM_PASSWORD_FILE"
chown root:wheel "$ROOT_VM_PASSWORD_FILE"
chmod 0600 "$ROOT_VM_PASSWORD_FILE"
# And none on the files themselves (an ACL could have come with the copy):
# only the mode bits checked above decide who can change what root runs.
chmod -N "$(dirname "$ROOT_EXPORTER_BIN")" "$ROOT_EXPORTER_BIN" "$ROOT_DATA_DIR" "$ROOT_VM_PASSWORD_FILE"

say "Writing $ROOT_EXPORTER_PLIST"
cat > "$ROOT_EXPORTER_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL_PREFIX.exporter</string>
  <key>ProgramArguments</key><array>
    <string>$(xml_escape "$ROOT_EXPORTER_BIN")</string>
    <string>--interval</string><string>$(xml_escape "$BAROGRAPH_INTERVAL")</string>
    <string>--push-url</string><string>http://127.0.0.1:$(xml_escape "$BAROGRAPH_VM_PORT")/api/v1/import/prometheus</string>
    <string>--push-password-file</string><string>$(xml_escape "$ROOT_VM_PASSWORD_FILE")</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>LowPriorityIO</key><true/>
  <key>StandardOutPath</key><string>/Library/Logs/barograph/exporter.log</string>
  <key>StandardErrorPath</key><string>/Library/Logs/barograph/exporter.log</string>
</dict></plist>
EOF
chown root:wheel "$ROOT_EXPORTER_PLIST"
chmod 0644 "$ROOT_EXPORTER_PLIST"
chmod -N "$ROOT_EXPORTER_PLIST"
plutil -lint -s "$ROOT_EXPORTER_PLIST"

say "Stopping the per-user exporter"
launchctl bootout "gui/$SUDO_UID/$LABEL_PREFIX.exporter" 2>/dev/null || true
rm -f "$AGENTS_DIR/$LABEL_PREFIX.exporter.plist"

say "Starting the root exporter"
launchctl bootout "system/$LABEL_PREFIX.exporter" 2>/dev/null || true
sleep 1
launchctl bootstrap system "$ROOT_EXPORTER_PLIST"

say "Done. Logs: /Library/Logs/barograph/exporter.log"
echo "To go back to the per-user exporter: sudo $BAROGRAPH_HOME/scripts/uninstall.sh --root-only && $BAROGRAPH_HOME/scripts/install.sh"
