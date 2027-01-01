import CoreGraphics
import AppKit
import os

/// Virtual key codes the switcher listens to (US layout, layout-independent for these keys).
enum AltTabKeys {
    static let tab: Int64 = 48
    static let esc: Int64 = 53
    static let `return`: Int64 = 36
    static let keypadEnter: Int64 = 76
    static let left: Int64 = 123
    static let right: Int64 = 124
    static let down: Int64 = 125
    static let up: Int64 = 126

    /// The ones that drive it once it is open, besides Tab.
    static let navigation = [esc, `return`, keypadEnter, left, right, down, up]

    /// Q, W, H, M: with the modifier they quit, close, hide or minimize an app, and the open
    /// switcher eats them (`AltTabMachine.keyDown`). Only the hotkeys need them listed; the tap sees all.
    static let swallowed: [Int64] = [0x0C, 0x0D, 0x04, 0x2E]
}

/// A session event tap that turns "hold ⌥ and tap Tab" into switcher commands.
///
/// While the modifier is held the tap is *modal*: Tab (and Shift-Tab), the arrow
/// keys, Return and Esc drive the switcher and are swallowed so they never reach
/// the app underneath. Releasing the modifier commits the highlighted window.
/// Every other key passes through untouched until the switcher is summoned.
///
/// The keys are answered on the taps' thread by `AltTabFilter`; this is the main thread's
/// half, which installs the tap and carries out what the keys ask for, one after the other.
///
/// While an app holds secure input the tap gets no key presses, only modifier changes:
/// `SecureInputFallback` hands the same keys over as hotkeys, and both go through the same
/// `AltTabMachine`.
///
/// Like `KeyboardBlocker`, the tap lives only as long as the process — if Hone
/// quits while a switch is in flight the OS tears it down and input is restored.
@MainActor
final class AltTabHotKeyTap {
    /// Modifier is held and Tab was tapped from idle. Return `true` if a switcher
    /// actually opened (≥2 windows); `false` leaves keys flowing normally.
    var onActivate: ((_ backward: Bool) -> Bool)?
    /// Tab / arrow pressed again while open — move the highlight.
    var onStep: ((_ backward: Bool) -> Void)?
    /// Modifier released, or Return pressed — focus the highlighted window.
    var onCommit: (() -> Void)?
    /// Esc pressed — dismiss without switching.
    var onCancel: (() -> Void)?

    /// The activation modifier's flag; updated from settings before `start()`.
    var modifierFlag: CGEventFlags = .maskAlternate {
        didSet { filter.setModifier(modifierFlag) }
    }

    fileprivate let fallback: SecureInputFallback
    private let relay: MainRelay
    private var tap: EventTap?
    private(set) var isRunning = false

    /// What answers the keys. A new one each time the tap stops: whatever the old one still
    /// had to say is then about nothing (see `AltTabFilter.tell`).
    private(set) var filter: AltTabFilter

    /// The session the switcher is really open in, as opposed to the one the keys are in.
    private var openSession: Int?

    /// Whether a switch is currently in progress (the tap is modal).
    var isActive: Bool { filter.isActive }

    init(fallback: SecureInputFallback? = nil, relay: MainRelay = .shared) {
        let fallback = fallback ?? .shared
        self.fallback = fallback
        self.relay = relay
        filter = AltTabFilter(relay: relay, clock: fallback.clock)
        prepareFilter()
    }

    private func prepareFilter() {
        filter.owner = self
        filter.setModifier(modifierFlag)
        hidSwapChanged()
    }

    /// Installs and enables the tap. Returns `false` if the OS refused — almost
    /// always the missing Accessibility permission.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }

        // Before the tap, which starts answering right away on its own thread.
        hidSwapChanged()

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        tap = EventTap(place: .headInsertEventTap, events: mask,
                       onInterruption: { [filter] in filter.interrupted() },
                       handler: { [filter] _, type, event in filter.handle(type: type, event: event) })
        guard tap != nil else { return false }

        isRunning = true
        fallback.attach(altTab: self)
        return true
    }

    /// End the modal session from the outside (e.g. the mouse committed a pick),
    /// so a still-held modifier releasing later doesn't fire a second commit.
    /// Only the one that is open: a newer one may already be on its way.
    func endSession() {
        guard let session = openSession else { return }
        openSession = nil
        filter.end(session: session)
    }

    func stop() {
        guard isRunning else { return }
        fallback.detach(altTab: self)
        tap?.remove()
        tap = nil
        isRunning = false
        openSession = nil
        filter = AltTabFilter(relay: relay, clock: fallback.clock)
        prepareFilter()
    }

    /// Carries out what a key asked for. Only for the session that is open: the ones after a
    /// summon that opened nothing, or after the mouse ended it, have nothing to act on.
    fileprivate func carryOut(_ order: AltTabMachine.Order) {
        if case let .activate(backward) = order.command {
            if onActivate?(backward) == true {
                openSession = order.session
            } else {
                filter.end(session: order.session)
            }
            return
        }

        guard openSession == order.session else { return }
        switch order.command {
        case .activate:
            break
        case .step(let backward):
            onStep?(backward)
        case .commit:
            openSession = nil
            onCommit?()
        case .cancel:
            openSession = nil
            onCancel?()
        }
    }
}

// MARK: - Secure input

extension AltTabHotKeyTap: SecureInputAltTabClient {
    var hotKeyState: SecureInputHotKeys.AltTab {
        SecureInputHotKeys.AltTab(modifier: modifierFlag, isOpen: isActive)
    }

    func hidSwapChanged() {
        filter.setSwappedInHID(fallback.isSwappedInHID)
    }

    func hotKeyPressed(code: Int64, backward: Bool) {
        filter.hotKeyDown(code: code, backward: backward)
        commitIfReleased()
    }

    /// The hotkey and the modifier's release come by different roads. On a quick tap the
    /// release can be here first, with nothing open yet to commit, and the switcher would
    /// then open and stay. The last change seen and the key itself both have to say it is
    /// up: one stale reading must not close a switcher that is being held open.
    func commitIfReleased() {
        guard let held = filter.sessionWithModifierUp,
              !fallback.isAnyKeyDown(Self.keyCodes(for: held.modifier))
        else { return }
        filter.commit(session: held.session)
    }

    private static func keyCodes(for modifier: CGEventFlags) -> [CGKeyCode] {
        switch modifier {
        case .maskCommand: return [0x37, 0x36]
        case .maskControl: return [0x3B, 0x3E]
        default: return [0x3A, 0x3D]
        }
    }
}

// MARK: - The taps' thread

/// The machine behind a lock, so the taps' thread answers a key at once and the main thread
/// (hotkeys, the mouse, the settings) can move it too. What follows from a key is left for the
/// main thread, in the order it happened.
///
/// The one key that does wait is what is typed right after a switch, while the main thread is
/// still making it: let go at once, it would land in the window being left.
final class AltTabFilter: @unchecked Sendable {
    /// How long a switch can hold back what is typed after it, counting from the switch and
    /// not from each key.
    static let switchLimit: TimeInterval = 0.3

    /// A switch asked for and not made yet.
    private final class Switch: Sendable {
        let deadline = DispatchTime.now() + AltTabFilter.switchLimit
        let isMade = DispatchSemaphore(value: 0)
    }

    private let machine = OSAllocatedUnfairLock(initialState: AltTabMachine())
    /// The last one asked for: the main thread makes them in order.
    private let pendingSwitch = OSAllocatedUnfairLock<Switch?>(initialState: nil)
    private let relay: MainRelay
    private let clock: () -> TimeInterval
    /// Set before the tap is installed and only followed on the main thread.
    fileprivate weak var owner: AltTabHotKeyTap?

    init(relay: MainRelay, clock: @escaping () -> TimeInterval) {
        self.relay = relay
        self.clock = clock
    }

    var isActive: Bool { machine.withLock { $0.isActive } }

    /// The session in progress and its modifier, if nothing seen so far says it is down.
    var sessionWithModifierUp: (session: Int, modifier: CGEventFlags)? {
        machine.withLock { machine in
            machine.sessionWithModifierUp.map { ($0, machine.eventModifier) }
        }
    }

    func setModifier(_ modifier: CGEventFlags) { machine.withLock { $0.modifier = modifier } }
    func setSwappedInHID(_ isSwapped: Bool) { machine.withLock { $0.isSwappedInHID = isSwapped } }

    /// Returns `nil` to swallow the event, or the event itself to let it through.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .flagsChanged:
            // Never swallow flag changes — other modifiers must keep working normally.
            let flags = event.flags
            move { machine in
                tell { $0.fallback.modifiersChanged(flags) }
                return ((), machine.modifiersChanged(flags))
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let time = clock()
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let flags = event.flags
            let isOurs = move { machine in
                let (isOurs, order) = machine.keyDown(code: code, hasModifier: flags.contains(machine.eventModifier),
                                                      backward: flags.contains(.maskShift), isRepeat: isRepeat)
                if isOurs { tell { $0.fallback.tapHandled(code: code, at: time) } }
                return (isOurs, order)
            }
            if isOurs { return nil }
            waitForSwitch()
            return Unmanaged.passUnretained(event)

        case .keyUp:
            // A released Tab or arrow can't reach the app, which never saw it pressed.
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            return machine.withLock { $0.keyUp(code: code) } ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// The system had the tap off for a moment.
    func interrupted() { machine.withLock { $0.interrupted() } }

    func hotKeyDown(code: Int64, backward: Bool) {
        move { ((), $0.keyDown(code: code, hasModifier: true, backward: backward, isRepeat: false).order) }
    }

    func commit(session: Int) { move { ((), $0.commit(session: session)) } }

    func end(session: Int) {
        move { machine in
            machine.end(session: session)
            return ((), nil)
        }
    }

    /// Changes the machine and takes the place of what follows in the main thread's line while
    /// still holding the lock, so two threads can't leave it out of order.
    private func move<Answer>(_ change: (inout AltTabMachine) -> (Answer, AltTabMachine.Order?)) -> Answer {
        let answer = machine.withLockUnchecked { machine in
            let wasActive = machine.isActive
            let (answer, order) = change(&machine)
            // Which keys have to be hotkeys depends on it.
            if machine.isActive != wasActive { tell { $0.fallback.setNeedsUpdate() } }
            if let order { give(order) }
            return answer
        }
        relay.flush()
        return answer
    }

    private func give(_ order: AltTabMachine.Order) {
        guard order.command == .commit else { return tell { $0.carryOut(order) } }
        let pending = Switch()
        pendingSwitch.withLock { $0 = pending }
        tell({ $0.carryOut(order) }, finally: { [pendingSwitch] in
            pendingSwitch.withLock { if $0 === pending { $0 = nil } }
            pending.isMade.signal()
        })
    }

    /// Nothing to wait for, nearly always. With no lock held, and never past the limit: the
    /// main thread may be busy, or taking this very tap out.
    private func waitForSwitch() {
        guard let pending = pendingSwitch.withLock({ $0 }) else { return }
        _ = pending.isMade.wait(timeout: pending.deadline)
    }

    /// Work for the main thread, dropped if the tap was stopped before it got there. `finally`
    /// comes after it either way.
    private func tell(_ work: @escaping @MainActor (AltTabHotKeyTap) -> Void,
                      finally done: @escaping () -> Void = {}) {
        relay.enqueue { [weak self] in
            defer { done() }
            guard let self, let owner, owner.filter === self else { return }
            work(owner)
        }
    }
}
