# Delta review brief (READ-ONLY — do NOT modify any files)

You reviewed `review/round3.diff` earlier (your findings: `review/codex-round3-review.md`). Since then these
changes were made: `review/round3-fixes.diff` ("reviewed/" = the code you saw, "app/Sources/" = now).
Read the full current files in `app/Sources/` for context. Device facts: `review/REVIEW_BRIEF.md`.

What changed and why:
- Your #1: glides no longer use CGEventPostToPid. The user reported scrolling dead in every app except
  excluded terminals: a freshly created pixel event posted to a pid never gets a target window. Now posted at
  cgSessionEventTap again (the earlier, working way); the glide ends if the new event's location is >40 px from
  the glide origin. Point/fixed-pt double fields and the cached CGEventSource were removed. User confirmed:
  scrolling, buttons, gestures, thumb wheel and quit restore all work on the device.
- Your #2–#10: quit budget + closing checks between steps, IOHIDManagerClose/openManager on a silent link
  (also from discovery failures), AX transition pending until acked, exhausted BUSY counted as transient,
  trailing 0x1D4B pass, glide origin fixed per spot, bounce filter same pid and 0.12 s, synchronous worker
  stop (0.5 s wait on main), phases latched per glide.

Verify each fix is correct and complete, and look for regressions they introduce — especially:
`checkAlive` → `IOHIDManagerClose` + `openManager()` (re-entrancy with the matching callback, the device
removal callback, the scroll tap gating via `mouse.device`, the 2 s Input Monitoring retry timer), the
`[dpiNow, …] as [() async -> Bool]` loop under @MainActor, `stop()` blocking main while the worker's teardown
posts an `ended` event, and `reapplyAgain` termination.

Output: ranked findings (severity, file:line, defect, failure scenario, fix, confidence). Only real defects or
regressions; say "clean" per area otherwise. Under ~600 words. Your final message must be the review itself.
