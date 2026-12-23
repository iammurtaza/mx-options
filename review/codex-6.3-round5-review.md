## Ranked findings

1. **High — `Mouse.swift:135–153, 196–203` — Connection setup has no deadline.**  
   Recovery depends on HID++ request timeouts, but those start only after manager opening, device inspection and input registration finish.  
   **Scenario:** Registration blocks on a device lock → status remains “Connecting” indefinitely, with no request in flight to trigger recovery.  
   **Fix:** Add a main-actor deadline covering manager creation through registration, retiring and replacing the generation on expiry. **Confidence: High.**

2. **High — `Scroll.swift:135–151` — Tap creation can freeze the main thread.**  
   `ready.wait()` has no timeout and waits for `install()` to complete, including `CGEvent.tapCreate`.  
   **Scenario:** WindowServer stalls during watchdog reconstruction → menus, HID deadlines and the four-second quit deadline all stop progressing.  
   **Fix:** Make worker startup asynchronous, with generation tracking and cleanup for late completions. **Confidence: High.**

3. **High — `App.swift:55–69, 319–323`, `Mouse.swift:139` — Input Monitoring revocation has no active recovery path.**  
   The watchdog checks Accessibility only. Input Monitoring is checked when opening a manager and displaying warnings.  
   **Scenario:** Permission is revoked while connected and input delivery stops without removal → diverted buttons remain unusable until another operation detects the failure.  
   **Fix:** Monitor both grants, attempt restoration when access changes, invalidate the session and reopen automatically when permitted. **Confidence: Medium.**

4. **Medium — `Mouse.swift:264–272` — Wake silently loses failed settings.**  
   The delayed wake task discards `applyAll()`’s result.  
   **Scenario:** The waking mouse exhausts BUSY retries for button diversion, then answers battery and wheel reads → the link looks healthy but button mappings remain absent indefinitely.  
   **Fix:** Reuse the transient retry logic from reconnect handling and surface persistent failures. **Confidence: High.**

5. **Medium — `Mouse.swift:480–495` — Reconfiguration requests can be lost across device generations.**  
   `reapplyRunning` and `reapplyAgain` belong to `Mouse`, while the running task captures a particular device.  
   **Scenario:** Device A enters retry backoff, reconnects as B, and B requests reconfiguration after initial setup → A's task consumes the pending flag and exits because B replaced it.  
   **Fix:** Scope reconfiguration state and tasks to each device generation. **Confidence: High.**

6. **Medium — `App.swift:51–65`, `Mouse.swift:396–412` — Accessibility bookkeeping can disagree with actual diversion.**  
   Only watchdog-initiated applies update `appliedAccessibility`, while every diversion operation independently samples permission.  
   **Scenario:** Accessibility is revoked during a menu apply and restored before the next watchdog tick → buttons are restored to native operation, but the watchdog believes diversion remains enabled.  
   **Fix:** Record confirmed permission state centrally after every successful diversion batch, resetting it on failure or replacement. **Confidence: High.**

7. **Medium — `Mouse.swift:531–546` — Horizontal gesture remainder can trigger the opposite action from current movement.**  
   A large sample retains multiple thresholds of unused movement. The cooldown limits subsequent reports but cannot constrain the first sample's remainder.  
   **Scenario:** Threshold 250, accepted movement +800 → right fires, leaving +550. After 400 ms, movement −250 fires right again.  
   **Fix:** Cap the remainder below one threshold and clear accumulated movement on deliberate reversal. **Confidence: High.**

8. **Medium — `Scroll.swift:245–276` — Fractional scrolling and acceleration cross application boundaries.**  
   Neither `subLine` nor `streak` is scoped to the target.  
   **Scenario:** Accumulate 0.8 lines in app A, then 0.3 in B within one second → B receives a full notch. A rapid spin in A can also give B's first notch 6× acceleration.  
   **Fix:** Reset both accumulators on target or significant location changes, including transitions through excluded apps. **Confidence: High.**

9. **Medium — `Scroll.swift:284–288` — Unattributed mouse events are treated as MX Master input.**  
   Zero sender ID and zero source PID bypass positive device identification.  
   **Scenario:** Another mouse produces an unattributed horizontal event → the tap swallows it and potentially navigates browser history.  
   **Fix:** Pass unidentified events through unless another reliable attribution mechanism confirms the MX Master. **Confidence: High.**

10. **Medium — `App.swift:84–96, 104–115`, `Scroll.swift:367–399` — Sleep and quit leave glide state unmanaged.**  
    Neither lifecycle path explicitly closes the scroll worker's active glide.  
    **Scenario:** Sleep interrupts a long glide → the surviving timer can resume scrolling after wake. Quitting during phased scrolling can omit the ended event.  
    **Fix:** Suspend scrolling and close active phases on sleep and termination, restarting on wake. **Confidence: High.**

11. **Medium — `Config.swift:81–100` — Invalid configuration can be silently overwritten.**  
    A decoding failure preserves in-memory settings, but the next menu change unconditionally saves those settings over the malformed file. Write errors are also discarded.  
    **Scenario:** A JSON typo prevents loading custom mappings → changing scroll speed destroys the user's edited configuration.  
    **Fix:** Preserve malformed files, inhibit automatic overwrite until recovery, and expose persistence failures. **Confidence: High.**

12. **Medium — `Actions.swift:80–85` — Malformed symbolic hotkeys can crash the app.**  
    `CGKeyCode(p[1])` and `UInt64(p[2])` perform trapping conversions without validating representability.  
    **Scenario:** An enabled shortcut contains key code −1 or 65536 → invoking desktop navigation terminates the process without restoring buttons.  
    **Fix:** Use `exactly:` conversions and reject invalid parameters. **Confidence: High.**

13. **Low — `HIDPP.swift:105–110, 289–302` — Input validation accepts malformed reports.**  
    The callback ignores its I/O result, and parsing accepts seven-byte reports without checking the device index.  
    **Scenario:** A truncated button notification containing zero CIDs is interpreted as a release and fires the gesture click.  
    **Fix:** Require successful delivery, expected report lengths and device index before dispatch. **Confidence: High.**

14. **Low — `Mouse.swift:437–447, 469–472` — Polling can overwrite a newer battery notification.**  
    Battery results are held across the subsequent wheel request.  
    **Scenario:** A poll reads 50%, a notification reports 20%, then the wheel reply arrives → the menu returns to 50%, potentially enabling a duplicate low-battery alert.  
    **Fix:** Commit battery results immediately or guard them with a notification revision counter. **Confidence: High.**

15. **Low — `Config.swift:10`, `Actions.swift:36, 123–127` — User-defined shortcuts enter public logs.**  
    Invalid action and shortcut strings are logged verbatim with `.public` privacy.  
    **Scenario:** A malformed custom shortcut exposes its contents in unified logs.  
    **Fix:** Redact user-controlled values or mark them private. **Confidence: High.**

**No additional findings** in continuation single-resume handling, callback-context ownership, normal HID++ software-ID matching and error decoding, verified feature layouts, synthetic-scroll feedback prevention, pixel carry arithmetic, login-item handling or the build script.

## Overall assessment

The transport serialization, generation checks and write cancellation are generally sound. The most important remaining risks are unbounded startup waits and recovery paths that assume a healthy connection implies successfully applied settings. This was a read-only static review of all eight Swift files and the build script, without building or running the app.