### Findings

1. **Medium** — [Mouse.swift:450–456](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L450-L456), [Mouse.swift:387–392](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L387-L392) — `divertsNow()` keeps sending after lock, and `fromMenu()` records a spurious failure.
   - **Defect:** `for (cid, flags) in plan where !closing` does not check `!screenLocked`, and `setScreenLocked(true)` only cancels `configureTask`, not the unstructured `serialized` task running `divertsNow()`.
   - **Scenario:** The screen locks mid-`divertsNow()` (during `configure()` or `reconcileDiverts()`). Up to 3 remaining CIDs are still written, each failing `0xe00002e2` and retrying once via `HIDPPDevice.call()` (up to 6–8 wasted writes/timeouts after `"screen locked: pausing"`). If initiated by `reconcileDiverts()` → `applyDiverts()` → `fromMenu()`, `fromMenu()` sets `applyProblem = "The mouse didn't take the new button setup"` and calls `startConfigure()` (which pauses until unlock).
   - **Fix:** Guard the loop with `where !closing && !screenLocked`; if `screenLocked`, return `false` without updating `divertsConfirmedFor` (otherwise a partial loop with `ok == true` and no timeouts would mark `divertsConfirmedFor = canAct`). In `fromMenu()`, if `screenLocked`, call `startConfigure()` instead of setting `applyProblem`.
   - **Confidence:** High.

2. **Medium** — [Mouse.swift:247–249](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L247-L249) — Missing `current()` check after the `0x2201` DPI-range read before `applyAll()`.
   - **Defect:** `configure(_:)` does not check `guard current() else { return }` between `d.call(feature: 0x2201, 1, [0])` and `applyAll()`.
   - **Scenario:** While awaiting `0x2201`, either `startConfigure()` replaces the run (from `0x1D4B` or reload), or `detach()` invalidates `d1` and (via change 4's immediate `inspectAll`) attaches `d2`. The stale run still enters `applyAll()`: on replacement it queues an extra full apply ahead of the new run; on swap to `d2`, `applyAll()` reads `self.device` (`d2`, empty `featureIndex`) and `divertsNow()` temporarily sets `divertsConfirmedFor = canAct` before `d2` is discovered (masked until `d2`'s own `configure()` runs).
   - **Fix:** Add `guard current() else { return }` immediately after line 247.
   - **Confidence:** High.

3. **Medium** — [Mouse.swift:283–290](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L283-L290) — `systemDidWake()` cancels and restarts an active configure 3 s after wake.
   - **Defect:** `systemDidWake()` checks only `if needsConfigure` after its 3 s sleep, not whether `startConfigure()` has already started running for this wake (or a later unlock/`0x1D4B`).
   - **Scenario:** Wake occurs while locked (or unlocked without a lock password), then unlock or `0x1D4B` triggers `startConfigure()` at t = 0.5 s. If that run is still in `discover()`, `applyAll()`, or retry at t = 3 s, the wake task calls `resetInputState(); startConfigure()`, cancelling the active run, dropping held gesture state, and restarting from scratch.
   - **Fix:** Guard against restarting an already-running configure (e.g., track a `configureSeq` incremented by `startConfigure()` and only fire `startConfigure()` if `configureSeq` is unchanged since `systemDidWake()`, or only when `configureTask == nil`).
   - **Confidence:** High.

4. **Low** — [Config.swift:110–131](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Config.swift#L110-L131) — `config.json` can be left missing if `keepUnloadedEdits()` moves it and the write then fails.
   - **Defect:** `keepUnloadedEdits()` renames `config.json` away before `data.write(to: Self.url, options: .atomic)` runs.
   - **Scenario:** `config.json` has unloaded edits and the user toggles a menu item when the disk is full (rename succeeds, atomic write fails). `saveError` is set, `config.edited-<time>.json` keeps the unloaded edit, but `config.json` no longer exists; next launch treats it as a first run and writes defaults.
   - **Fix:** In `save()`, if `data.write` throws after `keepUnloadedEdits()` moved the file, move it back to `Self.url` (and defer setting `loadError` until the write succeeds).
   - **Confidence:** Medium.

### Verdicts (changes 1–8)
1. **Lock (`setScreenLocked`, notifications, 5 s fallback):** Solid overall; handles launch-while-locked, missed notifications, and unlock recovery, except for finding 1 (in-flight `divertsNow()`/`fromMenu()`) and finding 3 (wake/unlock overlap).
2. **One configure path (`startConfigure`/`configure`):** Much cleaner than `reapplyRunning`/`reapplyAgain`; needs the `current()` guard in finding 2 and wake-task guard in finding 3. Quit handling cleanly unblocks pending calls via `beginShutdown()`.
3. **Accessibility tracking (`divertsConfirmedFor`, `reconcileDiverts`):** Correct gating on `!needsConfigure`/`!screenLocked`/`!divertUpdateRunning` and proper distinction between refusal and timeout; only exposed via finding 1 during a mid-loop lock.
4. **Detach rescan:** Correct — `UncheckedRef(ref)` keeps the old `IOHIDDevice` retained so `!==` cannot alias, and `attach()` guards `generation`, `!closing`, and `device == nil`.
5. **Stale warnings (`applyProblem`):** Properly cleared on detach, `checkAlive` recovery, and successful `configure()`.
6. **Config backup & `saveError`:** Good protection against overwriting unloaded/unreadable/broken edits and accurate error surfacing; minor write-failure rollback gap in finding 4.
7. **Hotkeys & Scroll:** `CGKeyCode(exactly:)` / `UInt64(exactly:)` avoid traps on out-of-range plist values; `subLinePid` and `newApp` streak reset in `Scroll.swift` are correct.
8. **Dead code removal (`deviceWheelMode`, `rejections`):** Clean removal with no remaining references.
