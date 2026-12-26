#!/usr/bin/env bash
# Builds and tests the Swift code that does not need macOS (BarographCore, MetricItems
# and barograph-usage) in Swift's official Linux container. CI runs it, and it needs no
# Mac. The exporter and the menu bar view are still built and tested on macOS only.
# Needs Docker. Your files are read-only to it, and the tests get no network.
#
# Usage: scripts/tests/linux-swift.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
image=swift@sha256:0c3cb5ee1d26d362bed002529027e9eda5389bd67319a2bb0734ede78be6e122   # 6.2-noble
docker info >/dev/null 2>&1 || { echo "Docker is not running" >&2; exit 1; }
docker run --rm --network none --volume "$PWD:/repo:ro" "$image" bash -euc '
  mkdir /tmp/repo && cd /repo && tar cf - --exclude .build --exclude .git . | tar xf - -C /tmp/repo
  cd /tmp/repo/exporter
  swift build -Xswiftc -warnings-as-errors
  swift test'
