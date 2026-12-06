// Settings, stored as JSON in ~/Library/Application Support/MX Options/config.json.
// Defaults are the values migrated from your Logi Options+ setup (2026-12-06):
// DPI 1750, SmartShift on with threshold 11 ("sensitivity 85"), back/forward = swipe gestures,
// gesture button = window navigation, thumb wheel = swipe between pages.
import Foundation
import os

/// Unified log, readable with: /usr/bin/log show --predicate 'subsystem == "local.mx-options.app"' --last 10m
private let logger = Logger(subsystem: "local.mx-options.app", category: "app")
func mxLog(_ message: String) { logger.notice("\(message, privacy: .public)") }

struct Config: Codable, Equatable {
    var dpi = 1750
    var wheelMode = "smartShift"      // smartShift | ratchet | freeSpin
    var smartShiftThreshold = 11      // 1…254; higher = needs a faster flick to free-spin. Device default 16.
    var wheelReversed = false         // invert the main wheel in the mouse firmware (trackpad unaffected)
    var smoothScrolling = true        // Options+ had smooth scrolling on ("isSmooth": true)
    var scrollSpeed = 1.0             // smooth-scrolling distance per notch, × 40 px
    var scrollAcceleration = true     // quick flicks / free-spin scroll further
    var smoothScrollPhases = false    // label glides with trackpad scroll phases (began/changed/ended), like Mos's option
    // Apps that get plain notched scrolling instead. Terminals: programs inside them (tmux, Herdr, vim,
    // less…) turn every scroll event into a wheel step, so a smooth glide becomes a burst of jumps.
    var smoothScrollingExcludedApps = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
                                       "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
                                       "dev.warp.Warp-Stable"]
    var lowBatteryAlerts = [20, 5]    // notify when the battery drops to these levels (%)
    var back = "swipeBack"
    var forward = "swipeForward"
    var gestureClick = "missionControl"
    var gestureUp = "missionControl"
    var gestureDown = "appExpose"
    var gestureLeft = "desktopLeft"
    var gestureRight = "desktopRight"
    var gestureThreshold = 250        // raw sensor counts the mouse must move while the gesture button is held
    var thumbWheel = "swipePages"     // swipePages | scroll
    var thumbWheelReversed = false
    var thumbWheelApps: [String: String] = [:]   // bundle id → swipePages | scroll, overriding thumbWheel

    init() {}

    // Missing keys fall back to defaults, so older config files keep working.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        func get<T: Decodable>(_ k: CodingKeys, _ def: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? def }
        dpi = try get(.dpi, d.dpi)
        wheelMode = try get(.wheelMode, d.wheelMode)
        smartShiftThreshold = try get(.smartShiftThreshold, d.smartShiftThreshold)
        wheelReversed = try get(.wheelReversed, d.wheelReversed)
        smoothScrolling = try get(.smoothScrolling, d.smoothScrolling)
        scrollSpeed = try get(.scrollSpeed, d.scrollSpeed)
        scrollAcceleration = try get(.scrollAcceleration, d.scrollAcceleration)
        smoothScrollPhases = try get(.smoothScrollPhases, d.smoothScrollPhases)
        smoothScrollingExcludedApps = try get(.smoothScrollingExcludedApps, d.smoothScrollingExcludedApps)
        lowBatteryAlerts = try get(.lowBatteryAlerts, d.lowBatteryAlerts)
        back = try get(.back, d.back)
        forward = try get(.forward, d.forward)
        gestureClick = try get(.gestureClick, d.gestureClick)
        gestureUp = try get(.gestureUp, d.gestureUp)
        gestureDown = try get(.gestureDown, d.gestureDown)
        gestureLeft = try get(.gestureLeft, d.gestureLeft)
        gestureRight = try get(.gestureRight, d.gestureRight)
        gestureThreshold = try get(.gestureThreshold, d.gestureThreshold)
        thumbWheel = try get(.thumbWheel, d.thumbWheel)
        thumbWheelReversed = try get(.thumbWheelReversed, d.thumbWheelReversed)
        thumbWheelApps = try get(.thumbWheelApps, d.thumbWheelApps)
    }
}

@MainActor
final class ConfigStore {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MX Options/config.json")
    private(set) var config = Config()
    private(set) var loadError: String?
    /// Called after every change (menu or reload), so running parts can pick up new values.
    var onChange: () -> Void = {}

    init() { reload() }

    func reload() {
        loadError = nil
        guard FileManager.default.fileExists(atPath: Self.url.path) else { save(); return }  // first run: write defaults
        guard let data = try? Data(contentsOf: Self.url) else { loadError = "can't read config.json"; return }
        do { config = try JSONDecoder().decode(Config.self, from: data); save() }  // save() adds any new keys
        catch { loadError = "config.json has an error; using last good settings" }
        onChange()
    }

    func update(_ change: (inout Config) -> Void) {
        change(&config)
        save()
        onChange()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? enc.encode(config).write(to: Self.url, options: .atomic)
    }
}
