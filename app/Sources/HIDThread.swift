// Background threads for every IOHID call (manager, device callbacks, input delivery).
// IOHIDFamily's device object holds a per-device lock for the whole of a synchronous output write
// (IOHIDDeviceClass setValue → IOConnectCallMethod), and input delivery takes the same lock before
// calling our callback. With input on the main run loop, one stalled BLE write froze the UI, the
// request deadlines and the quit deadline. Here only a HID thread (and the write queue) can wait on it;
// results reach the main actor with DispatchQueue.main.async, in order.
// Each HID manager gets its own thread, so a connection stuck on that lock can't stop a fresh manager
// from opening; a replaced manager's thread closes it and then exits.
import Foundation

final class HIDThread: @unchecked Sendable {
    private(set) var runLoop: CFRunLoop!
    private let ready = DispatchSemaphore(value: 0)
    private var retired = false   // own thread only

    init() {
        let thread = Thread { [self] in
            self.runLoop = CFRunLoopGetCurrent()
            RunLoop.current.add(NSMachPort(), forMode: .default)  // keeps the run loop alive with no other sources
            self.ready.signal()
            while !self.retired { _ = RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        thread.name = "MX Options HID"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()   // the thread signals as soon as it runs
    }

    /// Runs `block` on this thread, after everything submitted before it.
    func async(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    /// Ends the thread after everything submitted so far has run.
    func retire() {
        async { [self] in retired = true; CFRunLoopStop(CFRunLoopGetCurrent()) }
    }
}

/// Hands a value to the main actor from a nonisolated context.
func onMain(_ block: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { block() } }
}
