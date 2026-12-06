# Code review brief, round 3 (READ-ONLY — do NOT modify any files)

Review the changes in `review/round3.diff` (old: `backup/app-sources-before-round3/`, new: `app/Sources/`).
App context and device facts already verified on hardware: `review/REVIEW_BRIEF.md` (do not "fix" those).
The changes implement `review/COMPARE_SYNTHESIS.md`. Read the full new files, not just the diff.

Verified on the device after this change: the scroll event sender id (CGEvent field 87, 0x100025a5b =
AppleUserHIDEventService) resolves to the 2S's IOHIDUserDevice by walking IOService parents; the app
connects and configures; idle CPU ~0.6%.

## Focus (priority order)
1. Threading: `ScrollWorker` runs a CGEventTap + Timer on its own Thread/CFRunLoop; main thread owns
   `ScrollEngine`, pushes `Settings` through a lock. Check data races, start/stop/restart lifecycle
   (CFRunLoopPerformBlock + CFRunLoopStop), worker lifetime vs. `Unmanaged.passUnretained`, a tap that macOS
   invalidates, calls from the worker into `Actions` (CGEvent posting, UserDefaults), NSRunningApplication off main.
2. Glide correctness: postToPid with a fixed location, phase sequence (began/changed/ended) incl. cancellation
   and toggling the option mid-glide, bounce filter, sub-line reset, horizontal axis, monotonic time.
3. HID++ transport: reportID filter, Reply enum/retry loop (BUSY/timeout), deadline task cancellation,
   continuation always resumed exactly once, counters used by `Mouse.configure`/`checkAlive`.
4. Mouse: `serialized(force:)` + `closing` + `shutdown()` quit path (also with the 3 s quit deadline in App.swift),
   AX-gated diverts and the watchdog re-apply, `checkAlive` re-attach of the same IOHIDDevice ref,
   wake handling, 0x1D4B coalescing, gesture first-sample skip and 400 ms pacing, 0x2121 echo, battery 0.
5. App: watchdog timer, observers, login item states, per-app thumb-wheel menu, frame interval.

## Output
Ranked findings: severity (high/medium/low), file:line, defect, concrete failure scenario, fix, confidence.
Only real defects or regressions introduced by this diff (or pre-existing ones it makes worse); no style nits.
If an area is clean, say so in one line. Under ~900 words. Your final message must be the review itself.
