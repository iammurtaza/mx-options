## Ranked findings

1. **Medium — `Mouse.swift:452–465`** — A refused gesture hand-back can still be marked settled. With Accessibility granted, change every gesture action to “Do nothing.” If the mouse rejects `Divert.off`, the previous diversion and raw XY can remain active indefinitely because `canAct` is true. **Fix:** Track failed hand-backs by requested flags, independently of Accessibility. **Confidence: High.**

2. **Low — `Mouse.swift:446,465`, `App.swift:318`** — `buttonsHeldNative` reports intent before acknowledgement. Revoke Accessibility and have the mouse refuse Back’s restoration. The watchdog correctly retries, but the menu claims the buttons are native while Back remains dead. **Fix:** Show native status only after confirmed restoration, with a pending state otherwise. **Confidence: High.**

3. **Low — `Mouse.swift:259,395,471–478`** — The connection status can retain “refused some settings” indefinitely. If a full configure fails only on a native hand-back, the subsequent successful watchdog retry clears `applyProblem` but leaves `status` unchanged. **Fix:** Track outstanding refusals by setting and recompute status after successful retries. **Confidence: High.**

4. **Low — `Mouse.swift:395,476`** — An unrelated successful watchdog apply clears a legitimate menu warning. A rejected DPI change followed by successful Accessibility reconciliation silently loses the pointer-speed warning. **Fix:** Clear only the warning belonging to the successful operation, or clear everything after a successful full configure. **Confidence: High.**

## Verdicts

1. **Pause — Pass.** Ordinary requests unwind cleanly, urgent restoration bypasses pause, and counters reset correctly.
2. **Wake — Pass.** Pre-wake cancellation and delayed restart ownership look sound.
3. **DPI guard — Pass.** Replaced runs cannot proceed into `applyAll()` after the read.
4. **Menu results — Partial.** Connection identity and lock handling are correct. Warning ownership remains incomplete.
5. **Accessibility — Partial.** Missing-permission hand-backs retry correctly, with the remaining issues above.
6. **Config rollback — Pass.** The original edit is restored on write failure, subject to filesystem availability.

**Overall: No blocking issues.** No concrete stuck configure loop or paused-shutdown deadlock found in the read-only review.