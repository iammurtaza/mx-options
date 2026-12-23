// Finds the mouse, applies settings, diverts buttons and turns HID++ notifications into actions.
import Foundation
import IOKit.hid
import ApplicationServices

// MX Master 2S control ids (0x1B04), read from the device by probe/.
enum CID {
    static let back: UInt16 = 0x53, forward: UInt16 = 0x56, gesture: UInt16 = 0xC3, modeShift: UInt16 = 0xC4
}

/// Carries a CF object across to the main actor (CF objects are thread-safe to retain and compare).
struct UncheckedRef<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

// setCidReporting flag bits (Logitech 0x1B04 v4; also documented by lazy-mouse/Solaar):
// divert 0x01, dvalid 0x02, persist 0x04, pvalid 0x08, rawXY 0x10, rvalid 0x20.
private enum Divert {
    static let on: UInt8 = 0x03            // divert + dvalid
    static let onWithRawXY: UInt8 = 0x33   // + rawXY + rvalid (gesture button movement)
    static let onNoRawXY: UInt8 = 0x23     // divert, explicitly without raw XY (click-only gesture button)
    static let off: UInt8 = 0x22           // dvalid + rvalid with both bits clear → native behaviour
    static let offNotPersistent: UInt8 = 0x2A  // also clears a persistent divert (pvalid, persist 0)
}

@MainActor
final class Mouse {
    /// MX Master 2S over Bluetooth LE. Other Logitech devices (e.g. an M720 or M585) are ignored,
    /// so they never receive settings or button diverts meant for the 2S.
    static let supportedProductIDs: Set<Int> = [0xB019]

    let store: ConfigStore
    var onChange: () -> Void = {}

    private(set) var device: HIDPPDevice?
    private(set) var status = "Looking for mouse…" { didSet { if status != oldValue { mxLog("status: \(status)") } } }
    private(set) var battery: (level: Int, charging: Bool)?
    private(set) var dpiRange: ClosedRange<Int> = 200...4000
    /// Set when the mouse didn't take a change made from the menu; shown as a warning.
    private(set) var applyProblem: String?
    /// True while buttons are left native because Accessibility (needed to perform actions) is missing.
    private(set) var buttonsHeldNative = false

    private var pressed = Set<UInt16>()
    private var gesture = GestureState()
    private var batteryTimer: Timer?
    private var closing = false
    private var screenLocked = false
    private var configureTask: Task<Void, Never>?
    private var needsConfigure = false   // the mouse may not have all our settings yet
    /// Accessibility state the button setup on the mouse was last confirmed for; nil = unknown.
    private var divertsConfirmedFor: Bool?
    private var divertUpdateRunning = false
    private var lastRecovery = -Double.infinity
    private weak var probing: HIDPPDevice?   // the device a probe loop is running for

    private struct GestureState {
        var active = false, x = 0, y = 0, fired = false, firedVertical = false
        var skipFirstSample = false        // first raw-XY report of a hold is stale (see press)
        var lastHorizontal = -Double.infinity
    }

    init(store: ConfigStore) { self.store = store }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }  // monotonic

    func start() {
        openManager()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Don't wake an idle mouse just to poll; it reports battery changes itself.
                let anyInput = CGEventType(rawValue: ~0)!
                guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 900 else { return }
                Task { await self?.refresh() }
            }
        }
    }

    /// A HID manager, its own HID thread, and the context its callbacks carry; created, used and closed
    /// only on that thread.
    private final class ManagerHandle: @unchecked Sendable {
        let manager: IOHIDManager
        let thread: HIDThread
        let generation: Int
        unowned let mouse: Mouse   // the app's one Mouse outlives every manager
        init(_ m: IOHIDManager, _ thread: HIDThread, _ generation: Int, _ mouse: Mouse) {
            manager = m; self.thread = thread; self.generation = generation; self.mouse = mouse
        }
    }
    private var manager: ManagerHandle?
    private var managerGeneration = 0

    /// HID thread: a HID manager with matching and callbacks, not yet opened or scheduled. Closing a
    /// manager drops all of that, so every (re)open starts from a fresh one. Callbacks inspect the device
    /// here and hand the result to the main actor, tagged with the manager's generation so a replaced
    /// manager's are dropped.
    nonisolated private static func makeManager(_ thread: HIDThread, _ generation: Int, _ mouse: Mouse) -> ManagerHandle {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: kLogitechVID, kIOHIDProductIDKey: 0xB019] as CFDictionary)
        let h = ManagerHandle(m, thread, generation, mouse)
        let ctx = Unmanaged.passUnretained(h).toOpaque()   // h lives until closeManager, after the last callback
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, dev in
            let h = Unmanaged<ManagerHandle>.fromOpaque(ctx!).takeUnretainedValue()
            guard let info = HIDPPDevice.inspect(dev, on: h.thread) else { return }
            let mouse = h.mouse, gen = h.generation
            onMain { mouse.attach(info, generation: gen) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, dev in
            let h = Unmanaged<ManagerHandle>.fromOpaque(ctx!).takeUnretainedValue()
            let mouse = h.mouse, gen = h.generation, ref = UncheckedRef(dev)
            onMain { mouse.detach(ref.value, generation: gen) }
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
        if let d = device { d.invalidate(); device = nil; resetInputState() }   // it belonged to the old manager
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

    /// Drops any half-attached device and attaches whatever is connected now.
    private func rescan() {
        if let d = device { d.invalidate(); device = nil }
        guard let h = manager else { return }
        let gen = managerGeneration
        h.thread.async { [self] in
            let found = Self.inspectAll(h)
            onMain { if gen == self.managerGeneration { self.attachFound(found) } }
        }
    }

    private func attachFound(_ found: [HIDPPDevice.Info]) {
        for info in found { attach(info, generation: managerGeneration) }
        if device == nil { status = "Mouse not found (is it on and paired?)" }
        onChange()
    }

    private func attach(_ info: HIDPPDevice.Info, generation: Int) {
        guard generation == managerGeneration, !closing, device == nil,
              Self.supportedProductIDs.contains(info.productID) else { return }
        let d = HIDPPDevice(info)
        device = d
        d.paused = screenLocked
        divertsConfirmedFor = nil
        status = "Connecting to \(d.name)…"
        d.onNotification = { [weak self] f, e, p in self?.notification(f, e, p) }
        onChange()
        d.onTimeout = { [weak self, weak d] in if let self, let d { self.probeUntilAnswered(d) } }
        d.afterRegistration { [weak self] in
            if let self, self.device === d { self.startConfigure() }
        }
    }

    private func detach(_ ref: IOHIDDevice, generation: Int) {
        guard generation == managerGeneration, let d = device, d.ref === ref else { return }
        d.invalidate()
        device = nil
        resetInputState()
        battery = nil
        applyProblem = nil
        status = "Mouse disconnected"
        onChange()
        // A quick reconnect can show up before the old connection is removed, and attach() ignored it then.
        guard let h = manager else { return }
        let gone = UncheckedRef(ref)
        h.thread.async { [self] in
            let found = Self.inspectAll(h).filter { $0.ref !== gone.value }
            onMain { for info in found { self.attach(info, generation: generation) } }
        }
    }

    private func resetInputState() {
        pressed = []
        gesture.active = false
    }

    /// (Re)configures the mouse from scratch: features, all settings, battery. Used for a new connection,
    /// after wake or unlock, when the mouse asks for it (0x1D4B) and when a change got no answer. A new
    /// request replaces a run still in progress, so there is only ever one retry loop, and it belongs to
    /// one connection. While the screen is locked it only notes that this is needed (see setScreenLocked).
    func startConfigure() {
        needsConfigure = true
        configureTask?.cancel()
        configureTask = nil
        guard let d = device, !closing else { return }
        guard !screenLocked else { status = "Waiting for the screen to be unlocked"; return }
        configureTask = Task { [weak self] in await self?.configure(d) }
    }

    private func configure(_ d: HIDPPDevice) async {
        // False once this run was replaced or cancelled, the mouse went away, or we're quitting.
        func current() -> Bool { !Task.isCancelled && device === d && !closing }
        var attempt = 1
        while current() {
            if await d.discover() {
                guard current() else { return }
                if let r = await d.call(feature: 0x2201, 1, [0]) { dpiRange = Self.parseDpiRange(r) ?? dpiRange }
                guard current() else { return }
                let timeoutsBefore = d.timeouts
                let ok = await applyAll()
                guard current() else { return }
                if ok || d.timeouts == timeoutsBefore {
                    // Not ok without a timeout: it answered and refused something. Retrying won't change
                    // that, so run with what it took.
                    needsConfigure = false
                    if ok { applyProblem = nil }
                    status = ok ? "\(d.name) connected" : "\(d.name) connected (refused some settings)"
                    onChange()
                    await refresh()
                    return
                }
                status = "\(d.name) didn't accept settings; retrying"
                onChange()
            } else {
                guard current() else { return }
                status = "\(d.name) is not answering"
                onChange()
                checkAlive(d)   // throttled: reopens the connection at most once a minute
                guard current() else { return }
            }
            // e.g. the mouse is still waking up: retry quickly at first, then every 30 s, while it's attached
            try? await Task.sleep(nanoseconds: attempt < 5 ? 3_000_000_000 : 30_000_000_000)
            attempt += 1
        }
    }

    // MARK: Sleep, wake and silent links

    func systemWillSleep() { resetInputState() }

    /// After wake the BLE link may come back without a removal/arrival or a 0x1D4B request, and the
    /// mouse may have dropped our diverts. Reconfigure (or look for it again) once it has had time to reconnect.
    func systemDidWake() {
        // A run from before the sleep may have written settings the mouse has lost since: it doesn't count.
        configureTask?.cancel()
        configureTask = nil
        needsConfigure = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !closing, !screenLocked else { return }   // still locked: the unlock takes care of it
            if device == nil { rescan(); return }
            // Unless a reconnect, an unlock or the mouse itself already started one since.
            if needsConfigure, configureTask == nil { resetInputState(); startConfigure() }
        }
    }

    /// While the screen is locked macOS refuses every write to the mouse (kIOReturnNotPermitted), although
    /// it stays connected and its input still arrives. That is not a dead link: stop talking to it, and
    /// catch up on unlock.
    func setScreenLocked(_ locked: Bool) {
        guard locked != screenLocked else { return }
        screenLocked = locked
        device?.paused = locked
        mxLog("screen \(locked ? "locked: pausing" : "unlocked: resuming")")
        guard !closing else { return }
        if locked {
            configureTask?.cancel()   // needsConfigure stays set if it wasn't done
            configureTask = nil
        } else if device == nil {
            rescan()
        } else if needsConfigure {
            resetInputState()
            startConfigure()
        } else {
            Task { await refresh() }   // the battery level may be stale
        }
    }

    /// After any unanswered request, keep pinging every 5 s until the mouse answers or checkAlive gives up
    /// on the session, instead of waiting for the next menu action or the 10-minute battery read. (A write
    /// stuck in IOKit also stalls input, so nothing else would notice.) The ping queues behind a stuck
    /// write and times out too, so the three-in-a-row threshold is reached within seconds.
    private func probeUntilAnswered(_ d: HIDPPDevice) {
        guard probing !== d, device === d, !closing, !screenLocked else { return }
        probing = d
        Task { [weak self] in
            while let self, self.device === d, !self.closing, !self.screenLocked, d.consecutiveTimeouts > 0 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard self.device === d, !self.closing, !self.screenLocked else { break }
                _ = await d.ping()
                self.checkAlive(d)
            }
            if self?.probing === d { self?.probing = nil }
        }
    }

    /// A link that stops answering without a removal event (Mouser hid_gesture.py does the same check):
    /// after three unanswered requests in a row, drop the session and attach again (at most once a minute).
    private func checkAlive(_ d: HIDPPDevice) {
        guard device === d, d.consecutiveTimeouts >= 3, Self.now - lastRecovery > 60, !closing, !screenLocked else { return }
        lastRecovery = Self.now
        mxLog("\(d.name) stopped answering; reconnecting")
        d.invalidate()
        device = nil
        resetInputState()
        battery = nil
        applyProblem = nil
        status = "\(d.name) stopped answering; reconnecting…"
        onChange()
        // Reopen the HID connection itself (a fresh manager) rather than wrapping the stalled handle again.
        openManager()
    }

    // MARK: Applying settings
    // Every apply runs in one serial chain and reads the config when it actually runs, so quick
    // menu toggles can't interleave their read/modify/write steps; the last one always wins.
    // Once quitting starts, queued applies are skipped so nothing re-diverts a restored button.

    private var applyChain: Task<Bool, Never>?

    @discardableResult
    private func serialized(force: Bool = false, _ op: @escaping @MainActor () async -> Bool) async -> Bool {
        let previous = applyChain
        let task = Task<Bool, Never> { @MainActor in
            _ = await previous?.value
            guard force || !self.closing else { return false }
            return await op()
        }
        applyChain = task
        return await task.value
    }

    @discardableResult func applyAll() async -> Bool {
        await serialized { [self] in
            // Check between steps too, so quitting (or a screen lock) never waits behind the rest of a full apply.
            var ok = true
            for step in [dpiNow, smartShiftNow, invertNow, divertsNow] as [() async -> Bool] {
                guard !closing, !screenLocked else { return false }
                ok = await step() && ok
            }
            return ok
        }
    }
    @discardableResult func applyDPI() async -> Bool { await fromMenu("pointer speed") { [self] in await dpiNow() } }
    @discardableResult func applyWheelMode() async -> Bool { await fromMenu("wheel mode") { [self] in await smartShiftNow() } }
    @discardableResult func applyInvert() async -> Bool { await fromMenu("scroll direction") { [self] in await invertNow() } }
    @discardableResult func applyDiverts() async -> Bool { await fromMenu("button setup") { [self] in await divertsNow() } }

    private func fromMenu(_ what: String, _ op: @escaping @MainActor () async -> Bool) async -> Bool {
        let before = device, timeoutsBefore = before?.timeouts ?? 0
        let ok = await serialized(op)
        if let d = device, d === before, !closing {   // a new connection gets the current settings anyway
            applyProblem = ok || screenLocked ? nil : "The mouse didn't take the new \(what)"
            checkAlive(d)
            // No answer (rather than a refusal): keep trying in the background until the mouse has it
            // (after the unlock, if the screen was locked meanwhile).
            if !ok, device === d, d.timeouts > timeoutsBefore { startConfigure() }
            onChange()
        }
        return ok
    }

    private func dpiNow() async -> Bool {
        guard let d = device else { return false }
        guard d.featureIndex[0x2201] != nil else { return true }
        let dpi = min(max(store.config.dpi, dpiRange.lowerBound), dpiRange.upperBound) / 50 * 50
        return await d.call(feature: 0x2201, 3, [0, UInt8(dpi >> 8), UInt8(dpi & 0xFF)]) != nil
    }

    private func smartShiftNow() async -> Bool {
        guard let d = device else { return false }
        let c = store.config
        let params: [UInt8]
        switch c.wheelMode {
        case "freeSpin": params = [1, 0, 0]
        case "ratchet": params = [2, 0xFF, 0]   // threshold 0xFF = never auto-disengage
        default: params = [2, UInt8(clamping: min(max(c.smartShiftThreshold, 1), 254)), 0]
        }
        var ok = true
        if d.featureIndex[0x2110] != nil { ok = await d.call(feature: 0x2110, 1, params) != nil }
        else if d.featureIndex[0x2111] != nil { ok = await d.call(feature: 0x2111, 2, params) != nil }
        return ok
    }

    /// 0x2121 wheel mode byte: 0x01 report via HID++ (keep off: native HID scrolling), 0x02 hi-res (left as
    /// the mouse has it), 0x04 invert. Bytes 1–2 are echoed back unchanged, as Options+ does (OpenLogi
    /// hires_wheel.rs: Feature2121HiResWheel reads and rewrites two bytes it calls priority and rate).
    private func invertNow() async -> Bool {
        guard let d = device else { return false }
        guard d.featureIndex[0x2121] != nil else { return true }
        guard let r = await d.call(feature: 0x2121, 1), r.count >= 3 else { return false }
        var mode = r[0] & ~0x05
        if store.config.wheelReversed { mode |= 0x04 }
        if mode == r[0] { return true }
        return await d.call(feature: 0x2121, 2, [mode, r[1], r[2]]) != nil
    }

    private func divertsNow() async -> Bool {
        guard let d = device else { return false }
        let c = store.config
        // Without Accessibility the replacement actions can't be posted, so a diverted button would just
        // go dead. Leave everything native until it's granted (reconcileDiverts re-applies when that changes).
        let canAct = AXIsProcessTrusted()
        buttonsHeldNative = !canAct
        guard d.featureIndex[0x1B04] != nil else { divertsConfirmedFor = canAct; return true }
        let timeoutsBefore = d.timeouts
        // Raw XY (movement while held) only when a direction does something; a click-only setup diverts
        // the button without it, so movement can never cancel the click.
        let directionsUsed = Self.directionsUsed(c)
        let gestureFlags = directionsUsed ? Divert.onWithRawXY : (c.gestureClick != "none" ? Divert.onNoRawXY : Divert.off)
        // The mode-shift button is left native: the mouse's own firmware then toggles ratchet/free-spin.
        let plan: [(UInt16, UInt8)] = [(CID.back, canAct ? Divert.on : Divert.off),
                                       (CID.forward, canAct ? Divert.on : Divert.off),
                                       (CID.gesture, canAct ? gestureFlags : Divert.off),
                                       (CID.modeShift, Divert.off)]
        var ok = true
        for (cid, flags) in plan where !closing {
            ok = await d.call(feature: 0x1B04, 3, [UInt8(cid >> 8), UInt8(cid & 0xFF), flags, 0, 0, 0]) != nil && ok
        }
        if !canAct { resetInputState() }
        // No answer means we don't know what the mouse has. A refused divert is settled (the button just
        // stays native), but a refused hand-back would leave a dead button, so reconcileDiverts keeps trying.
        if device === d { divertsConfirmedFor = ok || (canAct && d.timeouts == timeoutsBefore) ? canAct : nil }
        return ok
    }

    /// Called regularly: buttons are only diverted while actions can be posted, so when Accessibility was
    /// granted or revoked since the mouse last confirmed its button setup, send it again.
    func reconcileDiverts() {
        guard device != nil, !needsConfigure, !screenLocked, !closing, !divertUpdateRunning,
              divertsConfirmedFor != AXIsProcessTrusted() else { return }
        divertUpdateRunning = true
        Task {
            await applyDiverts()
            divertUpdateRunning = false
        }
    }

    /// Quitting: stop all other writes, wait for any running apply, then hand every button back to the
    /// mouse (also clearing a persistent divert, falling back to the plain flags if that's refused).
    /// The caller bounds the total time.
    func shutdown() async {
        closing = true
        device?.beginShutdown()   // pending reads/applies fail at once; only the restore below goes to the mouse
        await serialized(force: true) { [self] in
            guard let d = device, d.featureIndex[0x1B04] != nil else { return true }
            // One short attempt per button first (a BLE round trip takes tens of ms), so a lost answer for
            // one can't use up the quit deadline before the others are tried; then the plain flags for any that failed.
            var failed: [UInt16] = []
            for cid in [CID.back, CID.forward, CID.gesture, CID.modeShift] {
                let p = [UInt8(cid >> 8), UInt8(cid & 0xFF), Divert.offNotPersistent, 0, 0, 0]
                if !(await d.callOnce(feature: 0x1B04, 3, p, timeout: 0.3)) { failed.append(cid) }
            }
            for cid in failed {
                _ = await d.callOnce(feature: 0x1B04, 3, [UInt8(cid >> 8), UInt8(cid & 0xFF), Divert.off, 0, 0, 0], timeout: 0.3)
            }
            return failed.isEmpty
        }
    }

    func refresh() async {
        guard let d = device, !closing, !screenLocked else { return }
        var level: (Int, Bool)?
        if let r = await d.call(feature: 0x1000, 0) { level = Self.battery1000(r) }
        else if let r = await d.call(feature: 0x1004, 1) { level = Self.battery1004(r) }
        guard device === d else { return }  // replaced or disconnected meanwhile: drop stale results
        if let level { battery = level }
        checkAlive(d)
        onChange()
    }

    // MARK: Notifications

    private func notification(_ feat: UInt8, _ event: UInt8, _ p: [UInt8]) {
        guard let d = device else { return }
        if feat == d.featureIndex[0x1B04] {
            if event == 0 {   // diverted buttons: up to 4 currently-pressed CIDs
                var now = Set<UInt16>()
                for i in stride(from: 0, to: 8, by: 2) where i + 1 < p.count {
                    let cid = UInt16(p[i]) << 8 | UInt16(p[i + 1])
                    if cid != 0 { now.insert(cid) }
                }
                for cid in now.subtracting(pressed) { press(cid) }
                for cid in pressed.subtracting(now) { release(cid) }
                pressed = now
            } else if event == 1, p.count >= 4 {   // raw XY while the gesture button is held
                let dx = Int(Int16(bitPattern: UInt16(p[0]) << 8 | UInt16(p[1])))
                let dy = Int(Int16(bitPattern: UInt16(p[2]) << 8 | UInt16(p[3])))
                move(dx, dy)
            }
        } else if feat == d.featureIndex[0x1000] {
            if event == 0 { setBattery1000(p); onChange() }
        } else if feat == d.featureIndex[0x1004] {
            if event == 0 { setBattery1004(p); onChange() }
        } else if feat == d.featureIndex[0x1D4B] {
            // Wireless device status: [status, request, reason]. Only request 1 means "software, please
            // reconfigure me" (e.g. after a reconnect); other status reports are informational (Solaar, logiops).
            if event == 0, p.count >= 2, p[1] == 1 {
                mxLog("the mouse asked to be reconfigured")
                resetInputState()
                startConfigure()
            }
        }
    }

    private func press(_ cid: UInt16) {
        let c = store.config
        switch cid {
        case CID.back: Actions.perform(c.back)
        case CID.forward: Actions.perform(c.forward)
        case CID.gesture:
            // The first raw-XY report of a hold carries motion the sensor gathered since the last report,
            // i.e. the hand's return stroke from the previous gesture (OpenLogi session/gesture/accum.rs).
            gesture = GestureState(active: true, skipFirstSample: true)
        default: break
        }
    }

    private func release(_ cid: UInt16) {
        guard cid == CID.gesture else { return }
        if gesture.active && !gesture.fired { Actions.perform(store.config.gestureClick) }
        gesture.active = false
    }

    /// Options+ "window navigation" preset paces left/right repeats at 400 ms (research/mx2s-assignments.json).
    private static let horizontalRepeat = 0.4

    private static func directionsUsed(_ c: Config) -> Bool {
        [c.gestureUp, c.gestureDown, c.gestureLeft, c.gestureRight].contains { $0 != "none" }
    }

    private func move(_ dx: Int, _ dy: Int) {
        // Raw XY that's still on from an earlier setup must not turn a click into a "stroke".
        guard gesture.active, Self.directionsUsed(store.config) else { return }
        if gesture.skipFirstSample { gesture.skipFirstSample = false; return }
        let c = store.config, t = max(c.gestureThreshold, 20)
        gesture.x += dx
        if !gesture.firedVertical { gesture.y += dy }  // after up/down fired, only left/right can follow
        if abs(gesture.x) >= t && abs(gesture.x) >= abs(gesture.y) {
            let sign = gesture.x < 0 ? -1 : 1
            guard Self.now - gesture.lastHorizontal >= Self.horizontalRepeat else {
                gesture.x = sign * t   // hold one pending step; don't bank a sweep's worth of switches
                return
            }
            // Left/right can repeat while held: one desktop per stretch of movement, at most every 400 ms.
            // A recognized stroke cancels the click even when its direction is set to "Do nothing" (with
            // every direction on "Do nothing" there's no raw XY and move() ignores movement).
            Actions.perform(sign < 0 ? c.gestureLeft : c.gestureRight)
            gesture.fired = true
            gesture.lastHorizontal = Self.now
            gesture.x -= sign * t      // keep the remainder of the stroke
            gesture.y = 0
        } else if abs(gesture.y) >= t && abs(gesture.y) > abs(gesture.x) && !gesture.firedVertical {
            Actions.perform(gesture.y < 0 ? c.gestureUp : c.gestureDown)
            gesture.fired = true; gesture.firedVertical = true
            gesture.x = 0; gesture.y = 0
        }
    }

    // MARK: Parsing

    private func setBattery1000(_ r: [UInt8]) { if let b = Self.battery1000(r) { battery = b } }
    private func setBattery1004(_ r: [UInt8]) { if let b = Self.battery1004(r) { battery = b } }

    /// 0x1000: level, next level, status. Level 0 means "unknown" (Solaar hidpp20.py), not empty.
    static func battery1000(_ r: [UInt8]) -> (Int, Bool)? {
        guard r.count >= 3, r[0] > 0, r[0] <= 100 else { return nil }
        return (Int(r[0]), [1, 2, 3, 4].contains(r[2]))
    }
    static func battery1004(_ r: [UInt8]) -> (Int, Bool)? {
        guard r.count >= 3, r[0] > 0, r[0] <= 100 else { return nil }
        return (Int(r[0]), [1, 2, 3].contains(r[2]))
    }

    /// 0x2201 getSensorDpiList: sensor, then 16-bit values; 0xE000|step marks a range step, 0 ends.
    static func parseDpiRange(_ r: [UInt8]) -> ClosedRange<Int>? {
        var values: [Int] = []
        var i = 1
        while i + 1 < r.count {
            let v = Int(r[i]) << 8 | Int(r[i + 1])
            if v == 0 { break }
            if v & 0xE000 != 0xE000 { values.append(v) }
            i += 2
        }
        guard let lo = values.min(), let hi = values.max(), lo < hi else { return nil }
        return lo...hi
    }
}
