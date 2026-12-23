// What each mapped action does. The recipes were taken from what Logi Options+ itself
// posts (recorded with probe/ --record on 2026-12-06), so behaviour matches what you had.
import AppKit
import CoreGraphics

enum Actions {
    /// Menu label → action id. "shortcut:cmd+shift+4" style ids are also accepted (config file).
    static let catalog: [(label: String, id: String)] = [
        ("Swipe back", "swipeBack"), ("Swipe forward", "swipeForward"),
        ("Mission Control", "missionControl"), ("App Exposé", "appExpose"),
        ("Launchpad", "launchpad"), ("Show desktop", "showDesktop"),
        ("Desktop to the left", "desktopLeft"), ("Desktop to the right", "desktopRight"),
        ("Mouse button 4", "mouseButton4"), ("Mouse button 5", "mouseButton5"),
        ("Middle click", "middleClick"), ("Do nothing", "none"),
    ]

    static func label(_ id: String) -> String {
        catalog.first { $0.id == id }?.label ?? (id.hasPrefix("shortcut:") ? "Shortcut " + id.dropFirst(9) : id)
    }

    static func perform(_ id: String) {
        switch id {
        case "swipeBack": navigationSwipe(4)
        case "swipeForward": navigationSwipe(8)
        case "missionControl": dock("com.apple.expose.awake")
        case "appExpose": dock("com.apple.expose.front.awake")
        case "launchpad": dock("com.apple.launchpad.toggle")
        case "showDesktop": dock("com.apple.showdesktop.awake")
        case "desktopLeft": symbolicHotKey(79, fallbackKey: 123)   // "Move left a space"
        case "desktopRight": symbolicHotKey(81, fallbackKey: 124)  // "Move right a space"
        case "mouseButton4": mouseButton(3)
        case "mouseButton5": mouseButton(4)
        case "middleClick": mouseButton(2)
        case "none", "": break
        default:
            if id.hasPrefix("shortcut:") { shortcut(String(id.dropFirst(9))) } else { mxLog("unknown action \(id)") }
        }
    }

    // MARK: Navigation swipe (what Safari/Finder/Chrome treat as a two-finger swipe back/forward)
    // Two gesture events (type 29): began, then ended with the direction.
    // Field 110 = HID event type 16 (navigation swipe); 115/117/164 = direction (4 left/back, 8 right/forward);
    // 132/134 = phase (1 began, 4 ended); 138 = 3. Integer fields only, as Options+ does.
    static func navigationSwipe(_ direction: Int64) {
        post(gesture: [(110, 16), (132, 1), (134, 1), (138, 3)])
        post(gesture: [(110, 16), (115, direction), (117, direction), (132, 4), (134, 4), (138, 3), (164, direction)])
    }

    private static func post(gesture fields: [(UInt32, Int64)]) {
        guard let e = CGEvent(source: nil), let type = CGEventType(rawValue: 29) else { return }
        e.type = type
        for (f, v) in fields { if let field = CGEventField(rawValue: f) { e.setIntegerValueField(field, value: v) } }
        e.post(tap: .cghidEventTap)
    }

    // MARK: Dock (private CoreDock API, the same call Options+ imports)
    private typealias CoreDockSendNotification = @convention(c) (CFString, Int32) -> Void
    private static let coreDockSend: CoreDockSendNotification? = {
        let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification")  // RTLD_DEFAULT
            ?? dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
                .flatMap { dlsym($0, "CoreDockSendNotification") }
        return sym.map { unsafeBitCast($0, to: CoreDockSendNotification.self) }
    }()

    static func dock(_ name: String) {
        guard let send = coreDockSend else { mxLog("CoreDockSendNotification unavailable"); return }
        send(name as CFString, 0)
    }

    // MARK: Keyboard
    /// Uses the shortcut configured in System Settings > Keyboard > Shortcuts > Mission Control, like Options+.
    static func symbolicHotKey(_ id: Int, fallbackKey: CGKeyCode) {
        var key = fallbackKey
        var flags: UInt64 = 0x840000  // control + fn (arrow keys carry fn)
        if let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"),
           let entry = all[String(id)] as? [String: Any] {
            // The user changed this shortcut. If it's disabled or unassigned, sending a key would only
            // reach the focused app as a stray keystroke, so do nothing.
            let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int).map { $0 != 0 } ?? true)
            guard enabled, let value = entry["value"] as? [String: Any], let p = value["parameters"] as? [Int],
                  p.count == 3, p[1] != 65535, let k = CGKeyCode(exactly: p[1]), let f = UInt64(exactly: p[2]) else {
                mxLog("desktop-switch shortcut \(id) is disabled or unusable in System Settings")
                return
            }
            key = k; flags = f
        }
        postKey(key, flags: CGEventFlags(rawValue: flags))
    }

    static func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
        "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111, "home": 115, "pageup": 116, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// "cmd+shift+4", "ctrl+left", "cmd+[" … Strict: any unknown part, or anything but exactly one key,
    /// rejects the whole shortcut (a typo like "cmd+shfit+q" must not turn into ⌘Q).
    static func shortcut(_ spec: String) {
        var flags: CGEventFlags = []
        var keys: [CGKeyCode] = []
        for part in spec.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
            switch part.trimmingCharacters(in: .whitespaces) {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            case let k:
                guard let code = keyCodes[k] else { mxLog("can't parse shortcut \(spec): unknown \"\(k)\""); return }
                keys.append(code)
            }
        }
        guard keys.count == 1, let k = keys.first else { mxLog("can't parse shortcut \(spec): needs exactly one key"); return }
        if (123...126).contains(k) { flags.insert(.maskSecondaryFn) }
        postKey(k, flags: flags)
    }

    // MARK: Mouse buttons
    static func mouseButton(_ number: Int64) {
        let loc = CGEvent(source: nil)?.location ?? .zero
        guard let button = CGMouseButton(rawValue: UInt32(number)) else { return }
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: loc, mouseButton: button)
            e?.setIntegerValueField(.mouseEventButtonNumber, value: number)
            e?.post(tap: .cghidEventTap)
        }
    }
}
