#!/usr/bin/env bash
# Puts the menu bar view, and the desktop widgets if you turned them on, in an app
# bundle, and signs it on this Mac. Needs no Xcode and no Apple account. It only writes
# the bundle: install.sh starts it and tells macOS about the widgets.
#
# Usage: scripts/build-app.sh <barograph.app>   (after: swift build -c release)
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
validate_settings
app="${1:?usage: build-app.sh <barograph.app>}"
[[ "$app" == *.app ]] || die "not an app bundle: $app"
built="$BAROGRAPH_HOME/exporter/.build/release"
umask 077

rm -rf -- "$app"
mkdir -p "$app/Contents/MacOS"
install -m 0600 "$BAROGRAPH_HOME/config/menubar/Info.plist" "$app/Contents/Info.plist"
install -m 0700 "$built/barograph-menubar" "$app/Contents/MacOS/barograph-menubar"
# macOS looks at the widgets again only when the version changes.
version="$(date +%s)"
plutil -replace CFBundleVersion -string "$version" "$app/Contents/Info.plist"

if [[ "$BAROGRAPH_WIDGETS" != off ]]; then
  appex="$app/Contents/PlugIns/barograph-widget.appex"
  mkdir -p "$appex/Contents/MacOS" "$appex/Contents/Resources" "$WIDGETS_DIR"
  chmod 700 "$WIDGETS_DIR"
  install -m 0700 "$built/barograph-widget" "$appex/Contents/MacOS/barograph-widget"
  cp -R "$BAROGRAPH_HOME/config/widget/Metadata.appintents" "$appex/Contents/Resources/"
  # The sandbox compares real paths, without links.
  folder="$(cd -P "$WIDGETS_DIR" && pwd -P)"
  install -m 0600 "$BAROGRAPH_HOME/config/widget/Info.plist" "$appex/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$version" "$appex/Contents/Info.plist"
  plutil -replace BarographSnapshot -string "$folder/snapshot.json" "$appex/Contents/Info.plist"
  # The widgets may read this folder. They get no network, no other file and no password.
  entitlements="$(mktemp)"
  trap 'rm -f "$entitlements"' EXIT
  cat > "$entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.absolute-path.read-only</key>
  <array><string>$(xml_escape "$folder/")</string></array>
</dict></plist>
EOF
  codesign --force --sign - --entitlements "$entitlements" "$appex"
fi
codesign --force --sign - "$app"
