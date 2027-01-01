import XCTest
import AppKit
import CoreGraphics
import SwiftUI
import os
@testable import Hone

// The taps' side of the three keyboard tools, called from another thread as the C callback
// does. No tap is installed and no event is ever sent to the system: the one `EventTap` here
// listens to a port of the test's own.

private typealias Rules = WindowShortcutRules

private let finder = Rules.finderBundleID
private let game = "com.example.game"

@MainActor
private final class NoHotKeys: HotKeyBackend {
    var onEvent: ((UInt32, Bool) -> Void)?
    func register(_ combo: SecureInputHotKeys.Combo, id: UInt32) -> Bool { true }
    func unregister(id: UInt32) {}
}

@MainActor
private final class FakeHUD: QuitHoldDisplay {
    var shown: Int { durations.count }
    var durations: [TimeInterval] = []
    var hidden = 0
    func show(icon: NSImage?, duration: TimeInterval, tint: Color) { durations.append(duration) }
    func hide() { hidden += 1 }
}

@MainActor
private final class FakeWindows: WindowSnapping {
    var snapped = 0
    var clicks: [CGPoint] = []
    func reset() {}
    func snapFocusedWindow(_ key: WindowSnap.Key, pid: pid_t) -> Bool { snapped += 1; return true }
    func handleGreenButtonClick(at point: CGPoint, option: Bool) -> Bool { clicks.append(point); return true }
}

/// An event as the keyboard would make it (source pid 0), for `handle` and nothing else.
/// What `handle` returns is the same event, unretained: only whether there is one may be looked at.
private func key(_ type: CGEventType, _ code: Int64, _ flags: CGEventFlags = [], isRepeat: Bool = false) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type != .keyUp)!
    event.type = type
    event.flags = flags
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    return event
}

private func click(_ type: CGEventType, at point: CGPoint) -> CGEvent {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
    event.flags = []
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return event
}

/// Work left for the main thread, done when the test says.
private final class Queued: @unchecked Sendable {
    private var blocks: [() -> Void] = []
    lazy var relay = MainRelay { [unowned self] in blocks.append($0) }
    func drain() { while !blocks.isEmpty { blocks.removeFirst()() } }
}

private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Stands in for the system's end of a tap: a port nobody else knows of, which hands each
/// message it gets to the real callback as an event of that type.
private final class OwnPort: @unchecked Sendable {
    private var port: CFMachPort?
    private let changes = OSAllocatedUnfairLock(initialState: [(isOn: Bool, onMain: Bool)]())
    /// Every time the tap was turned on or off, and whether the main thread did it.
    var enabled: [(isOn: Bool, onMain: Bool)] { changes.withLock { $0 } }

    var system: EventTap.System {
        EventTap.System(
            open: { [self] _, _, callee in
                var context = CFMachPortContext(version: 0, info: callee, retain: nil, release: nil,
                                                copyDescription: nil)
                port = CFMachPortCreate(kCFAllocatorDefault, { _, message, _, callee in
                    let id = message!.load(as: mach_msg_header_t.self).msgh_id
                    _ = eventTapCallback(proxy: CGEventTapProxy(bitPattern: 1)!, // never followed
                                         type: CGEventType(rawValue: UInt32(bitPattern: id))!,
                                         event: key(.keyDown, 0x0D), userInfo: callee)
                }, &context, nil)
                return port
            },
            setEnabled: { [self] _, isOn in
                let onMain = Thread.isMainThread
                changes.withLock { $0.append((isOn, onMain)) }
            })
    }

    func send(_ type: CGEventType) {
        var header = mach_msg_header_t()
        header.msgh_bits = UInt32(MACH_MSG_TYPE_MAKE_SEND)
        header.msgh_size = UInt32(MemoryLayout<mach_msg_header_t>.size)
        header.msgh_remote_port = CFMachPortGetPort(port)
        header.msgh_id = Int32(bitPattern: type.rawValue)
        XCTAssertEqual(mach_msg(&header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, header.msgh_size, 0, 0, 1000, 0),
                       KERN_SUCCESS)
    }
}

@MainActor
final class EventTapThreadTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: FakeKeyMappingStore!
    private var fallback: SecureInputFallback!
    private var hud: FakeHUD!
    private var windows: FakeWindows!
    private var settings: WindowsShortcutsSettings!
    private var quits = 0
    private var timers: [@MainActor () -> Void] = []
    /// Read and moved from any thread, one at a time.
    private let clock = Box<TimeInterval>(100)
    private var now: TimeInterval { get { clock.value } set { clock.value = newValue } }
    private var frontPID: pid_t = 42
    private var isEditing = false
    /// How long the Finder takes to say so.
    private var editingDelay: TimeInterval = 0
    /// What was sent straight to an app.
    private var sentToApp: [(pid: pid_t, key: Int64, flags: CGEventFlags)] = []
    /// Kept alive as the modules keep them: a filter does nothing for a tap that is gone.
    private var tools: [AnyObject] = []

    override func setUp() async throws {
        defaults = try throwawayDefaults()
        store = FakeKeyMappingStore()
        hud = FakeHUD()
        windows = FakeWindows()
        settings = WindowsShortcutsSettings(defaults: defaults)
        settings.snapWindows = true
        settings.greenButtonMaximizes = true
        quits = 0
        timers = []
        let clock = clock
        fallback = SecureInputFallback(
            mapping: HIDKeyMapping(store: store, defaults: defaults),
            switcherKeys: SystemSwitcherKeys(system: .init(isEnabled: { _ in true }, setEnabled: { _, _ in }),
                                             defaults: defaults),
            backend: NoHotKeys(),
            environment: .init(
                isSecureInputOn: { false }, session: { ["kCGSSessionOnConsoleKey": true] },
                isKeyDown: { _ in false }, frontmost: { .init(bundleID: game, pid: 42) },
                outlet: { pid in KeyOutlet { self.sentToApp.append((pid, $0, $1)) } }, now: { clock.value },
                wait: {}, keepWatchdog: { _ in }))
    }

    override func tearDown() async throws {
        tools = []
        fallback = nil
    }

    private func shortcuts(front: String = game, relay: MainRelay = .shared,
                           isTrafficLightClick: @escaping (CGPoint) -> Bool = { _ in false }) -> WindowsShortcutsTap {
        let tap = WindowsShortcutsTap(
            settings: settings, fallback: fallback, relay: relay,
            environment: .init(
                now: { self.now }, pasteboardChangeCount: { 5 }, pasteboardHoldsFiles: { true },
                isEditingText: { _ in Thread.sleep(forTimeInterval: self.editingDelay); return self.isEditing },
                after: { _, block in self.timers.append(block) },
                frontmostPID: { self.frontPID }, icon: { _ in nil }, postQuitToSystem: { self.quits += 1 },
                isTrafficLightClick: isTrafficLightClick),
            hud: hud, snapper: windows)
        tap.frontmostChanged(bundleID: front, pid: 42)
        tools.append(tap)
        return tap
    }

    private func altTab(relay: MainRelay = .shared, opens: @escaping () -> Bool = { true },
                        log: @escaping (String) -> Void = { _ in }) -> AltTabHotKeyTap {
        let tap = AltTabHotKeyTap(fallback: fallback, relay: relay)
        tap.onActivate = { _ in log("open"); return opens() }
        tap.onStep = { log($0 ? "back" : "next") }
        tap.onCommit = { log("commit") }
        tap.onCancel = { log("cancel") }
        tools.append(tap)
        return tap
    }

    private func keySwap(_ swapSettings: KeySwapSettings? = nil) -> KeySwapTap {
        KeySwapTap(settings: swapSettings ?? KeySwapSettings(defaults: defaults), fallback: fallback)
    }

    /// Runs the block on another thread with the main one stuck until it is over, so whatever
    /// in it needs the main thread gets no answer. Returns `false` if it never ended.
    private func withMainBlocked(_ block: @escaping @Sendable () -> Void) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { block(); done.signal() }
        thread.qualityOfService = .userInteractive
        thread.start()
        return done.wait(timeout: .now() + 30) == .success
    }

    /// The same with the main run loop turning, as it is while nothing holds Hone up.
    private func withMainFree(_ block: @escaping @Sendable () -> Void) {
        let done = Box(false)
        let thread = Thread { block(); MainRelay.shared.run { done.value = true } }
        thread.qualityOfService = .userInteractive
        thread.start()
        let limit = Date().addingTimeInterval(30)
        while !done.value, Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(done.value)
    }

    private func turnRunLoop(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - With the main thread stuck

    /// The one this is all for: every key of an ordinary game, through the three tools in the
    /// order the system has them, with the main thread stuck the whole time.
    func testNoOrdinaryKeyWaitsForTheMainThread() {
        let rewriter = keySwap().rewriter
        let altTabFilter = altTab().filter
        let shortcutsFilter = shortcuts(front: finder).filter

        let keys: [(name: String, type: CGEventType, code: Int64, flags: CGEventFlags)] = [
            ("W", .keyDown, 0x0D, []), ("W up", .keyUp, 0x0D, []), ("A", .keyDown, 0x00, []),
            ("space", .keyDown, 0x31, []), ("⇧W", .keyDown, 0x0D, .maskShift), ("Esc", .keyDown, 0x35, []),
            ("Tab", .keyDown, 0x30, []), ("⌃", .flagsChanged, 0x3B, .maskControl), ("⌃ up", .flagsChanged, 0x3B, []),
            ("⌃W", .keyDown, 0x0D, .maskControl), ("⌥W", .keyDown, 0x0D, .maskAlternate),
            ("⌘W", .keyDown, 0x0D, .maskCommand), ("⌥", .flagsChanged, 0x3A, .maskAlternate),
        ]
        let rounds = 40
        let slowest = Box([String: TimeInterval]())
        let swallowed = Box([String]())

        let ended = withMainBlocked {
            for _ in 0..<rounds {
                for (name, type, code, flags) in keys {
                    let event = key(type, code, flags)
                    let start = DispatchTime.now().uptimeNanoseconds
                    rewriter.handle(type: type, event: event) { _ in }
                    let passed = altTabFilter.handle(type: type, event: event) != nil
                        && shortcutsFilter.handle(type: type, event: event, outlet: KeyOutlet { _, _ in }) != nil
                    let took = TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                    slowest.value[name] = max(slowest.value[name] ?? 0, took)
                    if !passed { swallowed.value.append(name) }
                }
            }
        }

        XCTAssertTrue(ended)
        XCTAssertEqual(swallowed.value, [])
        XCTAssertEqual(slowest.value.count, keys.count)
        for (name, took) in slowest.value { XCTAssertLessThan(took, 0.02, name) }
        print("main blocked, slowest answer: \((slowest.value.values.max() ?? 0) * 1000) ms in \(rounds * keys.count)")
    }

    // MARK: ⌘Q with the main thread stuck

    private enum Step {
        case key(CGEventType, Int64, CGEventFlags)
        case wait(TimeInterval)
        case interruption
    }

    private static let qDown = Step.key(.keyDown, Rules.keyQ, .maskCommand)
    private static let qUp = Step.key(.keyUp, Rules.keyQ, .maskCommand)

    /// Goes through the steps with the main thread stuck, and says which keys the app got.
    private func press(_ steps: [Step], in tap: WindowsShortcutsTap) -> [Bool] {
        let filter = tap.filter
        let clock = clock
        let passed = Box([Bool]())
        let slowest = Box(TimeInterval(0))
        XCTAssertTrue(withMainBlocked {
            for step in steps {
                switch step {
                case .wait(let seconds): clock.value += seconds
                case .interruption: filter.interrupted()
                case let .key(type, code, flags):
                    let event = key(type, code, flags)
                    let start = Date()
                    passed.value.append(filter.handle(type: type, event: event, outlet: KeyOutlet { _, _ in }) != nil)
                    slowest.value = max(slowest.value, Date().timeIntervalSince(start))
                }
            }
        })
        XCTAssertLessThan(slowest.value, 0.02, "nobody is asked")
        return passed.value
    }

    /// The main thread gets to what was left for it, and every timer it set goes off.
    private func catchUp() {
        turnRunLoop()
        let due = timers
        timers = []
        due.forEach { $0() }
    }

    func testATapOnCommandQWithTheMainThreadStuckNeverQuits() {
        let tap = shortcuts()
        XCTAssertEqual(press([Self.qDown, .wait(0.1), Self.qUp], in: tap), [false, false])
        XCTAssertEqual(quits, 0)
        now += 5 // and the main thread only gets there now
        catchUp()
        XCTAssertEqual(quits, 0)
        XCTAssertEqual(hud.shown, 0, "there is nothing left to hold")
        XCTAssertTrue(sentToApp.isEmpty)
    }

    func testTapsAndHoldsWithTheMainThreadStuckAreToldApart() {
        let tap = shortcuts()
        XCTAssertEqual(press([Self.qDown, .wait(0.5), Self.qUp, .wait(0.1), Self.qDown, .wait(0.5), Self.qUp], in: tap),
                       [false, false, false, false])
        now += 5
        catchUp()
        XCTAssertEqual(quits, 0, "two taps don't add up to a hold")

        _ = press([Self.qDown, .wait(0.7), Self.qUp, .wait(0.1), Self.qDown, .wait(0.1), Self.qUp], in: tap)
        catchUp()
        XCTAssertEqual(quits, 1, "the first one was a whole hold")
    }

    func testAWholeHoldOfCommandQWithTheMainThreadStuckQuitsOnce() {
        let tap = shortcuts()
        XCTAssertEqual(press([Self.qDown, .wait(0.7), Self.qUp], in: tap), [false, false])
        catchUp()
        XCTAssertEqual(quits, 1)
        catchUp()
        XCTAssertEqual(quits, 1)
    }

    func testAHoldTheMainThreadHearsOfLateIsTimedFromThePress() {
        let tap = shortcuts()
        XCTAssertEqual(press([Self.qDown, .wait(0.2)], in: tap), [false])
        turnRunLoop()
        XCTAssertEqual(hud.shown, 1)
        XCTAssertEqual(hud.durations.first ?? 0, 0.4, accuracy: 0.001, "what is left of it")
        now += 0.4
        catchUp()
        XCTAssertEqual(quits, 1)
        XCTAssertEqual(press([Self.qUp], in: tap), [false])
        catchUp()
        XCTAssertEqual(quits, 1)
    }

    func testLettingGoOfCommandFirstWithTheMainThreadStuckEndsTheHold() {
        let tap = shortcuts()
        XCTAssertEqual(press([Self.qDown, .wait(0.3), .key(.flagsChanged, 0x37, []), .wait(0.7),
                              .key(.keyUp, Rules.keyQ, [])], in: tap),
                       [false, true, false])
        catchUp()
        XCTAssertEqual(quits, 0)
    }

    func testAHoldWithTheMainThreadStuckIsOnlyForTheAppItStartedIn() {
        let tap = shortcuts()
        _ = press([Self.qDown, .wait(0.7), Self.qUp], in: tap)
        frontPID = 77
        tap.frontmostChanged(bundleID: "com.apple.Notes", pid: 77)
        catchUp()
        XCTAssertEqual(quits, 0)
    }

    func testAHoldTheSystemInterruptedQuitsNothing() {
        let tap = shortcuts()
        _ = press([Self.qDown, .wait(0.3), .interruption, .wait(0.7), Self.qUp], in: tap)
        catchUp()
        XCTAssertEqual(quits, 0)
    }

    func testAnExceptionKeepsItsCommandQWithTheMainThreadStuck() {
        settings.add(game)
        let tap = shortcuts()
        XCTAssertEqual(press([Self.qDown, .wait(0.7), Self.qUp], in: tap), [true, true])
        catchUp()
        XCTAssertEqual(quits, 0)
        XCTAssertEqual(hud.shown, 0)
    }

    // MARK: A question that takes long

    func testAShortcutRightAfterABusyOneIsNotLost() {
        XCTAssertLessThan(WindowsShortcutsFilter.startLimit + WindowsShortcutsFilter.finishLimit, 1,
                          "past that the system turns the tap off")
        let filter = shortcuts().filter
        let passed = Box(true)
        withMainFree {
            MainRelay.shared.run { Thread.sleep(forTimeInterval: 0.2) }
            let event = key(.keyDown, Rules.keyLeftArrow, .maskAlternate)
            passed.value = filter.handle(type: .keyDown, event: event, outlet: KeyOutlet { _, _ in }) != nil
        }
        XCTAssertFalse(passed.value)
        XCTAssertEqual(windows.snapped, 1)
    }

    /// Cuts in a Finder that takes longer to answer than a key can be held.
    private func cutInASlowFinder() {
        editingDelay = WindowsShortcutsFilter.finishLimit + 0.3
        let filter = shortcuts(front: finder).filter
        let passed = Box([Bool]())
        let inPlace = Box(0)
        withMainFree {
            for event in [key(.keyDown, Rules.keyX, .maskCommand), key(.keyUp, Rules.keyX, .maskCommand)] {
                passed.value.append(filter.handle(type: event.type, event: event,
                                                  outlet: KeyOutlet { _, _ in inPlace.value += 1 }) != nil)
            }
        }
        XCTAssertEqual(passed.value, [false, false])
        XCTAssertEqual(inPlace.value, 0, "the event is not being held any more")
        XCTAssertEqual(sentToApp.map(\.pid), [42], "once, to the app it was pressed in")
        XCTAssertEqual(sentToApp.first?.flags, .maskCommand)
    }

    func testWhatASlowShortcutTypesStillReachesTheApp() {
        cutInASlowFinder()
        XCTAssertEqual(sentToApp.map(\.key), [Rules.keyC])
    }

    func testAKeyThatTurnsOutNotToBeAShortcutTooLateStillReachesTheApp() {
        isEditing = true
        cutInASlowFinder()
        XCTAssertEqual(sentToApp.map(\.key), [Rules.keyX])
    }

    // MARK: Clicks and switches

    func testAnOrdinaryClickDoesNotWaitAndOneOnTheGreenButtonIsAsked() {
        let corner = CGPoint(x: 10, y: 10)
        let filter = shortcuts(isTrafficLightClick: { $0 == corner }).filter
        let passed = Box(false)
        let took = Box(TimeInterval(1))
        XCTAssertTrue(withMainBlocked {
            let event = click(.leftMouseDown, at: CGPoint(x: 500, y: 500))
            let start = Date()
            passed.value = filter.handle(type: .leftMouseDown, event: event, outlet: KeyOutlet { _, _ in }) != nil
            took.value = Date().timeIntervalSince(start)
        })
        XCTAssertTrue(passed.value)
        XCTAssertLessThan(took.value, 0.02)

        let results = Box([Bool]())
        withMainFree {
            for type in [CGEventType.leftMouseDown, .leftMouseUp, .leftMouseUp] {
                let event = click(type, at: corner)
                results.value.append(filter.handle(type: type, event: event, outlet: KeyOutlet { _, _ in }) != nil)
            }
        }
        XCTAssertEqual(results.value, [false, false, true], "the click and its up are ours, and no other up")
        XCTAssertEqual(windows.clicks, [corner])
    }

    func testAQuickSwitchWithTheMainThreadStuckIsDoneInOrderAfterwards() {
        var log: [String] = []
        let tap = altTab(log: { log.append($0) })
        let filter = tap.filter
        let passed = Box([Bool]())
        XCTAssertTrue(withMainBlocked {
            for event in [key(.flagsChanged, 0x3A, .maskAlternate), key(.keyDown, AltTabKeys.tab, .maskAlternate),
                          key(.keyUp, AltTabKeys.tab, .maskAlternate), key(.flagsChanged, 0x3A)] {
                passed.value.append(filter.handle(type: event.type, event: event) != nil)
            }
        })
        XCTAssertEqual(passed.value, [true, false, false, true])
        XCTAssertEqual(log, [])
        turnRunLoop()
        XCTAssertEqual(log, ["open", "commit"])
        XCTAssertFalse(tap.isActive)
    }

    /// ⌥Tab let go at once, as the taps' thread gets it.
    private nonisolated static func quickSwitch(_ filter: AltTabFilter) {
        for event in [key(.keyDown, AltTabKeys.tab, .maskAlternate), key(.flagsChanged, 0x3A)] {
            _ = filter.handle(type: event.type, event: event)
        }
    }

    func testWhatIsTypedRightAfterASwitchWaitsForIt() {
        let log = OSAllocatedUnfairLock(initialState: [String]())
        let tap = altTab(log: { entry in log.withLock { $0.append(entry) } })
        let filter = tap.filter
        withMainFree {
            MainRelay.shared.run { Thread.sleep(forTimeInterval: 0.1) }
            Self.quickSwitch(filter)
            for event in [key(.keyDown, 0x0D), key(.keyUp, 0x0D)] {
                XCTAssertTrue(filter.handle(type: event.type, event: event) != nil)
            }
            log.withLock { $0.append("W") }
        }
        XCTAssertEqual(log.withLock { $0 }, ["open", "commit", "W"])

        let took = Box(TimeInterval(1))
        XCTAssertTrue(withMainBlocked {
            let event = key(.keyDown, 0x0D)
            let start = Date()
            _ = filter.handle(type: .keyDown, event: event)
            took.value = Date().timeIntervalSince(start)
        })
        XCTAssertLessThan(took.value, 0.02, "with the switch made there is nothing to wait for")
    }

    func testASwitchThatIsNotMadeHoldsTheKeysBackOnceAndNotForLong() {
        let tap = altTab()
        let filter = tap.filter
        let took = Box([TimeInterval]())
        let passed = Box([Bool]())
        XCTAssertTrue(withMainBlocked {
            Self.quickSwitch(filter)
            for type in [CGEventType.keyDown, .keyUp, .keyDown, .keyUp, .keyDown] {
                let event = key(type, 0x0D)
                let start = Date()
                passed.value.append(filter.handle(type: type, event: event) != nil)
                took.value.append(Date().timeIntervalSince(start))
            }
        })
        XCTAssertEqual(passed.value, [true, true, true, true, true])
        XCTAssertGreaterThan(took.value[0], AltTabFilter.switchLimit * 0.8)
        XCTAssertLessThan(took.value[0], AltTabFilter.switchLimit + 0.2)
        for later in took.value.dropFirst() { XCTAssertLessThan(later, 0.02, "the limit is for all of them together") }
    }

    func testASwitchWithNothingToSwitchToHoldsNothingBack() {
        let tap = altTab(relay: MainRelay { $0() }, opens: { false })
        Self.quickSwitch(tap.filter)
        let start = Date()
        XCTAssertTrue(tap.filter.handle(type: .keyDown, event: key(.keyDown, 0x0D)) != nil)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.02)
    }

    func testAKeyDownSinceBeforeTheSwitchComesUpForItsApp() {
        let tap = altTab(relay: MainRelay { $0() })
        func passes(_ type: CGEventType, _ code: Int64, _ flags: CGEventFlags) -> Bool {
            tap.filter.handle(type: type, event: key(type, code, flags)) != nil
        }
        XCTAssertTrue(passes(.keyDown, 0x0D, []))
        XCTAssertFalse(passes(.keyDown, AltTabKeys.tab, .maskAlternate))
        XCTAssertTrue(passes(.keyUp, 0x0D, .maskAlternate), "W")
        XCTAssertTrue(passes(.flagsChanged, 0x3A, []))
        XCTAssertFalse(passes(.keyUp, AltTabKeys.tab, []), "the app never saw that Tab")
    }

    // MARK: - Alt-Tab, the main thread's half

    func testASummonThatOpensNothingDoesNotCloseTheNextOne() {
        let queue = Queued()
        var log: [String] = []
        var opens = [false, true]
        let tap = altTab(relay: queue.relay, opens: { opens.removeFirst() }, log: { log.append($0) })
        func send(_ type: CGEventType, _ code: Int64, _ flags: CGEventFlags) {
            _ = tap.filter.handle(type: type, event: key(type, code, flags))
        }
        send(.keyDown, AltTabKeys.tab, .maskAlternate)
        send(.flagsChanged, 0x3A, [])
        send(.keyDown, AltTabKeys.tab, .maskAlternate)
        queue.drain()
        XCTAssertEqual(log, ["open", "open"], "there was nothing to commit in the first one")
        XCTAssertTrue(tap.isActive)
        send(.keyDown, AltTabKeys.right, .maskAlternate)
        send(.flagsChanged, 0x3A, [])
        queue.drain()
        XCTAssertEqual(log, ["open", "open", "next", "commit"])
    }

    func testWithNothingToSwitchToTheKeysGoBackToTheApp() {
        let tap = altTab(relay: MainRelay { $0() }, opens: { false })
        XCTAssertTrue(tap.filter.handle(type: .keyDown, event: key(.keyDown, AltTabKeys.tab, .maskAlternate)) == nil)
        XCTAssertFalse(tap.isActive)
        XCTAssertTrue(tap.filter.handle(type: .keyDown, event: key(.keyDown, 0x0D, .maskAlternate)) != nil)
    }

    func testAPickWithTheMouseEndsTheSessionWithoutASecondCommit() {
        var log: [String] = []
        let tap = altTab(relay: MainRelay { $0() }, log: { log.append($0) })
        _ = tap.filter.handle(type: .keyDown, event: key(.keyDown, AltTabKeys.tab, .maskAlternate))
        XCTAssertTrue(tap.isActive)
        tap.endSession()
        XCTAssertFalse(tap.isActive)
        _ = tap.filter.handle(type: .flagsChanged, event: key(.flagsChanged, 0x3A))
        XCTAssertEqual(log, ["open"])
    }

    // MARK: - Windows Shortcuts, the main thread's half

    func testACutInTheFinderIsSentFromTheTapsThread() {
        let filter = shortcuts(front: finder).filter
        let sent = Box([(key: Int64, flags: CGEventFlags, onMain: Bool)]())
        let passed = Box([Bool]())
        withMainFree {
            let outlet = KeyOutlet { sent.value.append(($0, $1, Thread.isMainThread)) }
            for event in [key(.keyDown, Rules.keyX, .maskCommand), key(.keyDown, Rules.keyX, .maskCommand, isRepeat: true),
                          key(.keyUp, Rules.keyX, .maskCommand)] {
                passed.value.append(filter.handle(type: event.type, event: event, outlet: outlet) != nil)
            }
        }
        XCTAssertEqual(passed.value, [false, false, false])
        XCTAssertEqual(sent.value.map(\.key), [Rules.keyC])
        XCTAssertEqual(sent.value.first?.flags, .maskCommand)
        XCTAssertEqual(sent.value.first?.onMain, false)
    }

    func testAShortcutThatCannotBeDoneGoesToTheApp() {
        isEditing = true
        let filter = shortcuts(front: finder).filter
        let passed = Box([Bool]())
        withMainFree {
            for event in [key(.keyDown, Rules.keyF2), key(.keyUp, Rules.keyF2)] {
                passed.value.append(filter.handle(type: event.type, event: event, outlet: KeyOutlet { _, _ in }) != nil)
            }
        }
        XCTAssertEqual(passed.value, [true, true])
    }

    /// The Q came up in time but the main thread only hears of it later, after the timer.
    func testAShortCommandQNeverQuitsHoweverLateTheMainThreadIs() {
        let filter = shortcuts().filter
        let passed = Box(true)
        withMainFree {
            let event = key(.keyDown, Rules.keyQ, .maskCommand)
            passed.value = filter.handle(type: .keyDown, event: event, outlet: KeyOutlet { _, _ in }) != nil
        }
        XCTAssertFalse(passed.value)
        XCTAssertEqual(hud.shown, 1)

        XCTAssertTrue(withMainBlocked {
            let event = key(.keyUp, Rules.keyQ, .maskCommand)
            _ = filter.handle(type: .keyUp, event: event, outlet: KeyOutlet { _, _ in })
        })
        now += 2
        timers.forEach { $0() }
        XCTAssertEqual(quits, 0)
        turnRunLoop()
        XCTAssertEqual(quits, 0)
        XCTAssertEqual(hud.hidden, 1)
    }

    func testAHeldCommandQQuits() {
        let tap = shortcuts()
        let filter = tap.filter
        withMainFree {
            let event = key(.keyDown, Rules.keyQ, .maskCommand)
            _ = filter.handle(type: .keyDown, event: event, outlet: KeyOutlet { _, _ in })
        }
        now += QuitHold.duration
        timers.forEach { $0() }
        XCTAssertEqual(quits, 1)
    }

    func testAQuestionFromATapThatWasReplacedIsDropped() {
        let queue = Queued()
        let tap = shortcuts(relay: queue.relay)
        let old = tap.filter
        XCTAssertEqual(old.key(code: Rules.keyQ, isDown: true, isRepeat: false, flags: .maskCommand), .holdQuit)
        tap.stop()
        XCTAssertFalse(tap.filter === old)
        let hidden = hud.hidden
        _ = old.handle(type: .keyUp, event: key(.keyUp, Rules.keyQ, .maskCommand), outlet: KeyOutlet { _, _ in })
        queue.drain()
        XCTAssertEqual(hud.shown, 0)
        XCTAssertEqual(hud.hidden, hidden)
    }

    func testANewExceptionIsKnownAtOnce() {
        let tap = shortcuts(relay: MainRelay { $0() })
        settings.onExceptionsChange = { [weak tap] in tap?.exceptionsChanged() }
        settings.addSnapException(game)
        let event = key(.keyDown, Rules.keyLeftArrow, .maskAlternate)
        XCTAssertTrue(tap.filter.handle(type: .keyDown, event: event, outlet: KeyOutlet { _, _ in }) != nil)
        settings.removeSnapException(game)
        XCTAssertTrue(tap.filter.handle(type: .keyDown, event: event, outlet: KeyOutlet { _, _ in }) == nil)
        XCTAssertEqual(windows.snapped, 1)
    }

    // MARK: - Key Swap

    func testTheSwapFollowsTheAppInFrontTheExceptionsAndTheMapping() {
        let swapSettings = KeySwapSettings(defaults: defaults)
        let tap = keySwap(swapSettings)
        swapSettings.onChange = { [weak tap] in tap?.exceptionsChanged() }

        func rewritten() -> CGEventFlags {
            let event = key(.keyDown, Rules.keyC, .maskControl)
            tap.rewriter.handle(type: .keyDown, event: event) { _ in }
            return event.flags.intersection([.maskCommand, .maskControl])
        }

        tap.frontmostChanged(bundleID: game)
        XCTAssertEqual(rewritten(), .maskCommand)
        swapSettings.exceptions = [game]
        XCTAssertEqual(rewritten(), .maskControl, "known at once, with the app already in front")
        tap.frontmostChanged(bundleID: "com.apple.Safari")
        XCTAssertEqual(rewritten(), .maskCommand)
        tap.rewriter.hidSwapChanged(isSwapped: true)
        XCTAssertEqual(rewritten(), .maskControl, "swapped already")
        tap.hidSwapChanged()
        XCTAssertEqual(rewritten(), .maskCommand)
    }

    func testAnEventFromAnotherAppIsNotSwapped() {
        let event = key(.keyDown, Rules.keyV, .maskControl)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 77)
        KeySwapRewriter().handle(type: .keyDown, event: event) { _ in }
        XCTAssertTrue(event.flags.contains(.maskControl))
    }

    func testTheModifierTabWasPressedWithStaysItselfUntilItIsLetGo() {
        let rewriter = KeySwapRewriter()
        var emitted: [(code: Int64, flags: CGEventFlags)] = []
        func send(_ type: CGEventType, _ code: Int64, _ flags: CGEventFlags) -> CGEventFlags {
            let event = key(type, code, flags)
            rewriter.handle(type: type, event: event) {
                emitted.append(($0.getIntegerValueField(.keyboardEventKeycode), $0.flags.intersection([.maskCommand, .maskControl])))
            }
            return event.flags.intersection([.maskCommand, .maskControl])
        }
        XCTAssertEqual(send(.flagsChanged, 0x37, .maskCommand), .maskControl)
        XCTAssertTrue(emitted.isEmpty)
        XCTAssertEqual(send(.keyDown, AltTabKeys.tab, .maskCommand), .maskCommand)
        XCTAssertEqual(emitted.map(\.code), [0x3B, 0x37], "⌃ comes up and ⌘ goes down, ahead of the Tab")
        XCTAssertEqual(emitted.map(\.flags), [[], .maskCommand])
        rewriter.frontChanged(isExcluded: true)
        XCTAssertEqual(send(.keyDown, Rules.keyQ, .maskCommand), .maskCommand)
        rewriter.frontChanged(isExcluded: false)
        XCTAssertEqual(send(.flagsChanged, 0x37, []), [])
        XCTAssertEqual(send(.keyDown, Rules.keyC, .maskCommand), .maskControl, "swapped again")
    }

    // MARK: - The thread

    func testTheThreadIsItsOwnKeepsTheOrderAndStaysAlive() {
        for round in 0..<2 { // with nothing to do in between
            let order = Box([Int]())
            let wasMain = Box(true)
            let done = DispatchSemaphore(value: 0)
            for i in 0..<20 { EventTapThread.shared.perform { order.value.append(i) } }
            EventTapThread.shared.perform { wasMain.value = Thread.isMainThread; done.signal() }
            XCTAssertEqual(done.wait(timeout: .now() + 30), .success, "round \(round)")
            XCTAssertEqual(order.value, Array(0..<20))
            XCTAssertFalse(wasMain.value)
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    // MARK: - The relay

    func testTheRelayKeepsTheOrder() {
        let order = Box([Int]())
        XCTAssertTrue(withMainBlocked { for i in 0..<50 { MainRelay.shared.run { order.value.append(i) } } })
        XCTAssertEqual(order.value, [])
        turnRunLoop()
        XCTAssertEqual(order.value, Array(0..<50))
    }

    func testAQuestionIsAnsweredWhenTheMainThreadIsFree() {
        let answer = Box(0)
        withMainFree {
            if case .answered(let value) = MainRelay.shared.ask(startLimit: 10, finishLimit: 10, { 7 }) { answer.value = value }
        }
        XCTAssertEqual(answer.value, 7)
    }

    func testAQuestionNobodyTookInTimeIsWithdrawn() {
        let asked = Box(0)
        let withdrawn = Box(false)
        XCTAssertTrue(withMainBlocked {
            if case .notStarted = MainRelay.shared.ask(startLimit: 0.05, finishLimit: 10, { asked.value += 1 }) {
                withdrawn.value = true
            }
        })
        XCTAssertTrue(withdrawn.value)
        turnRunLoop()
        XCTAssertEqual(asked.value, 0)
    }

    func testAnAnswerThatTakesTooLongIsNotWaitedFor() {
        let unfinished = Box(false)
        let asked = Box(0)
        let late = Box([Int]())
        withMainFree {
            let reply = MainRelay.shared.ask(startLimit: 10, finishLimit: 0.05, {
                Thread.sleep(forTimeInterval: 0.5)
                asked.value += 1
                return 7
            }, late: { late.value.append($0) })
            if case .unfinished = reply { unfinished.value = true }
        }
        XCTAssertTrue(unfinished.value)
        XCTAssertEqual(asked.value, 1, "it was taken, so it is done")
        XCTAssertEqual(late.value, [7])
    }

    /// With the answer coming just as the wait for it ends, over and over.
    func testAnAnswerGoesToOneSideOnly() {
        let answered = Box(0), unfinished = Box(0), late = Box(0)
        withMainFree {
            for _ in 0..<200 {
                let reply = MainRelay.shared.ask(startLimit: 10, finishLimit: 0.001, {
                    Thread.sleep(forTimeInterval: 0.001)
                }, late: { late.value += 1 })
                switch reply {
                case .answered: answered.value += 1
                case .unfinished: unfinished.value += 1
                case .notStarted: XCTFail("there was time for it")
                }
            }
        }
        XCTAssertEqual(answered.value + unfinished.value, 200)
        XCTAssertEqual(late.value, unfinished.value)
    }

    // MARK: - A real tap, on a port of the test's own

    /// The main thread is stuck from the first event to the last, so a tap back on its run loop
    /// would answer none of them.
    func testATapIsAnsweredOnTheTapsThreadWithTheMainOneStuck() throws {
        let port = OwnPort()
        let answers = Box([(type: CGEventType, onMain: Bool, thread: String?)]())
        let interruptions = Box([Bool]())
        let done = DispatchSemaphore(value: 0)
        let tap = try XCTUnwrap(EventTap(
            place: .headInsertEventTap, events: 1 << CGEventType.keyDown.rawValue, system: port.system,
            onInterruption: { interruptions.value.append(Thread.isMainThread); done.signal() },
            handler: { _, type, event in
                answers.value.append((type, Thread.isMainThread, Thread.current.name))
                done.signal()
                return Unmanaged.passUnretained(event)
            }))
        for type in [CGEventType.keyDown, .keyUp, .tapDisabledByTimeout] {
            port.send(type)
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success, "nobody answered with the main thread stuck")
        }

        XCTAssertEqual(answers.value.map(\.type), [.keyDown, .keyUp])
        XCTAssertEqual(answers.value.map(\.onMain), [false, false])
        XCTAssertEqual(answers.value.map(\.thread), Array(repeating: "com.tiagof.hone.event-taps", count: 2))
        XCTAssertEqual(interruptions.value, [false])
        XCTAssertEqual(port.enabled.map(\.isOn), [true, true], "turned back on by itself")
        XCTAssertEqual(port.enabled.last?.onMain, false)
        tap.remove()
    }

    /// The taps' thread can be in the middle of an answer that waits for the main one, which is
    /// the one that takes the tap out.
    func testRemovingATapDoesNotWaitForAnAnswerAndNothingIsAskedAfterIt() throws {
        let port = OwnPort()
        let answers = Box(0)
        let entered = DispatchSemaphore(value: 0), leave = DispatchSemaphore(value: 0)
        let tap = try XCTUnwrap(EventTap(
            place: .headInsertEventTap, events: 1 << CGEventType.keyDown.rawValue, system: port.system,
            handler: { _, _, _ in
                answers.value += 1
                entered.signal()
                _ = leave.wait(timeout: .now() + 10)
                return nil
            }))
        port.send(.keyDown)
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        port.send(.keyDown) // already on its way when the tap goes

        let start = Date()
        tap.remove()
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        leave.signal()

        let settled = DispatchSemaphore(value: 0)
        EventTapThread.shared.perform { settled.signal() }
        XCTAssertEqual(settled.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(answers.value, 1)
        XCTAssertEqual(port.enabled.last?.isOn, false)
    }

    // MARK: - A tap that was removed

    func testARemovedTapAnswersNothingMore() throws {
        var handled = 0
        let callee = EventTap.Callee(onInterruption: { handled += 1 }, handler: { _, _, _ in handled += 1; return nil })
        let proxy = try XCTUnwrap(CGEventTapProxy(bitPattern: 1)) // never followed
        let event = key(.keyDown, 0x0D)
        XCTAssertTrue(callee.answer(proxy, .keyDown, event) == nil)
        XCTAssertTrue(callee.answer(proxy, .tapDisabledByTimeout, event) != nil)
        XCTAssertEqual(handled, 2)
        XCTAssertTrue(callee.markRemoved())
        XCTAssertFalse(callee.markRemoved())
        XCTAssertTrue(callee.answer(proxy, .keyDown, event) != nil)
        XCTAssertTrue(callee.answer(proxy, .tapDisabledByTimeout, event) != nil)
        XCTAssertEqual(handled, 2)
    }
}
