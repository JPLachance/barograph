#!/usr/bin/env bash
# Links barograph's agent skills into Claude Code's skills folder, so that anyone
# who turned on `barograph claude` can just ask Claude to optimize its setup.
#
#   scripts/skills.sh add      link each skill, unless something else has its name
#   scripts/skills.sh remove [name]   remove the links (or one) that point to this copy of barograph
#
# Only ever creates and removes links: a folder or a link of yours is left alone.
# Run as you, never as root (uninstall.sh drops to your user first).
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
[[ $EUID -ne 0 ]] || die "Run this as your normal user, not with sudo."

folder="$BAROGRAPH_CLAUDE_DIR/skills"
# A link to this copy of barograph, also when it was made through another path to the same
# folder: under sudo, uninstall.sh runs this file through the checkout's real path.
ours() { [[ -L "$1" ]] && { [[ "$(readlink "$1")" == "$2" ]] || [[ "$1" -ef "$2" ]]; }; }
for name in barograph-health barograph-optimize; do
  source_dir="$BAROGRAPH_HOME/skills/$name"
  link="$folder/$name"
  [[ -z "${2:-}" || "$2" == "$name" ]] || continue
  case "${1:-}" in
    add)
      if ours "$link" "$source_dir"; then continue; fi
      if [[ -L "$link" || -e "$link" ]]; then
        warn "$link already exists, so barograph's skill of that name was not linked"
        continue
      fi
      mkdir -p "$folder"
      ln -s "$source_dir" "$link"
      echo "    Skill: $link" ;;
    remove)
      if ours "$link" "$source_dir"; then rm -f -- "$link"; fi ;;
    *) die "usage: scripts/skills.sh add|remove [name]" ;;
  esac
done
