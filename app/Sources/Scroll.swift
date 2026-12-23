// One scroll-event tap for two jobs (needs Accessibility):
//  1. Smooth scrolling: each wheel notch becomes a short eased glide of pixel-precise scroll events,
//     with adjustable speed and acceleration for fast spins. Options+ did this too (it re-posted
//     every scroll as continuous events); the easing here is our own.
//  2. Thumb wheel → swipe between pages (or smooth horizontal scrolling), per app if configured.
//     The 2S has no HID++ thumb-wheel feature (0x2150), so the thumb wheel arrives as plain
//     horizontal line scrolling, which we swallow and turn into swipes.
// Only notched events from the MX Master itself are touched: other mice, trackpads and Magic Mouse
// pass straight through, and so do scrolls with ⌘/⌃/⌥/⇧ held (zoom, horizontal scroll, etc.).
//
// The tap and the glide timer live on their own thread (as in lazy-mouse ScrollFilter.swift and MXControl
// ScrollInterceptor.swift), so a busy main thread (menus, HID++ traffic) can never hold up scrolling.
import AppKit
import CoreGraphics
import IOKit

/// Owner of the scroll worker; lives on the main thread.
@MainActor
final class ScrollEngine {
    struct Settings: Equatable {
        var smoothScrolling = false
        var speed = 1.0
        var acceleration = true
        var phases = false
        var excludedApps: Set<String> = []
        var thumbWheel = "swipePages"
        var thumbWheelApps: [String: String] = [:]
        var thumbWheelReversed = false
        var deviceID: UInt64 = 0          // IORegistry id of the connected MX Master; 0 = not connected
        var frameInterval = 1.0 / 60

        /// Run only while the mouse is connected and something needs the tap.
        var wanted: Bool {
            deviceID != 0 && (smoothScrolling || thumbWheel == "swipePages" || thumbWheelApps.values.contains("swipePages"))
        }
    }

    private let box = SettingsBox()
    private var worker: ScrollWorker?

    private var retiring: ScrollWorker?   // a stopped worker that hasn't finished tearing down yet

    var isRunning: Bool { worker != nil }

    /// Updates settings and starts or stops the tap to match. Returns false only if it should run but
    /// can't (no Accessibility permission yet, or the previous worker is still shutting down).
    @discardableResult
    func apply(_ s: Settings) -> Bool {
        box.set(s)
        if s.wanted && worker == nil { startWorker() }
        if !s.wanted, let w = worker { retire(w) }
        return !s.wanted || worker != nil
    }

    /// Never runs two workers at once: a replacement waits until the old one has closed its glide and tap.
    private func startWorker() {
        if let r = retiring {
            guard r.hasFinished else { return }   // the watchdog tries again on its next tick
            retiring = nil
        }
        worker = ScrollWorker.start(box)
    }

    private func retire(_ w: ScrollWorker) {
        worker = nil
        if !w.stop() { retiring = w }
    }

    /// Watchdog: macOS can leave a tap disabled (sleep, permission changes, repeated timeouts) without
    /// telling us. Rebuild it if so (LinearMouse GlobalEventTapWatchdog, OpenLogi hook/macos/watchdog.rs).
    func checkHealth() {
        guard let w = worker, !w.isHealthy else { return }
        mxLog("scroll tap was disabled; rebuilding it")
        retire(w)
        startWorker()
    }
}

final class SettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ScrollEngine.Settings()
    func get() -> ScrollEngine.Settings { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ s: ScrollEngine.Settings) { lock.lock(); value = s; lock.unlock() }
}

/// Everything below runs on the worker's own thread, except start/stop/isHealthy.
final class ScrollWorker: @unchecked Sendable {
    private let box: SettingsBox
    private var tap: CFMachPort!
    private var runLoop: CFRunLoop!
    private let marker: Int64 = 0x4D_58_4F  // "MXO": tags events we post so the tap lets them through
    private var reEnables: [TimeInterval] = []

    // Device attribution: scroll events carry the IORegistry id of the service that sent them (field 87,
    // see mac-mouse-fix Constants.h kMFCGEventFieldSenderID); the MX Master's event service sits below its
    // IOHIDDevice in the registry.
    private static let senderField = CGEventField(rawValue: 87)!
    private var senderCache: [UInt64: Bool] = [:]
    private var senderCacheDevice: UInt64 = 0
    private var bundleIDs: [pid_t: String] = [:]

    // Thumb wheel
    private var thumbAccumulated = 0
    private var thumbLast = -Double.infinity
    private var thumbCooldownUntil = -Double.infinity
    private var thumbPid: pid_t = -1

    // Smooth scrolling
    static let pixelsPerNotch = 40.0     // × speed; about 4 lines of text at speed 1
    static let pixelsPerThumbStep = 24.0 // × speed, horizontal
    static let glideTime = 0.09          // seconds; time constant of the ease-out
    static let bounceWindow = 0.12       // ratchet spring-back (lazy-mouse uses 0.2 for the 3S; kept tighter)
    private var remainingY = 0.0, carryY = 0.0
    private var remainingX = 0.0, carryX = 0.0
    private var subLine = 0.0            // fractional wheel lines not yet turned into a notch
    private var subLineLast = -Double.infinity
    private var subLinePid: pid_t = 0    // the app those lines were meant for
    private var lastNotch = -Double.infinity
    private var lastSign = 0
    private var lastPid: pid_t = 0
    private var lastNotchSpot = CGPoint.zero
    private var suppressedBounce = false
    private var streak = 1.0             // acceleration multiplier for rapid notches
    private var animation: Timer?
    private var lastFrame = 0.0
    private var glidePid: pid_t = 0      // the glide belongs to the app it started in…
    private var glideLocation = CGPoint.zero  // …and the spot it started over
    private var phaseOpen = false
    private var glidePhases = false      // the phase option, fixed for the whole glide

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }  // monotonic

    private init(box: SettingsBox) { self.box = box }

    /// Starts a worker thread with its own tap; nil if the tap can't be created (no Accessibility).
    static func start(_ box: SettingsBox) -> ScrollWorker? {
        let w = ScrollWorker(box: box)
        let ready = DispatchSemaphore(value: 0)
        var created = false
        let thread = Thread {
            created = w.install()
            ready.signal()
            guard created else { return }
            CFRunLoopRun()   // until stop()
            w.teardown()
            w.finished.signal()
        }
        thread.name = "MX Options scroll"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return created ? w : nil
    }

    private let finished = DispatchSemaphore(value: 0)
    private var finishedSeen = false   // main thread only

    /// Stops the worker and waits (briefly) until its glide is closed and its tap is gone. Returns false
    /// if it hasn't finished yet (e.g. a stalled callback); the owner then holds off any replacement.
    func stop() -> Bool {
        guard let rl = runLoop else { return true }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(rl)
        return waitFinished(0.5)
    }

    var hasFinished: Bool { waitFinished(0) }

    private func waitFinished(_ seconds: Double) -> Bool {
        if !finishedSeen { finishedSeen = finished.wait(timeout: .now() + seconds) == .success }
        return finishedSeen
    }

    var isHealthy: Bool { CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap) }

    private func install() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, ctx in
            Unmanaged<ScrollWorker>.fromOpaque(ctx!).takeUnretainedValue().handle(type, event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(1) << CGEventType.scrollWheel.rawValue,
                                        callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        tap = t
        runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    private func teardown() {
        endGlide()
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
    }

    /// macOS switches a tap off after a slow callback or certain user input. Switch it back on, but not
    /// in a tight loop (Mos Interceptor.swift): past 5 times in 10 s, leave it to the watchdog to rebuild.
    private func reEnable() {
        let now = Self.now
        reEnables.removeAll { now - $0 > 10 }
        guard reEnables.count < 5 else { return }
        reEnables.append(now)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ e: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(e)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { reEnable(); return pass }
        guard type == .scrollWheel, e.getIntegerValueField(.eventSourceUserData) != marker else { return pass }
        if e.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
            // Trackpad / Magic Mouse input: stop our glide so the two don't fight.
            if animation != nil { endGlide() }
            return pass
        }
        let s = box.get()
        guard fromOurMouse(e, s) else { return pass }

        // Anything with a modifier held is left alone (Shift+wheel = horizontal scroll, ⌘/⌃+wheel = zoom),
        // and doesn't count towards a thumb-wheel swipe either.
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        guard e.flags.isDisjoint(with: modifiers) else {
            if animation != nil { endGlide() }
            resetThumb()
            return pass
        }

        let dx = Int(e.getIntegerValueField(.scrollWheelEventDeltaAxis2))
        let dy = Int(e.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let pid = pid_t(e.getIntegerValueField(.eventTargetUnixProcessID))
        let app = pid != 0 ? bundleID(pid) : ""

        if dx != 0 && dy == 0 {
            // Thumb-wheel steps and cooldown belong to one swipe target: a horizontal event for any other
            // app, or one this app scrolls instead of swiping, starts the count over.
            // Target unknown: no swipe (it could be any app), and the event is left exactly as it was.
            let swipe = (s.thumbWheelApps[app] ?? s.thumbWheel) == "swipePages"
            if !swipe || pid == 0 || pid != thumbPid { resetThumb(); thumbPid = swipe ? pid : -1 }
            if swipe { return pid != 0 ? thumbWheel(dx, s) : pass }
            guard s.smoothScrolling, pid != 0, !s.excludedApps.contains(app) else { return pass }
            let step = Double(min(abs(dx), 3)) * Self.pixelsPerThumbStep * Self.speed(s)
            glide(dx: dx > 0 ? step : -step, dy: 0, e, pid, s)
            return nil
        }
        // Target unknown: leave the event exactly as it was.
        guard s.smoothScrolling, dx == 0, pid != 0, !s.excludedApps.contains(app) else { return pass }
        var lines = dy
        let now = Self.now
        if lines == 0 {  // sub-line event: accumulate fractional lines until a whole line builds up
            let frac = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            if now - subLineLast > 1 || pid != subLinePid || (frac > 0) != (subLine > 0) { subLine = 0 }  // stale, other app or reversed
            subLineLast = now
            subLinePid = pid
            subLine += frac
            guard abs(subLine) >= 1 else { return abs(subLine) > 0 ? nil : pass }
            lines = subLine > 0 ? 1 : -1
            subLine -= Double(lines)
        }
        // A ratchet that springs back after a notch sends one detent the other way within a few ms.
        let sign = lines > 0 ? 1 : -1
        let sameTarget = pid == lastPid && hypot(e.location.x - lastNotchSpot.x, e.location.y - lastNotchSpot.y) <= 40
        if lastSign != 0, sign != lastSign, sameTarget, abs(lines) == 1, now - lastNotch < Self.bounceWindow, !suppressedBounce {
            suppressedBounce = true
            return nil
        }
        suppressedBounce = false
        let newApp = pid != lastPid
        lastSign = sign
        lastPid = pid
        lastNotchSpot = e.location

        let gap = now - lastNotch
        lastNotch = now
        // Rapid notches (a quick flick, or the wheel in free-spin) build up speed; a pause or another app resets it.
        if newApp || gap > 0.2 { streak = 1 } else if gap < 0.07 { streak = min(streak * 1.25, 6) }
        if remainingY != 0 && (remainingY > 0) != (sign > 0) { remainingY = 0; carryY = 0; streak = 1 }  // reversed: stop
        let accel = s.acceleration ? streak : 1
        let px = Double(sign) * Double(min(abs(lines), 3)) * Self.pixelsPerNotch * Self.speed(s) * accel
        glide(dx: 0, dy: px, e, pid, s)
        return nil
    }

    private static func speed(_ s: ScrollEngine.Settings) -> Double { min(max(s.speed.isFinite ? s.speed : 1, 0.1), 10) }

    // MARK: Which device sent it

    private func fromOurMouse(_ e: CGEvent, _ s: ScrollEngine.Settings) -> Bool {
        let sender = UInt64(bitPattern: e.getIntegerValueField(Self.senderField))
        // No sender: posted by another app (it has a source pid) → not ours; otherwise we can't tell → treat as ours.
        if sender == 0 { return e.getIntegerValueField(.eventSourceUnixProcessID) == 0 }
        if senderCacheDevice != s.deviceID { senderCache.removeAll(); senderCacheDevice = s.deviceID }
        if let known = senderCache[sender] { return known }
        let ours = Self.service(sender, isBelow: s.deviceID)
        if senderCache.count > 64 { senderCache.removeAll() }
        senderCache[sender] = ours
        mxLog("scroll source 0x\(String(sender, radix: 16)) is \(ours ? "the MX Master" : "another device")")
        return ours
    }

    private static func service(_ id: UInt64, isBelow target: UInt64) -> Bool {
        guard target != 0 else { return false }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard entry != 0 else { return false }
        defer { IOObjectRelease(entry) }
        for _ in 0..<8 {
            var entryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(entry, &entryID)
            if entryID == target { return true }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
            IOObjectRelease(entry)
            entry = parent
        }
        return false
    }

    private func bundleID(_ pid: pid_t) -> String {
        if let cached = bundleIDs[pid] { return cached }
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        if bundleIDs.count > 200 { bundleIDs.removeAll() }
        bundleIDs[pid] = id
        return id
    }

    // MARK: Thumb wheel

    private func resetThumb() { thumbPid = -1; thumbAccumulated = 0; thumbCooldownUntil = -.infinity }

    private func thumbWheel(_ dx: Int, _ s: ScrollEngine.Settings) -> Unmanaged<CGEvent>? {
        let now = Self.now
        if now - thumbLast > 0.35 { thumbAccumulated = 0 }
        thumbLast = now
        if now < thumbCooldownUntil { return nil }
        thumbAccumulated += dx
        if abs(thumbAccumulated) >= 2 {
            // dx > 0 is "scroll left" (content moves right), like a two-finger swipe right = back.
            let back = (thumbAccumulated > 0) != s.thumbWheelReversed
            Actions.perform(back ? "swipeBack" : "swipeForward")
            thumbAccumulated = 0
            thumbCooldownUntil = now + 0.6
        }
        return nil
    }

    // MARK: Smooth scrolling

    private func glide(dx: Double, dy: Double, _ e: CGEvent, _ pid: pid_t, _ s: ScrollEngine.Settings) {
        // A notch for a different app starts a fresh glide there instead of bending the old one.
        // A notch for another app or another spot starts a fresh glide instead of bending the old one;
        // the origin stays fixed while a glide runs.
        if animation != nil && (pid != glidePid || hypot(e.location.x - glideLocation.x, e.location.y - glideLocation.y) > 40) {
            endGlide()
        }
        if animation == nil {
            glidePid = pid
            glideLocation = e.location
            glidePhases = s.phases
        }
        if dx != 0 && remainingX != 0 && (remainingX > 0) != (dx > 0) { remainingX = 0; carryX = 0 }
        remainingX = min(max(remainingX + dx, -20_000), 20_000)
        remainingY = min(max(remainingY + dy, -20_000), 20_000)
        if animation == nil {
            lastFrame = Self.now
            let t = Timer(timeInterval: s.frameInterval, repeats: true) { [unowned self] _ in self.frame() }
            RunLoop.current.add(t, forMode: .common)
            animation = t
        }
    }

    private func frame() {
        guard box.get().smoothScrolling else { endGlide(); return }
        let now = Self.now
        let dt = min(max(now - lastFrame, 0), 0.05)   // monotonic clock, bounded both ways
        lastFrame = now
        let k = 1 - exp(-dt / Self.glideTime)          // exponential ease-out
        let y = advance(&remainingY, &carryY, k)
        let x = advance(&remainingX, &carryX, k)
        if y != 0 || x != 0 { post(y, x, phase: phaseOpen ? 2 : 1) }
        if abs(remainingY) < 0.5 && abs(remainingX) < 0.5 {
            let ry = (remainingY + carryY).rounded(), rx = (remainingX + carryX).rounded()
            if ry != 0 || rx != 0 { post(ry, rx, phase: phaseOpen ? 2 : 1) }
            remainingY = 0; remainingX = 0; carryY = 0; carryX = 0
            endGlide()
        }
    }

    /// Moves a fraction k of what's left and returns the whole pixels to post now (sub-pixels carry over).
    private func advance(_ remaining: inout Double, _ carry: inout Double, _ k: Double) -> Double {
        guard remaining.isFinite, carry.isFinite else { remaining = 0; carry = 0; return 0 }
        let step = remaining * k
        remaining -= step
        let total = step + carry
        let whole = total.rounded(.towardZero)
        carry = total - whole
        return whole
    }

    private func endGlide() {
        animation?.invalidate(); animation = nil
        if phaseOpen { post(0, 0, phase: 4) }   // ended
        remainingY = 0; remainingX = 0; carryY = 0; carryX = 0
    }

    /// Pixel event posted through the session tap, so the window server routes it like real input.
    /// (CGEventPostToPid with a freshly made event does NOT work here: it skips the window server, so the
    /// event never gets a target window and apps drop it. Mos only gets away with it by copying the original.)
    /// The glide belongs to the spot it started over: if the pointer has moved away, it stops instead.
    private func post(_ y: Double, _ x: Double, phase: Int64) {
        let phases = glidePhases
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
        if phase != 4, hypot(ev.location.x - glideLocation.x, ev.location.y - glideLocation.y) > 40 {
            endGlide()   // the new event already carries the pointer position: no extra lookup
            return
        }
        ev.flags = []
        ev.setIntegerValueField(.eventSourceUserData, value: marker)
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if phases || phase == 4 { ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase) }
        ev.post(tap: .cgSessionEventTap)
        // Only a posted "began" opens the sequence, so a glide cancelled before its first frame never sends "ended".
        if phase == 4 { phaseOpen = false } else if phases { phaseOpen = true }
    }
}
