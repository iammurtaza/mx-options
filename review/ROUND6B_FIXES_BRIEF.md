# Re-review: fixes for your round 6 findings

READ-ONLY. Do not edit, build, run the app or control the screen.
Sources: /Users/murtazahasan/vibe/mx-options/app/Sources. Your findings: review/codex-round6-review.md; Antigravity's: review/antigravity-round6-review.md. Full diff against HEAD: review/round6-m720-final.diff.

Fixes: one session per connection instead of per model (Mice.swift attach/receiverReported/detach); receiver enumerate() retries until confirmed, and 0x8F code 0x08 drops the slot (Receiver.swift); mice sharing a receiver reverse the wheel the same way (reversesInTap, sharedWheelChanged, reconcileInvert); thumb/tilt state per device and opposite tilts accepted (Scroll.swift); battery wording and per-connection battery ids.
Finding 1 (quit during a reopen) is deliberately not fixed.

Report only real defects introduced by or left in these fixes: file:line, concrete scenario, fix, confidence. Check especially ghost or duplicate sessions, enumerate loops, and regressions for one Bluetooth 2S. If there are none, say so. Under 350 words.
