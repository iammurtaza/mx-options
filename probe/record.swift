// Passive recorder: logs what Logi Options+ posts into macOS when you press the mouse buttons.
// Listen-only event tap (needs Input Monitoring) + Dock distributed notifications. Changes nothing.
import Foundation
import CoreGraphics

var recStart = Date()
func ts() -> String { String(format: "%7.2f", Date().timeIntervalSince(recStart)) }
var recTap: CFMachPort?

let skipTypes: Set<UInt32> = [5, 6, 7, 27]  // mouse moved / dragged: too noisy, not relevant

func dumpFields(_ e: CGEvent) -> String {
    var parts: [String] = []
    for i in 0...255 {
        guard let f = CGEventField(rawValue: UInt32(i)) else { continue }
        let iv = e.getIntegerValueField(f), dv = e.getDoubleValueField(f)
        if iv != 0 || dv != 0 {
            parts.append(dv != Double(iv) && dv != 0 ? "\(i)=\(iv)|\(String(format: "%.4f", dv))" : "\(i)=\(iv)")
        }
    }
    return parts.joined(separator: " ")
}

func recordEvent(_ type: CGEventType, _ e: CGEvent) {
    let t = type.rawValue
    if t == 0xFFFFFFFE || t == 0xFFFFFFFF { if let tap = recTap { CGEvent.tapEnable(tap: tap, enable: true) }; print("\(ts()) (tap re-enabled)"); return }
    if skipTypes.contains(t) { return }
    let pid = e.getIntegerValueField(.eventSourceUnixProcessID)
    switch t {
    case 10, 11:
        print("\(ts()) KEY \(t == 10 ? "down" : "up  ") keycode \(e.getIntegerValueField(.keyboardEventKeycode)) flags 0x\(String(e.flags.rawValue, radix: 16)) pid \(pid)")
    case 12:
        print("\(ts()) FLAGS 0x\(String(e.flags.rawValue, radix: 16)) pid \(pid)")
    case 1, 2, 3, 4, 25, 26:
        print("\(ts()) MOUSE type \(t) button \(e.getIntegerValueField(.mouseEventButtonNumber)) pid \(pid)")
    case 22:
        print("\(ts()) SCROLL dy \(e.getIntegerValueField(.scrollWheelEventDeltaAxis1)) dx \(e.getIntegerValueField(.scrollWheelEventDeltaAxis2)) cont \(e.getIntegerValueField(.scrollWheelEventIsContinuous)) phase \(e.getIntegerValueField(.scrollWheelEventScrollPhase)) mom \(e.getIntegerValueField(.scrollWheelEventMomentumPhase)) pid \(pid)")
    default:  // gesture, swipe, dock-swipe, magnify, etc.: dump every non-zero field
        print("\(ts()) EVENT type \(t) pid \(pid) :: \(dumpFields(e))")
    }
}

func runRecorder(seconds: Double) {
    recStart = Date()
    print("Recording for \(Int(seconds))s. Options+ agent pid(s) are listed at the end.")
    let dnc = DistributedNotificationCenter.default()
    for n in ["com.apple.expose.awake", "com.apple.expose.front.awake", "com.apple.showdesktop.awake",
              "com.apple.launchpad.toggle", "com.apple.exposelauncher", "com.apple.dock.swipe"] {
        dnc.addObserver(forName: Notification.Name(n), object: nil, queue: nil) { note in
            print("\(ts()) NOTIFICATION \(note.name.rawValue) object=\(String(describing: note.object)) info=\(String(describing: note.userInfo))")
        }
    }
    let cb: CGEventTapCallBack = { _, type, event, _ in recordEvent(type, event); return Unmanaged.passUnretained(event) }
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                      eventsOfInterest: CGEventMask.max, callback: cb, userInfo: nil) else {
        print("CGEvent.tapCreate failed (Input Monitoring?)"); return
    }
    recTap = tap
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    CFRunLoopRunInMode(.defaultMode, seconds, false)
    print("\(ts()) done")
}
