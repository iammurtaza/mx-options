### Findings (ranked by severity)

1. **High — [Scroll.swift:78-82](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L78-L82): Modifier check runs after `thumbWheel`, hijacking Shift-scroll**
   - **Defect**: Horizontal scroll events (`dx != 0 && dy == 0`) are routed to `thumbWheel(dx)` before checking `e.flags.isDisjoint(with: modifiers)` at line 82, contradicting the header comment that modifier-held scrolls pass through.
   - **Failure scenario**: With `thumbWheel == "swipePages"` (default), holding `Shift` while scrolling the main vertical wheel causes macOS to emit horizontal notched events (`dx != 0, dy == 0`, `.maskShift` set). `thumbWheel(dx)` swallows them and fires `swipeBack` / `swipeForward` instead of scrolling horizontally.
   - **Suggested fix**: Check `e.flags.isDisjoint(with: modifiers)` before calling `thumbWheel(dx)` (e.g., right after the `marker` / `isContinuous` guard).
   - **Confidence**: High.

2. **Medium — [Mouse.swift:92-108](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L92-L108): `configure()` disconnect race and permanent failure after 5 retries**
   - **Defect**: `configure(attempt:)` only checks `device === d` in the retry sleep branch (line 99), not after `discover()`, `0x2201`, `applyAll()`, or `refresh()`. If all 5 `discover()` attempts fail, `device` remains non-nil with an empty `featureIndex` and stops retrying; additionally, in [HIDPP.swift:50-58](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L50-L58), `discover()` returns `true` even if individual feature lookups time out after the ping succeeds.
   - **Failure scenario**: (a) Mouse disconnects while `configure()` is awaiting `applyAll()`; `detach()` sets `status = "Mouse disconnected"`, then `configure()` resumes and overwrites `status` with `"… connected"`. (b) Mouse stays asleep >15 s on connect so 5 pings fail; when it later wakes and sends a `0x1D4B` notification, `d.featureIndex[0x1D4B]` is `nil`, leaving the mouse unconfigured until re-attached.
   - **Suggested fix**: Guard `device === d` after every `await` in `configure()`, fail `discover()` if essential lookups (`0x1B04`, `0x1D4B`) return `nil`, and clear `device` (or re-trigger discovery on later activity) if all retries fail.
   - **Confidence**: High.

3. **Medium — [HIDPP.swift:17-47](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L17-L47), [66-74](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift#L66-L74): `inbuf` leak, missing `deinit`, and post-invalidate queued calls**
   - **Defect**: `inbuf` (64 bytes) is allocated before the failable `init?` guards and never freed because there is no `deinit` to unregister the callback and deallocate `inbuf`. Also, `invalidate()` resumes only the active `waiter` without marking the device invalidated.
   - **Failure scenario**: Every non-`0xFF43` Logitech HID interface inspected during attach/rescan and every disconnect leaks 64 bytes; dropping a `HIDPPDevice` without calling `invalidate()` would also leave `Unmanaged.passUnretained(self)` dangling in the IOKit callback. Any `call()`s already queued on `tail` still execute `send()` on the detached `IOHIDDevice` after `invalidate()` (potentially waiting 1.5 s each if `IOHIDDeviceSetValue` does not fail synchronously).
   - **Suggested fix**: Allocate `inbuf` only after the `init?` guards pass, call `invalidate()` and `inbuf.deallocate()` in `deinit`, and set an `invalidated` flag checked at the start of `send()`.
   - **Confidence**: High.

4. **Medium — [Mouse.swift:147](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L147), [218-230](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L218-L230): Gesture state machine drops clicks on `"none"` and locks out horizontal swipes**
   - **Defect**: `move()` sets `gesture.fired = true` even when the triggered direction is mapped to `"none"`. Separately, once `gesture.firedVertical` is `true`, `gesture.y` continues accumulating without reset, while horizontal activation requires `abs(gesture.x) >= abs(gesture.y)`.
   - **Failure scenario**: (a) With `gestureClick` set to `"missionControl"` and directions set to `"none"`, moving past `gestureThreshold` while clicking triggers `"none"`, sets `gesture.fired = true`, and suppresses `gestureClick` on release. (b) Holding the gesture button, swiping up (`firedVertical = true`), and continuing vertical drift makes `abs(gesture.y)` large enough that a subsequent left/right swipe cannot fire until horizontal movement exceeds the accumulated `y`.
   - **Suggested fix**: Only divert with `rawXY` when at least one directional gesture is not `"none"`, only set `gesture.fired = true` when a non-`"none"` action fires, and reset `gesture.x = 0; gesture.y = 0` (or stop accumulating `y`) after `firedVertical` is set.
   - **Confidence**: High.

5. **Medium — [Scroll.swift:83-88](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L83-L88): Sub-line scroll events (`dy == 0`) amplified to full 40 px notches**
   - **Defect**: When `dy == 0` and `scrollWheelEventPointDeltaAxis1` (`p`) is non-zero, `lines` is coerced to `±1` and passed to `notch(lines)`.
   - **Failure scenario**: `Mouse.applyWheel()` ([Mouse.swift:136](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L136)) leaves the `0x2121` hi-res bit untouched; if hi-res mode is active (or macOS emits small sub-line deltas with `dy == 0`), each small `p` event triggers a full `40 * scrollSpeed * accel` px glide and multiplies `streak` by `1.25`.
   - **Suggested fix**: Accumulate fractional `p` deltas until reaching a line threshold or feed `p` directly into `remaining` without full-notch scaling/streak acceleration.
   - **Confidence**: Medium-high (trigger depends on hi-res mode or sub-line events from the HID driver).

6. **Low — [App.swift:65-75](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L65-L75), [191-199](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L191-L199): Synchronous `pgrep` on main thread hosting `CGEventTap`**
   - **Defect**: `menuNeedsUpdate` calls `warnings()` → `optionsPlusRunning()`, which spawns `/usr/bin/pgrep` and calls `p.waitUntilExit()` synchronously on the main thread.
   - **Failure scenario**: Opening the menu while the system is busy stalls the main runloop (which hosts the `CGEventTap` and smooth-scroll `Timer`), hitching scrolling or risking `tapDisabledByTimeout`.
   - **Suggested fix**: Check `NSWorkspace.shared.runningApplications` or run the process check asynchronously instead of blocking `menuNeedsUpdate`.
   - **Confidence**: High.

7. **Low — [Mouse.swift:196-199](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L196-L199), [App.swift:50-52](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L50-L52): Stale button state on `0x1D4B` and un-restored buttons on `SIGTERM`**
   - **Defect**: `0x1D4B` event `0` re-applies settings without clearing `pressed` / `gesture.active`, and `restoreNative()` only runs in `applicationWillTerminate` (skipped on `SIGTERM`, e.g. `pkill -x MXOptions` in `build.sh`).
   - **Failure scenario**: Sleeping/switching hosts while holding a button leaves `pressed` stale; terminating via `SIGTERM` leaves `back`/`forward`/`gesture` diverted in mouse RAM until power-cycle.
   - **Suggested fix**: Clear `pressed` and `gesture.active` on `0x1D4B` event `0`, and trap `SIGTERM` with a `DispatchSource` signal handler that invokes `NSApp.terminate(nil)`.
   - **Confidence**: High.

8. **Low — [Config.swift:66](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Config.swift#L66), [Actions.swift:75-79](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Actions.swift#L75-L79): Config overwrite on read error; disabled symbolic hotkeys ignored**
   - **Defect**: `reload()` treats any `Data(contentsOf:)` failure as first run and calls `save()`, overwriting `config.json`. `symbolicHotKey` ignores `entry["enabled"]` and `p[1] == 65535` ("none").
   - **Failure scenario**: A transient read error on `reload()` overwrites user config with defaults; a disabled symbolic hotkey can still emit `p[1]` (or keycode `0xFFFF`).
   - **Suggested fix**: Check `!FileManager.default.fileExists(atPath: Self.url.path)` before writing defaults, and verify `enabled != false` and `p[1] != 65535` in `symbolicHotKey`.
   - **Confidence**: High.

---
### Areas checked with no significant issues found
- **Continuation safety & isolation (`HIDPP.swift`)**: `tail` serializes calls on `@MainActor` and `finish` checks `waiter.id`, preventing double-resumes or dropped continuations.
- **Tap feedback loops & carry math (`Scroll.swift`)**: `marker` + `scrollWheelEventIsContinuous` prevent feedback loops, and reversal/carry/timer cleanup behave cleanly (aside from re-enabling on `.tapDisabledByUserInput` at line 67).
- **HID++ layouts & battery alerts (`Mouse.swift`, `Battery.swift`)**: `0x1000`/`0x1004`/`0x2110`/`0x2111`/`0x2121`/`0x2201` layouts and threshold-crossing logic match spec.
- **Security & privacy**: Input Monitoring/Accessibility usage and `MXO_DEBUG` logging (`dx`/`dy` only) show no keystroke logging or command injection; `shortcut:` synthesis relies on user-owned `config.json`.

### Overall assessment
The codebase is compact, clean, and structurally sound around `@MainActor` isolation and HID++ request serialization. The main practical bugs are Shift-scroll hijacking in the scroll tap, gesture state edge cases, and lifecycle/race gaps in `HIDPPDevice` buffer management and `Mouse.configure()`. Addressing those few items will make reconnects, gestures, and modifier scrolling solid.
