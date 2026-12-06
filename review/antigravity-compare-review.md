### Comparative Review: MX Options

Below are 15 ranked recommendations across **stability**, **performance**, **fidelity**, and **feature**, excluding issues already verified/fixed in [review/](file:///Users/murtazahasan/vibe/mx-options/review/REVIEW_BRIEF.md).

---

### Ranked Recommendations

1. **[Stability | High]** Move `CGEventTap` and the 120 Hz scroll timer off `RunLoop.main` onto a `.userInteractive` thread/queue
   - **Ours:** [Scroll.swift:53-65](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L53-L65), [Scroll.swift:154-158](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L154-L158), [HIDPP.swift:134](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L134)
   - **Ref:** [ScrollFilter.swift:90-105](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/LazyMouse/ScrollFilter.swift#L90-L105), [ScrollInterceptor.swift:229-239](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollInterceptor.swift#L229-L239), [ScrollSmoother.swift:93-97](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L93-L97), [EventThread.swift:46-59](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/EventTap/EventThread.swift#L46-L59)
   - **Change:** Run the `CGEventTap` on a dedicated `.userInteractive` `Thread`/`CFRunLoop` and drive smooth scrolling with a serial `.userInteractive` `DispatchSourceTimer` using an immutable/locked config snapshot.
   - **Failure scenario:** Any `@MainActor` stall (AppKit menu tracking, uncached `NSRunningApplication` lookup, TCC prompts, or fallback synchronous `IOHIDDeviceSetValue`) stalls the active scroll tap, triggering `tapDisabledByTimeout` and stuttering system-wide input.
   - **Confidence:** High

2. **[Stability | High]** Rate-limit tap re-arming and monitor runtime Accessibility revocation
   - **Ours:** [Scroll.swift:69-72](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L69-L72), [App.swift:43-48](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L43-L48)
   - **Ref:** [watchdog.rs:537-562](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-hook/src/macos/watchdog.rs#L537-L562), [Interceptor.swift:8-18](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/Utils/Interceptor.swift#L8-L18), [Interceptor.swift:84-93](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/Utils/Interceptor.swift#L84-L93), [MFEventTap.m:317-322](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/mac-mouse-fix/Helper/Core/Coordinate/MFEventTap.m#L317-L322)
   - **Change:** Gate re-enable calls on `AXIsProcessTrusted()`, cap auto-rearms per sliding window (e.g., 3/60s or 10/10s), avoid blind immediate re-enabling on `tapDisabledByUserInput`, and keep a low-cost permission check if the tap dies.
   - **Failure scenario:** Re-enabling an unresponsive tap in a tight loop during TCC/modal hangs locks user mouse input ([Interceptor.swift:8-10](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/Utils/Interceptor.swift#L8-L10)), while stopping the startup timer at [App.swift:46](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L46) leaves MX Options blind to later Accessibility revocation.
   - **Confidence:** High

3. **[Stability | High]** Add `NSWorkspace` sleep/wake, display-wake, and session-switch recovery observers
   - **Ours:** [Mouse.swift:39-67](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L39-L67), [Scroll.swift:53-65](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L53-L65)
   - **Ref:** [AppDelegate.swift:145-194](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/AppDelegate.swift#L145-L194), [mouse_hook_macos.py:515-575](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mouser/core/mouse_hook_macos.py#L515-L575)
   - **Change:** Subscribe to `willSleepNotification`, `didWakeNotification`, `screensDidWakeNotification`, and `sessionDidBecomeActiveNotification`; pause HID++ retries across sleep, verify/re-enable the event tap on wake, and trigger `applyAll()` + `refresh()` if BLE resumes silently.
   - **Failure scenario:** After sleep/wake or fast user switching, macOS can leave the `CGEventTap` disabled or drop BLE button diverts without sending a `0x1D4B` notification or IOKit removal/re-match.
   - **Confidence:** High

4. **[Fidelity | High]** Fix MX Master 2S gesture state machine (first-sample drop, hold gate, straightness band, repeat hysteresis)
   - **Ours:** [Mouse.swift:257-290](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L257-L290)
   - **Ref:** [accum.rs:35-42](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-device/src/session/gesture/accum.rs#L35-L42), [accum.rs:243-249](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-device/src/session/gesture/accum.rs#L243-L249), [swipe.rs:10-65](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-core/src/binding/swipe.rs#L10-L65), [GestureEngine.swift:31-37](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Gesture/GestureEngine.swift#L31-L37)
   - **Change:** On `CID.gesture` press: (1) drop the first `event == 1` `rawXY` packet; (2) require >=160–200 ms hold before committing swipes; (3) enforce cross-axis <= `max(40, 35% of dominant)`; (4) use a larger repeat distance (e.g. `2.5–3x` initial threshold) instead of resetting to 0 after horizontal triggers.
   - **Failure scenario:** MX firmware outputs accumulated return-stroke motion since the previous gesture in the very first `rawXY` packet ([accum.rs:35-40](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-device/src/session/gesture/accum.rs#L35-L40)), misfiring swipes on brisk clicks; resetting `x = 0` at [Mouse.swift:283](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L283) also overshoots multiple Spaces in one hand sweep.
   - **Confidence:** High

5. **[Fidelity | High]** Preserve `0x2121` bytes 1–2 (`priority`/`rate`), reset stale `subLine`, and filter ratchet spring-back bounce
   - **Ours:** [Mouse.swift:175-180](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L175-L180), [Scroll.swift:89-94](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L89-L94)
   - **Ref:** [hires_wheel.rs:215-257](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-hidpp/src/feature/hires_wheel.rs#L215-L257), [LogitechHighResolutionWheelNormalizer.swift:139-160](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/EventTransformer/LogitechHighResolutionWheelNormalizer.swift#L139-L160), [ScrollFilter.swift:10-18](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/LazyMouse/ScrollFilter.swift#L10-L18), [reverse_lock.rs:1-80](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-agent-core/src/runtime/scroll/reverse_lock.rs#L1-L80)
   - **Change:** Echo `r[1]` and `r[2]` when calling `0x2121` `SetWheelMode` (`[mode, r[1], r[2]]`), reset `subLine = 0` on direction reversal or >1s pause, and suppress/hold single opposite-direction detents within ~100–120 ms of the last tick.
   - **Failure scenario:** Sending 1 byte (`[mode]`) zeros firmware bytes 1–2 (`priority`, `rate`); un-reset `subLine` carries stale fraction across pauses; magnetic ratchet rest bounce visibly jumps content backward by one notch ([ScrollFilter.swift:10-12](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/LazyMouse/ScrollFilter.swift#L10-L12)).
   - **Confidence:** High

6. **[Fidelity | High]** Set dual `PointDelta`/`FixedPtDelta` fields, apply active flags, and lock momentum to target PID
   - **Ours:** [Scroll.swift:165-193](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L165-L193)
   - **Ref:** [ScrollSmoother.swift:473-485](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L473-L485), [SmoothedScrollingTransformer.swift:613-622](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/EventTransformer/SmoothedScrollingTransformer.swift#L613-L622), [ScrollDispatchContext.swift:142-148](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/ScrollCore/ScrollDispatchContext.swift#L142-L148)
   - **Change:** Explicitly set `.scrollWheelEventPointDeltaAxis1` and `.scrollWheelEventFixedPtDeltaAxis1` on synthetic events, apply `CGEventSource.flagsState(.combinedSessionState)` (or cancel glide on modifier press), and route momentum via `postToPid(targetPID)` instead of cancelling whenever the pointer moves >40 px.
   - **Failure scenario:** Omitting sub-pixel point/fixed-pt fields degrades scrolling across AppKit vs Chromium/Electron apps; posting via `.cgSessionEventTap` + 40 px abort abruptly kills glides if the pointer drifts slightly.
   - **Confidence:** High

7. **[Performance | High]** Cache one `CGEventSource` and eliminate per-notch/120 Hz `CGEvent(source: nil)` allocations
   - **Ours:** [Scroll.swift:151](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L151), [Scroll.swift:165](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L165), [Scroll.swift:188](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L188)
   - **Ref:** [ScrollSmoother.swift:105-109](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L105-L109), [ScrollSmoother.swift:458-462](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L458-L462), [ScrollPoster.swift:98-102](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/ScrollCore/ScrollPoster.swift#L98-L102)
   - **Change:** Cache a single `CGEventSource(stateID: .privateState)` on `ScrollEngine` (and `Actions`) and remove `CGEvent(source: nil)?.location` from `frame()` (using PID routing or `e.location` captured once at `notch()`).
   - **Failure scenario:** Allocating `CGEvent(source: nil)` 120 times/sec just to read cursor position—plus kernel event-source churn—increases WindowServer IPC and memory/Mach-port pressure ([ScrollSmoother.swift:105-108](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L105-L108)).
   - **Confidence:** High

8. **[Stability | Medium]** Retry transient HID++ errors (`0x04` HwError, `0x08` Busy) before failing `discover()` / `applyAll()`
   - **Ours:** [HIDPP.swift:66-75](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L66-L75), [HIDPP.swift:149-152](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L149-L152)
   - **Ref:** [HIDTransport.swift:48-81](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/HIDPP/Transport/HIDTransport.swift#L48-L81)
   - **Change:** Inspect error code byte `b[5]` when `b[2] == 0xFF` and retry transient `.busy` (`0x08`), `.hardwareError` (`0x04`), or timeouts 2–3 times with 100–300 ms backoff before failing `call()`.
   - **Failure scenario:** A single `Busy` packet during BLE wake fails all of `discover()` ([HIDPP.swift:70](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L70)) and drops `configure()` into a 3s/30s retry delay ([Mouse.swift:101-108](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L101-L108)).
   - **Confidence:** High

9. **[Fidelity | Medium]** Fix `0x1000` `0%` unknown battery sentinel and prefer `0x1004` Unified Battery
   - **Ours:** [Mouse.swift:215-216](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L215-L216), [Mouse.swift:297-302](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L297-L302)
   - **Ref:** [hidpp20.py:2191-2194](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Solaar/lib/logitech_receiver/hidpp20.py#L2191-L2194)
   - **Change:** Query `0x1004` before `0x1000`, and in `battery1000` treat `r[0] == 0` as unknown (keep last level or skip UI update) rather than `0%`.
   - **Failure scenario:** Firmware reporting `0` while charging/initializing displays a red `0%` in the status bar ([App.swift:79-82](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L79-L82)) and triggers false low-battery alerts.
   - **Confidence:** High

10. **[Fidelity | Medium]** Harden key synthesis (`FlagsChanged` edges, `.maskNumericPad`, live CGS lookup) and `scrollPhase` guard
    - **Ours:** [Actions.swift:72-97](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Actions.swift#L72-L97), [Actions.swift:125](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Actions.swift#L125), [Scroll.swift:73-75](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L73-L75)
    - **Ref:** [symbolic_hotkey.rs:168-218](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-inject/src/inject/macos/symbolic_hotkey.rs#L168-L218), [SymbolicHotKeys.m:134-146](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/mac-mouse-fix/Helper/Core/Actions/SymbolicHotKeys.m#L134-L146), [Scroll.m:175-187](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/mac-mouse-fix/Helper/Core/Scroll/Scroll.m#L175-L187)
    - **Change:** Emit explicit `FlagsChanged` down/up events around chords, include `.maskNumericPad` (`0x200000`) on arrow virtual keys (`123...126`), resolve symbolic hotkeys via `CGSGetSymbolicHotKeyValue`/`CGSIsSymbolicHotKeyEnabled` (with plist fallback), and bypass events where `scrollWheelEventScrollPhase != 0` or `tabletEventDeviceID != 0`.
    - **Failure scenario:** WindowServer can ignore custom Spaces arrow hotkeys lacking `.maskNumericPad` + `FlagsChanged` edges or stale plist caches ([symbolic_hotkey.rs:168-174](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-inject/src/inject/macos/symbolic_hotkey.rs#L168-L174)); tablet/phase-bearing scroll events get wrongly intercepted.
    - **Confidence:** High

11. **[Stability | Medium]** Clear `persist` (`0x2A`) in `restoreNative()` and add `HIDPPDevice.deinit` cleanup
    - **Ours:** [Mouse.swift:14](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L14), [Mouse.swift:203-210](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L203-L210), [HIDPP.swift:54-62](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L54-L62)
    - **Ref:** [SpecialButtonsFeature.swift:133-136](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/HIDPPKit/Features/SpecialButtonsFeature.swift#L133-L136)
    - **Change:** Set `Divert.off = 0x2A` (`dvalid | pvalid | rvalid`) in `restoreNative()`, and add a safety `deinit` / task cleanup on `HIDPPDevice` if dropped unexpectedly.
    - **Failure scenario:** If another tool or prior state set `persist`, restoring only `0x22` leaves persistent diversion active after quit so native clicks never recover.
    - **Confidence:** High

12. **[Feature | Medium]** Add horizontal smooth scrolling for `thumbWheel == "scroll"`
    - **Ours:** [Scroll.swift:84-87](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L84-L87), [Scroll.swift:187-193](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L187-L193)
    - **Ref:** [ScrollSmoother.swift:121-125](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L121-L125), [ScrollSmoother.swift:464-470](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L464-L470), [SmoothedScrollingTransformer.swift:557-568](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/EventTransformer/SmoothedScrollingTransformer.swift#L557-L568)
    - **Change:** Add an independent horizontal accumulator (`wheel2` + `PointDeltaAxis2`/`FixedPtDeltaAxis2`) with slightly heavier smoothing when `thumbWheel == "scroll"`, and handle simultaneous `dx != 0 && dy != 0` cleanly.
    - **Benefit:** Eliminates choppy ~20–50 Hz thumb-wheel jumps in timelines, code diffs, and spreadsheets without breaking `"swipePages"`.
    - **Confidence:** High

13. **[Feature | Medium]** Gate 10-minute `batteryTimer` on user activity and consider per-app button profiles
    - **Ours:** [Mouse.swift:52-54](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L52-L54), [Config.swift:17-19](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Config.swift#L17-L19), [App.swift:133-143](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L133-L143)
    - **Ref:** [engine.py:36-53](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mouser/core/engine.py#L36-L53)
    - **Change:** Skip `batteryTimer` `refresh()` when `CGEventSource.secondsSinceLastEventType` shows extended user idle; optionally generalize `smoothScrollingExcludedApps` into per-bundle button/thumb-wheel overrides.
    - **Benefit:** Avoids waking a sleeping BLE mouse or burning background retries while idle; per-app button bindings mirror Options+ without cluttering the menu bar UI.
    - **Confidence:** High

14. **[Fidelity | Low]** Gate `0x1D4B` `applyAll()` on `p[1] == 1` (`reconfNeeded`)
    - **Ours:** [Mouse.swift:247-253](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L247-L253)
    - **Ref:** [wireless_device_status.rs:48-53](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-hidpp/src/feature/wireless_device_status.rs#L48-L53), [WirelessDeviceStatus.cpp:26-34](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/logiops/src/logid/backend/hidpp20/features/WirelessDeviceStatus.cpp#L26-L34)
    - **Change:** Check `p.count >= 2 && p[1] == 1` before calling `applyAll()`, running only `refresh()` otherwise.
    - **Failure scenario:** Non-reconfig `0x1D4B` broadcasts unnecessarily overwrite wheel/DPI/divert registers mid-use.
    - **Confidence:** High

15. **[Stability | Low]** Budgeted recovery if another client strips `0x1B04` diverts
    - **Ours:** [Mouse.swift:228-242](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L228-L242), [App.swift:209-211](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L209-L211)
    - **Ref:** [redivert.rs:1-49](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-device/src/session/capture/redivert.rs#L1-L49)
    - **Change:** When `Options+` isn't running, periodically/on-wake re-assert diverts (e.g., max 3/min per CID via a `RedivertBudget`) if foreign `setCidReporting` echoes reset a button.
    - **Failure scenario:** Another HID++ utility transiently opening the device can revert Back/Forward/Gesture to native clicks while MX Options still reports "connected."
    - **Confidence:** Medium

---

### Most Transferable Ideas by Reference Project

| Reference | Top 1–2 Transferable Ideas |
| :--- | :--- |
| **lazy-mouse** | Dedicated `.userInteractive` tap thread + 1-detent ratchet spring-back bounce filter ([ScrollFilter.swift:90-105](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/LazyMouse/ScrollFilter.swift#L90-L105), [ScrollFilter.swift:166-169](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/LazyMouse/ScrollFilter.swift#L166-L169)); clearing `persistValid` (`0x2A`) on teardown ([SpecialButtonsFeature.swift:133-136](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/lazy-mouse/Sources/HIDPPKit/Features/SpecialButtonsFeature.swift#L133-L136)). |
| **MXControl** | Cached `.privateState` `CGEventSource` + dual `PointDelta`/`FixedPtDelta` fields ([ScrollSmoother.swift:105-109](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L105-L109), [ScrollSmoother.swift:458-485](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/DeviceCore/Scroll/ScrollSmoother.swift#L458-L485)); HID++ retry backoff on transient errors ([HIDTransport.swift:48-81](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/MXControl/Sources/HIDPP/Transport/HIDTransport.swift#L48-L81)). |
| **OpenLogi** | First-`rawXY` drop + 160 ms hold gate + 35% deadzone + 12× repeat hysteresis ([accum.rs:35-42](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-device/src/session/gesture/accum.rs#L35-L42), [swipe.rs:10-65](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-core/src/binding/swipe.rs#L10-L65)); `0x2121` byte 1–2 echo + `FlagsChanged`/`.maskNumericPad` keys ([hires_wheel.rs:215-257](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-hidpp/src/feature/hires_wheel.rs#L215-L257), [symbolic_hotkey.rs:168-218](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/OpenLogi/crates/openlogi-inject/src/inject/macos/symbolic_hotkey.rs#L168-L218)). |
| **Mouser** | `NSWorkspace` wake / `ScreensDidWake` / session-switch hook + HID recovery ([mouse_hook_macos.py:515-575](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mouser/core/mouse_hook_macos.py#L515-L575)); idle-gated background HID polling ([engine.py:36-53](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mouser/core/engine.py#L36-L53)). |
| **linearmouse** | Dedicated `EventThread` + sleep/session lifecycle state machine ([EventThread.swift:41-63](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/EventTap/EventThread.swift#L41-L63), [AppDelegate.swift:145-194](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/AppDelegate.swift#L145-L194)); time-gap/reversal reset on fractional wheel accumulator ([LogitechHighResolutionWheelNormalizer.swift:139-160](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/linearmouse/LinearMouse/EventTransformer/LogitechHighResolutionWheelNormalizer.swift#L139-L160)). |
| **mac-mouse-fix** | Live `CGSGetSymbolicHotKeyValue`/`CGSIsSymbolicHotKeyEnabled` lookup ([SymbolicHotKeys.m:134-146](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/mac-mouse-fix/Helper/Core/Actions/SymbolicHotKeys.m#L134-L146)); guarding `scrollPhase != 0` & tablet IDs + distinguishing timeout vs user-input disable ([Scroll.m:175-191](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/mac-mouse-fix/Helper/Core/Scroll/Scroll.m#L175-L191), [MFEventTap.m:317-322](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/mac-mouse-fix/Helper/Core/Coordinate/MFEventTap.m#L317-L322)). |
| **Mos** | `CGEvent.postToPid(targetPID)` to anchor momentum to the originating app ([ScrollDispatchContext.swift:142-148](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/ScrollCore/ScrollDispatchContext.swift#L142-L148)); `3/60s` tap-restart throttle + permission gate ([Interceptor.swift:8-18](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/Utils/Interceptor.swift#L8-L18), [Interceptor.swift:84-93](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Mos/Mos/Utils/Interceptor.swift#L84-L93)). |
| **Solaar** | Treating `0x1000` battery `level == 0` as unknown/`None` ([hidpp20.py:2191-2194](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Solaar/lib/logitech_receiver/hidpp20.py#L2191-L2194)); fixed cooperative `sw_id` (`0x0B`) convention ([base.py:910-915](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/Solaar/lib/logitech_receiver/base.py#L910-L915)). |
| **logiops** | Parsing all three `0x1D4B` status bytes including `reconfNeeded` ([WirelessDeviceStatus.cpp:26-34](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/logiops/src/logid/backend/hidpp20/features/WirelessDeviceStatus.cpp#L26-L34)); clean version-probing feature wrappers ([SmartShift.cpp:41-61](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/logiops/src/logid/backend/hidpp20/features/SmartShift.cpp#L41-L61), [ReprogControls.cpp:49-61](file:///private/tmp/claude-501/s/231095591202/scratchpad/refs/logiops/src/logid/backend/hidpp20/features/ReprogControls.cpp#L49-L61)). |

---

### Overall Assessment

MX Options already has an unusually clean, low-footprint core for a single MX Master 2S—its `FF43`/`0x11` IOHID transport, serialized apply chain, and `CoreDock`/`type 29` gesture synthesis match Options+ mechanics without daemon bloat. The main architectural gaps are keeping the event tap and 120 Hz scroll loop on `RunLoop.main` with unthrottled tap re-arming and no sleep/wake recovery, plus several firmware/input-edge bugs (notably first-`rawXY` gesture jumps, 1-byte `0x2121` writes, `0x1000` `0%` reads, and un-cached `CGEventSource`/location allocations). Addressing the top 6 stability and fidelity items will close virtually all real-world flakiness while preserving the app's ~1,200-line simplicity.
