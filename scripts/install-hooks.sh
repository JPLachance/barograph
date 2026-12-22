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
#   git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s                from main (the reviewed branch)
#   git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s -- <rev>       from another commit you reviewed
#   git show-ref --verify -q refs/heads/main && git show refs/heads/main:scripts/install-hooks.sh | bash -s -- --staged    from the index, after you read the
#                                                    staged changes to the hook or its tests
# Run it again whenever the hook or its tests change on main.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# Full ref names only: Git reads a bare "main" as a tag first, and fetching someone
# else's remote can bring in a tag of that name. show-ref --verify takes the exact ref.
# Anything Git would have to guess at (main~1, a short SHA, which a tag can also be
# named) is refused; a full SHA is never read as a name.
branch="${1:-main}" src="${1:-}"
if git show-ref --verify --quiet "refs/heads/$branch"; then src="refs/heads/$branch"
elif [[ -n "$src" ]] && git show-ref --verify --quiet "refs/remotes/$src"; then src="refs/remotes/$src"
elif [[ -z "$src" ]]; then   # a clone may have main only as origin/main
  git show-ref --verify --quiet refs/remotes/origin/main || { echo "no main branch here, local or from origin" >&2; exit 2; }
  src=refs/remotes/origin/main
elif [[ "$src" != --staged && ! "$src" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
  if [[ "$src" != refs/* ]] || ! git show-ref --verify --quiet "$src"; then
    echo "give a branch, a full refs/... name or a full commit SHA (git rev-parse), not: $src" >&2; exit 2
  fi
fi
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
