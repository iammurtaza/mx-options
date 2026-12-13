## Ranked findings

1. **High — `HIDPP.swift:81,217–218` · `Mouse.swift:84,91` — A stalled write can still freeze MainActor.**  
   I verified in the installed macOS 27.2.1 implementation that `setValue` holds the same device lock across `IOConnectCallMethod` that input delivery acquires before invoking your callback. [Apple’s write implementation](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDLib/IOHIDDeviceClass.m#L935-L984) and [input implementation](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDLib/IOHIDDeviceClass.m#L1117-L1156) confirm this.  
   **Scenario:** A BLE write stalls, then a pointer report arrives on the main run loop. MainActor blocks acquiring the device lock, preventing both deadlines from running. Manager close can encounter the same contention.  
   **Fix:** Move HID input delivery and manager lifecycle onto a dedicated background run loop, forwarding copied reports to MainActor.  
   **Confidence:** High.

2. **High — `HIDPP.swift:158–161,192–225` · `Mouse.swift:315–329` — Expired and cancelled writes remain executable, starving restoration.**  
   `finish()` releases the waiter but cannot remove the corresponding dispatch block. Subsequent deadlines start while writes are still waiting behind an earlier synchronous write.  
   **Scenario:** A write stalls for three seconds when quit starts. All eight possible restore attempts exhaust their combined 2.4 seconds while queued. The app exits before any restore reaches the mouse, despite the four-second outer budget. Similarly, queued ordinary writes can execute after invalidation or shutdown.  
   **Fix:** Give each write a thread-safe cancellation token checked immediately before submission. Cancel unsent writes on timeout, invalidation and shutdown. Track physical write completion separately and start restore reply deadlines when transmission begins, retaining the overall quit deadline.  
   **Confidence:** High.

3. **Medium — `Mouse.swift:298–302,432–441` — Click-only gestures still request raw XY.**  
   `gestureUsed` includes `gestureClick`, so a click-only configuration still selects `Divert.onWithRawXY`. The new unconditional `fired` assignment consequently suppresses clicks that previously worked.  
   **Scenario:** Set all four directions to `"none"` and click to Mission Control. Hold, move past the threshold and release. Nothing happens.  
   **Fix:** Compute directional usage separately. For click-only, explicitly clear raw XY while keeping diversion enabled (`0x23` under the documented flag layout). Also ignore movement when no directions are configured.  
   **Confidence:** High.

4. **Low — `Scroll.swift:230–235,317–324` — Thumb state survives intervening non-swipe targets.**  
   PID reconciliation runs only inside `thumbWheel()`.  
   **Scenario:** One step in Safari, horizontal scrolling in a Finder override, then another Safari step within 350 ms triggers navigation. A mapping change can similarly preserve cooldown.  
   **Fix:** Reconcile PID and effective mapping before branching between swipe and horizontal scrolling. Clear state for unknown targets too.  
   **Confidence:** High.

## Other checks

Early replies are safe because waiter IDs reject subsequent stale write failures. The captured CF objects retain their lifetimes. `.closed` does not increment health counters, `checkAlive` respects `closing`, and repeated `beginShutdown()` preserves urgent waiters. I found no material worsening of #3–6, #9, #11 or #12.

## Verdicts

- **#1 — Incomplete.** Callback leak fixed. Main-thread lock contention and stale writes remain.
- **#2 — Incomplete.** Logical queue starvation fixed. Physical write starvation remains.
- **#7 — Incomplete.** Direct swipe-to-swipe PID changes work.
- **#8 — Incomplete.** Disabled strokes suppress clicks correctly, but click-only configurations regress.
- **#10 — Correct.** Unknown, empty, missing-key and multiple-key inputs are rejected.

Read-only review of all seven Swift files. The saved diff matches the working tree. No files modified or device tests performed.