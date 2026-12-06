#!/bin/bash
# RightSight (webcam), old Logitech Options leftovers, stale receipts, MX Probe permission. Root, explicit paths.
launchctl bootout gui/501/com.logitech.LogiRightSight.Agent 2>/dev/null
pkill -f '/LogiRightSight.app/' 2>/dev/null
sleep 1
rm -f  /Library/LaunchAgents/com.logitech.LogiRightSight.Agent.plist
rm -rf "/Library/Application Support/Logitech.localized"
for p in com.logitech.LogiRightSightForWebcams.pkg com.logitech.manager.pkg com.logi.bolt.pkg; do pkgutil --forget $p >/dev/null 2>&1; done
tccutil reset ListenEvent local.mx-options.probe >/dev/null 2>&1
echo "system part done"
