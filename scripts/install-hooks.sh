#!/usr/bin/env bash
# Installs the pre-commit hook (.githooks/pre-commit) and the test programs it
# runs into .git/barograph-hooks, from a revision you trust, and points Git at it.
# Checking out a branch never changes that copy, so a branch from someone else
# cannot replace the tests the hook runs on your commits.
#
# Run main's copy of this installer, never the working tree's: a branch could
# change this file, and it would run before anything is checked.
#
# Usage:
#   git show main:scripts/install-hooks.sh | bash -s                from main (the reviewed branch)
#   git show main:scripts/install-hooks.sh | bash -s -- <rev>       from another commit you reviewed
#   git show main:scripts/install-hooks.sh | bash -s -- --staged    from the index, after you read the
#                                                    staged changes to the hook or its tests
# Run it again whenever the hook or its tests change on main.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
src="${1:-main}"
# A fresh clone may have main only as origin/main.
[[ -n "${1:-}" ]] || git rev-parse --verify --quiet main >/dev/null || src=origin/main
case "$src" in
  --staged) spec=":" what="the index (staged files)" ;;
  *) rev="$(git rev-parse --verify --quiet "$src^{commit}")" || { echo "no such commit: $src" >&2; exit 2; }
     spec="$rev:" what="$src ($(git rev-parse --short "$rev"))" ;;
esac

# The common git folder, shared by every worktree like core.hooksPath itself: a
# worktree's own folder disappears with it, and Git then runs no hook at all.
dest="$(git rev-parse --path-format=absolute --git-common-dir)/barograph-hooks"
new="$(mktemp -d "$dest.XXXXXX")"
trap 'rm -rf "$new"' EXIT
for f in .githooks/pre-commit scripts/tests/security-invariants.sh; do
  git show "$spec$f" > "$new/$(basename "$f")"
done
chmod 700 "$new" "$new"/*
rm -rf "$dest"
mv "$new" "$dest"
trap - EXIT
git config core.hooksPath "$dest"
echo "pre-commit hook installed from $what into $dest"
