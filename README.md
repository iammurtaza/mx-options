# MX Options

A small native macOS menu bar app that replaces Logitech Options+ for an **MX Master 2S over Bluetooth LE**.
One process, ~25 MB, no updater, no telemetry. Swift + AppKit + IOKit, ~1,500 lines, no dependencies.

## What it does
- **Buttons** (HID++ 2.0 `0x1B04` diversion): back/forward → swipe back/forward; gesture button →
  click / hold-and-move up, down, left, right (Mission Control, App Exposé, switch desktops, shortcuts…).
- **Pointer speed** (`0x2201` DPI), **SmartShift** (`0x2110`) with sensitivity, ratchet/free-spin,
  **reverse wheel** in firmware (`0x2121`, trackpad unaffected).
- **Smooth scrolling** for the 2S only (other mice and trackpads untouched), speed + flick acceleration,
  per-app opt-out (terminals by default), optional trackpad-style scroll phases.
- **Thumb wheel** → swipe between pages or (smooth) horizontal scroll, with per-app overrides.
- **Battery** in the menu bar plus low-battery notifications.
- Restores the mouse's native buttons on quit; recovers after sleep/wake, reconnects and permission changes.

## Build & install
```sh
cd app && ./build.sh --install     # → ~/Applications/MX Options.app
```
Needs macOS 13+, Xcode command line tools, and ideally an Apple Development signing identity (so the
Input Monitoring and Accessibility grants survive rebuilds). Grant both permissions on first launch.
Settings live in `~/Library/Application Support/MX Options/config.json` (also editable from the menu).
Logs: `/usr/bin/log show --predicate 'subsystem == "local.mx-options.app"' --last 10m`

## Layout
- `app/Sources/` — `HIDPP.swift` (transport), `Mouse.swift` (device, settings, buttons, gestures),
  `Scroll.swift` (event tap on its own thread: smooth scrolling + thumb wheel), `Actions.swift`, `App.swift` (menu),
  `Config.swift`, `Battery.swift`.
- `probe/` — read-only HID++ probe and event recorder used to capture how Options+ behaved.
- `uninstall/` — scripts used to remove Logi Options+ and older Logitech software.
- `review/` — review briefs and findings from Claude, Codex and Antigravity review rounds.

## Prior art
lazy-mouse (MIT), OpenLogi, Mouser, LinearMouse, Mac Mouse Fix, Mos, Solaar and logiops informed the HID++
details and techniques; references are cited in the code comments. No code was copied.
