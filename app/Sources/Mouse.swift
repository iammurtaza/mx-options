// One connected mouse: applies its settings, diverts buttons and turns HID++ notifications into actions.
// Mice.swift finds the mice and owns one of these per connection.
import Foundation
import IOKit.hid
import ApplicationServices

// Control ids (0x1B04).
enum CID {
    static let back: UInt16 = 0x53, forward: UInt16 = 0x56
    static let gesture2S: UInt16 = 0xC3, modeShift: UInt16 = 0xC4             // MX Master 2S, read by probe/
    static let gestureM720: UInt16 = 0xD0, tiltLeft: UInt16 = 0x5B, tiltRight: UInt16 = 0x5D  // M720 (Solaar dump, Options+ slots); tilt also M585/M590
}

/// What differs between the supported mice. Other Logitech devices are ignored, so they never receive
/// settings or button diverts meant for these.
struct MouseModel: Equatable {
    let name: String
    let shortName: String             // for the menu, when more than one mouse is connected
    let productID: Int                // over Bluetooth LE
    let wirelessID: Int               // behind a Unifying receiver
    let gesture: UInt16?              // nil: no gesture button
    let native: [UInt16]              // controls we make sure are not diverted
    let gestureScale: Double          // × gestureThreshold, which was tuned at the 2S's 1750 DPI
    let speedMultiplier: WritableKeyPath<Config, Double>?   // its 0x2205 setting; nil: adjustable DPI (0x2201) instead
    let hasThumbWheel: Bool           // otherwise the wheel tilts
    let rechargeable: Bool

    static let master2S = MouseModel(name: "MX Master 2S", shortName: "MX Master", productID: 0xB019, wirelessID: 0x4069,
                                     gesture: CID.gesture2S, native: [CID.modeShift], gestureScale: 1, speedMultiplier: nil,
                                     hasThumbWheel: true, rechargeable: true)
    /// No 0x2201, 0x2110/0x2111 or 0x2150 (Solaar docs/devices, "M720 … B015" and "… 405E"): fixed 1000 DPI with a
    /// speed multiplier, a mechanical ratchet/free-spin switch, and a wheel that tilts for horizontal scrolling.
    /// Only one of those two units had 0x2121, so whether it can reverse its wheel is asked, not assumed.
    static let m720 = MouseModel(name: "M720 Triathlon", shortName: "M720", productID: 0xB015, wirelessID: 0x405E,
                                 gesture: CID.gestureM720, native: [CID.tiltLeft, CID.tiltRight], gestureScale: 1000.0 / 1750,
                                 speedMultiplier: \.m720PointerSpeed, hasThumbWheel: false, rechargeable: false)
    /// One mouse sold under two names. Like the M720, but without a gesture button and with no 0x2121 at all
    /// (Solaar docs/devices, "M585-M590 406B", which also names B01B as its Bluetooth id, as libratbag does).
    static let m585 = MouseModel(name: "M585/M590", shortName: "M585/M590", productID: 0xB01B, wirelessID: 0x406B,
                                 gesture: nil, native: [CID.tiltLeft, CID.tiltRight], gestureScale: 1,
                                 speedMultiplier: \.m585PointerSpeed, hasThumbWheel: false, rechargeable: false)
    static let all = [master2S, m720, m585]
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
    let model: MouseModel
    let store: ConfigStore
    private unowned let owner: Mice   // the app's one Mice outlives every mouse

    /// nil once this connection is over; a reconnect gets a new Mouse.
    private(set) var device: HIDPPDevice?
    private(set) var status: String { didSet { if status != oldValue { mxLog("status: \(status)") } } }
    private(set) var battery: (level: Int, charging: Bool)?
    private(set) var dpiRange: ClosedRange<Int> = 200...4000
    /// Set when the mouse didn't take a change made from the menu; shown as a warning.
    private(set) var applyProblem: String?
    /// True while buttons are left native because Accessibility (needed to perform actions) is missing.
    private(set) var buttonsHeldNative = false

    private var pressed = Set<UInt16>()
    private var gesture = GestureState()
    private var closing: Bool { owner.closing }
    private var screenLocked: Bool { owner.screenLocked }
    private var configureTask: Task<Void, Never>?
    private var needsConfigure = false   // the mouse may not have all our settings yet
    /// Accessibility state the button setup on the mouse was last confirmed for; nil = unknown.
    private var divertsConfirmedFor: Bool?
    private var divertUpdateRunning = false
    private weak var probing: HIDPPDevice?   // the device a probe loop is running for

    private struct GestureState {
        var active = false, x = 0, y = 0, fired = false, firedVertical = false
        var skipFirstSample = false        // first raw-XY report of a hold is stale (see press)
        var lastHorizontal = -Double.infinity
    }

    init(_ info: HIDPPDevice.Info, model: MouseModel, owner: Mice) {
        self.model = model
        self.owner = owner
        store = owner.store
        let d = HIDPPDevice(info)
        device = d
        status = "Connecting to \(d.name)…"
        mxLog("status: \(status)")   // didSet doesn't run in init
        d.paused = owner.screenLocked
        d.onNotification = { [weak self] f, e, p in self?.notification(f, e, p) }
        d.onTimeout = { [weak self, weak d] in if let self, let d { self.probeUntilAnswered(d) } }
        d.afterRegistration { [weak self] in
            if let self, self.device === d { self.startConfigure() }
        }
    }

    /// The connection is over (or being replaced): nothing more is sent or acted on.
    func close() {
        configureTask?.cancel()
        configureTask = nil
        device?.invalidate()
        device = nil
        resetInputState()
    }

    /// The mouse has told us its features and can't reverse its wheel itself (0x2121).
    var lacksWheelInvert: Bool {
        guard let f = device?.featureIndex, !f.isEmpty else { return false }
        return f[0x2121] == nil
    }
    private var invertedInFirmware: Bool?   // what the mouse last confirmed; nil = unknown

    /// See Mice.reversesInTap: the answer can change when another mouse joins or leaves the receiver.
    func reconcileInvert() {
        guard let done = invertedInFirmware, !needsConfigure, !screenLocked, !closing,
              done != (store.config.wheelReversed && !owner.reversesInTap(self)) else { return }
        Task { await applyInvert() }
    }

    var batteryID: String { "\(model.productID)-\(device?.locationID ?? 0)-\(device?.index ?? 0)" }

    private func onChange() { owner.onChange() }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }  // monotonic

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
        let started = Self.now
        var attempt = 1
        while current() {
            let refusalsBefore = d.refusals
            let answered = await d.discover()
            guard current() else { return }
            if answered {
                owner.sharedWheelChanged(by: self)
                if let r = await d.call(feature: 0x2201, 1, [0]) { dpiRange = Self.parseDpiRange(r) ?? dpiRange }
                guard current() else { return }
                let timeoutsBefore = d.timeouts
                let ok = await applyAll()
                guard current() else { return }
                if ok || d.timeouts == timeoutsBefore {
                    // Not ok without a timeout: it answered and refused something. Retrying won't change
                    // that, so run with what it took.
                    needsConfigure = false
                    reconcileInvert()   // another mouse on the receiver may have changed the answer meanwhile
                    if ok { applyProblem = nil }
                    status = ok ? "\(d.name) connected" : "\(d.name) connected (refused some settings)"
                    onChange()
                    await refresh()
                    return
                }
            }
            if d.refusals != refusalsBefore {
                // macOS goes on refusing writes for a moment after the unlock: ask again soon, for the first 10 s.
                if Self.now - started < 10 {
                    let connecting = "Connecting to \(d.name)…"
                    if status != connecting { status = connecting; onChange() }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                status = "macOS is blocking access to \(d.name); retrying"
            } else {
                status = answered ? "\(d.name) didn't accept settings; retrying" : "\(d.name) is not answering"
            }
            onChange()
            if !answered {
                checkAlive(d)   // throttled: reopens the connection at most once a minute
                guard current() else { return }
            }
            // e.g. the mouse is still waking up: retry quickly at first, then every 30 s, while it's attached
            try? await Task.sleep(nanoseconds: attempt < 5 ? 3_000_000_000 : 30_000_000_000)
            attempt += 1
        }
    }

    // MARK: Sleep, wake and silent links (Mice.swift decides when)

    func willSleep() { resetInputState() }

    /// A run from before the sleep may have written settings the mouse has lost since: it doesn't count.
    func invalidateSetup() {
        configureTask?.cancel()
        configureTask = nil
        needsConfigure = true
    }

    /// Some time after wake, unless a reconnect, an unlock or the mouse itself already started a run since.
    func configureAfterWake() {
        if needsConfigure, configureTask == nil { resetInputState(); startConfigure() }
    }

    func screenLockChanged() {
        device?.paused = screenLocked
        guard !closing else { return }
        if screenLocked {
            configureTask?.cancel()   // needsConfigure stays set if it wasn't done
            configureTask = nil
        } else if needsConfigure {
            resetInputState()
            startConfigure()
        } else {
            reconcileInvert()          // a mouse may have left the receiver meanwhile
            Task { await refresh() }   // the battery level may be stale
        }
    }

    /// After any unanswered request, keep pinging every 5 s until the mouse answers or checkAlive gives up
    /// on the session, instead of waiting for the next menu action or the 10-minute battery read. (A write
    /// stuck in IOKit also stalls input, so nothing else would notice.) The ping queues behind a stuck
    /// write and times out too, so the three-in-a-row threshold is reached within seconds.
    private func probeUntilAnswered(_ d: HIDPPDevice) {
        guard !d.viaReceiver, probing !== d, device === d, !closing, !screenLocked else { return }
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
    /// Not behind a receiver: there the mouse may just be asleep, and the receiver reports real changes.
    private func checkAlive(_ d: HIDPPDevice) {
        guard !d.viaReceiver, device === d, d.consecutiveTimeouts >= 3, !closing, !screenLocked else { return }
        owner.reopen(because: d.name)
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
            for step in [dpiNow, pointerSpeedNow, smartShiftNow, invertNow, divertsNow] as [() async -> Bool] {
                guard !closing, !screenLocked else { return false }
                ok = await step() && ok
            }
            return ok
        }
    }
    @discardableResult func applyDPI() async -> Bool { await fromMenu("pointer speed") { [self] in await dpiNow() } }
    @discardableResult func applyPointerSpeed() async -> Bool { await fromMenu("pointer speed") { [self] in await pointerSpeedNow() } }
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

    /// 0x2205 for mice without adjustable DPI: a 16-bit speed multiplier, 256 = ×1 (Solaar settings_templates.py
    /// PointerSpeed: 0x002E…0x01FF, written with function 1).
    private func pointerSpeedNow() async -> Bool {
        guard let d = device else { return false }
        guard let setting = model.speedMultiplier, d.featureIndex[0x2205] != nil else { return true }
        let v = Self.pointerSpeedValue(store.config[keyPath: setting])
        return await d.call(feature: 0x2205, 1, [UInt8(v >> 8), UInt8(v & 0xFF)]) != nil
    }

    static func pointerSpeedValue(_ multiplier: Double) -> Int {
        guard multiplier.isFinite else { return 0x100 }
        return Int((min(max(multiplier, 0), 2) * 256).rounded()).clamped(to: 0x2E...0x1FF)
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
        let invert = store.config.wheelReversed && !owner.reversesInTap(self)
        if invert { mode |= 0x04 }
        if mode != r[0] {
            guard await d.call(feature: 0x2121, 2, [mode, r[1], r[2]]) != nil else { return false }
        }
        if device === d {
            invertedInFirmware = invert
            reconcileInvert()   // the answer may have changed while this was on its way
        }
        return true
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
        // Left native: the 2S's mode-shift button (its firmware toggles ratchet/free-spin) and the wheel tilt of
        // the M720 and M585/M590 (arrives as plain horizontal scrolling, like the 2S's thumb wheel).
        let plan: [(UInt16, UInt8)] = [(CID.back, canAct ? Divert.on : Divert.off),
                                       (CID.forward, canAct ? Divert.on : Divert.off)]
            + [model.gesture].compactMap { $0 }.map { ($0, canAct ? gestureFlags : Divert.off) }
            + model.native.map { ($0, Divert.off) }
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
    /// Mice sets `closing` first; the app bounds the total time.
    func shutdown() async {
        device?.beginShutdown()   // pending reads/applies fail at once; only the restore below goes to the mouse
        await serialized(force: true) { [self] in
            guard let d = device, d.featureIndex[0x1B04] != nil else { return true }
            // One short attempt per button first (a BLE round trip takes tens of ms), so a lost answer for
            // one can't use up the quit deadline before the others are tried; then the plain flags for any that failed.
            var failed: [UInt16] = []
            for cid in [CID.back, CID.forward] + [model.gesture].compactMap({ $0 }) + model.native {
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
        case _ where cid == model.gesture:
            // The first raw-XY report of a hold carries motion the sensor gathered since the last report,
            // i.e. the hand's return stroke from the previous gesture (OpenLogi session/gesture/accum.rs).
            gesture = GestureState(active: true, skipFirstSample: true)
        default: break
        }
    }

    private func release(_ cid: UInt16) {
        guard cid == model.gesture else { return }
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
        let c = store.config, t = max(Int(Double(min(max(c.gestureThreshold, 0), 30_000)) * model.gestureScale), 20)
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

private extension Int {
    func clamped(to r: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}
