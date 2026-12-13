# Review brief: round-4 fixes, second pass (read-only — do NOT modify any files)

Your first-pass review of the round-4 fixes is in `review/codex-6.3-round4-review.md`. All four of
its findings were addressed. The full uncommitted change against dedecab is in the working tree
(`git diff`, also `review/round4b-fixes.diff`; new file `app/Sources/HIDThread.swift`). Read the
diff and the full files around it.

## What changed since your first pass
1. **Main-thread lock contention:** new `HIDThread` (one background thread with a run loop). All
   IOHID calls except the write now run there: manager create/schedule/open/close/copyDevices,
   device inspection (`HIDPPDevice.inspect`, properties + elements), input-report callback
   registration/unregistration. Callbacks copy bytes and hop to the main actor (`onMain`). Managers
   carry a generation; main ignores callbacks/results from a replaced manager. Writes stay on a
   per-device serial queue (synchronous `IOHIDDeviceSetValue`). Input callback context is a retained
   `InputSink` (buffer + weak device), released 1 s after unregistering.
2. **Stale writes:** each write has a `WriteContext` with a lock-protected cancel flag; `finish()`
   cancels it, and the write queue skips a cancelled write. Urgent (restore) requests get a 4 s outer
   deadline at enqueue and their 0.3 s reply deadline restarts when their write actually starts.
3. **Click-only gesture:** raw XY only when a direction is used; click-only diverts with 0x23
   (divert+dvalid+rvalid, rawXY clear); `move()` ignores movement when no direction is used.
4. **Thumb state:** reset before branching, whenever the target pid changes or the event isn't a swipe.

## Verified on the device
App connects (discovery replies arrive through the new HID-thread input path), scroll attribution
works, quit took 0.73 s with no errors logged.

## Look for
Correctness of the above, plus new bugs: threading/isolation mistakes (anything IOHID still on main,
anything main-actor touched off main), lifetime (ManagerHandle unowned/unretained contexts, InputSink
release timing vs. late callbacks, device ref used after manager close), ordering (managerOpened vs.
matching callbacks, removal of an old-generation device, attach/detach races), deadlocks, the
`openManager` path now invalidating the current device first, and regressions to earlier fixes
(sleep/wake, checkAlive recovery, permission-grant retry loop, quit restore).

## Output format
Ranked list: severity, file:line, defect, concrete failure scenario, fix, confidence. Then a one-line
verdict per original fix (#1, #2, #7, #8, #10): correct / incomplete / wrong. Under ~700 words.
