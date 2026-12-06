# MX Options vs. prior art — combined findings (2026-12-06)

Sources: Claude (own pass), Codex gpt-6.2-astra high (`codex-compare-review.md`, 17 findings),
Antigravity gemini-4-hydrogen-high, effort high (`antigravity-compare-review.md`, 15 findings).
References: shallow clones in the session scratchpad (lazy-mouse, MXControl, OpenLogi, Mouser, LinearMouse,
mac-mouse-fix, Mos, Solaar, logiops). Tags: [C] Claude, [X] Codex, [A] Antigravity. ✔ = checked against code/refs.

## Stability
1. ✔ [C][X][A] Event tap + 120 Hz glide timer live on the main run loop; any main-thread stall (menu, sync
   `IOHIDDeviceSetValue` fallback at HIDPP.swift:134) stalls system-wide scrolling / times the tap out.
   → dedicated `.userInteractive` thread + config snapshot (lazy-mouse ScrollFilter.swift:93, MXControl
   ScrollInterceptor.swift:230, LinearMouse EventTap/EventThread.swift). Drop the sync fallback.
2. ✔ [C] HID input callback (HIDPP.swift:44-48, 147) handles EVERY input report of the device (mouse motion
   too), hops each to main, and prepends 0x11 when the first byte isn't 0x10/0x11 — so a pointer report can
   be parsed as a fake HID++ notification. → filter `reportID == 0x11` like lazy-mouse HIDPPTransport.swift:136
   and delete the "stripped report id" heuristic. Verify on device.
3. ✔ [X][A] No tap health check after startup; no sleep/wake handling. → watchdog (LinearMouse
   GlobalEventTapWatchdog.swift, OpenLogi hook/macos/watchdog.rs) + willSleep/didWake observers
   (LinearMouse AppDelegate.swift:176-193) that re-check tap, re-apply, refresh.
4. ✔ [X] Quit race: `restoreNative()` bypasses the apply chain, so a queued `applyAll()` can re-divert after
   restore. → close the chain first. [A] also restore with persist cleared (flags 0x2A).
5. ✔ [X] Buttons are diverted even when Accessibility is missing → Back/Forward go dead. Gate diverts on AX.
6. ✔ [X] Scroll.swift:172 caps dt only from above; wall clock jumping back mid-glide → huge step →
   `Int(whole)` traps → crash with buttons diverted. Use monotonic time; clamp both ends.
7. ✔ [X][A] HID++ error byte ignored; retry BUSY (0x08) / timeouts with short backoff instead of failing whole discover/apply.
8. ✔ [X][A] 0x1D4B: re-apply only when `p[1] == 1` (Solaar notifications.py:326, logiops WirelessDeviceStatus.cpp).
9. [X] Silent HID session (no removal event, all calls time out) stays "connected" forever → count failures, reopen.

## Fidelity
10. ✔ [A][X] Gesture: drop first raw-XY sample of each hold (OpenLogi session/gesture/accum.rs:35 — it carries
    the return stroke), keep residual travel / pace repeated desktop switches (Options+ preset: 400 ms).
11. ✔ [A] 0x2121 SetWheelMode sends 1 byte; Options+ echoes bytes 1–2 (priority/rate) — OpenLogi
    hires_wheel.rs:215. [X] Reverse-scroll toggle also rewrites SmartShift mode (undoes a free-spin set by the button).
12. [X][A][C] Smooth scroll: add scroll/momentum phases (Mos ScrollPhase.swift, MMF), set point + fixed-pt deltas,
    bind glide to its target pid, display-linked/monotonic clock, no per-frame `CGEvent(source:nil)` cursor probe,
    ratchet spring-back filter (lazy-mouse ScrollFilter.swift).
13. ✔ [X][A] Battery level 0 = unknown, not 0% (Solaar hidpp20.py:2191) → no false red/alerts.
14. [C] Thumb-wheel device attribution IS possible: CGEvent field 87 = IORegistry sender ID (MMF Constants.h:298,
    EventUtility.m:112). Compare with the 2S service's registry entry ID → swipe/smoothing only for the 2S.

## Features (value/effort)
- Horizontal smooth scrolling when thumb wheel = scroll [A]; per-app thumb-wheel override [X].
- Login-item approval state + error shown [X]; skip battery poll when user idle [A].

## Not adopted
- [A] FlagsChanged/numeric-pad flag for desktop arrows: desktop switching already verified on device; keep as fallback idea only.
- [A] Re-divert budget against other HID++ tools: no other Logitech software installed.
