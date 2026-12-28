#!/usr/bin/env bash
# Runs python-compat.sh on Linux with Python 3.9, the version in macOS.
# Needs Docker. Your files are read-only to it, and the tests get no network.
#
# Usage: scripts/tests/python-3.9.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
image=python@sha256:da5aee29682d12a6649f51c8d6f15b87deb3e6c524b923c41d0cb3304d07c913   # 3.9.25
docker run --rm --network none --volume "$PWD:/repo:ro" "$image" bash -euc '
  mkdir /tmp/repo && cd /repo && tar cf - --exclude .build --exclude ./.git . | tar xf - -C /tmp/repo --no-same-owner
  chown -R 1000:1000 /tmp/repo && cd /tmp/repo   # some tests need a user other than root
  # The copy is a repository of its own: the .git of a git worktree only points to a folder that is not here.
  HOME=/tmp exec setpriv --reuid 1000 --regid 1000 --clear-groups bash -euc "
    git init --quiet && git add --all && exec scripts/tests/python-compat.sh python3"'
