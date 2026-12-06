// Read-only HID++ 2.0 probe for Logitech devices over Bluetooth LE on macOS.
// Sends only "get" requests: it changes nothing on the device.
import Foundation
import IOKit.hid

let logiVID = 0x046D
let swID: UInt8 = 0x0A  // our software id (Logi uses others; responses are matched on it)

final class Dev {
    let ref: IOHIDDevice
    var longReportID: UInt8 = 0x11
    var inbuf = [UInt8](repeating: 0, count: 64)
    var pending: [UInt8]? = nil
    var waitingFor: (UInt8, UInt8)? = nil  // (featIdx, funcSw)
    init(_ r: IOHIDDevice) { ref = r }

    func prop(_ k: String) -> Any? { IOHIDDeviceGetProperty(ref, k as CFString) }

    func describeElements() {
        guard let els = IOHIDDeviceCopyMatchingElements(ref, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else { return }
        var seen = Set<String>()
        for e in els {
            let up = IOHIDElementGetUsagePage(e), u = IOHIDElementGetUsage(e)
            let rid = IOHIDElementGetReportID(e), t = IOHIDElementGetType(e).rawValue
            let s = String(format: "  page 0x%04X usage 0x%04X reportID 0x%02X type %d size %d x %d",
                           up, u, rid, t, IOHIDElementGetReportSize(e), IOHIDElementGetReportCount(e))
            if up >= 0xFF00 && !seen.contains(s) { seen.insert(s); print(s) }
        }
    }

    func send(_ feat: UInt8, _ fn: UInt8, _ params: [UInt8] = [], timeout: Double = 1.5) -> [UInt8]? {
        var msg = [UInt8](repeating: 0, count: 20)
        msg[0] = longReportID; msg[1] = 0xFF; msg[2] = feat; msg[3] = (fn << 4) | swID
        for (i, p) in params.prefix(16).enumerated() { msg[4 + i] = p }
        // Recent macOS drops IOHIDDeviceSetReport on BLE (per lazy-mouse); write the vendor output element instead.
        for useSetValue in [true, false] {
            pending = nil; waitingFor = (feat, msg[3])
            var r: IOReturn
            if useSetValue, let el = outputElement {
                let body = Array(msg[1...])  // 19-byte body; report id comes from the element
                guard let v = IOHIDValueCreateWithBytes(kCFAllocatorDefault, el, mach_absolute_time(), body, body.count) else { continue }
                r = IOHIDDeviceSetValue(ref, el, v)
            } else if useSetValue { continue }
            else { r = IOHIDDeviceSetReport(ref, kIOHIDReportTypeOutput, CFIndex(longReportID), msg, msg.count) }
            if r != kIOReturnSuccess { print(String(format: "  %@ failed 0x%08X", useSetValue ? "SetValue" : "SetReport", r)); continue }
            let end = Date().addingTimeInterval(timeout)
            while pending == nil && Date() < end { CFRunLoopRunInMode(.defaultMode, 0.02, true) }
            waitingFor = nil
            if let p = pending { if sendMethod == nil { sendMethod = useSetValue ? "IOHIDDeviceSetValue" : "IOHIDDeviceSetReport"; print("Send method that works: \(sendMethod!)") }; return p }
        }
        return nil
    }

    var sendMethod: String? = nil
    lazy var outputElement: IOHIDElement? = {
        let els = (IOHIDDeviceCopyMatchingElements(ref, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
        return els.first { IOHIDElementGetUsagePage($0) >= 0xFF00 && IOHIDElementGetType($0) == kIOHIDElementTypeOutput
            && IOHIDElementGetReportCount($0) == 19 && IOHIDElementGetReportSize($0) == 8 }
    }()

    func onInput(_ buf: UnsafeMutablePointer<UInt8>, _ len: Int) {
        var b = Array(UnsafeBufferPointer(start: buf, count: len))
        if b.first != 0x11 && b.first != 0x10 { b.insert(longReportID, at: 0) }  // report id may be stripped
        guard b.count >= 7, let (f, fs) = waitingFor else { return }
        if b[2] == f && b[3] == fs { pending = Array(b[4...]) }
        else if b[2] == 0xFF && b[3] == f && b[4] == fs { print(String(format: "  HID++ error 0x%02X", b[5])); pending = [] }
    }
}

func hex(_ a: [UInt8]) -> String { a.map { String(format: "%02X", $0) }.joined(separator: " ") }

// When launched as MXProbe.app there is no terminal: write to a file (path as argv[1], else a default).
if isatty(STDOUT_FILENO) == 0 {
    let record = CommandLine.arguments.contains("--record")
    let out = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("--") }
        ?? NSHomeDirectory() + "/vibe/mx-options/probe/" + (record ? "record-output.txt" : "probe-output.txt")
    freopen(out, "w", stdout); freopen(out, "a", stderr)
}
setvbuf(stdout, nil, _IOLBF, 0)
print("MX Probe run at \(Date())")

// Input Monitoring: the 2S also exposes a keyboard collection, so opening it needs this permission.
let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
print("Input Monitoring access: \(access == kIOHIDAccessTypeGranted ? "granted" : access == kIOHIDAccessTypeDenied ? "denied" : "not decided")")
if access != kIOHIDAccessTypeGranted {
    let ok = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    print("Requested access -> \(ok)")
    if !ok {
        print("Not granted yet. Enable \"MX Probe\" in System Settings > Privacy & Security > Input Monitoring, then run it again.")
        exit(2)
    }
}

if CommandLine.arguments.contains("--record") {
    runRecorder(seconds: 75)
    exit(0)
}

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: logiVID] as CFDictionary)
let openR = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
print(String(format: "IOHIDManagerOpen: 0x%08X", openR))
guard let set = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, !set.isEmpty else {
    print("No Logitech HID++ (usage page 0xFF43) devices found"); exit(1)
}

for ref in set {
    let d = Dev(ref)
    let pairs = (d.prop(kIOHIDDeviceUsagePairsKey) as? [[String: Int]]) ?? []
    print("device pid", String(format: "0x%04X", d.prop(kIOHIDProductIDKey) as? Int ?? 0), "usage pairs:",
          pairs.map { String(format: "%04X:%04X", $0[kIOHIDDeviceUsagePageKey] ?? 0, $0[kIOHIDDeviceUsageKey] ?? 0) })
    guard pairs.contains(where: { ($0[kIOHIDDeviceUsagePageKey] ?? 0) >= 0xFF00 }) else { continue }
    print(String(format: "\n== %@  PID 0x%04X  transport %@  primary usage %04X:%04X",
                 (d.prop(kIOHIDProductKey) as? String ?? "?"), d.prop(kIOHIDProductIDKey) as? Int ?? 0,
                 d.prop(kIOHIDTransportKey) as? String ?? "?",
                 d.prop(kIOHIDPrimaryUsagePageKey) as? Int ?? 0, d.prop(kIOHIDPrimaryUsageKey) as? Int ?? 0))
    print("Vendor-page HID elements:"); d.describeElements()
    let ctx = Unmanaged.passUnretained(d).toOpaque()
    d.inbuf.withUnsafeMutableBufferPointer { bp in
        IOHIDDeviceRegisterInputReportCallback(ref, bp.baseAddress!, 64, { c, _, _, _, _, rep, len in
            Unmanaged<Dev>.fromOpaque(c!).takeUnretainedValue().onInput(rep, len)
        }, ctx)
    }
    IOHIDDeviceScheduleWithRunLoop(ref, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

    // Root.getProtocolVersion (ping)
    guard let ping = d.send(0x00, 1, [0, 0, 0x5A]) else { print("  no response to ping"); continue }
    print("HID++ protocol \(ping[0]).\(ping[1])")

    // Enumerate features via FeatureSet (0x0001)
    func idx(_ fid: UInt16) -> UInt8? {
        guard let r = d.send(0x00, 0, [UInt8(fid >> 8), UInt8(fid & 0xFF)]), !r.isEmpty, r[0] != 0 else { return nil }
        return r[0]
    }
    var features: [UInt16: UInt8] = [:]
    if let fs = idx(0x0001), let cnt = d.send(fs, 0)?.first {
        var list: [String] = []
        for i in 0...cnt {
            if let r = d.send(fs, 1, [i]), r.count >= 2 {
                let fid = UInt16(r[0]) << 8 | UInt16(r[1]); features[fid] = i
                list.append(String(format: "%02d:%04X", i, fid))
            }
        }
        print("Features: " + list.joined(separator: " "))
    }

    if let f = features[0x0005], let r = d.send(f, 0), let n = r.first {  // device name
        var name = ""; var off: UInt8 = 0
        while name.count < Int(n), let part = d.send(f, 1, [off]) { name += String(decoding: part.prefix(Int(n) - name.count).filter { $0 != 0 }, as: UTF8.self); off += 16; if part.allSatisfy({ $0 == 0 }) { break } }
        print("Name: \(name)")
    }
    if let f = features[0x1000], let r = d.send(f, 0) { print("Battery 0x1000: level \(r[0])% next \(r[1])% status \(r[2])") }
    if let f = features[0x1004], let r = d.send(f, 1) { print("Battery 0x1004: \(r[0])% level \(r[1]) charging \(r[2])") }
    if let f = features[0x2201] {
        if let r = d.send(f, 1, [0]) { print("DPI list: " + hex(Array(r.prefix(16)))) }
        if let r = d.send(f, 2, [0]) { print("DPI current: \(Int(r[1]) << 8 | Int(r[2]))  default: \(Int(r[3]) << 8 | Int(r[4]))") }
    }
    if let f = features[0x2110], let r = d.send(f, 0) { print("SmartShift 0x2110: mode \(r[0]) (1=free 2=ratchet) threshold \(r[1]) default \(r[2])") }
    if let f = features[0x2111] {
        if let r = d.send(f, 0) { print("SmartShift 0x2111 caps: " + hex(Array(r.prefix(6)))) }
        if let r = d.send(f, 1) { print("SmartShift 0x2111 state: mode \(r[0]) threshold \(r[1]) torque \(r[2])") }
    }
    if let f = features[0x2121], let r = d.send(f, 1) { print("HiRes wheel mode: " + hex(Array(r.prefix(2)))) }
    if let f = features[0x2150], let r = d.send(f, 1) { print("Thumbwheel status: " + hex(Array(r.prefix(3)))) }
    if let f = features[0x1B04], let cnt = d.send(f, 0)?.first {
        print("Reprogrammable controls (0x1B04): \(cnt)")
        for i in 0..<cnt {
            guard let r = d.send(f, 1, [i]), r.count >= 9 else { continue }
            let cid = UInt16(r[0]) << 8 | UInt16(r[1]), tid = UInt16(r[2]) << 8 | UInt16(r[3])
            var rep = ""
            if let g = d.send(f, 2, [r[0], r[1]]), g.count >= 5 {
                rep = String(format: " reporting flags 0x%02X remap 0x%04X", g[2], UInt16(g[3]) << 8 | UInt16(g[4]))
            }
            print(String(format: "  cid 0x%04X (%3d) tid 0x%04X flags 0x%02X pos %d group %d gmask 0x%02X addl 0x%02X",
                         cid, cid, tid, r[4], r[5], r[6], r[7], r[8]) + rep)
        }
    }
}
