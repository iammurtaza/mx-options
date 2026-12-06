#!/bin/zsh
# Builds "MX Options.app" and installs it to ~/Applications.
# Signed with your Apple Development identity and kept at a fixed path, so macOS keeps the
# Input Monitoring / Accessibility grants across rebuilds.
set -euo pipefail
cd "${0:A:h}"
NAME="MX Options"
BUILD="build/$NAME.app"
DEST="$HOME/Applications/$NAME.app"

rm -rf build && mkdir -p "$BUILD/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos13.0 \
  -o "$BUILD/Contents/MacOS/MXOptions" Sources/*.swift
cat > "$BUILD/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.mx-options.app</string>
  <key>CFBundleName</key><string>MX Options</string>
  <key>CFBundleDisplayName</key><string>MX Options</string>
  <key>CFBundleExecutable</key><string>MXOptions</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHumanReadableCopyright</key><string>Personal build</string>
</dict></plist>
PLIST
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --options runtime --sign "${IDENTITY:--}" "$BUILD"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x MXOptions 2>/dev/null && while pgrep -x MXOptions >/dev/null; do sleep 0.2; done || true
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST" && cp -R "$BUILD" "$DEST"
  echo "Installed: $DEST"
fi
