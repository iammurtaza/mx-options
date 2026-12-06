// Low-battery notifications. The 2S reports battery in coarse steps (e.g. 100/50/20/5 %), so with the
// default thresholds [20, 5] you get one heads-up at 20% and a final warning at 5%.
// Alerts fire when the level drops past a threshold while discharging (not for the level seen at
// launch, unless that is already at or below the lowest threshold).
import Foundation
import UserNotifications

@MainActor
final class BatteryAlerts {
    private let store: ConfigStore
    private var lastLevel: Int?
    private var lastCharging = false

    init(store: ConfigStore) { self.store = store }

    func start() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func update(level: Int, charging: Bool, deviceName: String) {
        defer { lastLevel = level; lastCharging = charging }
        guard !charging, lastLevel != level || lastCharging else { return }
        let thresholds = store.config.lowBatteryAlerts
        let crossed: Int?
        if let previous = lastLevel, !lastCharging {
            crossed = thresholds.filter { level <= $0 && previous > $0 }.min()
        } else if lastLevel == nil, let lowest = thresholds.min(), level <= lowest {
            crossed = lowest
        } else {
            crossed = nil
        }
        guard crossed != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(deviceName) battery low"
        content.body = level <= 5 ? "\(level)% left. Charge it now." : "\(level)% left. Charge it soon."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "mx-options-battery", content: content, trigger: nil))
    }
}
