// HID++ 2.0 over Bluetooth LE on macOS.
// Channel facts (verified with probe/ on an MX Master 2S, macOS 27):
//   vendor collection FF43:0202, long report 0x11 with a 19-byte body, device index 0xFF.
//   Write the vendor output element (IOHIDDeviceSetValue family); IOHIDDeviceSetReport is
//   unreliable on recent macOS (same finding as github.com/RRY/lazy-mouse, MIT).
// The vendor collection is one usage pair on the same IOHIDDevice as the mouse and keyboard
// collections, so the input-report callback also sees every pointer report: only report 0x11 is HID++.
import Foundation
import IOKit.hid

let kLogitechVID = 0x046D

@MainActor
final class HIDPPDevice {
    let ref: IOHIDDevice
    let name: String
    let productID: Int
    /// IORegistry entry id of the device. Scroll events carry the id of a service below it (field 87),
    /// which lets the scroll tap tell this mouse's events from any other pointing device's.
    let serviceID: UInt64
    private let output: IOHIDElement
    private let inbuf: UnsafeMutablePointer<UInt8>
    private var callbackContext: UnsafeMutableRawPointer?
    private var invalidated = false
    private var waiter: Waiter?
    private var nextID = 0
    private var nextSwID: UInt8 = 0
    private var tail: Task<Void, Never>?
    private(set) var featureIndex: [UInt16: UInt8] = [:]
    var onNotification: ((_ featIdx: UInt8, _ event: UInt8, _ params: [UInt8]) -> Void)?

    // Health counters: requests that got no answer in a row, and totals the caller can compare
    // before/after a batch (a rejected setting is permanent; timeouts and a mouse that stays busy
    // are transient and counted in `timeouts`).
    private(set) var consecutiveTimeouts = 0
    private(set) var timeouts = 0
    private(set) var rejections = 0
    /// Set when quitting: no retries, so restoring the buttons gets the remaining time.
    var noRetries = false

    fileprivate enum Reply { case ok([UInt8]), error(UInt8), timeout, closed }
    private struct Waiter {
        let feat: UInt8, funcSw: UInt8, id: Int
        let cont: CheckedContinuation<Reply, Never>
        let deadline: Task<Void, Never>
    }

    /// HID++ 2.0 error codes worth naming in the log.
    private static let errorNames: [UInt8: String] = [
        1: "unknown", 2: "invalid argument", 3: "out of range", 4: "hardware error", 5: "internal",
        6: "invalid feature index", 7: "invalid function", 8: "busy", 9: "unsupported",
    ]

    /// Returns nil unless the device exposes the HID++ vendor collection.
    init?(_ ref: IOHIDDevice) {
        let pairs = (IOHIDDeviceGetProperty(ref, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]) ?? []
        guard pairs.contains(where: { ($0[kIOHIDDeviceUsagePageKey] ?? 0) == 0xFF43 }) else { return nil }
        let els = (IOHIDDeviceCopyMatchingElements(ref, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
        guard let out = els.first(where: {
            IOHIDElementGetUsagePage($0) >= 0xFF00 && IOHIDElementGetType($0) == kIOHIDElementTypeOutput
                && IOHIDElementGetReportID($0) == 0x11 && IOHIDElementGetReportCount($0) == 19 && IOHIDElementGetReportSize($0) == 8
        }) else { return nil }
        self.ref = ref
        self.output = out
        self.inbuf = .allocate(capacity: 64)
        self.productID = (IOHIDDeviceGetProperty(ref, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        self.name = ((IOHIDDeviceGetProperty(ref, kIOHIDProductKey as CFString) as? String) ?? "Logitech mouse")
            .trimmingCharacters(in: .whitespaces)
        var entryID: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(ref), &entryID)
        self.serviceID = entryID
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        callbackContext = ctx
        IOHIDDeviceRegisterInputReportCallback(ref, inbuf, 64, { ctx, _, _, _, reportID, report, length in
            // Pointer/keyboard reports share this callback; drop them before any copying or actor hop.
            guard reportID == 0x11, let ctx else { return }
            let dev = Unmanaged<HIDPPDevice>.fromOpaque(ctx).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            MainActor.assumeIsolated { dev.handle(bytes) }
        }, ctx)
    }

    /// Must be called before dropping the device. Unregisters the input callback (IOKit matches the
    /// registration by its context, so pass the same one), fails any in-flight request, and frees the
    /// report buffer once input delivery has drained.
    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        IOHIDDeviceRegisterInputReportCallback(ref, inbuf, 64, nil, callbackContext)
        callbackContext = nil
        if let w = waiter { waiter = nil; w.deadline.cancel(); w.cont.resume(returning: .closed) }
        let buffer = inbuf
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { buffer.deallocate() }
    }

    /// Ping, then look up the feature indexes we use. Fails (so the caller retries) if any lookup
    /// gets no answer; a feature the mouse doesn't have answers with index 0 and is simply absent.
    func discover() async -> Bool {
        guard await call(0x00, 1, [0, 0, 0x5A]) != nil else { return false }
        var found: [UInt16: UInt8] = [:]
        for fid: UInt16 in [0x1000, 0x1004, 0x1B04, 0x1D4B, 0x2110, 0x2111, 0x2121, 0x2201] {
            guard let r = await call(0x00, 0, [UInt8(fid >> 8), UInt8(fid & 0xFF)]), let i = r.first else { return false }
            if i != 0 { found[fid] = i }
        }
        featureIndex = found
        return true
    }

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
            switch await enqueue(feat, fn, params) {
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
                rejections += 1
                mxLog("HID++ feature \(feat) fn \(fn) rejected: \(Self.errorNames[code] ?? "error \(code)")")
                return nil
            case .timeout where timeoutRetries < 1 && !invalidated && !noRetries:
                timeoutRetries += 1
            case .timeout:
                consecutiveTimeouts += 1
                timeouts += 1
                return nil
            case .closed:
                return nil
            }
        }
    }

    /// A single attempt with a short deadline and no retries (used when quitting).
    func callOnce(feature: UInt16, _ fn: UInt8, _ params: [UInt8], timeout: Double) async -> Bool {
        guard let idx = featureIndex[feature] else { return false }
        if case .ok = await enqueue(idx, fn, params, timeout: timeout) { return true }
        return false
    }

    /// One request on the wire at a time. Each gets the next software id (1…15), so a late reply to a
    /// timed-out request can't be mistaken for the reply to the next one.
    private func enqueue(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8], timeout: Double = 1.5) async -> Reply {
        let previous = tail
        let task = Task<Reply, Never> { @MainActor in
            await previous?.value
            return await self.send(feat, fn, params, timeout: timeout)
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    private func body(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8]) -> [UInt8] {
        nextSwID = nextSwID % 15 + 1  // 1…15; 0 is reserved for notifications from the device
        var b = [UInt8](repeating: 0, count: 19)
        b[0] = 0xFF; b[1] = feat; b[2] = (fn << 4) | nextSwID
        for (i, p) in params.prefix(16).enumerated() { b[3 + i] = p }
        return b
    }

    private func send(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8], timeout: Double) async -> Reply {
        if invalidated { return .closed }
        let b = body(feat, fn, params)
        nextID += 1
        let id = nextID
        return await withCheckedContinuation { cont in
            // The timeout starts before the write, so a stalled write can't extend it.
            let deadline = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if !Task.isCancelled { self.finish(id, .timeout) }
            }
            waiter = Waiter(feat: feat, funcSw: b[2], id: id, cont: cont, deadline: deadline)
            write(b, id: id)
        }
    }

    /// Asynchronous element write with its own deadline, so a stalled BLE write never blocks the main
    /// thread. If it can't even be queued the request fails (and call() retries it once).
    private func write(_ b: [UInt8], id: Int) {
        guard !invalidated,
              let v = IOHIDValueCreateWithBytes(kCFAllocatorDefault, output, mach_absolute_time(), b, b.count)
        else { finish(id, .closed); return }
        let box = Unmanaged.passRetained(WriteContext(device: self, id: id)).toOpaque()
        let queued = IOHIDDeviceSetValueWithCallback(ref, output, v, 1.0, { ctx, result, _, _ in
            let w = Unmanaged<WriteContext>.fromOpaque(ctx!).takeRetainedValue()
            if result != kIOReturnSuccess {
                MainActor.assumeIsolated { w.device?.finish(w.id, .timeout) }
            }
        }, box)
        if queued != kIOReturnSuccess {
            Unmanaged<WriteContext>.fromOpaque(box).release()
            finish(id, .timeout)
        }
    }

    fileprivate func finish(_ id: Int, _ reply: Reply) {
        guard let w = waiter, w.id == id else { return }
        waiter = nil
        w.deadline.cancel()
        w.cont.resume(returning: reply)
    }

    private func handle(_ raw: [UInt8]) {
        guard !invalidated else { return }
        var b = raw
        if b.count == 19 { b.insert(0x11, at: 0) }  // some paths deliver the body without its report id
        guard b.count >= 7, b[0] == 0x11 else { return }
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

private final class WriteContext {
    weak var device: HIDPPDevice?
    let id: Int
    init(device: HIDPPDevice, id: Int) { self.device = device; self.id = id }
}
