import CoreGraphics
import Foundation
import os

/// The thread Hone's active keyboard and mouse taps answer on.
///
/// macOS holds every event an active tap listens to until the tap answers, and whatever
/// comes after it waits behind. Answering on the main thread meant that a key pressed in any
/// app, a game included, waited for whatever Hone's interface was doing, for seconds with the
/// Mac under load. Nothing else runs here, so the answer never waits for the interface; what
/// does need the main thread goes there through `MainRelay`.
///
/// One thread for all of them: the order the taps see an event in is the system's, and a
/// second thread would buy nothing.
final class EventTapThread: @unchecked Sendable {
    /// Started by the first tap and kept for as long as Hone lives.
    static let shared = EventTapThread()

    fileprivate let runLoop: CFRunLoop

    private init() {
        final class Started: @unchecked Sendable { var runLoop: CFRunLoop? }
        let started = Started()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            // A source that never fires: a run loop with nothing in it returns at once, and
            // there are moments with no tap installed.
            var context = CFRunLoopSourceContext()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context),
                               .commonModes)
            started.runLoop = CFRunLoopGetCurrent()
            ready.signal()
            while true { CFRunLoopRun() }
        }
        thread.name = "com.tiagof.hone.event-taps"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait() // only for the lines above, which wait for nobody
        runLoop = started.runLoop!
    }

    /// Runs the block on the thread, after what it is doing now. Never waits for it: the
    /// thread can itself be waiting for the main one.
    func perform(_ block: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }
}

/// One active event tap answering on `EventTapThread`. Installed by `init`, gone with
/// `remove()` or with the object.
final class EventTap {
    /// Returns the event to let it through, or `nil` to swallow it. Runs on the taps' thread.
    typealias Handler = (CGEventTapProxy, CGEventType, CGEvent) -> Unmanaged<CGEvent>?

    /// What the C callback talks to. The tap holds its own reference, let go on the taps'
    /// thread once the port is dead: a callback can be running while the main thread removes
    /// the tap, and it must never find its context gone.
    final class Callee: @unchecked Sendable {
        private let handler: Handler
        private let onInterruption: () -> Void
        private let removed = OSAllocatedUnfairLock(initialState: false)
        /// Turns the tap on or off. Set before the first event can come.
        fileprivate var setEnabled: (Bool) -> Void = { _ in }

        init(onInterruption: @escaping () -> Void, handler: @escaping Handler) {
            self.onInterruption = onInterruption
            self.handler = handler
        }

        /// From here on every event goes through untouched. `false` when it was so already.
        func markRemoved() -> Bool {
            removed.withLock { removed in
                defer { removed = true }
                return !removed
            }
        }

        func answer(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
            guard !removed.withLock({ $0 }) else { return Unmanaged.passUnretained(event) }
            // The system disables a slow or interrupted tap and tells us via these types.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                setEnabled(true)
                onInterruption()
                return Unmanaged.passUnretained(event)
            }
            return autoreleasepool { handler(proxy, type, event) }
        }
    }

    /// The system's end of a tap. Tests have a port of their own instead, which no key of the
    /// user's goes through, to see where its events are answered.
    struct System {
        /// The port the events come by, each of them for `eventTapCallback` with this pointer.
        var open: (CGEventTapPlacement, CGEventMask, UnsafeMutableRawPointer) -> CFMachPort?
        var setEnabled: (CFMachPort, Bool) -> Void

        static let session = System(
            open: { place, events, callee in
                CGEvent.tapCreate(tap: .cgSessionEventTap, place: place, options: .defaultTap,
                                  eventsOfInterest: events, callback: eventTapCallback, userInfo: callee)
            },
            setEnabled: { CGEvent.tapEnable(tap: $0, enable: $1) })
    }

    private let callee: Callee
    private let port: CFMachPort
    private let source: CFRunLoopSource?

    /// `nil` if the OS refused, which is almost always the missing Accessibility permission.
    /// `onInterruption` is told, on the taps' thread, that the system had the tap disabled
    /// (it is already back on) and events may have been missed.
    init?(place: CGEventTapPlacement, events: CGEventMask, system: System = .session,
          onInterruption: @escaping () -> Void = {}, handler: @escaping Handler) {
        let callee = Callee(onInterruption: onInterruption, handler: handler)
        let retained = Unmanaged.passRetained(callee)
        guard let port = system.open(place, events, retained.toOpaque()) else {
            retained.release()
            return nil
        }

        callee.setEnabled = { system.setEnabled(port, $0) }
        self.callee = callee
        self.port = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)

        let runLoop = EventTapThread.shared.runLoop
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CFRunLoopWakeUp(runLoop)
        callee.setEnabled(true)
    }

    deinit { remove() }

    /// Takes the tap out. An answer being given at this very moment may still finish; nothing
    /// is asked of the handler after it. Doesn't wait for the taps' thread, which may be
    /// waiting for this one.
    func remove() {
        guard callee.markRemoved() else { return }
        callee.setEnabled(false)
        EventTapThread.shared.perform { [callee, port, source] in
            // Again: an interruption being handled just now may have turned it back on.
            callee.setEnabled(false)
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFMachPortInvalidate(port)
            Unmanaged.passUnretained(callee).release() // the tap's own reference
        }
    }
}

/// C-compatible tap callback, on the taps' thread (where the source was added).
func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventTap.Callee>.fromOpaque(userInfo).takeUnretainedValue().answer(proxy, type, event)
}
