#!/usr/bin/env bash
# Builds the app bundle with the desktop widgets in a temporary folder, and checks what
# macOS would enforce. It does not start or register anything. Needs a Mac and:
#   (cd exporter && swift build -c release)
#
# Usage: scripts/tests/widget-app-test.sh
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
tmp="$(mktemp -d)" || exit 2
trap 'rm -rf "$tmp"' EXIT
work="$(cd -P "$tmp" && pwd -P)" || exit 2   # the sandbox needs the path without links
failures=0
ok() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then echo "  ✔ $d"; else echo "  ✘ $d"; failures=$((failures + 1)); fi; }
no() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then echo "  ✘ $d"; failures=$((failures + 1)); else echo "  ✔ $d"; fi; }

# A folder name that would break a plist, or a pattern, if it were not escaped.
var="$work/data & <more>"; mkdir -p "$var" "$work/home"
app="$work/barograph.app" appex="$work/barograph.app/Contents/PlugIns/barograph-widget.appex"
build() { env HOME="$work/home" BAROGRAPH_VAR="$var" BAROGRAPH_MENUBAR=on BAROGRAPH_WIDGETS="$1" scripts/build-app.sh "$app"; }

build on || { echo "build-app.sh failed"; exit 1; }
ok "the bundle is signed, the widgets too" codesign --verify --deep --strict "$app"
codesign -d --entitlements - --xml "$appex" > "$work/entitlements" 2>/dev/null
granted="$(python3 -I -c 'import json, plistlib, sys; print(json.dumps(plistlib.load(open(sys.argv[1], "rb")), sort_keys=True))' "$work/entitlements")"
expected="$(python3 -I -c 'import json, sys; print(json.dumps({"com.apple.security.app-sandbox": True, "com.apple.security.temporary-exception.files.absolute-path.read-only": [sys.argv[1]]}, sort_keys=True))' "$var/widgets/")"
ok "the widgets get the sandbox and one folder, nothing else" test "$granted" = "$expected"
ok "the widgets know where the snapshot is" test "$(plutil -extract BarographSnapshot raw "$appex/Contents/Info.plist")" = "$var/widgets/snapshot.json"
ok "only you can open the snapshot's folder" test "$(stat -f %Lp "$var/widgets")" = 700
ok "the intent's description is in the bundle" test -s "$appex/Contents/Resources/Metadata.appintents/extract.actionsdata"
# shellcheck disable=SC2016   # sh expands it
ok "macOS starts the widgets at the entry point of an extension" sh -c 'nm -u "$1" | grep -q _NSExtensionMain' - "$appex/Contents/MacOS/barograph-widget"

# What you pick in "Edit Widget" must reach the widget: macOS drops it without an error if the
# type of a setting needs a Team ID. The check uses names that are private to Apple.
settings() {
  local release=exporter/.build/release probe="$work/probe.app"   # macOS wants a bundle with an identifier
  mkdir -p "$probe/Contents/MacOS"
  plutil -create xml1 "$probe/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string dev.barograph.widget-settings "$probe/Contents/Info.plist"
  plutil -insert CFBundleExecutable -string probe "$probe/Contents/Info.plist"
  plutil -insert BarographSnapshot -string "$work/snapshot.json" "$probe/Contents/Info.plist"
  python3 -I -c 'import json, sys, time
entry = lambda name: {"name": name, "unit": "percent", "dashboard": "overview", "trends": {}, "averages": {}}
json.dump({"version": 1, "written": time.time(), "trended": time.time(), "entries": [entry(n) for n in ("CPU", "Pressure", "Claude")]}, open(sys.argv[1], "w"))' "$work/snapshot.json"
  xcrun swiftc -swift-version 5 -suppress-warnings -target "$(uname -m)-apple-macos14" -module-cache-path "$work/modules" \
    scripts/tests/widget-settings.swift "$release"/{MetricWidgets,MetricItems,BarographCore}.o -o "$probe/Contents/MacOS/probe" &&
    codesign --force --sign - "$probe" &&
    "$probe/Contents/MacOS/probe" "$appex/Contents/Resources/Metadata.appintents/extract.actionsdata" | tee "$work/settings" &&
    grep -qx 'metric: CPU, Pressure, Claude; a new widget has CPU' "$work/settings"
}
if (( $(sw_vers -productVersion | cut -d. -f1) == 27 )); then
  settings >"$work/log" 2>&1; result=$?
  cat "$work/log"
  ok "each choice in Edit Widget reaches the widget" test "$result" = 0
else echo "  - skipped: the check of Edit Widget knows macOS 27 only"; fi

build off
ok "without widgets, the app is signed" codesign --verify --deep --strict "$app"
no "without widgets, the app has none" test -e "$app/Contents/PlugIns"
no "a folder that is not an app is refused" env HOME="$work/home" BAROGRAPH_VAR="$var" scripts/build-app.sh "$work/home"
ok "and it is still there" test -d "$work/home"

if (( failures )); then echo "widget-app-test: $failures failed"; exit 1; fi
echo "widget-app-test: all passed"
