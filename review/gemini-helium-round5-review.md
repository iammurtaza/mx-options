### Ranked Findings

1. **Medium — [App.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L55-L79), [Scroll.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L33-L60)**  
   **Defect:** `ScrollEngine.apply(_:)` spawns a scroll worker thread whenever `s.wanted` is true and `worker == nil`, without checking `AXIsProcessTrusted()`. `AppDelegate.healthCheck()` calls `pushScrollSettings()` every 5 s (plus every `mouse.onChange()` / `store.onChange()`).  
   **Failure scenario:** With the mouse connected and Accessibility missing or revoked, the app spawns a `.userInteractive` OS thread, calls `CGEvent.tapCreate` (which returns `nil`), signals semaphores, and tears down the thread every 5 s and on every battery/menu/config update until Accessibility is granted.  
   **Fix:** Gate `startWorker()` (or `Settings.wanted`) on `AXIsProcessTrusted()`.  
   **Confidence:** High.

2. **Medium — [Mouse.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L47-L48), [Mouse.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L480-L494)**  
   **Defect:** `reapplyRunning` is a single `Bool` not scoped to the active `HIDPPDevice`. A disconnect/reattach during the `0x1D4B` retry sleep causes the old task to ignore the new device's reapply request.  
   **Failure scenario:** Device `d1` hits a transient failure during a `0x1D4B` reapply and sleeps 2–6 s; `d1` detaches and `d2` attaches in that window; `d2` sends `0x1D4B` (`p[1] == 1`), sees `reapplyRunning == true`, sets `reapplyAgain = true`, and returns. When `d1`'s task wakes, `self.device === d1` is false, so it exits, clears `reapplyRunning = false`, and drops `d2`'s reapply (leaving `reapplyAgain` stale `true` until the next `0x1D4B`).  
   **Fix:** Track `private weak var reapplying: HIDPPDevice?` (matching `probing`) and scope the guard/loop to that device, or clear `reapplyAgain` / kick off a fresh task on device replacement.  
   **Confidence:** High.

3. **Medium — [Actions.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Actions.swift#L72-L85)**  
   **Defect:** `symbolicHotKey` checks `p.count == 3, p[1] != 65535` but performs unchecked traps `CGKeyCode(p[1])` (`UInt16`) and `UInt64(p[2])` on values read from `com.apple.symbolichotkeys`.  
   **Failure scenario:** If entry `79` or `81` has a negative or out-of-range integer (e.g., `-1` or `> 65535` for `p[1]`, or negative `p[2]`) from a corrupted plist or third-party shortcut tool, triggering desktop-left/right traps with an integer overflow and crashes the app—leaving mouse buttons diverted.  
   **Fix:** Use `guard let key = UInt16(exactly: p[1]), let flags = UInt64(exactly: p[2])` (or `UInt64(bitPattern: Int64(p[2]))` if signed flag bits are expected), returning safely if out of range.  
   **Confidence:** High.

4. **Low — [Scroll.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L314-L320)**  
   **Defect:** `bundleID(_:)` caches PID → bundle ID permanently (including `""` on lookup failure) until the dictionary exceeds 200 entries, and calls `NSRunningApplication(processIdentifier:)` synchronously inside the `.userInteractive` event-tap callback.  
   **Failure scenario:** After PID reuse, a new app inherits the previous process's exclusion/thumb-wheel override; an app queried before its bundle ID is ready stays cached as `""`. Slow LaunchServices lookups inside the tap can also contribute to tap timeouts.  
   **Fix:** Evict PIDs on `NSWorkspace.didTerminateApplicationNotification` (or verify process liveness/start time) and avoid permanently caching `""`.  
   **Confidence:** Medium-high.

5. **Low — [Mouse.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L39), [Mouse.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift#L347)**  
   **Defect:** `applyProblem` is only cleared inside `fromMenu(_:_:)`, never on disconnect or after a successful `configure()`.  
   **Failure scenario:** A user changes DPI while the mouse is out of range → menu shows `⚠︎ The mouse didn't take the new pointer speed`. Even after disconnect/reconnect and a clean `configure()`, the stale warning persists until another menu toggle succeeds.  
   **Fix:** Reset `applyProblem = nil` in `detach(_:generation:)`, `checkAlive(_:)`, and when `configure()` finishes `applyAll()` successfully.  
   **Confidence:** High.

6. **Low — [Battery.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Battery.swift#L20-L31)**  
   **Defect:** Unplugging while already at or below a low-battery threshold never fires a notification: `lastCharging` flips `true → false` and passes the `guard`, but the `if` branch requires `!lastCharging` and the `else if` requires `lastLevel == nil`, so `crossed` is always `nil`.  
   **Failure scenario:** App launches with the mouse charging at 15% (or the user unplugs at 20%/15%); no alert appears until the level drops past the next threshold (e.g., 5%).  
   **Fix:** Decide whether unplugging at `≤ lowest` should alert; if so, handle the `lastCharging && !charging` transition explicitly.  
   **Confidence:** High (may be intentional to avoid nagging on brief unplugs).

7. **Low — [Config.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Config.swift#L81-L101)**  
   **Defect:** `save()` swallows all errors with `try?` and writes `.atomic`, while `reload()` calls `save()` unconditionally on every valid load.  
   **Failure scenario:** If `config.json` is a symlink into a dotfiles repo, launching the app silently replaces the symlink with a regular file; if the file/directory is read-only or disk is full, menu changes appear to apply until next launch with no error shown.  
   **Fix:** Only rewrite in `reload()` when defaults or new keys were missing (or resolve symlinks before writing), and surface save failures via `mxLog` / `loadError`.  
   **Confidence:** High.

8. **Low — [App.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L161-L162), [App.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift#L220-L222)**  
   **Defect:** Menu labels reflect raw `config.json` values rather than effective state: out-of-range `dpi` is shown and appended to the submenu even though `dpiNow()` clamps it, and `Threshold N` stays checkmarked when `wheelMode` is `"ratchet"` or `"freeSpin"`.  
   **Failure scenario:** Setting `dpi: 99999` or `wheelMode: "ratchet"` produces misleading checkmarks/labels (`99999 DPI`, `✓ Threshold 11`).  
   **Fix:** Clamp the displayed DPI to `dpiRange` (or validate on decode) and require `c.wheelMode == "smartShift"` for threshold checkmarks.  
   **Confidence:** High.

9. **Low — [Scroll.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift#L248-L255)**  
   **Defect:** When `dy == 0` and `frac == 0` while `subLine < 0`, `(frac > 0) != (subLine > 0)` is `false != false`, so `subLine` is not reset and `abs(subLine) > 0` returns `nil`, swallowing the zero-delta event.  
   **Failure scenario:** A zero-delta vertical event arriving within 1 s of a negative fractional scroll event is silently dropped instead of passed through.  
   **Fix:** Guard `frac != 0` before accumulating (or reset `subLine` when `frac == 0`).  
   **Confidence:** High.

### Areas Checked with No Issues Found
- **HIDThread & HIDPP transport ([HIDThread.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDThread.swift), [HIDPP.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/HIDPP.swift)):** `runLoop` init barrier, FIFO registration/unregistration, `CheckedContinuation` single-resume via `finish(_:_:)`, `swID` rotation (1–15), BUSY/timeout retry, error frame parsing (`b[2] == 0xFF`), `beginShutdown()`/`writeStarted(_:)` urgent deadline handoff, and `WriteContext` locking are sound.
- **HID++ protocol layouts & gesture state machine ([Mouse.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Mouse.swift)):** `0x2201`, `0x2110`/`0x2111`, `0x2121`, `0x1B04` (including `offNotPersistent` → `off` quit restore), `0x1000`/`0x1004`, `0x1D4B`, `ManagerHandle` lifetime, `skipFirstSample`, horizontal repeat clamp, and `divertsNow()` Accessibility gating are correct.
- **Event-tap mechanics & glide math ([Scroll.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Scroll.swift)):** No feedback loops (`marker` + `isContinuous`), `IOObjectRelease` in `service(_:isBelow:)` has no leaks, `SettingsBox` locking, `sub-pixel` carry, direction reversal, `phaseOpen` tracking, and `ScrollWorker` teardown lifetime are sound.
- **Security/privacy & build ([Actions.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Actions.swift), [Config.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/Config.swift), [build.sh](file:///Users/murtazahasan/vibe/mx-options/app/build.sh)):** Strict shortcut parsing rejects partial/typo specs, `mxLog` logs no user input or typed text, and `build.sh` signing/install settings match the bundle and deployment target (note as expected for TCC apps: any local process running as the user can edit `~/Library/Application Support/MX Options/config.json` to bind `shortcut:` actions).
- **App lifecycle & login item ([App.swift](file:///Users/murtazahasan/vibe/mx-options/app/Sources/App.swift)):** `applicationShouldTerminate` replies once on `@MainActor` within the 4 s bound, `SMAppService.mainApp` handles `.requiresApproval`, and battery/warning updates are clean. (Dead minor state noted in passing: `Mouse.deviceWheelMode` is written in `smartShiftNow`/`refresh` and never read.)

### Overall Assessment
This is a notably disciplined, well-structured macOS utility: the concurrency boundaries (dedicated HID thread per manager, per-device write queue, separate scroll tap thread, serialized main-actor applies) are cleanly isolated and free of deadlocks, double-resumed continuations, or feedback loops. No high-severity defects were found; the most worthwhile fixes are gating scroll-worker creation on `AXIsProcessTrusted()`, scoping `reapplyRunning` to the device, and guarding `symbolicHotKey`'s integer conversions against out-of-range plist values. The remaining items are low-severity polish and edge cases.
