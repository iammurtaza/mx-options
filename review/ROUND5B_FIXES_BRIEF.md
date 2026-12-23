# Review brief: MX Options round-5 fixes, second pass (read-only — do NOT modify any files)

Follow the rules in `review/ROUND5_FIXES_BRIEF.md` (single simple commands, no building, no pipes; it also
describes the change). Your own first-pass review is `review/codex-6.3-round5-fixes-review.md` (Codex) or
`review/gemini-helium-round5-fixes-review.md` (Gemini); you may read both. The full change vs 8052916 is
`git diff -- app`. Read the current files in `app/Sources/`.

## Since the first pass
1. `HIDPPDevice.paused` (set by setScreenLocked and attach): ordinary requests, in flight or queued, end as
   `.paused`: counted in `timeouts` (transient), not in `consecutiveTimeouts`, which is reset.
2. `systemDidWake` cancels a pre-wake configure at once, and after 3 s starts one only if none has started since.
3. `configure` re-checks `current()` after the DPI-range read.
4. `fromMenu` ignores results from a replaced connection; no warning when the screen locked meanwhile.
5. `divertsConfirmedFor`: a refused hand-back to native (Accessibility missing) is no longer "settled".
6. Config: if the write fails after the edited file was moved aside, it is moved back.

Not fixed, by decision: quitting while the screen is locked can't restore the buttons (writes are refused;
the diverts are non-persistent); an editor saving in the milliseconds between compare and replace.

## Look for
Concrete bugs in these six changes or in how they interact with the rest (quit while paused, unlock while
a paused request unwinds, stuck `needsConfigure`/`configureTask`, warnings that never clear). Realistic
scenarios only; say "no blocking issues" if that's the case.

## Output format
Ranked list: severity, file:line, defect, scenario, fix, confidence. Then a one-line verdict per change.
Under ~400 words. Print it as your final answer.
