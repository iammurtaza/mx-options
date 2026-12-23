# Review brief: MX Options round-5 fixes (read-only — do NOT modify any files)

Uncommitted change vs 8052916: `git diff` (same text in `review/round5-fixes.diff`). Read the diff, then the
full current files in `app/Sources/`. Background on the app, verified device facts and accepted
behaviour: `review/ROUND5_REVIEW_BRIEF.md` (its rule against reading other files in `review/` still holds,
apart from this brief and the diff).

Rules: only file reading and single simple commands (ls, cat, head, grep, rg, find, sed -n, wc, git diff).
No pipes, no `&&`, no building, no running the app, no computer use. Print the review as your final
answer; do not write it to a file.

## Observed problem behind the main fix
While the screen is locked, macOS refuses HID++ writes with 0xe00002e2 (kIOReturnNotPermitted), though the
mouse connects and input arrives. The app took that for a dead link and kept retrying and reopening
the HID manager. Writes work again within seconds of unlocking.

## What changed
1. **Lock:** `Mouse.setScreenLocked`, driven by com.apple.screenIsLocked/Unlocked distributed notifications
   and, as a fallback, CGSessionCopyCurrentDictionary every 5 s. Locked: no configure, probe, recovery or
   battery reads. Unlock: rescan, reconfigure if `needsConfigure`, else a battery read.
2. **One configure path:** `startConfigure()` cancels and replaces the running `configure(d)` loop. Used by
   attach, wake, unlock, 0x1D4B, "Reload config file", and a menu change that got no answer. Replaces the
   recursive configure and `reapplyRunning`/`reapplyAgain` (which could lose a new connection's request).
3. **Accessibility tracking** moved into Mouse (`divertsConfirmedFor`, `reconcileDiverts`).
4. **Detach** looks again for a mouse whose new connection arrived before the old one was removed.
5. **Stale warnings:** `applyProblem` cleared on detach, recovery and a successful configure.
6. **Config:** a config.json on disk that differs from what was last loaded/written is moved to
   `config.edited-<time>.json` before saving; save errors are shown in the menu.
7. **Hotkeys:** `exactly:` conversions. **Scroll:** fractional lines and acceleration reset per app.
8. Removed the unused wheel-mode read and `rejections` counter.

## Look for
Bugs in these changes and regressions around them: configure/cancel/replace races, `needsConfigure` left
true or false wrongly, a retry loop that never ends or never starts, lock/unlock/wake orderings (wake
while locked, unlock before the 3 s wake delay, lock mid-configure, launch while locked, missed
notification), a mouse left without settings or with dead diverted buttons, quit during any of these, config
data loss, actor isolation. Only concrete defects with a realistic scenario; no nits or speculation.

## Output format
Ranked list: severity, file:line, defect, scenario, fix, confidence. Then a one-line verdict for each of
changes 1–8. Under ~700 words.
