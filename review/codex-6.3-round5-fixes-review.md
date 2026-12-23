## Ranked findings

1. **High — `Mouse.swift:438–456,463` — Failed button restoration can leave buttons permanently dead.**  
   Revoke Accessibility while Back is diverted. If the mouse returns a HID++ hardware or internal error when asked to restore Back, `divertsNow()` records `divertsConfirmedFor = false` despite the failure. The watchdog considers restoration complete, and the menu incorrectly promises native buttons.  
   **Fix:** Only confirm successfully applied diverts. Retry recoverable refusals with backoff and distinguish requested from confirmed native state. **Confidence: High.**

2. **High — `Mouse.swift:255,283–289` — An older configure can consume a wake request.**  
   Sleep during configuration without a subsequent screen lock. The mouse reconnects silently, losing settings already written. Wake sets `needsConfigure = true`, but the surviving configure finishes its remaining writes successfully and clears it before the three-second wake task runs. Earlier settings, including diverts, remain missing.  
   **Fix:** Invalidate the pre-wake configure immediately or use a generation counter so only a configure started after wake can satisfy that request. **Confidence: High.**

3. **Medium — `Mouse.swift:302,359–365,451–453`; `HIDPP.swift:161–184,211–216` — Cancellation does not stop outstanding writes.**  
   Lock during the first divert write. The independently created serialized task survives cancellation, and the remaining three buttons are still written, potentially twice each. Those permission failures accumulate as consecutive timeouts, allowing an unnecessary recovery immediately after unlock if writes are still refused. Queued menu applies have the same missing lock guard.  
   **Fix:** Gate ordinary requests and retries at transport execution, abort pending ordinary requests on lock, and exclude lock-related failures from link-health counters. **Confidence: High.**

4. **Medium — `Mouse.swift:475–491`; `App.swift:107–118` — Quit while locked leaves diverts installed.**  
   SIGTERM while locked makes both restoration passes fail immediately with `NotPermitted`. Shutdown returns and exits even if unlocking happens within the existing four-second deadline. Buttons can remain diverted without an app handling them.  
   **Fix:** Allow restoration to resume on unlock within the quit deadline and report unsuccessful restoration. Forced termination while still locked remains inherently limited. **Confidence: High.**

5. **Medium — `Config.swift:110–111,123–129` — Concurrent editor saves can still lose edits.**  
   An editor autosaves after `keepUnloadedEdits()` compares the file but before the atomic replacement commits. The new contents are overwritten without a backup. Atomic writing protects against partial writes, but the comparison and replacement are separate operations.  
   **Fix:** Preserve the actual displaced file during replacement, then compare its contents against `synced` before discarding it. **Confidence: High.**

6. **Low — `Mouse.swift:385–391` — A stale menu result can restore a cleared warning.**  
   Disconnect during a menu write and reconnect before its awaiting caller resumes. The failed old request sets `applyProblem` on the replacement connection. The identity check protects only the retry decision.  
   **Fix:** Require `device === before` before updating warnings or checking liveness. **Confidence: High.**

## Verdict by change

1. **Lock — Partial.** Normal pause/resume works, but outstanding writes and locked shutdown remain problematic.
2. **Configure — Partial.** Replacement improves ownership, but wake requests can still be lost.
3. **Accessibility — Needs correction.** Failed restoration can be marked confirmed.
4. **Detach — Pass.** Rescan handles reversed arrival/removal ordering with generation checks.
5. **Warnings — Partial.** Clearing works, but stale completions can repopulate warnings.
6. **Config — Partial.** Protects existing unloaded edits, with a concurrent-save race remaining.
7. **Hotkeys and scroll — Pass.** Checked conversions and PID-based resets look sound.
8. **Cleanup — Pass.** No remaining dependency on either removed value.

Read-only static review completed. No additional concrete actor-isolation defect found.