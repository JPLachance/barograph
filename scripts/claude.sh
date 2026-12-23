#!/usr/bin/env bash
# `barograph claude`: records where Claude Code's tokens and money go.
#
#   barograph claude enable             receive Claude Code's OpenTelemetry export on 127.0.0.1;
#                                       where another setup already collects it (a company
#                                       collector, your shell), read Claude Code's session files
#   barograph claude enable --sessions  read the session files and change no Claude Code setting
#   barograph claude import             write past sessions at the times they happened (enable does it once)
#   barograph claude disable            stop, and take barograph's keys out of Claude Code's settings
#   barograph claude status             which source is on, and when data last arrived
#   barograph claude tune [--days N] [--json]
#                                       read-only: what to switch off per project, and its worth
#   barograph claude tune apply [--project LABEL]... [--everywhere] [--yes]
#                                       write that advice (shows it first; --yes writes it)
#   barograph claude tune revert (ID | --all) [--yes]
#                                       undo a change apply made
#   barograph claude tune pin|unpin ITEM
#                                       always keep an item, or stop keeping it
#   barograph claude tune experiment start --project LABEL (effortLevel|model)=VALUE [--yes]
#                                       switch a setting at each session's end, and compare
#   barograph claude tune experiment stop ID [--keep a|b] [--yes]
#                                       end it; unset the setting, or keep one arm's value
#   barograph claude tune trim [--skill NAME --yes]
#                                       a shorter skill description, checked by replaying prompts
#   barograph claude statusline         the statusLine setting that shows context, cache time left
#                                       and a cold turn's re-write (prints it; you add it)
#
# One source per Mac. barograph never takes the export away from another setup:
# Claude Code sends it to a single destination (see claude_settings.py).
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

AGENT="$LABEL_PREFIX.usage"
AGENT_PLIST="$AGENTS_DIR/$AGENT.plist"
DOMAIN="gui/$(id -u)"

settings() {   # <command> [args...]
  python3 -I "$BAROGRAPH_HOME/scripts/claude_settings.py" "$@" --claude-dir "$BAROGRAPH_CLAUDE_DIR"
}

indent() { local line; while IFS= read -r line; do printf '      %s\n' "$line"; done; }

write_source() {   # otlp | sessions
  (umask 077; mkdir -p "$USAGE_DIR")
  chmod 700 "$USAGE_DIR"
  rm -f "$USAGE_SOURCE_FILE"
  (umask 077; printf '%s\n' "$1" > "$USAGE_SOURCE_FILE")
}

# Past sessions, at the times they happened, once per Mac (barograph-usage --import):
# it marks the import done in $USAGE_DIR/import.json, which disable and uninstall
# keep, as VictoriaMetrics keeps what it wrote: a second import would count it twice.
# An import that stopped half-way notes how far it got in import-pending.json (also
# kept), and the next try sends only the rest.
# The VictoriaMetrics password and cache-reset key travel as files only.
import_history() {
  local out rc=0
  out="$("$BAROGRAPH_VAR/bin/barograph-usage" --import --state-dir "$USAGE_DIR" --claude-dir "$BAROGRAPH_CLAUDE_DIR" \
           --push-url "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/import/prometheus" \
           --push-password-file "$VM_PASSWORD_FILE" --cache-key-file "$VM_CACHE_KEY_FILE" \
           2>>"$BAROGRAPH_LOGS/usage.log")" || rc=$?
  [[ -n "$out" ]] && echo "    $out"
  return "$rc"
}

# An install from before the cache-reset key has neither the key nor a barograph-usage that takes it.
import_ready() { secret_file_ok "$VM_CACHE_KEY_FILE" || die "barograph was updated since it was installed: run barograph install first"; }

# Exit status 75: another import is running with the agent stopped, and starts it when it ends.
import_busy() { (( $1 != 75 )) || die "another import of past sessions is running; it starts the agent again when it ends"; }

import_cmd() {
  [[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."
  [[ -x "$BAROGRAPH_VAR/bin/barograph-usage" ]] || die "this needs barograph-usage: run barograph install first"
  # The import hands its state to the live reader: with none running, a later enable
  # would count everything since then at once. enable imports by itself.
  [[ -f "$USAGE_SOURCE_FILE" && ! -L "$USAGE_SOURCE_FILE" ]] || die "Claude Code usage is off: barograph claude enable turns it on and imports past sessions"
  import_ready
  (umask 077; mkdir -p "$USAGE_DIR")
  # The live reader must not start from scratch while the import writes its state.
  stop_agent || die "the Claude Code agent did not stop, so nothing was imported; try again in a moment"
  local rc=0
  import_history || rc=$?
  import_busy "$rc"
  restart_agent || warn "could not start the Claude Code agent; see $BAROGRAPH_LOGS/usage.log"
  (( rc == 0 )) || die "could not import past sessions; see $BAROGRAPH_LOGS/usage.log"
}

# bootout returns before the agent has stopped: wait until it is gone (at most
# 10 s), so it cannot save its state or push while an import hands over to it.
stop_agent() {
  launchctl bootout "$DOMAIN/$AGENT" 2>/dev/null || true
  for _ in $(seq 1 50); do
    if ! launchctl print "$DOMAIN/$AGENT" >/dev/null 2>&1 \
       && ! pgrep -u "$(id -u)" -x barograph-usage >/dev/null 2>&1; then   # by name: a path would be a regex
      return 0
    fi
    sleep 0.2
  done
  return 1
}

restart_agent() {
  launchctl bootout "$DOMAIN/$AGENT" 2>/dev/null || true
  # bootout is asynchronous; retry briefly while the old instance goes away.
  for _ in 1 2 3 4 5; do
    launchctl bootstrap "$DOMAIN" "$AGENT_PLIST" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

enable() {
  local mode=auto found rc=0
  case "${1:-}" in
    "") ;;
    --sessions) mode=sessions ;;
    *) die "usage: barograph claude enable [--sessions]" ;;
  esac
  [[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."
  [[ -x "$BAROGRAPH_VAR/bin/barograph-usage" && -f "$AGENT_PLIST" ]] ||
    die "this needs the Claude Code agent: run barograph install first"
  import_ready
  [[ -d "$BAROGRAPH_CLAUDE_DIR" ]] ||
    die "Claude Code's folder $BAROGRAPH_CLAUDE_DIR does not exist: run Claude Code once, or set BAROGRAPH_CLAUDE_DIR and run barograph install"

  if [[ "$mode" == auto ]]; then
    found="$(settings detect --port "$BAROGRAPH_OTLP_PORT")" || rc=$?
    case "$rc" in
      0) mode=otlp ;;
      3) mode=sessions
         say "Another setup already configures Claude Code's telemetry:"
         indent <<<"$found"
         echo "    barograph leaves it alone and reads Claude Code's session files instead." ;;
      *) die "could not check Claude Code's settings (see above); to change no setting, run: barograph claude enable --sessions" ;;
    esac
  fi

  if [[ "$mode" == otlp ]]; then
    rc=0
    secret_file_ok "$OTLP_TOKEN_FILE" || die "Claude Code's token is missing: run barograph install first"
    found="$(settings enable --port "$BAROGRAPH_OTLP_PORT" < "$OTLP_TOKEN_FILE")" || rc=$?
    if (( rc == 3 )); then   # something appeared since detect: never take its export
      indent <<<"$found"
      die "another setup configures Claude Code's telemetry; run barograph claude enable again"
    fi
    (( rc == 0 )) || die "could not update Claude Code's settings; to change no setting, run: barograph claude enable --sessions"
    write_source otlp
  else
    # Never leave barograph's endpoint or token in Claude Code's settings while
    # another setup collects the export.
    settings disable || die "could not take barograph's keys out of Claude Code's settings"
    write_source sessions
  fi
  # Stopped while past sessions are imported: the import hands over to it where it ended.
  if stop_agent; then
    local rc=0
    import_history || rc=$?
    import_busy "$rc"
    (( rc == 0 )) || warn "could not import past sessions (see $BAROGRAPH_LOGS/usage.log); try again with: barograph claude import"
  else
    # Starting it again now could run two readers at once.
    die "the Claude Code agent did not stop, so nothing changed in how it runs; run barograph claude enable again in a moment"
  fi
  restart_agent || die "could not start the Claude Code agent; see $BAROGRAPH_LOGS/usage.log"

  if [[ "$mode" == otlp ]]; then
    say "Claude Code now sends its usage to barograph on 127.0.0.1:$BAROGRAPH_OTLP_PORT"
    echo "    Settings: $BAROGRAPH_CLAUDE_DIR/settings.json (six keys; barograph claude disable removes them)"
    echo "    Claude Code sessions that are already open keep their old settings: restart them."
  else
    say "barograph now reads Claude Code's session files in $BAROGRAPH_CLAUDE_DIR/projects"
    echo "    No Claude Code setting changed."
  fi
  echo "    Dashboard: $BAROGRAPH_URL/d/barograph-claude"
  "$BAROGRAPH_HOME/scripts/skills.sh" add || true
  if [[ "$(readlink "$BAROGRAPH_CLAUDE_DIR/skills/barograph-optimize")" == "$BAROGRAPH_HOME/skills/barograph-optimize" ]]; then
    echo "    In a new Claude Code session, ask: optimize my Claude Code setup"
  else
    warn "the barograph-optimize skill is not linked in $BAROGRAPH_CLAUDE_DIR/skills"
  fi
}

disable() {
  [[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."
  launchctl bootout "$DOMAIN/$AGENT" 2>/dev/null || true
  settings disable || warn "could not take barograph's keys out of $BAROGRAPH_CLAUDE_DIR/settings.json; remove the OTEL_ and CLAUDE_CODE_ENABLE_TELEMETRY keys yourself"
  # A later enable starts again from the end of each session file. import.json stays:
  # what the import wrote stays in VictoriaMetrics, and must not be imported twice.
  rm -f "$USAGE_SOURCE_FILE" "$USAGE_DIR/reader-state.json"
  # barograph-health stays: it also answers questions about the Mac, and you may have linked it yourself.
  "$BAROGRAPH_HOME/scripts/skills.sh" remove barograph-optimize || warn "could not remove the barograph-optimize link from $BAROGRAPH_CLAUDE_DIR/skills"
  say "Stopped recording Claude Code usage"
  echo "    What was recorded stays until retention ($BAROGRAPH_RETENTION) removes it."
}

status() {
  local source="off" state rc=0 age out
  [[ -f "$USAGE_SOURCE_FILE" && ! -L "$USAGE_SOURCE_FILE" ]] && source="$(head -n 1 "$USAGE_SOURCE_FILE")"
  case "$source" in
    otlp)     echo "Source:   Claude Code's OpenTelemetry export, received on 127.0.0.1:$BAROGRAPH_OTLP_PORT" ;;
    sessions) echo "Source:   Claude Code's session files in $BAROGRAPH_CLAUDE_DIR/projects" ;;
    *)        echo "Source:   none (turn it on with: barograph claude enable)" ;;
  esac
  state="$(launchctl print "$DOMAIN/$AGENT" 2>/dev/null | awk -F' = ' '/^\tstate = /{print $2; exit}')" || state=""
  echo "Agent:    ${state:-not running}"
  echo "Settings:"
  out="$(settings status --port "$BAROGRAPH_OTLP_PORT" 2>&1)" || rc=$?
  indent <<<"$out"
  case "$source:$rc" in
    otlp:4) warn "Claude Code sends to another port: run barograph claude enable" ;;
    otlp:5) warn "barograph's keys are gone from Claude Code's settings: run barograph claude enable" ;;
    *:6)    warn "another setup now configures Claude Code's telemetry: run barograph claude enable (it switches to session files)" ;;
  esac
  age="$(vm_curl -fsS --max-time 5 "http://127.0.0.1:$BAROGRAPH_VM_PORT/api/v1/query" \
           --data-urlencode 'query=time() - max(timestamp(barograph_claude_collector_info))' 2>/dev/null |
         python3 -I -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(round(float(r[0]["value"][1])) if r else "")' 2>/dev/null)" || age=""
  if [[ -n "$age" ]]; then echo "Data:     the agent last reported ${age}s ago"; else echo "Data:     nothing recorded yet"; fi
}

# Read-only: reads the session files and settings, prints a report, changes nothing.
tune() {
  [[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."
  case "${1:-}" in
    apply|revert|pin|unpin|experiment)   # the only part of tune that writes (claude_tune_apply.py)
      BAROGRAPH_CLAUDE_DIR="$BAROGRAPH_CLAUDE_DIR" BAROGRAPH_VAR="$BAROGRAPH_VAR" \
        python3 -I "$BAROGRAPH_HOME/scripts/claude_tune_apply.py" "$@" ;;
    trim)   # the only part of tune that spends tokens (claude -p), with --yes only
      shift
      BAROGRAPH_CLAUDE_DIR="$BAROGRAPH_CLAUDE_DIR" BAROGRAPH_VAR="$BAROGRAPH_VAR" \
        python3 -I "$BAROGRAPH_HOME/scripts/claude_tune_trim.py" "$@" ;;
    *) BAROGRAPH_CLAUDE_DIR="$BAROGRAPH_CLAUDE_DIR" BAROGRAPH_VAR="$BAROGRAPH_VAR" \
         python3 -I "$BAROGRAPH_HOME/skills/barograph-health/scripts/claude_tune.py" "$@" ;;
  esac
}

cmd="${1:-status}"
[[ $# -gt 0 ]] && shift
case "$cmd" in
  enable)  enable "$@" ;;
  import)  import_cmd ;;
  disable) disable ;;
  status)  status ;;
  tune)    tune "$@" ;;
  statusline)   # prints the setting to add; Claude Code runs the script itself
    [[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."
    python3 -I "$BAROGRAPH_HOME/scripts/claude_statusline.py" --print-setting ;;
  -h|--help|help) sed -n '2,26s/^# \{0,1\}//p' "$0" ;;
  *) die "unknown command '$cmd' (try: barograph claude help)" ;;
esac
