#!/bin/bash
# Removes Logi Options+ per-user data (no root needed). Explicit paths only.
rm -rf "$HOME/Library/Application Support/LogiOptionsPlus"
rm -rf "$HOME/Library/Application Support/Logi/LogiPluginService" "$HOME/Library/Application Support/Logi/LogiPluginServiceUI"
rm -rf "$HOME/Library/Caches/com.logi.optionsplus.installer"
rm -rf "$HOME/Library/Logs/Logi"
for d in com.logi.cp-dev-mgr com.logi.lps.settings com.logi.optionsplus.driverhost com.logi.optionsplus com.logi.pluginservice com.logitech.logiaipromptbuilder; do
  defaults delete "$d" >/dev/null 2>&1; rm -f "$HOME/Library/Preferences/$d.plist"
done
echo "user part done"
