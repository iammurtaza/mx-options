Reviewed all seven source files and `app/build.sh` at `dedecab`. Read-only review, including inspection of the installed macOS 27.2.1 HID implementation. No files modified or device settings changed.

## Ranked findings

1. **High — `HIDPP.swift:181–208` — The asynchronous write is actually synchronous.**  
   Apple's HID implementation ignores the element-write callback and timeout, issuing a synchronous `IOConnectCallMethod`. I confirmed this in the installed arm64 implementation. Successful writes also leak the retained `WriteContext` and IOKit's callback allocation. [Apple HID source](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDLib/IOHIDDeviceClass.m#L919-L985) · [IOKit wrapper](https://github.com/apple-oss-distributions/IOKitUser/blob/main/hid.subproj/IOHIDDevice.c#L1250-L1281)  
   **Scenario:** A stalled BLE write blocks MainActor, including both the request deadline and quit deadline.  
   **Fix:** Keep the verified FF43 element transport, use synchronous `IOHIDDeviceSetValue` on a dedicated serial queue, and coordinate device lifetime and completion with MainActor. **Confidence: High.**

2. **High — `Mouse.swift:315–339`, `HIDPP.swift:158–165`, `App.swift:104–115` — Quit restoration can starve behind ordinary requests.**  
   `noRetries` leaves existing requests and queued attempts intact. An already-running refresh can enqueue further reads after closing begins.  
   **Scenario:** Three outstanding menu refreshes encounter lost replies. Their 1.5-second deadlines consume the entire four-second quit budget before restoration starts. Buttons remain diverted.  
   **Fix:** Reject pending ordinary requests when closing, prioritize restoration, and check closing between refresh operations. **Confidence: High.**

3. **Medium — `App.swift:51–68`, `Mouse.swift:290–309` — Accessibility reconciliation can permanently lose synchronization.**  
   Only watchdog-initiated applies update `appliedAccessibility`. Other applies change actual diversion independently.  
   **Scenario:** Accessibility is granted during initial configuration, buttons are diverted, then permission is revoked before the first watchdog tick. The cached initial value is already false, so restoration never runs.  
   **Fix:** Track acknowledged diversion state centrally in Mouse, invalidating it on partial failure and device replacement. **Confidence: High.**

4. **Medium — `Mouse.swift:182–190` — Wake reconfiguration silently abandons transient failures.**  
   The wake path discards `applyAll()`'s result.  
   **Scenario:** Firmware resets during sleep, the gesture diversion receives repeated BUSY responses, and subsequent battery reads succeed. The mouse stays connected with gestures disabled indefinitely.  
   **Fix:** Route wake through the same bounded transient-retry mechanism as wireless reconfiguration. **Confidence: High.**

5. **Medium — `Mouse.swift:377–391` — An old connection can consume a new connection's reconfiguration request.**  
   `reapplyRunning` and `reapplyAgain` span device generations.  
   **Scenario:** Device A enters retry backoff, reconnects as B, and B requests reconfiguration after initial setup. A's task exits on identity mismatch without processing B's request.  
   **Fix:** Scope reconfiguration tasks and pending requests to each device generation. **Confidence: High.**

6. **Medium — `Scroll.swift:138–150` — Worker startup has an unbounded main-thread wait.**  
   `ready.wait()` blocks MainActor until tap installation finishes.  
   **Scenario:** Tap creation stalls during a WindowServer or permission transition. The menu, HID processing and quit handling all freeze.  
   **Fix:** Publish startup completion asynchronously with generation-aware cancellation and a bounded timeout. **Confidence: Medium.**

7. **Medium — `Scroll.swift:229–230,316–329` — Thumb-wheel state crosses application boundaries.**  
   Accumulation and cooldown have no target identity.  
   **Scenario:** One horizontal step in Safari followed by one in Finder within 350 ms unexpectedly navigates Finder back. A previous application's cooldown can also suppress legitimate input.  
   **Fix:** Reset thumb state when target PID or effective mapping changes. **Confidence: High.**

8. **Medium — `Mouse.swift:410–442` — Disabled gesture directions can trigger the click action.**  
   Crossing a threshold only marks the gesture fired when its action differs from `"none"`.  
   **Scenario:** Set Hold + move up to Do nothing and Click to Mission Control. Moving upward and releasing opens Mission Control.  
   **Fix:** Track threshold recognition separately from action execution and suppress click after a recognized stroke. **Confidence: High.**

9. **Medium — `Actions.swift:75–85` — Malformed symbolic hotkeys can crash the app.**  
   Integer conversions to `CGKeyCode` and `UInt64` can trap.  
   **Scenario:** An imported preferences entry contains keycode `-1` or negative flags. A desktop gesture crashes the process, bypassing restoration.  
   **Fix:** Use checked `exactly:` conversions and reject invalid entries. **Confidence: High.**

10. **Medium — `Actions.swift:111–126` — Invalid shortcuts can execute unintended commands.**  
    Unknown tokens overwrite `key`, and subsequent valid tokens silently recover parsing.  
    **Scenario:** `shortcut:cmd+shfit+q` posts Command-Q, quitting the focused application.  
    **Fix:** Reject unknown tokens and require exactly one non-modifier key. **Confidence: High.**

11. **Low — `Scroll.swift:240–247,261–267` — Fractional scroll and acceleration state leak across targets.**  
    **Scenario:** Two applications each receive 0.6 fractional lines within one second. The second gets a full notch. A rapid switch can also inherit the first application's acceleration.  
    **Fix:** Reset fractional carry and acceleration on target changes and incompatible input. **Confidence: High.**

12. **Low — `Config.swift:81–100` — Configuration errors can lead to silent data loss.**  
    **Scenario:** A malformed JSON file fails reload. Changing any menu setting then overwrites it with the previous configuration. Save failures are also ignored.  
    **Fix:** Preserve failed input before overwriting and surface persistence errors. **Confidence: High.**

## Areas checked without additional findings

- **HID++:** No concrete layout, notification parsing, BUSY-code or ordinary software-ID matching defects found for the specified 2S.
- **Continuations and callback ownership:** No double-resume path identified. Input callback registration and invalidation appear consistent with main-run-loop delivery.
- **Scrolling:** Event tagging prevents self-feedback. Pixel carry, exponential decay, timer teardown and worker serialization look sound.
- **Battery and privacy:** No significant notification-state or input-collection issues identified.

## Overall assessment

The architecture is substantially sound, particularly the serialized applies and isolated scroll worker. The element-write implementation is the most important remaining issue because it undermines both timeout guarantees and resource management. I would address that and quit prioritization before relying on unattended operation.