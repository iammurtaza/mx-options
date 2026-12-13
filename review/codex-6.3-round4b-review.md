## Ranked findings

1. **High — `HIDPP.swift:117–120,303–308` · `Mouse.swift:257–264` — Report buffer can be freed while still in use.**  
   Unregistering removes the callback from IOKit's collection, but leaves the underlying report buffer installed. The driver copies into that buffer before dispatching callbacks. [IOKit registration](https://github.com/apple-oss-distributions/IOKitUser/blob/main/hid.subproj/IOHIDDevice.c#L1859-L1892) · [Driver delivery](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDLib/IOHIDDeviceClass.m#L1117-L1167)  
   **Scenario:** During recovery, unregister executes before manager teardown. An intervening pointer report blocks on a stalled write's device lock. The global one-second release fires, the old wrapper disappears, and delivery resumes into freed memory.  
   **Fix:** Retain the sink through device unscheduling and teardown on HIDThread. Remove the independent release timer. **Confidence: Medium-high.**

2. **Medium — `Mouse.swift:127–130,253–264` · `HIDThread.swift:10` — A stalled connection can prevent its own recovery.**  
   The single HID thread can block inside input delivery or manager close waiting for the [same lock held by the write](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDLib/IOHIDDeviceClass.m#L935-L984).  
   **Scenario:** Three requests time out, `checkAlive()` clears the device, but the fresh manager cannot open until the stalled connection releases its lock. An indefinite stall leaves the app permanently reconnecting despite a responsive UI.  
   **Fix:** Allow replacement on an independent run loop when teardown stalls, with bounded retirement of old sessions. **Confidence: High.**

3. **Medium — `Mouse.swift:102,130–150` — Failed permission retries leak managers.**  
   With an initially matched mouse, scheduling retains the manager for initial enumeration. Immediate unscheduling invalidates that source before its callback balances the retain. I confirmed this pattern in installed macOS 27.2.1 and [Apple's scheduling](https://github.com/apple-oss-distributions/IOKitUser/blob/main/hid.subproj/IOHIDManager.c#L1234-L1240), [enumeration](https://github.com/apple-oss-distributions/IOKitUser/blob/main/hid.subproj/IOHIDManager.c#L554-L585) and [unscheduling](https://github.com/apple-oss-distributions/IOKitUser/blob/main/hid.subproj/IOHIDManager.c#L1283-L1302) implementations.  
   **Scenario:** Leave Input Monitoring denied with the mouse connected. Another manager can leak every two seconds. This appears to predate round 4b.  
   **Fix:** Check permission before creating the manager and schedule only after successful open. **Confidence: High.**

4. **Medium — `Mouse.swift:122–146,257–264,376–380` — Quit can skip restoration during recovery.**  
   **Scenario:** The mouse still has diverted buttons when `checkAlive()` begins asynchronous reopening. Quit arrives while `device` is nil. Shutdown immediately succeeds without attempting restoration, and `closing` prevents reattachment.  
   **Fix:** Track pending recovery and allow a restore-only attachment within the remaining quit budget. **Confidence: High.**

5. **Low — `HIDPP.swift:96–105` · `Mouse.swift:174–179` — Discovery races callback registration.**  
   **Scenario:** HIDThread is busy inspecting another match. The independent write queue sends the first discovery ping before the input queue starts. Its reply is lost, costing a timeout.  
   **Fix:** Start configuration from an identity-checked registration completion. **Confidence: High.**

6. **Low — `Scroll.swift:220–237` — Thumb isolation misses unknown and modified input.**  
   **Scenario:** Two PID-zero events can accumulate into a swipe. A modified horizontal event in Finder also preserves Safari's previous step.  
   **Fix:** Clear thumb state before modifier bypass and pass unknown-target events through. **Confidence: High.**

## Verdicts

- **#1 — Incomplete.** Main-thread device-lock contention and write-context leaks are fixed. Buffer lifetime and stalled recovery remain.
- **#2 — Incomplete.** Ordinary queue starvation is fixed. Recovery can bypass restoration entirely.
- **#7 — Incomplete.** Known, unmodified targets work correctly.
- **#8 — Correct.** Click-only diversion and disabled-stroke suppression are consistent.
- **#10 — Correct.** Strict shortcut validation remains sound.

Read-only review of all eight Swift files. The saved diff matches the working tree. No files modified or device tests performed.