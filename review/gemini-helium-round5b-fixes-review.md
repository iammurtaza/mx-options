**No blocking issues.**

### Ranked findings

1. **Low — [Mouse.swift:466–488](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L466-L488) — Refused hand-back retries every 5 s without backoff.**
   - **Defect:** With `canAct == false`, any non-timeout HID++ refusal leaves `divertsConfirmedFor = nil`, so every `healthCheck()` tick calls `applyDiverts()` again indefinitely.
   - **Scenario:** Accessibility is revoked and the mouse keeps returning a permanent error (e.g., hardware/internal/invalid argument) for one CID—even `modeShift`, which is already native. Every 5 s the app sends all 4 `0x1B04` writes and logs an error forever, keeping `applyProblem` set.
   - **Fix:** Add backoff after consecutive refusals (e.g., 5 s → 30 s → 5 min), or only treat CIDs that were actually diverted as unsettled.
   - **Confidence:** High.

2. **Low — [Mouse.swift:376–384](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L376-L384), [Mouse.swift:460–465](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L460-L465), [Mouse.swift:397–408](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L397-L408) — Pause-on-lock unwind doesn't capture that a lock caused the failure.**
   - **Defect:** `applyAll()` checks current `!screenLocked` (not a lock generation or task cancellation), `divertsNow()` doesn't check `!screenLocked` in its loop, and `fromMenu()` checks current `screenLocked` only after `await serialized(op)`.
   - **Scenario:** Screen locks mid-`applyAll()` or mid-`fromMenu()`, `paused = true` fails the in-flight call with `.paused` (bumping `timeouts`), and screen unlocks before the continuation resumes. `applyAll()` runs its remaining steps before the replacement `configure()`, and `fromMenu()` sets a spurious `applyProblem` (which stays if the follow-up `configure()` hits an unrelated permanent refusal). In the normal still-locked case, `divertsNow()` finishes its remaining CIDs immediately as `.paused` with no IOKit writes—just extra `timeouts` increments.
   - **Fix:** Guard `divertsNow()`'s loop with `!screenLocked`, and capture a `screenLockGeneration` counter in `applyAll()` and `fromMenu()` (or distinguish `.paused` from `.timeout`).
   - **Confidence:** Medium (narrow lock→unlock timing window).

*(Checked and clean: quit while paused drains `applyChain` via `beginShutdown()`/`noRetries`, and `urgent` bypasses `paused`; `writeQueue` completing late after `paused` is safely dropped by `waiter.id`; `probeUntilAnswered` stops cleanly on lock; `needsConfigure`/`configureTask` cannot get stuck.)*

### Verdicts

1. **`HIDPPDevice.paused` — Pass.** Cleanly aborts in-flight/queued ordinary requests as `.paused` without affecting `consecutiveTimeouts`, and never stalls `urgent` quit calls.
2. **`systemDidWake` — Pass.** Cancels pre-wake runs immediately and skips restarting at 3 s if another run already started.
3. **`configure` `current()` check — Pass.** Prevents entering `applyAll()` from a replaced, cancelled, or detached run.
4. **`fromMenu` guard — Pass.** Ignores stale connections and suppresses lock-time warnings (aside from the narrow unlock-race note above).
5. **`divertsConfirmedFor` — Pass with minor note.** No longer marks failed hand-backs settled; add backoff if permanent refusals matter.
6. **Config rollback — Pass.** Restores the moved file on write failure without corrupting `loadError` or `synced`.
