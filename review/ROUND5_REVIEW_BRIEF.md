# Full code review brief: MX Options @ 8052916 (read-only — do NOT modify any files)

Native macOS menu bar app (Swift 5 mode, AppKit, IOKit, CGEventTap) replacing Logitech Options+ for
ONE MX Master 2S (BLE, PID 0xB019). Source: `app/Sources/*.swift` (~2,000 lines), built by
`app/build.sh`. macOS 13+, runs on macOS 27 arm64. `probe/`, `research/`, `uninstall/` are OUT of scope.

This is an independent review of the whole committed app. Read every file in `app/Sources/` fully,
plus `app/build.sh`, before reporting. Do NOT open anything in `review/` other than this brief, and
do not read git history: earlier reviews live there and would bias you.

Rules: use only file reading and single simple commands (ls, cat, head, grep, rg, find, sed -n,
wc). No pipes, no `&&`, no building, no running the app, no computer use. Print the review as your
final answer; do not write it to a file.

## Files
- `HIDThread.swift` — a dedicated run-loop thread per IOHIDManager generation; all IOHID calls
  happen there. A thread stuck on a device lock is abandoned and a new manager gets a new thread.
- `HIDPP.swift` — HID++ 2.0 transport: one request in flight, rotating software IDs, BUSY/timeout
  retry, writes on a per-device queue, input reports filtered to report ID 0x11.
- `Mouse.swift` — manager open/retry, feature discovery, applies DPI 0x2201, SmartShift 0x2110,
  wheel invert 0x2121 (echoes bytes 1-2), diverts via 0x1B04 (only with Accessibility granted),
  gesture-button state machine on rawXY, battery 0x1000, reconnect 0x1D4B, serialized applies,
  liveness ping, quit restore.
- `Scroll.swift` — scroll CGEventTap on its own thread, smooth-scrolling glide, thumb wheel → swipe,
  device attribution via CGEvent field 87, per-app exclusions, 5 s tap watchdog, sleep/wake.
- `Actions.swift` — synthesized nav-swipe gesture events, private `CoreDockSendNotification`,
  keyboard shortcuts from the user's symbolic hotkeys, mouse buttons.
- `Battery.swift` low-battery notifications; `Config.swift` JSON config; `App.swift` menu UI,
  lifecycle, SIGTERM, login item, quit via terminateLater.

## Verified on the real device — do not "fix"
- `IOHIDDeviceSetValue(WithCallback)` on the FF43 output element (report 0x11, 19-byte body, device
  index 0xFF) is deliberate; SetReport doesn't deliver over BLE on current macOS.
- Gesture event fields in `Actions.navigationSwipe` were recorded from Options+ and work.
- 0x1B04 flags: divert 0x01, dvalid 0x02, rawXY 0x10, rvalid 0x20. Mode-shift 0xC4 intentionally
  un-diverted. The 2S has no 0x2150; its thumb wheel arrives as horizontal line scroll events.
- Field 87 sender id resolves to the 2S via an IORegistry parent walk.
- Glides post at `cgSessionEventTap` with a fixed origin; `postToPid` of a fresh event broke
  scrolling in every app — don't suggest it.
- `perform(afterDelay: 0)` before terminate is a deliberate deadlock workaround.

## Known and accepted — do not report
- A glide may leak a few px across a window edge within the 40 px cancel radius.
- `InputSink` (context + 64-byte buffer) is never freed: IOKit keeps the buffer installed.
- A HID thread stuck on a device lock is leaked on purpose.
- Quit during checkAlive recovery skips restoring the mouse.

## What to look for (priority order)
1. Correctness: races across scroll thread / main actor / HID threads, re-entrancy, continuations
   resumed twice or never, C callback context lifetimes, reconnect / sleep-wake / permission-revoked
   edge cases, gesture state machine errors.
2. HID++ protocol mistakes (parameter layouts, notification parsing, error handling, swID matching).
3. Event tap problems: feedback loops, tap timeouts, stuck state, glide math (sub-pixel carry,
   direction reversal, timer lifecycle), trackpad / other mice.
4. Anything that can freeze or crash the app, or leave the mouse diverted after quit/crash.
5. Security/privacy (it holds Input Monitoring + Accessibility); config parsing robustness.
6. User-visible misbehavior in the menu, battery alerts, login item, permission flow.
Skip style nits unless they hide a bug. Only report what you can support from the code.

## Output format
A ranked list. For each finding: **severity** (high / medium / low), **file:line**, the defect in
one or two sentences, a concrete **failure scenario** (inputs/state → wrong result), a suggested fix,
and your confidence. If you checked an area and found nothing, say so in one line. End with at most
3 sentences of overall assessment. Keep it under ~1,200 words.
