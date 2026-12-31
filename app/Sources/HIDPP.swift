// HID++ 2.0 on macOS, over Bluetooth LE or through a Unifying receiver (Receiver.swift).
// Bluetooth channel facts (verified with probe/ on an MX Master 2S, macOS 27):
//   vendor collection FF43:0202, long report 0x11 with a 19-byte body, device index 0xFF.
//   Write the vendor output element (IOHIDDeviceSetValue family); IOHIDDeviceSetReport is
//   unreliable on recent macOS (same finding as github.com/RRY/lazy-mouse, MIT).
// The vendor collection is one usage pair on the same IOHIDDevice as the mouse and keyboard
// collections, so the input-report callback also sees every pointer report: only report 0x11 is HID++.
// Every IOHID call except the write runs on HIDThread (see there for why); the write has its own queue.
import Foundation
@preconcurrency import IOKit.hid  // IOHIDDevice/Element/Value are captured by the write queue (CF objects, used immutably)

let kLogitechVID = 0x046D

@MainActor
final class HIDPPDevice {
    let ref: IOHIDDevice
    let name: String
    let productID: Int
    /// IORegistry entry id of the device. Scroll events carry the id of a service below it (field 87),
    /// which lets the scroll tap tell this mouse's events from any other pointing device's.
    let serviceID: UInt64
    /// Stays the same across reconnects (for Bluetooth it's derived from the mouse's address).
    let locationID: Int
    /// 0xFF over Bluetooth, the slot number behind a receiver.
    let index: UInt8
    /// Behind a receiver a sleeping mouse is still "attached" but silent, so silence says nothing about the link.
    let viaReceiver: Bool
    private weak var receiver: Receiver?   // owns the input callback for all its mice
    private let output: IOHIDElement
    private let sink: InputSink?           // Bluetooth only
    private let thread: HIDThread   // the thread of the manager that found this device
    private var invalidated = false
    private var waiter: Waiter?
    private var nextID = 0
    private var nextSwID: UInt8 = 0
    private var tail: Task<Void, Never>?
    private(set) var featureIndex: [UInt16: UInt8] = [:]
    var onNotification: ((_ featIdx: UInt8, _ event: UInt8, _ params: [UInt8]) -> Void)?
    /// Called when a request finally gets no answer (after its retry).
    var onTimeout: (() -> Void)?

    // Health counters: requests that got no answer in a row, and a total the caller can compare
    // before/after a batch (a rejected setting is permanent; timeouts and a mouse that stays busy
    // are transient and counted in `timeouts`).
    private(set) var consecutiveTimeouts = 0
    private(set) var timeouts = 0
    /// Requests macOS itself refused to send (kIOReturnNotPermitted; also counted in `timeouts`). It does so
    /// while the screen is locked and for a moment after it reports the unlock. Says nothing about the link.
    private(set) var refusals = 0
    private var refusing = false   // the last request was refused (so a series is logged once)
    /// Set when quitting (beginShutdown): no retries, and every request except an urgent one fails at
    /// once, so restoring the buttons gets the remaining time.
    private(set) var noRetries = false
    private var shuttingDown = false
    /// Set while the screen is locked (macOS refuses writes then): ordinary requests, including the one in
    /// flight, end at once as `paused`. That says nothing about the link, so it counts as transient only.
    var paused = false {
        didSet {
            consecutiveTimeouts = 0
            if paused, let w = waiter, !w.urgent { finish(w.id, .paused) }
        }
    }
    /// Writes go out from here. IOHIDDeviceSetValue is synchronous (the WithCallback variant is too:
    /// IOHIDFamily ignores its callback and timeout), so a stalled BLE write must not block the main thread.
    /// One queue per device, so a write stuck on an old connection can't hold up a new one.
    private let writeQueue = DispatchQueue(label: "local.mx-options.hidpp-write", qos: .userInitiated)

    fileprivate enum Reply { case ok([UInt8]), error(UInt8), timeout, refused, unreachable, paused, closed }
    private struct Waiter {
        let feat: UInt8, funcSw: UInt8, id: Int
        let urgent: Bool, replyTimeout: Double
        let write: WriteContext
        let cont: CheckedContinuation<Reply, Never>
        var deadline: Task<Void, Never>
    }

    /// HID++ 2.0 error codes worth naming in the log.
    private static let errorNames: [UInt8: String] = [
        1: "unknown", 2: "invalid argument", 3: "out of range", 4: "hardware error", 5: "internal",
        6: "invalid feature index", 7: "invalid function", 8: "busy", 9: "unsupported",
    ]

    /// What the HID thread found out about a matched device (mouse or receiver); nil unless it exposes the
    /// HID++ vendor collection.
    struct Info: @unchecked Sendable {   // CF objects, used immutably
        let ref: IOHIDDevice, output: IOHIDElement
        var productID: Int, name: String
        let serviceID: UInt64, locationID: Int
        let thread: HIDThread
        var shortOutput: IOHIDElement?     // set for a receiver itself (7-byte reports, id 0x10)
        var index: UInt8 = 0xFF
        weak var receiver: Receiver?       // set for a mouse behind a receiver
    }

    /// Runs on HIDThread (it reads device properties, which IOHIDFamily may guard with the device lock).
    nonisolated static func inspect(_ ref: IOHIDDevice, on thread: HIDThread) -> Info? {
        let pairs = (IOHIDDeviceGetProperty(ref, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]) ?? []
        let productID = (IOHIDDeviceGetProperty(ref, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let isReceiver = Receiver.productIDs.contains(productID)
        guard pairs.contains(where: { ($0[kIOHIDDeviceUsagePageKey] ?? 0) == (isReceiver ? 0xFF00 : 0xFF43) }) else { return nil }
        let els = (IOHIDDeviceCopyMatchingElements(ref, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
        func output(_ reportID: UInt32, _ count: UInt32) -> IOHIDElement? {
            els.first {
                IOHIDElementGetUsagePage($0) >= 0xFF00 && IOHIDElementGetType($0) == kIOHIDElementTypeOutput
                    && IOHIDElementGetReportID($0) == reportID && IOHIDElementGetReportCount($0) == count && IOHIDElementGetReportSize($0) == 8
            }
        }
        guard let long = output(0x11, 19) else { return nil }
        var short: IOHIDElement?
        if isReceiver {
            short = output(0x10, 6)
            guard short != nil else { return nil }
        }
        return Info(ref: ref, output: long, productID: productID,
                    name: ((IOHIDDeviceGetProperty(ref, kIOHIDProductKey as CFString) as? String) ?? "Logitech mouse")
                        .trimmingCharacters(in: .whitespaces),
                    serviceID: scrollRoot(IOHIDDeviceGetService(ref), isReceiver),
                    locationID: (IOHIDDeviceGetProperty(ref, kIOHIDLocationIDKey as CFString) as? Int) ?? 0, thread: thread, shortOutput: short)
    }

    /// The registry entry that this device's scroll events come from below: the device itself, or for a
    /// receiver the USB device, because the pointer is on another interface than HID++.
    nonisolated private static func scrollRoot(_ service: io_service_t, _ isReceiver: Bool) -> UInt64 {
        var id: UInt64 = 0
        guard isReceiver else { IORegistryEntryGetRegistryEntryID(service, &id); return id }
        var entry = service
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        for _ in 0..<8 {
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 { IORegistryEntryGetRegistryEntryID(entry, &id); return id }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(entry)
            entry = parent
        }
        return 0   // not found: scrolling is left alone, buttons still work
    }

    init(_ info: Info) {
        ref = info.ref
        output = info.output
        productID = info.productID
        name = info.name
        serviceID = info.serviceID
        locationID = info.locationID
        thread = info.thread
        index = info.index
        receiver = info.receiver
        viaReceiver = info.receiver != nil
        sink = info.receiver == nil ? InputSink(reportIDs: [0x11]) : nil
        if let receiver { receiver.add(self); return }
        // Pointer/keyboard reports share this callback; only 0x11 is HID++.
        sink?.onReport = { [weak self] in self?.handle($0) }
        sink?.register(ref, on: thread)
    }

    /// Runs `block` on the main actor once the input callback is registered (writes go out on another
    /// queue, so a request sent earlier could get its reply before anyone listens).
    func afterRegistration(_ block: @escaping @MainActor () -> Void) {
        let b = UncheckedRef(block)
        thread.async { onMain { b.value() } }
    }

    /// Must be called before dropping the device. Fails the request in flight (cancelling its write and,
    /// through finish(), every write still queued behind it), then unregisters the input callback on the
    /// HID thread (IOKit matches the registration by its context). The sink stays alive (see init).
    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        if let w = waiter { finish(w.id, .closed) }
        sink?.unregister(ref, on: thread)
        receiver?.remove(self)
    }

    /// Ping, then look up the feature indexes we use. Fails (so the caller retries) if any lookup
    /// gets no answer; a feature the mouse doesn't have answers with index 0 and is simply absent.
    func discover() async -> Bool {
        guard await call(0x00, 1, [0, 0, 0x5A]) != nil else { return false }
        var found: [UInt16: UInt8] = [:]
        for fid: UInt16 in [0x1000, 0x1004, 0x1B04, 0x1D4B, 0x2110, 0x2111, 0x2121, 0x2201, 0x2205] {
            guard !Task.isCancelled,   // the caller has been replaced
                  let r = await call(0x00, 0, [UInt8(fid >> 8), UInt8(fid & 0xFF)]), let i = r.first else { return false }
            if i != 0 { found[fid] = i }
        }
        featureIndex = found
        return true
    }

    /// Root feature ping: any answer proves the link is alive.
    func ping() async -> Bool { await call(0x00, 1, [0, 0, 0x5A]) != nil }

    func call(feature: UInt16, _ fn: UInt8, _ params: [UInt8] = []) async -> [UInt8]? {
        guard let idx = featureIndex[feature] else { return nil }
        return await call(idx, fn, params)
    }

    /// Sends one request and returns the reply's parameters, or nil. A BUSY answer is retried up to
    /// three times with a short backoff, and a request that gets no answer is sent once more (all our
    /// requests are idempotent). Any other error is final.
    func call(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8] = []) async -> [UInt8]? {
        var busyRetries = 0, timeoutRetries = 0
        while true {
            let reply = await enqueue(feat, fn, params)
            if case .refused = reply {
                if !refusing { mxLog("macOS refuses writes to \(name) for now") }
                refusing = true
                refusals += 1
                timeouts += 1
                return nil
            }
            refusing = false
            switch reply {
            case .ok(let p):
                consecutiveTimeouts = 0
                return p
            case .error(let code) where code == 8:
                guard busyRetries < 3, !noRetries else {   // still busy: transient, so callers retry later
                    consecutiveTimeouts = 0
                    timeouts += 1
                    return nil
                }
                busyRetries += 1
                try? await Task.sleep(nanoseconds: UInt64(busyRetries) * 100_000_000)
            case .error(let code):
                consecutiveTimeouts = 0   // it answered, so the link is alive
                mxLog("HID++ feature \(feat) fn \(fn) rejected: \(Self.errorNames[code] ?? "error \(code)")")
                return nil
            case .timeout where timeoutRetries < 1 && !invalidated && !noRetries:
                timeoutRetries += 1
            case .timeout:
                consecutiveTimeouts += 1
                onTimeout?()
                timeouts += 1
                return nil
            case .unreachable:   // asleep or out of the receiver's range: transient, and not a broken link
                consecutiveTimeouts = 0
                timeouts += 1
                return nil
            case .paused:
                timeouts += 1
                return nil
            case .refused, .closed:   // refused: handled above
                return nil
            }
        }
    }

    /// Quitting: fail the request on the wire and every queued one right away (each takes no time once
    /// it reaches the front), so only the urgent restore requests that follow use the quit deadline.
    func beginShutdown() {
        noRetries = true
        shuttingDown = true
        if let w = waiter, !w.urgent { finish(w.id, .closed) }
    }

    /// A single urgent attempt with a short deadline and no retries (restoring buttons when quitting).
    func callOnce(feature: UInt16, _ fn: UInt8, _ params: [UInt8], timeout: Double) async -> Bool {
        guard let idx = featureIndex[feature] else { return false }
        if case .ok = await enqueue(idx, fn, params, timeout: timeout, urgent: true) { return true }
        return false
    }

    /// One request on the wire at a time. Each gets the next software id (1…15), so a late reply to a
    /// timed-out request can't be mistaken for the reply to the next one.
    private func enqueue(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8], timeout: Double = 1.5,
                         urgent: Bool = false) async -> Reply {
        let previous = tail
        let task = Task<Reply, Never> { @MainActor in
            await previous?.value
            return await self.send(feat, fn, params, timeout: timeout, urgent: urgent)
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    private func body(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8]) -> [UInt8] {
        nextSwID = nextSwID % 15 + 1  // 1…15; 0 is reserved for notifications from the device
        var b = [UInt8](repeating: 0, count: 19)
        b[0] = index; b[1] = feat; b[2] = (fn << 4) | nextSwID
        for (i, p) in params.prefix(16).enumerated() { b[3 + i] = p }
        return b
    }

    private func send(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8], timeout: Double, urgent: Bool) async -> Reply {
        if invalidated || (shuttingDown && !urgent) { return .closed }
        if paused && !urgent { return .paused }
        let b = body(feat, fn, params)
        nextID += 1
        let id = nextID
        return await withCheckedContinuation { cont in
            // An ordinary request's timeout starts before the write, so a stalled write can't extend it (and
            // on timeout its write is cancelled if it hasn't gone out yet, so no backlog builds up behind a stall).
            // An urgent one gets a longer outer deadline here and its own reply timeout once its write starts.
            let deadline = startDeadline(id, urgent ? max(timeout, 4) : timeout)
            let ctx = WriteContext(device: self, id: id, urgent: urgent)
            waiter = Waiter(feat: feat, funcSw: b[2], id: id, urgent: urgent, replyTimeout: timeout, write: ctx, cont: cont, deadline: deadline)
            write(b, ctx)
        }
    }

    private func startDeadline(_ id: Int, _ timeout: Double) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { self.finish(id, .timeout) }
        }
    }

    /// An urgent (restore) request's reply deadline starts when its write actually goes out, so a stalled
    /// write ahead of it can't use up its time while it waits; the quit deadline still bounds the total.
    fileprivate func writeStarted(_ ctx: WriteContext) {
        guard ctx.urgent, var w = waiter, w.id == ctx.id else { return }
        w.deadline.cancel()
        w.deadline = startDeadline(ctx.id, w.replyTimeout)
        waiter = w
    }

    /// Element write on the device's write queue; the request's deadline runs on the main actor, so a
    /// stalled write only costs that request its timeout. A write whose request has already finished
    /// (timed out, failed, or the device went away / is quitting) is skipped. A failed write fails the
    /// request at once (and call() retries it once, unless macOS refused it).
    private func write(_ b: [UInt8], _ ctx: WriteContext) {
        guard !invalidated,
              let v = IOHIDValueCreateWithBytes(kCFAllocatorDefault, output, mach_absolute_time(), b, b.count)
        else { finish(ctx.id, .closed); return }
        let ref = ref, output = output
        writeQueue.async {
            guard ctx.begin() else { return }
            if ctx.urgent { onMain { ctx.device?.writeStarted(ctx) } }
            let result = IOHIDDeviceSetValue(ref, output, v)
            guard result != kIOReturnSuccess else { return }
            onMain {
                if result == kIOReturnNotPermitted { ctx.device?.finish(ctx.id, .refused); return }
                mxLog("HID++ write failed: 0x\(String(UInt32(bitPattern: result), radix: 16))")
                ctx.device?.finish(ctx.id, .timeout)
            }
        }
    }

    fileprivate func finish(_ id: Int, _ reply: Reply) {
        guard let w = waiter, w.id == id else { return }
        waiter = nil
        w.write.cancel()   // not sent yet → never sent
        w.deadline.cancel()
        w.cont.resume(returning: reply)
    }

    func handle(_ raw: [UInt8]) {
        guard !invalidated else { return }
        var b = raw
        if b.count == 19 { b.insert(0x11, at: 0) }  // some paths deliver the body without its report id
        guard b.count >= 7 else { return }
        if b[0] == 0x10 {   // from the receiver: it couldn't deliver the request
            if b[2] == 0x8F, let w = waiter, w.feat == b[3], w.funcSw == b[4] { finish(w.id, .unreachable) }
            return
        }
        guard b[0] == 0x11 else { return }
        if b[2] == 0xFF {  // error: FF <feat> <funcSw> <code>
            if let w = waiter, w.feat == b[3], w.funcSw == b[4] { finish(w.id, .error(b[5])) }
            return
        }
        if (b[3] & 0x0F) == 0 {
            onNotification?(b[2], b[3] >> 4, Array(b[4...]))
        } else if let w = waiter, w.feat == b[2], w.funcSw == b[3] {
            finish(w.id, .ok(Array(b[4...])))
        }  // else: a late reply to a request that already timed out; ignore it
    }
}

/// One write: `device` is only read on the main actor; `state` is shared with the write queue.
private final class WriteContext: @unchecked Sendable {
    weak var device: HIDPPDevice?
    let id: Int, urgent: Bool
    private let lock = NSLock()
    private var cancelled = false, started = false
    init(device: HIDPPDevice, id: Int, urgent: Bool) { self.device = device; self.id = id; self.urgent = urgent }
    /// Write queue: true if the write may go out (it wasn't cancelled first).
    func begin() -> Bool { lock.lock(); defer { lock.unlock() }; started = !cancelled; return started }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

/// Input-report callback, context and buffer. Never freed once registered (a few dozen bytes per
/// connection): IOKit keeps the buffer installed after the callback is unregistered and copies reports
/// into it before checking for a callback (IOHIDDeviceClass), possibly late, after waiting for the device lock.
final class InputSink: @unchecked Sendable {
    private static let size = 64
    private let reportIDs: Set<UInt32>
    /// Set on the main actor before registration, called there only.
    var onReport: (@MainActor ([UInt8]) -> Void)?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)

    init(reportIDs: Set<UInt32>) { self.reportIDs = reportIDs }
    deinit { buffer.deallocate() }

    func register(_ ref: IOHIDDevice, on thread: HIDThread) {
        thread.async { [self] in
            let ctx = Unmanaged.passRetained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(ref, buffer, Self.size, { ctx, _, _, _, reportID, report, length in
                guard let ctx else { return }
                let sink = Unmanaged<InputSink>.fromOpaque(ctx).takeUnretainedValue()
                guard sink.reportIDs.contains(reportID) else { return }   // before any copying or thread hop
                let bytes = Array(UnsafeBufferPointer(start: report, count: length))
                onMain { sink.onReport?(bytes) }
            }, ctx)
        }
    }

    /// IOKit matches the registration by its context.
    func unregister(_ ref: IOHIDDevice, on thread: HIDThread) {
        thread.async { [self] in
            IOHIDDeviceRegisterInputReportCallback(ref, buffer, Self.size, nil, Unmanaged.passUnretained(self).toOpaque())
        }
    }
}
