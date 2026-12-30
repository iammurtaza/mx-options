// Low-battery notifications. The 2S reports battery in coarse steps (e.g. 100/50/20/5 %), so with the
// default thresholds [20, 5] you get one heads-up at 20% and a final warning at 5%.
// Alerts fire when the level drops past a threshold while discharging (not for the level seen at
// launch, unless that is already at or below the lowest threshold), and when the mouse is unplugged
// while still at or below one.
import Foundation
import UserNotifications

@MainActor
final class BatteryAlerts {
    private let store: ConfigStore
    private var last: [String: (level: Int, charging: Bool)] = [:]   // by Mouse.batteryID

    init(store: ConfigStore) { self.store = store }

    func start() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func update(_ id: String, level: Int, charging: Bool, deviceName: String, rechargeable: Bool) {
        let previous = last[id]
        last[id] = (level, charging)
        guard Self.shouldAlert(level: level, charging: charging, previous: previous, thresholds: store.config.lowBatteryAlerts)
        else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(deviceName) battery low"
        content.body = "\(level)% left. " + (rechargeable ? "Charge it" : "Change the battery") + (level <= 5 ? " now." : " soon.")
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "mx-options-battery-\(id)", content: content, trigger: nil))
    }

    nonisolated static func shouldAlert(level: Int, charging: Bool, previous: (level: Int, charging: Bool)?, thresholds: [Int]) -> Bool {
        guard !charging else { return false }
        guard let previous else { return thresholds.min().map { level <= $0 } ?? false }
        if previous.charging { return thresholds.contains { level <= $0 } }   // unplugged too early
        return thresholds.contains { level <= $0 && previous.level > $0 }
    }
}
