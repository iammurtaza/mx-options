# Review brief: round-4 fixes, third pass (read-only — do NOT modify any files)

Your second-pass review is `review/codex-6.3-round4b-review.md`. Current uncommitted change vs dedecab:
`git diff` (also `review/round4c-fixes.diff`; new file `app/Sources/HIDThread.swift`). Read the diff
and the full files around it.

## Since your second pass
1. Report buffer: `InputSink` (context + 64-byte buffer) is now never freed — a deliberate tiny
   per-connection leak, since IOKit keeps the buffer installed after unregistering.
2. Stalled recovery: one `HIDThread` per manager generation. `openManager` invalidates the current
   device, retires the old manager (close on its own thread, then the thread exits), and opens a
   fresh manager on a new thread. A thread stuck on a device lock stays stuck alone.
3. Permission-retry leak: permission is checked before creating a manager; the manager is scheduled
   only after a successful open; a failed open closes it unscheduled and retires its thread.
4. Discovery vs registration: `attach` starts `configure()` only after the input callback is
   registered (`HIDPPDevice.afterRegistration`, identity-checked).
5. Thumb: state resets on modified events and when the target is unknown; unknown-target horizontal
   events pass through untouched (no swipe).
Not fixed, by decision: quit during checkAlive recovery skips restore (the mouse had already stopped
answering; diverts are non-persistent and clear when the mouse reconnects or power-cycles).

## Verified on the device
Connects, scroll attribution works, quit 0.73–0.92 s with no errors.

## Look for
Bugs in the above and regressions anywhere in the change: thread lifetime (retire ordering vs.
pending blocks such as invalidate's unregister, blocks submitted to an exited thread), ManagerHandle
unretained context vs. retire, callbacks after retire, generation checks, isolation/Sendable holes.
Only report concrete defects with a realistic scenario; skip speculative ones and nits.

## Output format
Ranked list: severity, file:line, defect, scenario, fix, confidence. Then one-line verdicts for
#1, #2, #7, #8, #10. Under ~500 words.
