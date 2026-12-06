#!/bin/zsh
# Builds MXProbe.app, signed with the local Apple Development identity so the
# Input Monitoring grant survives rebuilds (TCC keys on the signing identity + bundle id).
set -euo pipefail
cd "${0:A:h}"
APP=MXProbe.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
swiftc -O -o $APP/Contents/MacOS/MXProbe main.swift record.swift
cat > $APP/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.mx-options.probe</string>
  <key>CFBundleName</key><string>MX Probe</string>
  <key>CFBundleDisplayName</key><string>MX Probe</string>
  <key>CFBundleExecutable</key><string>MXProbe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" $APP
codesign -dv $APP 2>&1 | grep -E 'Identifier|Authority=Apple Development' || true
