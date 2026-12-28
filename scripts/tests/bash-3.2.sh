#!/usr/bin/env bash
# Runs a command on Linux with Bash 3.2, the version in macOS, as its `bash`. The other tools are Linux's own:
# only a Mac shows a problem with macOS's stat, sed or ls.
# Needs Docker, which only provides the program: the command runs on this machine.
#
# Usage: scripts/tests/bash-3.2.sh COMMAND [ARGUMENT...]
set -euo pipefail
(( $# )) || { sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2; }
image=bash@sha256:cf0cad9724a4ef6abc3a94e83bb3b7622770ed3063f4a4827339c0ab62d2b643   # 3.2.57

tmp="$(mktemp -d)"
container=""
cleanup() { rm -rf "$tmp"; [[ -z "$container" ]] || docker rm "$container" >/dev/null; }
trap cleanup EXIT
container="$(docker create "$image")"
mkdir "$tmp/lib" "$tmp/bin"
for file in /usr/local/bin/bash /lib/ld-musl-x86_64.so.1 /usr/lib/libncursesw.so.6; do
  docker cp --quiet --follow-link "$container:$file" "$tmp/lib/"
done
# The image has another C library than this machine, so its loader starts it.
printf '#!/bin/sh\nexec "%s/ld-musl-x86_64.so.1" --library-path "%s" --argv0 bash "%s/bash" "$@"\n' "$tmp/lib" "$tmp/lib" "$tmp/lib" > "$tmp/bin/bash"
chmod 755 "$tmp/bin/bash"
export PATH="$tmp/bin:$PATH"
# shellcheck disable=SC2016  # the other Bash reads its version
version="$(bash -c 'echo "$BASH_VERSION"')"
[[ "$version" == 3.2.* ]] || { echo "this is Bash $version, not 3.2" >&2; exit 1; }
"$@"
