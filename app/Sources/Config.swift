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
    var dpi = 1750                    // MX Master 2S
    var m720PointerSpeed = 1.0        // M720: its DPI is fixed; this multiplies the pointer speed (0.18…2)
    var m585PointerSpeed = 1.0        // M585/M590: the same
    var wheelMode = "smartShift"      // smartShift | ratchet | freeSpin
    var smartShiftThreshold = 11      // 1…254; higher = needs a faster flick to free-spin. Device default 16.
    var wheelReversed = false         // reverse the main wheel of these mice (trackpad unaffected)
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
    var thumbWheel = "swipePages"     // swipePages | scroll; also the wheel tilt of the M720 and M585/M590
    var thumbWheelReversed = false
    var thumbWheelApps: [String: String] = [:]   // bundle id → swipePages | scroll, overriding thumbWheel

    init() {}

    // Missing keys fall back to defaults, so older config files keep working.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        func get<T: Decodable>(_ k: CodingKeys, _ def: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? def }
        dpi = try get(.dpi, d.dpi)
        m720PointerSpeed = try get(.m720PointerSpeed, d.m720PointerSpeed)
        m585PointerSpeed = try get(.m585PointerSpeed, d.m585PointerSpeed)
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
    private(set) var saveError: String?
    /// The file's contents as we last loaded or wrote them; anything else on disk is an edit of yours that
    /// isn't in `config` (broken, or not reloaded yet).
    private var synced: Data?
    /// Called after every change (menu or reload), so running parts can pick up new values.
    var onChange: () -> Void = {}

    init() { reload() }

    func reload() {
        loadError = nil
        guard FileManager.default.fileExists(atPath: Self.url.path) else { save(); return }  // first run: write defaults
        let using = synced == nil ? "default" : "last good"
        guard let data = try? Data(contentsOf: Self.url) else { loadError = "Can't read config.json; using \(using) settings"; return }
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
            synced = data
            save()   // adds any new keys
        } catch { loadError = "config.json has an error; using \(using) settings" }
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
        do {
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try enc.encode(config)
            let kept = try keepUnloadedEdits()
            do { try data.write(to: Self.url, options: .atomic) } catch {
                if let kept { try? FileManager.default.moveItem(at: kept, to: Self.url) }   // put it back
                throw error
            }
            if let kept {
                loadError = "Your edited config.json wasn't loaded; it was kept as \(kept.lastPathComponent)"
                mxLog("kept an edited config.json as \(kept.lastPathComponent)")
            }
            synced = data
            saveError = nil
        } catch {
            saveError = "Can't save settings: \(error.localizedDescription)"
            mxLog("saving config.json failed: \(error)")
        }
    }

    /// Moves a config.json that holds edits we haven't loaded out of the way instead of overwriting it, and
    /// returns where it went. If that fails, nothing is written.
    private func keepUnloadedEdits() throws -> URL? {
        guard FileManager.default.fileExists(atPath: Self.url.path), (try? Data(contentsOf: Self.url)) != synced || synced == nil
        else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let kept = Self.url.deletingLastPathComponent().appendingPathComponent("config.edited-\(f.string(from: Date())).json")
        try FileManager.default.moveItem(at: Self.url, to: kept)
        return kept
    }
}
