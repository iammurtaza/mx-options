// MX Options: a small menu bar replacement for Logi Options+ (MX Master 2S).
import AppKit
import ServiceManagement
import IOKit.hid

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private let store = ConfigStore()
    private lazy var mouse = Mouse(store: store)
    private let scroll = ScrollEngine()
    private lazy var batteryAlerts = BatteryAlerts(store: store)
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "MX Options")
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // Ask for both permissions up front: Input Monitoring (talk to the mouse) and
        // Accessibility (post swipes/shortcuts, and the thumb-wheel event tap).
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)

        batteryAlerts.start()
        handleSIGTERM()
        mouse.onChange = { [weak self] in self?.updateButton(); self?.pushScrollSettings() }
        store.onChange = { [weak self] in self?.pushScrollSettings() }
        mouse.setScreenLocked(Self.screenIsLocked())
        mouse.start()
        pushScrollSettings()
        updateButton()
        observeSystem()
        // Watchdog: picks up Accessibility being granted or revoked, and rebuilds a scroll tap macOS
        // has quietly disabled (LinearMouse checks every 10 s; this is just as cheap).
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.healthCheck() }
        }
    }

    private func healthCheck() {
        mouse.setScreenLocked(Self.screenIsLocked())   // in case a lock/unlock notification was missed
        mouse.reconcileDiverts()
        pushScrollSettings()
        scroll.checkHealth()
    }

    /// The window server's own flag; the key is only there while the screen is locked.
    private static func screenIsLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    @objc private func screenLocked() { mouse.setScreenLocked(true) }
    @objc private func screenUnlocked() { mouse.setScreenLocked(false) }

    /// Hands the scroll thread a snapshot of everything it needs; it starts/stops itself to match.
    private func pushScrollSettings() {
        let c = store.config
        let fps = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        scroll.apply(ScrollEngine.Settings(
            smoothScrolling: c.smoothScrolling, speed: c.scrollSpeed, acceleration: c.scrollAcceleration,
            phases: c.smoothScrollPhases, excludedApps: Set(c.smoothScrollingExcludedApps),
            thumbWheel: c.thumbWheel, thumbWheelApps: c.thumbWheelApps, thumbWheelReversed: c.thumbWheelReversed,
            deviceID: mouse.device?.serviceID ?? 0, frameInterval: 1.0 / Double(min(max(fps, 60), 120))))
    }

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouse.systemWillSleep() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.mouse.systemDidWake()
                    self?.healthCheck()
                }
            }
        }
        // Delivered immediately: by default these are held back while an app isn't active, and we never are.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(screenLocked), name: Notification.Name("com.apple.screenIsLocked"),
                                object: nil, suspensionBehavior: .deliverImmediately)
        distributed.addObserver(self, selector: #selector(screenUnlocked), name: Notification.Name("com.apple.screenIsUnlocked"),
                                object: nil, suspensionBehavior: .deliverImmediately)
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.healthCheck() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushScrollSettings() }   // refresh rate may have changed
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var replied = false
        let reply = { if !replied { replied = true; NSApp.reply(toApplicationShouldTerminate: true) } }
        Task { @MainActor in
            await self.mouse.shutdown()
            reply()
        }
        Task { @MainActor in  // never hang on quit: give up after 4 s
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            reply()
        }
        return .terminateLater
    }

    private var sigterm: DispatchSourceSignal?

    private func handleSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Not NSApp.terminate directly: this handler runs inside a main-queue drain, and terminate's
        // nested event loop would then block the MainActor work that restores the buttons (deadlock).
        src.setEventHandler { NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0) }
        src.resume()
        sigterm = src
    }

    private func updateButton() {
        guard let b = mouse.battery else { statusItem.button?.title = ""; return }
        // Just the mouse icon normally; the level appears next to it only once it's low (≤ 20%).
        // The menu always shows the exact level.
        if b.level <= 20 {
            let text = " \(b.level)%" + (b.charging ? "⚡︎" : "")
            let low = !b.charging && b.level <= 10
            statusItem.button?.attributedTitle = NSAttributedString(
                string: text, attributes: low ? [.foregroundColor: NSColor.systemRed] : [:])
        } else {
            statusItem.button?.title = ""
        }
        batteryAlerts.update(level: b.level, charging: b.charging, deviceName: mouse.device?.name ?? "Mouse")
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        Task { await mouse.refresh() }
        healthCheck()   // e.g. Accessibility was just granted
        menu.removeAllItems()
        let c = store.config

        menu.addItem(info(mouse.status))
        if let b = mouse.battery {
            menu.addItem(info("Battery \(b.level)%" + (b.charging ? " (charging)" : "")))
        }
        for warning in warnings() { menu.addItem(warning) }
        menu.addItem(.separator())

        // Pointer speed
        var dpis = [400, 800, 1000, 1200, 1500, 1750, 2000, 2500, 3000, 4000].filter { mouse.dpiRange.contains($0) }
        if !dpis.contains(c.dpi) { dpis = (dpis + [c.dpi]).sorted() }
        menu.addItem(submenu("Pointer speed: \(c.dpi) DPI", dpis.map { dpi in
            item("\(dpi) DPI", checked: dpi == c.dpi) { [weak self] in
                self?.store.update { $0.dpi = dpi }; Task { await self?.mouse.applyDPI() }
            }
        }))

        // Scroll wheel
        let modes = [("SmartShift (switches to free-spin when flicked)", "smartShift"),
                     ("Always ratchet", "ratchet"), ("Always free-spin", "freeSpin")]
        var wheelItems: [NSMenuItem] = [
            item("Reverse scroll direction (this mouse only)", checked: c.wheelReversed) { [weak self] in
                self?.store.update { $0.wheelReversed.toggle() }; Task { await self?.mouse.applyInvert() }
            },
            .separator(),
        ]
        wheelItems.append(item("Smooth scrolling", checked: c.smoothScrolling) { [weak self] in
            self?.store.update { $0.smoothScrolling.toggle() }
        })
        if c.smoothScrolling {
            let speeds: [(String, Double)] = [("Slow", 0.6), ("Normal", 1.0), ("Fast", 1.5), ("Faster", 2.2), ("Fastest", 3.2)]
            let nearest = speeds.min { abs($0.1 - c.scrollSpeed) < abs($1.1 - c.scrollSpeed) }?.1
            for (label, v) in speeds {
                wheelItems.append(item("  Speed: \(label)", checked: v == nearest) { [weak self] in
                    self?.store.update { $0.scrollSpeed = v }
                })
            }
            wheelItems.append(item("  Speed up quick flicks", checked: c.scrollAcceleration) { [weak self] in
                self?.store.update { $0.scrollAcceleration.toggle() }
            })
            wheelItems.append(item("  Trackpad-style scroll phases (try if an app scrolls oddly)", checked: c.smoothScrollPhases) {
                [weak self] in self?.store.update { $0.smoothScrollPhases.toggle() }
            })
            if let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
               id != Bundle.main.bundleIdentifier {
                let name = app.localizedName ?? id
                let on = !c.smoothScrollingExcludedApps.contains(id)
                wheelItems.append(item("  Smooth scrolling in \(name)", checked: on) { [weak self] in
                    self?.store.update { cfg in
                        if on { cfg.smoothScrollingExcludedApps.append(id) }
                        else { cfg.smoothScrollingExcludedApps.removeAll { $0 == id } }
                    }
                })
            }
        } else {
            wheelItems.append(info("  Speed: System Settings › Mouse › Scrolling speed"))
        }
        wheelItems.append(.separator())
        wheelItems += modes.map { label, id in
            item(label, checked: c.wheelMode == id) { [weak self] in
                self?.store.update { $0.wheelMode = id }; Task { await self?.mouse.applyWheelMode() }
            }
        }
        wheelItems.append(.separator())
        wheelItems.append(info("SmartShift sensitivity"))
        let thresholds = [(5, "switches very easily"), (8, ""), (11, "your Options+ setting"), (16, "Logitech default"),
                          (24, ""), (32, "needs a hard flick")]
        for (t, note) in thresholds {
            wheelItems.append(item("  Threshold \(t)" + (note.isEmpty ? "" : " — \(note)"), checked: c.smartShiftThreshold == t) {
                [weak self] in
                self?.store.update { $0.smartShiftThreshold = t; $0.wheelMode = "smartShift" }
                Task { await self?.mouse.applyWheelMode() }
            })
        }
        wheelItems.append(.separator())
        wheelItems.append(info("The button behind the wheel toggles ratchet/free-spin"))
        menu.addItem(submenu("Scroll wheel", wheelItems))

        menu.addItem(.separator())

        // Buttons
        menu.addItem(actionMenu("Back button", c.back) { v in { $0.back = v } })
        menu.addItem(actionMenu("Forward button", c.forward) { v in { $0.forward = v } })
        menu.addItem(submenu("Gesture button", [
            actionMenu("Click", c.gestureClick) { v in { $0.gestureClick = v } },
            actionMenu("Hold + move up", c.gestureUp) { v in { $0.gestureUp = v } },
            actionMenu("Hold + move down", c.gestureDown) { v in { $0.gestureDown = v } },
            actionMenu("Hold + move left", c.gestureLeft) { v in { $0.gestureLeft = v } },
            actionMenu("Hold + move right", c.gestureRight) { v in { $0.gestureRight = v } },
        ]))
        var thumbItems: [NSMenuItem] = [
            item("Swipe between pages", checked: c.thumbWheel == "swipePages") { [weak self] in
                self?.store.update { $0.thumbWheel = "swipePages" }
            },
            item("Horizontal scroll", checked: c.thumbWheel == "scroll") { [weak self] in
                self?.store.update { $0.thumbWheel = "scroll" }
            },
            .separator(),
            item("Reverse swipe direction", checked: c.thumbWheelReversed) { [weak self] in
                self?.store.update { $0.thumbWheelReversed.toggle() }
            },
        ]
        if let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
           id != Bundle.main.bundleIdentifier {
            let current = c.thumbWheelApps[id]
            let choices: [(String, String?)] = [("Same as above", nil), ("Swipe between pages", "swipePages"),
                                                ("Horizontal scroll", "scroll")]
            thumbItems.append(.separator())
            thumbItems.append(submenu("In \(app.localizedName ?? id)", choices.map { label, value in
                item(label, checked: current == value) { [weak self] in
                    self?.store.update { $0.thumbWheelApps[id] = value }
                }
            }))
        }
        menu.addItem(submenu("Thumb wheel", thumbItems))

        menu.addItem(.separator())
        menu.addItem(loginItem())
        menu.addItem(item("Edit config file…") { NSWorkspace.shared.open(ConfigStore.url) })
        menu.addItem(item("Reload config file") { [weak self] in
            self?.store.reload(); self?.mouse.startConfigure()
        })
        menu.addItem(.separator())
        menu.addItem(item("Quit MX Options") { NSApp.terminate(nil) })
    }

    // MARK: Open at login

    private var loginError: String?

    /// Shows the real state, including "waiting for your approval" (lazy-mouse LoginItem.swift does the same).
    private func loginItem() -> NSMenuItem {
        let service = SMAppService.mainApp
        switch service.status {
        case .enabled:
            return item("Open at login", checked: true) { [weak self] in
                do { try service.unregister(); self?.loginError = nil } catch { self?.loginError = error.localizedDescription }
            }
        case .requiresApproval:
            return item("Open at login: approve MX Options in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
        default:
            return item("Open at login", checked: false) { [weak self] in
                do {
                    try service.register()
                    self?.loginError = nil
                    if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                } catch {
                    self?.loginError = error.localizedDescription
                }
            }
        }
    }

    private func warnings() -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        if let e = store.loadError { out.append(info("⚠︎ " + e)) }
        if let e = store.saveError { out.append(info("⚠︎ " + e)) }
        if let p = mouse.applyProblem { out.append(info("⚠︎ " + p)) }
        if let e = loginError { out.append(info("⚠︎ Open at login: " + e)) }
        if Self.optionsPlusRunning() {
            out.append(info("⚠︎ Logi Options+ is running: buttons may conflict"))
        }
        if !AXIsProcessTrusted() {
            out.append(item(mouse.buttonsHeldNative ? "⚠︎ Buttons are native until Accessibility is granted…"
                                                     : "⚠︎ Grant Accessibility (needed for actions)…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            })
        }
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            out.append(item("⚠︎ Grant Input Monitoring (needed to talk to the mouse)…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
            })
        }
        return out
    }

    private static func optionsPlusRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.executableURL?.lastPathComponent == "logioptionsplus_agent" || $0.bundleIdentifier == "com.logi.optionsplus"
        }
    }

    // MARK: Menu helpers

    private func actionMenu(_ title: String, _ current: String,
                            _ setter: @escaping (String) -> (inout Config) -> Void) -> NSMenuItem {
        var items = Actions.catalog.map { a in
            item(a.label, checked: a.id == current) { [weak self] in
                self?.store.update(setter(a.id)); Task { await self?.mouse.applyDiverts() }
            }
        }
        if !Actions.catalog.contains(where: { $0.id == current }) {
            items.append(.separator())
            items.append(item(Actions.label(current), checked: true) {})
        }
        return submenu("\(title): \(Actions.label(current))", items)
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        items.forEach { sub.addItem($0) }
        parent.submenu = sub
        return parent
    }

    private func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func item(_ title: String, checked: Bool = false, _ run: @escaping () -> Void) -> NSMenuItem {
        let i = ClosureItem(title: title, run: run)
        i.state = checked ? .on : .off
        return i
    }
}

private final class ClosureItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
