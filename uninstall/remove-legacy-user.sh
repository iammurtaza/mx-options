#!/bin/bash
for d in com.logitech.Logi-Options com.logitech.manager.daemon com.logitech.manager.devinfo com.logitech.manager.setting.0006b019 com.logitech.manager.setting.0006b01b com.logitech.manager.setting.ffff; do
  defaults delete "$d" >/dev/null 2>&1; rm -f "$HOME/Library/Preferences/$d.plist"
done
rm -rf "$HOME/Library/Saved Application State/com.logi.bolt.app.savedState" "$HOME/Library/Saved Application State/com.logitech.FirmwareUpdateTool.savedState"
rm -rf "$HOME/Library/Application Support/Logitech" "$HOME/Library/Application Support/Logi/FirmwareUpdateTool"
rmdir "$HOME/Library/Application Support/Logi" 2>/dev/null
rm -rf "$HOME/Library/Logs/Logitech" "$HOME/Library/Logs/xlog_logitech"
tccutil reset ListenEvent local.mx-options.probe >/dev/null 2>&1
P="$HOME/vibe/mx-options/probe"
rm -rf "$P/MXProbe.app" "$P/probe-output.txt" "$P/record-output.txt"
echo "user part done"
