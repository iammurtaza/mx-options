// Finds the supported mice and keeps one Mouse per connected one. Owns the HID manager and everything
// that concerns all mice at once: permission, sleep/wake, screen lock, quitting.
import Foundation
import IOKit.hid
import ApplicationServices

@MainActor
final class Mice {
    let store: ConfigStore
    var onChange: () -> Void = {}

    /// One per connection. A mouse that reconnects or moves between Bluetooth and a receiver can briefly
    /// have two, until the old connection's own removal arrives.
    private(set) var mice: [Mouse] = []
    /// What to show while no mouse is connected.
    private(set) var status = "Looking for mouse…" { didSet { if status != oldValue { mxLog("status: \(status)") } } }

    private var receivers: [Receiver] = []
    private(set) var closing = false
    private(set) var screenLocked = false
    private var batteryTimer: Timer?
    private var lastReopen = -Double.infinity

    init(store: ConfigStore) { self.store = store }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }  // monotonic

    func start() {
        openManager()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Don't wake an idle mouse just to poll; it reports battery changes itself.
                let anyInput = CGEventType(rawValue: ~0)!
                guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 900 else { return }
                self?.refresh()
            }
        }
    }

    // MARK: All mice

    func refresh() { for m in mice { Task { await m.refresh() } } }
    func startConfigure() { for m in mice { m.startConfigure() } }
    func reconcileDiverts() { for m in mice { m.reconcileDiverts() } }

    /// Runs one of Mouse's apply… methods on every connected mouse, independently of each other.
    func apply(_ op: @escaping @MainActor (Mouse) async -> Bool) {
        for m in mice { Task { _ = await op(m) } }
    }

    /// Quitting: every mouse gets its buttons back, at the same time, so a silent one can't use up the
    /// other's share of the quit deadline.
    func shutdown() async {
        closing = true
        let restores = mice.map { m in Task { await m.shutdown() } }
        for r in restores { await r.value }
    }

    // MARK: HID manager

    /// A HID manager, its own HID thread, and the context its callbacks carry; created, used and closed
    /// only on that thread.
    private final class ManagerHandle: @unchecked Sendable {
        let manager: IOHIDManager
        let thread: HIDThread
        let generation: Int
        unowned let mice: Mice   // the app's one Mice outlives every manager
        init(_ m: IOHIDManager, _ thread: HIDThread, _ generation: Int, _ mice: Mice) {
            manager = m; self.thread = thread; self.generation = generation; self.mice = mice
        }
    }
    private var manager: ManagerHandle?
    private var managerGeneration = 0

    /// HID thread: a HID manager with matching and callbacks, not yet opened or scheduled. Closing a
    /// manager drops all of that, so every (re)open starts from a fresh one. Callbacks inspect the device
    /// here and hand the result to the main actor, tagged with the manager's generation so a replaced
    /// manager's are dropped.
    nonisolated private static func makeManager(_ thread: HIDThread, _ generation: Int, _ mice: Mice) -> ManagerHandle {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        var supported = MouseModel.all.map { [kIOHIDVendorIDKey: kLogitechVID, kIOHIDProductIDKey: $0.productID] }
        // Only a receiver's HID++ interface, not its keyboard and pointer ones.
        supported += Receiver.productIDs.map {
            [kIOHIDVendorIDKey: kLogitechVID, kIOHIDProductIDKey: $0, kIOHIDDeviceUsagePageKey: 0xFF00]
        }
        IOHIDManagerSetDeviceMatchingMultiple(m, supported as CFArray)
        let h = ManagerHandle(m, thread, generation, mice)
        let ctx = Unmanaged.passUnretained(h).toOpaque()   // h lives until closeManager, after the last callback
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, dev in
            let h = Unmanaged<ManagerHandle>.fromOpaque(ctx!).takeUnretainedValue()
            guard let info = HIDPPDevice.inspect(dev, on: h.thread) else { return }
            let mice = h.mice, gen = h.generation
            onMain { mice.attach(info, generation: gen) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, dev in
            let h = Unmanaged<ManagerHandle>.fromOpaque(ctx!).takeUnretainedValue()
            let mice = h.mice, gen = h.generation, ref = UncheckedRef(dev)
            onMain { mice.detach(ref.value, generation: gen) }
        }, ctx)
        return h
    }

    /// The manager's thread: closes it (no callback runs afterwards: same thread, unscheduled first), then
    /// ends the thread. If the thread is stuck on a stalled device, it stays stuck alone.
    nonisolated private static func retire(_ h: ManagerHandle, scheduled: Bool) {
        h.thread.async {
            if scheduled { IOHIDManagerUnscheduleFromRunLoop(h.manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue) }
            IOHIDManagerClose(h.manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        h.thread.retire()
    }

    /// HID thread: the devices the manager has now.
    nonisolated private static func inspectAll(_ h: ManagerHandle) -> [HIDPPDevice.Info] {
        ((IOHIDManagerCopyDevices(h.manager) as? Set<IOHIDDevice>) ?? []).compactMap { HIDPPDevice.inspect($0, on: h.thread) }
    }

    /// Opens a fresh HID manager on a fresh HID thread (retiring any old one); if Input Monitoring isn't
    /// granted yet, keeps checking and connects by itself once it is (no relaunch needed). The IOHID work
    /// happens on the HID thread; the outcome comes back here.
    private func openManager() {
        for m in mice { m.close() }   // they belonged to the old manager
        for r in receivers { r.close() }
        mice = []
        receivers = []
        if let old = manager { Self.retire(old, scheduled: true) }
        manager = nil
        managerGeneration += 1
        let gen = managerGeneration
        let thread = HIDThread()
        thread.async { [self] in
            // Permission first, and schedule only after a successful open: a manager scheduled and then
            // unscheduled before its first enumeration ran is never freed (IOHIDManager.c).
            guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else {
                thread.retire()
                onMain { self.managerOpened(nil, gen, kIOReturnNotPermitted, []) }
                return
            }
            let h = Self.makeManager(thread, gen, self)
            let r = IOHIDManagerOpen(h.manager, IOOptionBits(kIOHIDOptionsTypeNone))
            guard r == kIOReturnSuccess else {
                Self.retire(h, scheduled: false)
                onMain { self.managerOpened(nil, gen, r, []) }
                return
            }
            IOHIDManagerScheduleWithRunLoop(h.manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            let found = Self.inspectAll(h)
            onMain { self.managerOpened(h, gen, r, found) }
        }
    }

    private func managerOpened(_ h: ManagerHandle?, _ gen: Int, _ r: IOReturn, _ found: [HIDPPDevice.Info]) {
        guard gen == managerGeneration else {   // replaced meanwhile
            if let h { Self.retire(h, scheduled: true) }
            return
        }
        if let h { manager = h; attachFound(found); return }
        status = r == kIOReturnNotPermitted ? "Needs Input Monitoring permission" : String(format: "Can't open HID (0x%08X)", r)
        onChange()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.managerGeneration == gen { self?.openManager() } }
        }
    }

    /// Attaches whatever is connected now and not attached yet, directly or behind a receiver.
    private func rescan() {
        enumerateReceivers()
        guard let h = manager else { return }
        let gen = managerGeneration
        h.thread.async { [self] in
            let found = Self.inspectAll(h)
            onMain { if gen == self.managerGeneration { self.attachFound(found) } }
        }
    }

    private func attachFound(_ found: [HIDPPDevice.Info]) {
        for info in found { attach(info, generation: managerGeneration) }
        if mice.isEmpty { status = receivers.isEmpty ? "Mouse not found (is it on and paired?)" : "Receiver found; no supported mouse is on" }
        onChange()
    }

    private func attach(_ info: HIDPPDevice.Info, generation: Int) {
        guard generation == managerGeneration, !closing else { return }
        if Receiver.productIDs.contains(info.productID) { attachReceiver(info); return }
        guard let model = MouseModel.all.first(where: { $0.productID == info.productID }),
              !mice.contains(where: { $0.device?.ref === info.ref }) else { return }
        // Perhaps it just left a receiver (Easy-Switch), which may not have noticed yet: ask.
        if mice.contains(where: { $0.model == model && $0.device?.viaReceiver == true }) { enumerateReceivers() }
        mice.append(Mouse(info, model: model, owner: self))
        onChange()
    }

    private func attachReceiver(_ info: HIDPPDevice.Info) {
        guard !receivers.contains(where: { $0.ref === info.ref }) else { return }
        mxLog("Unifying receiver found")
        let r = Receiver(info)
        r.isPaused = { [weak self] in self?.screenLocked ?? true }
        r.onDevice = { [weak self, weak r] slot, id, online, asked in
            if let self, let r { self.receiverReported(r, slot, id, online, asked) }
        }
        receivers.append(r)
    }

    private func receiverReported(_ r: Receiver, _ slot: UInt8, _ wirelessID: Int, _ online: Bool, _ asked: Bool) {
        guard !closing, receivers.contains(where: { $0 === r }) else { return }
        let known = mice.first { $0.device?.ref === r.ref && $0.device?.index == slot }
        if let known, !online || known.model.wirelessID != wirelessID { drop([known]) }
        guard online, let model = MouseModel.all.first(where: { $0.wirelessID == wirelessID }) else { return }
        if let known, known.device != nil {
            // Back on the air: it may have lost its settings. (Unless this only answers our own question.)
            if !asked { known.startConfigure() }
        } else {
            mice.append(Mouse(r.deviceInfo(slot: slot, model: model), model: model, owner: self))
            onChange()
        }
    }

    private func drop(_ gone: [Mouse]) {
        for m in gone {
            mxLog("\(m.device?.name ?? "mouse") disconnected")
            m.close()
        }
        mice.removeAll { m in gone.contains { $0 === m } }
        status = "Mouse disconnected"
        sharedWheelChanged()
        onChange()
    }

    private func detach(_ ref: IOHIDDevice, generation: Int) {
        guard generation == managerGeneration else { return }
        let gone = mice.filter { $0.device?.ref === ref }   // for a receiver, every mouse behind it
        if let i = receivers.firstIndex(where: { $0.ref === ref }) { receivers.remove(at: i).close() } else if gone.isEmpty { return }
        drop(gone)
    }

    private func enumerateReceivers() { for r in receivers { r.enumerate() } }

    // MARK: Reversing the wheel

    /// Mice behind one receiver can't be told apart in scroll events, so they must all reverse their wheel the
    /// same way: in the scroll tap as soon as one of them can't do it itself (no 0x2121), else each in firmware.
    func reversesInTap(_ m: Mouse) -> Bool {
        guard let id = m.device?.serviceID else { return false }
        return mice.contains { $0.device?.serviceID == id && $0.lacksWheelInvert }
    }

    /// A mouse told us its features, or left: mice sharing its receiver may have to switch.
    func sharedWheelChanged(by changed: Mouse? = nil) {
        for m in mice where m !== changed && m.device?.viaReceiver == true { m.reconcileInvert() }
    }

    /// A mouse stopped answering without a removal event: reopen the HID connection itself (a fresh
    /// manager) rather than wrapping the stalled handle again. That reconnects every mouse, at most once a minute.
    func reopen(because name: String) {
        guard Self.now - lastReopen > 60, !closing, !screenLocked else { return }
        lastReopen = Self.now
        mxLog("\(name) stopped answering; reconnecting")
        status = "\(name) stopped answering; reconnecting…"
        openManager()
        onChange()
    }

    // MARK: Sleep, wake and screen lock

    func systemWillSleep() { for m in mice { m.willSleep() } }

    /// After wake the BLE link may come back without a removal/arrival or a 0x1D4B request, and the
    /// mouse may have dropped our diverts. Reconfigure (or look for it again) once it has had time to reconnect.
    func systemDidWake() {
        for m in mice { m.invalidateSetup() }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !closing, !screenLocked else { return }   // still locked: the unlock takes care of it
            for m in mice { m.configureAfterWake() }
            rescan()
        }
    }

    /// While the screen is locked macOS refuses every write to the mouse (kIOReturnNotPermitted), although
    /// it stays connected and its input still arrives. That is not a dead link: stop talking to it, and
    /// catch up on unlock.
    func setScreenLocked(_ locked: Bool) {
        guard locked != screenLocked else { return }
        screenLocked = locked
        mxLog("screen \(locked ? "locked: pausing" : "unlocked: resuming")")
        for m in mice { m.screenLockChanged() }
        if !locked, !closing { rescan() }
    }
}
