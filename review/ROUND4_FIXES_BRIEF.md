# Review brief: round-4 fixes to MX Options (read-only — do NOT modify any files)

You (Codex) reviewed `app/Sources/*.swift` at commit dedecab; your findings are in
`review/codex-6.3-full-review.md`. Five of them were fixed. The uncommitted change is in the
working tree and also saved as `review/round4-fixes.diff` (`git diff` shows it too). Read the diff
AND the surrounding code in full files: check the fixes are correct and haven't introduced new bugs.

## What was fixed (your numbering)
- **#1 HIDPP write:** `IOHIDDeviceSetValueWithCallback` replaced by synchronous `IOHIDDeviceSetValue`
  on a per-device serial `DispatchQueue`; the request deadline stays on the main actor; a failed
  write hops to main and fails the request (`.timeout`, so `call()` retries once). WriteContext holds
  the device weakly; no more Unmanaged retain/leak.
- **#2 quit starvation:** `HIDPPDevice.beginShutdown()` (called from `Mouse.shutdown`) sets
  noRetries, makes every non-urgent request fail with `.closed` when it reaches the front of the
  queue, and fails a non-urgent in-flight request at once. `callOnce` (restore) is urgent.
- **#7 thumb wheel:** accumulation and cooldown reset when the target pid changes.
- **#8 gesture:** any stroke past the threshold marks the gesture fired (so release doesn't run the
  click), even if that direction's action is "none". Raw XY isn't diverted when every direction is
  "none", so a click-only setup is unaffected.
- **#10 shortcut parsing:** unknown tokens or anything but exactly one key reject the shortcut.

## Verified on the device after the change
App connected (discovery + apply via the new write path), quit took 0.44 s with no errors logged.

## Look for
1. Is each fix correct and complete? Edge cases you'd still hit (e.g. order of writes vs. replies,
   a reply arriving before the write-queue block returns, stale `.closed` results misread by Mouse's
   retry/health logic during shutdown, `beginShutdown` racing an in-flight urgent request).
2. New bugs: threading (anything touched off the main actor that shouldn't be), lifetimes (device
   invalidated / manager closed while a write is queued), deadlocks, ordering.
3. Anything in the unfixed findings (#3–6, #9, #11, #12) that the change made worse.
Skip style nits.

## Output format
Ranked list: severity (high/medium/low), file:line, defect, concrete failure scenario, suggested
fix, confidence. Then a one-line verdict per fix (#1, #2, #7, #8, #10): correct / incomplete / wrong.
Under ~700 words.
