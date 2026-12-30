# Review: M720 Triathlon + Unifying receiver support, and two small fixes

READ-ONLY. Do not edit, build, run the app or control the screen. Use only file reading tools or single simple commands (ls, cat, grep, rg, find, sed -n), no pipes, redirects or chained commands.

App: /Users/murtazahasan/vibe/mx-options/app/Sources (Swift menu bar app; it handled one Bluetooth MX Master 2S before).
Diff: /Users/murtazahasan/vibe/mx-options/review/round6-m720.diff. Old sources: /Users/murtazahasan/vibe/mx-options/backup/app-3fd3884-sources
Protocol references: /private/tmp/claude-501/s/948774712224/scratchpad/refs/solaar and .../refs/logiops (M720 dumps: solaar/docs/devices/M720*.txt)

What changed:
1. Mouse.swift was split: Mice.swift owns the HID manager, sleep/wake/lock/quit and one Mouse per connected mouse.
2. MouseModel describes the 2S and M720 (gesture CID 0xD0, 0x2205 pointer speed, no DPI/SmartShift, wheel tilt).
3. Receiver.swift: Unifying receiver (C52B, C532): one input callback, slot routing, 0x41 link notices, 0x8F delivery errors. HIDPPDevice has an index and an optional receiver.
4. Scroll.swift: several mice; software wheel reversal when the mouse lacks 0x2121; tilt = one swipe per tilt; acceleration resets when the spot changes.
5. Battery.swift: per mouse; alerts when unplugged at or below a threshold.

The M720 and the receiver could NOT be tested on hardware, so correctness of the protocol and state handling matters most.
Focus on: (a) regressions for the Bluetooth 2S; (b) wrong bytes, offsets, function numbers or matching for the receiver/M720; (c) lost, duplicate or stuck sessions on reconnect, Easy-Switch between Bluetooth and receiver, a sleeping mouse, lock/unlock, wake, unplugging the receiver; (d) threading and lifetime of callbacks; (e) quit restoring buttons within 4 s.

Report only real defects, most severe first: file:line, concrete scenario, fix, confidence. No style notes, no speculative hardening. If something is fine, say so in one line. Under 700 words.
