// A Logitech Unifying receiver (USB). Mice paired to it are reached through its HID++ interface by their
// slot number (1…6) instead of 0xFF; the receiver tells us when they come and go.
// Protocol facts from Solaar (receiver.py, notifications.py) and logiops (hidpp10/Receiver.cpp):
//   register 0x00, flag 0x000100: report wireless devices coming and going;
//   register 0x02 := 0x02: report every paired device now;
//   the report: 10 <slot> 41 <protocol> <flags> <wireless id, low byte first>, flags 0x40 = link down;
//   10 <slot> 40 02 …: unpaired; 10 <slot> 8F <feature> <function> <code>: request not delivered.
import Foundation
@preconcurrency import IOKit.hid

@MainActor
final class Receiver {
    nonisolated static let productIDs: Set<Int> = [0xC52B, 0xC532]

    let info: HIDPPDevice.Info
    var ref: IOHIDDevice { info.ref }
    /// A paired device came online (or was reported online again) or went away. `asked`: this may just be the answer to enumerate().
    var onDevice: ((_ slot: UInt8, _ wirelessID: Int, _ online: Bool, _ asked: Bool) -> Void)?
    private var devices: [UInt8: HIDPPDevice] = [:]
    private let sink = InputSink(reportIDs: [0x10, 0x11])
    private let writeQueue = DispatchQueue(label: "local.mx-options.receiver-write", qos: .userInitiated)
    private var closed = false
    private var lastEnumerate = -Double.infinity
    private var unconfirmed = Set<UInt8>()   // registers written by the last enumerate() and not acknowledged yet
    /// While the screen is locked macOS refuses writes; the unlock enumerates again.
    var isPaused: () -> Bool = { false }

    init(_ info: HIDPPDevice.Info) {
        self.info = info
        sink.onReport = { [weak self] in self?.handle($0) }
        sink.register(info.ref, on: info.thread)
        // Enumerate only once the callback is registered, or the answers could be missed.
        info.thread.async { [weak self] in onMain { self?.enumerate() } }
    }

    func close() {
        guard !closed else { return }
        closed = true
        devices = [:]
        sink.unregister(info.ref, on: info.thread)
    }

    func add(_ d: HIDPPDevice) { devices[d.index] = d }
    func remove(_ d: HIDPPDevice) { if devices[d.index] === d { devices[d.index] = nil } }

    /// What a mouse in `slot` looks like to HIDPPDevice.
    func deviceInfo(slot: UInt8, model: MouseModel) -> HIDPPDevice.Info {
        var i = info
        i.productID = model.productID
        i.name = model.name
        i.index = slot
        i.receiver = self
        return i
    }

    /// Asks for notifications and for a report of every paired device. Safe to repeat; tried again,
    /// quickly at first, until the receiver confirms both (it may have just been plugged in).
    func enumerate(attempt: Int = 1) {
        guard !closed else { return }
        guard !isPaused() else { return }
        unconfirmed = [0x00, 0x02]
        let asked = ProcessInfo.processInfo.systemUptime
        lastEnumerate = asked
        write([0xFF, 0x80, 0x00, 0x00, 0x01, 0x00])
        write([0xFF, 0x80, 0x02, 0x02, 0x00, 0x00])
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(attempt * 2, 30)) * 1_000_000_000)
            // Not if it has confirmed, or was asked again since.
            if let self, !self.unconfirmed.isEmpty, self.lastEnumerate == asked { self.enumerate(attempt: attempt + 1) }
        }
    }

    private func write(_ b: [UInt8]) {
        guard let out = info.shortOutput,
              let v = IOHIDValueCreateWithBytes(kCFAllocatorDefault, out, mach_absolute_time(), b, b.count) else { return }
        let ref = info.ref
        writeQueue.async {
            let r = IOHIDDeviceSetValue(ref, out, v)
            if r != kIOReturnSuccess { mxLog("receiver write failed: 0x\(String(UInt32(bitPattern: r), radix: 16))") }
        }
    }

    enum Event: Equatable { case link(slot: UInt8, wirelessID: Int, online: Bool), unpaired(slot: UInt8), confirmed(register: UInt8) }

    /// Receiver notifications (nil for anything else, i.e. traffic of a paired device).
    nonisolated static func parse(_ b: [UInt8]) -> Event? {
        guard b.count >= 7, b[0] == 0x10 else { return nil }
        if b[1] == 0xFF, b[2] == 0x80 { return .confirmed(register: b[3]) }   // the reply to a register write
        guard (1...6).contains(b[1]) else { return nil }
        if b[2] == 0x41 { return .link(slot: b[1], wirelessID: Int(b[6]) << 8 | Int(b[5]), online: b[4] & 0x40 == 0) }
        if b[2] == 0x40, b[3] == 0x02 { return .unpaired(slot: b[1]) }
        if b[2] == 0x8F, b[5] == 0x08 { return .unpaired(slot: b[1]) }   // "unknown device": we missed the unpairing
        return nil
    }

    /// Some paths deliver a report without its id (HIDPPDevice.handle does the same).
    nonisolated static func withReportID(_ b: [UInt8]) -> [UInt8] {
        b.count == 6 ? [0x10] + b : b.count == 19 ? [0x11] + b : b
    }

    private func handle(_ raw: [UInt8]) {
        let b = Self.withReportID(raw)
        guard !closed, b.count >= 7 else { return }
        switch Self.parse(b) {
        case .link(let slot, let id, let online):
            onDevice?(slot, id, online, ProcessInfo.processInfo.systemUptime - lastEnumerate < 1)
        case .unpaired(let slot): onDevice?(slot, 0, false, false)
        case .confirmed(let register): unconfirmed.remove(register)
        case nil: devices[b[1]]?.handle(b)
        }
    }
}
