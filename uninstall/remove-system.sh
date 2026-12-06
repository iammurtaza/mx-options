#!/bin/bash
# Removes Logi Options+ system components. Run as root. Explicit paths only.
launchctl bootout system/com.logi.optionsplus.updater 2>/dev/null
launchctl bootout gui/501/com.logi.cp-dev-mgr 2>/dev/null
pkill -f '/LogiOptionsPlus/logioptionsplus_agent.app' 2>/dev/null
pkill -f '/LogiPluginService.app/' 2>/dev/null
pkill -x logioptionsplus 2>/dev/null
sleep 1
rm -f  /Library/LaunchAgents/com.logi.optionsplus.plist
rm -f  /Library/LaunchDaemons/com.logi.optionsplus.updater.plist
rm -rf /Applications/logioptionsplus.app
rm -rf "/Applications/Utilities/Logi Options+ Driver Installer.bundle"
rm -rf /Applications/Utilities/LogiPluginService.app
rm -rf "/Library/Application Support/Logitech.localized/LogiOptionsPlus"
rm -rf "/Library/Application Support/Logi"
pkgutil --forget com.logi.installer.pluginservice.package >/dev/null 2>&1
pkgutil --forget com.logi.installer.pluginservice.media.package >/dev/null 2>&1
echo "system part done"
