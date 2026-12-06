# Code review brief: MX Options (read-only review — do NOT modify any files)

You are reviewing a small native macOS menu bar app (Swift, AppKit, IOKit) that replaces Logitech
Options+ for one MX Master 2S mouse connected over Bluetooth LE. Source: `app/Sources/*.swift`
(~900 lines total), built by `app/build.sh` with `swiftc -swift-version 5 -parse-as-library`, macOS 13+,
runs on macOS 27 arm64. A throwaway diagnostic tool lives in `probe/` — **out of scope**.

## What the app does
- `HIDPP.swift` — HID++ 2.0 transport: async request/response (one in flight), notifications.
- `Mouse.swift` — finds the mouse (IOHIDManager), applies DPI (0x2201), SmartShift (0x2110), wheel
  invert (0x2121), diverts buttons via 0x1B04 setCidReporting, turns notifications into actions,
  gesture-button state machine using raw XY, battery (0x1000/0x1004), reconnect handling (0x1D4B).
- `Actions.swift` — performs actions: synthesized navigation-swipe gesture events, private
  `CoreDockSendNotification`, keyboard shortcuts (incl. user's symbolic hotkeys), mouse buttons.
- `Scroll.swift` — one CGEventTap: smooth scrolling (eased pixel scroll events) + thumb wheel → swipe.
- `Battery.swift` — low-battery notifications. `Config.swift` — JSON config. `App.swift` — menu UI.

## Facts already verified on the real device — do not "fix" these
- Sending with `IOHIDDeviceSetValue` on the vendor output element (FF43, report 0x11, 19-byte body,
  device index 0xFF) is deliberate: `IOHIDDeviceSetReport` does not deliver on current macOS over BLE.
- Gesture event field numbers in `Actions.navigationSwipe` (type 29; fields 110/115/117/132/134/138/164)
  were recorded from what Logi Options+ itself posts, and work.
- 0x1B04 flags: divert 0x01, dvalid 0x02, rawXY 0x10, rvalid 0x20. Mode-shift button (0xC4) is
  intentionally left un-diverted so the mouse firmware toggles the wheel itself.
- The 2S has no 0x2150 thumb-wheel feature; its thumb wheel arrives as horizontal line scroll events.
- Reading/applying settings while running was verified with a probe; all buttons were user-tested OK.

## What to look for (priority order)
1. Correctness bugs: wrong logic, races, re-entrancy, continuation misuse (double resume / never
   resumed), lifetime bugs around `Unmanaged.passUnretained` contexts and C callbacks, use-after-free
   of the input buffer, reconnect/sleep/wake edge cases, gesture state machine mistakes.
2. HID++ protocol mistakes (parameter layouts, notification parsing, error handling).
3. Event tap / synthesized event problems: feedback loops, tap timeouts, stuck modifier state,
   smooth-scroll math (sub-pixel carry, direction reversal, timer lifecycle), interaction with
   trackpads or other mice.
4. Anything that can freeze or crash the app, or leave the mouse in a bad state after quit.
5. Security/privacy issues (it holds Input Monitoring + Accessibility).
Skip pure style nits unless they hide a bug.

## Output format
A ranked list. For each finding: **severity** (high / medium / low), **file:line**, the defect in
one or two sentences, a concrete **failure scenario** (inputs/state → wrong result), and a suggested
fix. Say how confident you are. If you checked an area and found nothing, say so in one line.
End with at most 3 sentences of overall assessment. Keep it under ~900 words.

## Since the first review round (already addressed — verify the fixes are correct, don't re-report the original bugs)
- Scroll tap now checks modifier keys before the thumb-wheel path; sub-line scroll deltas accumulate.
- `Mouse.configure` re-checks `device === d` after awaits and retries forever (3 s, then 30 s).
- `HIDPPDevice`: input buffer allocated after init guards, freed in `invalidate()`; `send`/`write` fail fast once invalidated.
- Gesture: "none" actions don't mark the gesture fired; vertical accumulation stops after an up/down fired.
- SIGTERM → `NSApp.terminate` (restores native buttons); no synchronous `pgrep` on the main thread;
  config file only written with defaults when it doesn't exist; unset symbolic hotkeys ignored.
- New: smooth scrolling is skipped for apps in `smoothScrollingExcludedApps` (terminals), identified from
  the scroll event's target pid (`eventTargetUnixProcessID`), cached pid → bundle id.
Known and accepted: the thumb-wheel path can't distinguish the 2S from other mice' horizontal scroll.
