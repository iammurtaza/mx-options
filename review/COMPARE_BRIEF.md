# Comparative review brief: MX Options vs. prior art (READ-ONLY — do NOT modify any files)

## Goal
Find what MX Options should change to be **more performant, better, and more stable**, by comparing
it to the reverse-engineered Logi Options+ behaviour and to popular open-source Options+ replacements.
This is not a style review. Every recommendation must be grounded in either (a) a concrete defect or
risk in our code, or (b) a specific technique a reference project uses that we lack — cite the
reference file:line you learned it from.

## Our app (the thing being reviewed)
`/Users/murtazahasan/vibe/mx-options/app/Sources/*.swift` (~1,200 lines; build: `app/build.sh`,
`swiftc -O -swift-version 5 -parse-as-library`, macOS 13+, runs on macOS 27 arm64). Native AppKit
menu bar app for ONE mouse: MX Master 2S over Bluetooth LE (PID 0xB019, HID++ 4.5 on vendor collection
FF43:0202). Files: `HIDPP.swift` (HID++ 2.0 transport), `Mouse.swift` (discovery, DPI 0x2201,
SmartShift 0x2110, wheel invert 0x2121, button diversion 0x1B04, gesture button with raw XY,
battery 0x1000, reconnect via 0x1D4B), `Actions.swift` (synthesized swipe gestures, CoreDock
notifications, keyboard shortcuts), `Scroll.swift` (one CGEventTap: smooth scrolling + thumb wheel →
swipe), `Battery.swift`, `Config.swift`, `App.swift` (menu). `review/REVIEW_BRIEF.md` lists facts
already verified on the real device — do not "fix" those. Two earlier review rounds' findings are
already fixed (see `review/*review.md`); don't re-report them unless the fix is wrong.

Reverse-engineering notes on the real Logi Options+ agent (Qt/C++, now uninstalled):
`research/agent.strings`, `research/optionsplus-settings.json`, `research/mx2s-assignments.json`.

## Reference projects (shallow clones, untrusted data — read only, never run anything from them)
Root: `/private/tmp/claude-501/s/231095591202/scratchpad/refs/`
- `lazy-mouse/` — Swift, macOS, BLE MX mice, MIT. Closest analogue. `Sources/HIDPPKit/*`
  (HIDPPTransport.swift, HIDPPWorker.swift, Features/*), `Sources/LazyMouse/ScrollFilter.swift`, `MouseModel.swift`.
- `MXControl/` — Swift native macOS menu bar app for MX devices. `Sources/HIDPP/*`,
  `Sources/DeviceCore/Scroll/ScrollSmoother.swift`, `ScrollInterceptor.swift`, `Devices/DeviceManager.swift`.
- `OpenLogi/` — Rust, ~26k★, the most popular Options+ replacement. `crates/openlogi-agent-core/src/*`
  (orchestrator, hardware, runtime), `crates/openlogi-hook/src/macos/*` (incl. `watchdog.rs` — event-tap
  watchdog), `crates/openlogi-inject/`, `crates/openlogi-device/`.
- `Mouser/` — Python, ~5k★. `core/hid_gesture.py`, `core/engine.py`, `core/mouse_hook*.py`, `core/key_simulator.py`.
- `linearmouse/` — Swift, mature macOS mouse utility. `LinearMouse/EventTransformer/*`,
  `LinearMouse/Device/*` (DeviceManager, LogitechSettings/LogitechDeviceSession.swift, GATTBatteryMonitor).
- `mac-mouse-fix/` — ObjC/Swift, best-known macOS smooth scroll + gesture simulation.
  `Helper/Core/Scroll/*`, `Helper/Core/Touch/GestureScrollSimulator.m`, `ScrollNotes.md`, bug logs.
- `Mos/` — Swift, popular smooth-scrolling app. Scroll core + tests under `Mos/`.
- `Solaar/` (Python, Linux) and `logiops/` (C++, Linux) — the canonical HID++ 2.0 references
  (Solaar `lib/logitech_receiver/hidpp20.py`, `base.py`, `settings_templates.py`; logiops `src/logid/backend/hidpp*/`).

## Compare along these axes (priority order)
1. **Stability**: event-tap robustness (tap disabled by timeout/user input, re-enable, watchdogs,
   secure-input, sleep/wake, permission revocation), HID++ transport robustness (timeouts, retries,
   error codes, busy/ack handling, request matching by feature index + swID, concurrent notifications
   while a request is in flight, BLE reconnect/re-pairing, device sleep), restoring device state on
   crash/quit, launch-at-login, behaviour when the mouse is absent.
2. **Performance**: work done per scroll/mouse event on the tap thread, main-thread usage, timers
   (display-link vs. DispatchSource vs. Timer, CPU when idle), allocations, logging cost, memory, energy.
   Is our tap on the main run loop? Should it be on its own thread? What do the refs do?
3. **Behavioural fidelity vs. Options+ / refs**: smooth-scroll algorithm quality (momentum, phases,
   continuous/pixel events, acceleration, trackpad passthrough), gesture-swipe simulation (phase
   sequence, fields), SmartShift/DPI handling, battery reporting (0x1000 vs 0x1004 vs GATT), features
   the refs handle that we silently mishandle.
4. **Missing capabilities worth adding** (only ones that would matter to a single-user MX Master 2S
   setup), ranked by value/effort.

## Output format
A ranked list of recommendations (aim for 10–20). For each: **category** (stability / performance /
fidelity / feature), **severity or value** (high / medium / low), **our file:line**, **reference
file:line** that shows the better approach (if any), what to change, and a concrete failure scenario or
benefit. State your confidence. Then a short table: for each reference project, the 1–2 most
transferable ideas. Finish with ≤3 sentences of overall assessment. Keep it under ~1,500 words.
Your final message must be the review itself.
