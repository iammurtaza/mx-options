## Ranked findings

1. **Medium — `Mouse.swift:63–69,271–282,413–423` · `HIDPP.swift:174–179` — A stalled write can leave input dead for ten minutes.**  
   **Scenario:** A periodic battery read succeeds, then the wheel-mode write stalls indefinitely. Its retry expires behind it, yielding only one `consecutiveTimeouts` increment. A pointer report blocks HIDThread on [the same device lock](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDLib/IOHIDDeviceClass.m#L1117-L1156), preventing button notifications and disconnect detection. Recovery requires three failures, but the next automatic refresh is ten minutes away.  
   **Fix:** Schedule a short, identity-checked health probe after a timeout, repeating until a reply or the existing recovery threshold. Preserve the recovery throttle.  
   **Confidence:** High.

2. **Low — `Mouse.swift:194–196,216–218` — Registration identity is checked before the asynchronous task starts.**  
   **Scenario:** During rapid BLE re-enumeration, the main queue receives A’s registration completion, A’s removal and B’s attachment in succession. A’s completion passes its identity check and schedules a task. When that task executes, `configure()` reads B from `device`. B consequently gets two configuration chains, potentially starting discovery before its own registration completes.  
   **Fix:** Move the identity check inside the `Task`, immediately before calling `configure()`, or pass the expected device into `configure()` and validate it on entry.  
   **Confidence:** High on the race, medium on frequency.

## Other checks

No concrete defects found in retirement ordering, pending unregister blocks, `ManagerHandle` lifetime, stale-generation callback rejection, permission retries, or Sendable isolation. The deliberate `InputSink` leak resolves the buffer lifetime hazard.

## Verdicts

- **#1 — Incomplete.** Write isolation and buffer lifetime are fixed. Recovery triggering and registration ordering retain edge cases.
- **#2 — Correct.** Queue starvation is fixed, subject to the explicitly accepted recovery exception.
- **#7 — Correct.** Horizontal target changes, modified input and unknown targets are handled.
- **#8 — Correct.** Disabled strokes suppress clicks while click-only configurations remain functional.
- **#10 — Correct.** Strict shortcut validation remains sound.

Read-only review of all eight Swift files. The saved diff matches the working tree. No files modified or device tests performed.