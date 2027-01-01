import AppKit
import ApplicationServices
import CoreGraphics
import HoneDesign
import os

/// The one event tap behind Windows Shortcuts. It listens only to what the
/// switches that are on need, and installs nothing when they are all off.
///
/// Most shortcuts are a rewrite: the original event is swallowed and a fresh one is
/// inserted in its place, so the app sees the Windows habit as the Mac action it
/// maps to (⌘X as ⌘C plus a "move" paste, F2 as Return, the side buttons as ⌘[ and
/// ⌘], a held ⌘Q as one ⌘Q after 0.6 s).
///
/// While an app holds secure input the tap gets no key presses. `SecureInputFallback` hands
/// the same combinations over as hotkeys, and both go through `WindowsShortcutsGate` and
/// `perform`; the only difference is where a rewritten key is sent (`KeyOutlet`).
///
/// Events are answered on the taps' thread by `WindowsShortcutsFilter`, which only comes here,
/// to the main thread, with a key that can be a shortcut. It holds ⌘Q by itself and says when
/// it went down and came up; the card, the timer and the quit are done here.
///
/// The two window ones are not: ⌥ + arrows and a click on a window's green button
/// are swallowed and `WindowSnapper` moves the window instead.
@MainActor
final class WindowsShortcutsTap {
    fileprivate typealias Rules = WindowShortcutRules

    /// Everything outside the process that the key handling reads, so tests can stand in for it.
    struct Environment {
        var now: () -> TimeInterval
        var pasteboardChangeCount: () -> Int
        /// The pasteboard holds files, which is what a cut in the Finder leaves there.
        var pasteboardHoldsFiles: () -> Bool
        /// The Finder (this pid) has the keyboard in a field you type into.
        var isEditingText: (pid_t) -> Bool
        /// Runs the block after the delay, on the main queue.
        var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
        var frontmostPID: () -> pid_t?
        var icon: (pid_t) -> NSImage?
        /// A fresh ⌘Q at the HID level, as Clippy pastes.
        var postQuitToSystem: () -> Void
        /// A click there can be on a window's green button. Called on the taps' thread.
        var isTrafficLightClick: (CGPoint) -> Bool = { WindowSnapper.isTrafficLightClick(at: $0) }

        static let system = Environment(
            now: { ProcessInfo.processInfo.systemUptime },
            pasteboardChangeCount: { NSPasteboard.general.changeCount },
            pasteboardHoldsFiles: {
                NSPasteboard.general.canReadObject(forClasses: [NSURL.self],
                                                   options: [.urlReadingFileURLsOnly: true])
            },
            isEditingText: { WindowsShortcutsTap.finderIsEditingText(pid: $0) },
            after: { delay, block in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(block) }
            },
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            icon: { NSRunningApplication(processIdentifier: $0)?.icon },
            postQuitToSystem: {
                // It carries Hone's pid, so neither Key Swap nor this tap touches it; the app
                // decides what ⌘Q does (the Finder ignores it, others may ask to save first).
                let source = CGEventSource(stateID: .combinedSessionState)
                for keyDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(Rules.keyQ), keyDown: keyDown)
                    event?.flags = .maskCommand
                    event?.post(tap: .cghidEventTap)
                }
            })
    }

    private let settings: WindowsShortcutsSettings
    fileprivate let fallback: SecureInputFallback
    private let relay: MainRelay
    private let environment: Environment
    private let hud: any QuitHoldDisplay
    private let snapper: any WindowSnapping
    private let tint = VibeToolColor.windowsShortcuts

    private var tap: EventTap?
    private var activationObserver: NSObjectProtocol?

    /// Whether the module is on. Kept apart from `tap` because the tap comes and
    /// goes as switches change, and can be missing altogether (no permission yet).
    private var wanted = false

    /// What answers the events. A new one each time the tap goes: it starts with nothing
    /// swallowed or held, and whatever the old one still had to say is dropped.
    private(set) var filter: WindowsShortcutsFilter

    /// The frontmost app, kept up to date by the activation observer. Asking
    /// `NSWorkspace` inside the callback would be an IPC round-trip per keystroke —
    /// slow enough for the OS to kill the tap by timeout.
    private var frontmostBundleID: String?
    fileprivate var frontmostPID: pid_t = 0

    private var cutTracker = FinderCutTracker() {
        // ⌘V is only a hotkey while there is a cut to paste.
        didSet {
            guard (oldValue.phase == .idle) != (cutTracker.phase == .idle) else { return }
            fallback.setNeedsUpdate()
            publish()
        }
    }
    private var quit = QuitHold()
    /// The hold `quit` is about.
    private var heldQuit: HeldQuit?

    fileprivate struct HeldQuit {
        /// As the gate counts them.
        let number: Int
        /// The app it started in; the quit is dropped if another one is in front by the time
        /// it fires.
        let pid: pid_t
        /// It came from a hotkey, so its release will too.
        let isFromHotKey: Bool
    }

    init(settings: WindowsShortcutsSettings, fallback: SecureInputFallback? = nil,
         relay: MainRelay = .shared, environment: Environment = .system,
         hud: (any QuitHoldDisplay)? = nil, snapper: (any WindowSnapping)? = nil) {
        let fallback = fallback ?? .shared
        self.settings = settings
        self.fallback = fallback
        self.relay = relay
        self.environment = environment
        self.hud = hud ?? QuitHoldHUD()
        self.snapper = snapper ?? WindowSnapper()
        filter = WindowsShortcutsFilter(relay: relay, clock: fallback.clock,
                                        isTrafficLightClick: environment.isTrafficLightClick)
        filter.owner = self
    }

    func start() {
        wanted = true
        install()
    }

    func stop() {
        wanted = false
        uninstall()
        snapper.reset() // a restart begins with no windows to put back
    }

    /// A switch changed: listen to the events the new set needs.
    func settingsChanged() {
        guard wanted else { return }
        uninstall()
        install()
    }

    /// An app went into a list of exceptions or came out of it.
    func exceptionsChanged() { publish() }

    /// What the rules go by, as it is now.
    private var context: Rules.Context {
        Rules.Context(finderCutPaste: settings.finderCutPaste, f2Rename: settings.f2Rename,
                      mouseButtons: settings.mouseButtons, holdToQuit: settings.holdToQuit,
                      snapWindows: settings.snapWindows,
                      greenButtonMaximizes: settings.greenButtonMaximizes,
                      quitExceptions: settings.quitExceptions, snapExceptions: settings.snapExceptions,
                      frontBundleID: frontmostBundleID, frontPID: frontmostPID,
                      isCutting: cutTracker.phase != .idle)
    }

    /// The filter goes by a copy, on its own thread: it has to be told of every change.
    private func publish() { filter.setContext(context) }

    // MARK: - Install

    private func install() {
        guard tap == nil else { return }

        let mask = Rules.eventMask(finderCutPaste: settings.finderCutPaste,
                                   f2Rename: settings.f2Rename,
                                   mouseButtons: settings.mouseButtons,
                                   holdToQuit: settings.holdToQuit,
                                   snapWindows: settings.snapWindows,
                                   greenButton: settings.greenButtonMaximizes)
        guard mask != 0 else { return }

        // Before the tap, which starts answering right away on its own thread.
        let front = NSWorkspace.shared.frontmostApplication
        frontmostChanged(bundleID: front?.bundleIdentifier, pid: front?.processIdentifier ?? 0)

        // Tail-append runs after the head-insert taps Hone has elsewhere (Key Swap,
        // Alt-Tab), so this one sees what the apps are about to see: with the swap
        // on, a physical ⌃X has already become ⌘X by the time it gets here.
        tap = EventTap(place: .tailAppendEventTap, events: mask,
                       onInterruption: { [filter] in filter.interrupted() },
                       handler: { [filter] proxy, type, event in
                           filter.handle(type: type, event: event, outlet: .tap(proxy))
                       })
        guard tap != nil else { return } // almost always missing Accessibility permission

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            let pid = app?.processIdentifier ?? 0
            MainActor.assumeIsolated { self?.frontmostChanged(bundleID: bundleID, pid: pid) }
        }
        fallback.attach(shortcuts: self)
    }

    /// The app in front, as the observer reports it.
    func frontmostChanged(bundleID: String?, pid: pid_t) {
        frontmostBundleID = bundleID
        frontmostPID = pid
        publish()
    }

    private func uninstall() {
        fallback.detach(shortcuts: self)
        tap?.remove()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        tap = nil
        activationObserver = nil
        frontmostBundleID = nil
        frontmostPID = 0

        quit = QuitHold()
        heldQuit = nil
        hud.hide()
        cutTracker = FinderCutTracker()
        filter = WindowsShortcutsFilter(relay: relay, clock: fallback.clock,
                                        isTrafficLightClick: environment.isTrafficLightClick)
        filter.owner = self
    }

    // MARK: - Shortcuts

    /// A key that can be this shortcut, from the tap or from a hotkey. Returns `true` when it
    /// was ours, so the app must not get it; `outlet` is where what it becomes is sent.
    fileprivate func perform(_ shortcut: Rules.Shortcut, code: Int64, flags: CGEventFlags,
                             via outlet: KeyOutlet) -> Bool {
        // The app in front or a switch may have changed while the key was on its way here.
        guard Rules.shortcut(code: code, flags: flags, in: context) == shortcut else { return false }

        let isOurs: Bool
        switch shortcut {
        case .quit:
            return false // the gate holds it without asking
        case .snap(let key):
            isOurs = snapper.snapFocusedWindow(key, pid: frontmostPID)
        case .cut:
            isOurs = handleFinderCut(via: outlet)
        case .paste:
            isOurs = handleFinderPaste(via: outlet)
        case .rename:
            isOurs = !environment.isEditingText(frontmostPID)
            if isOurs { outlet.press(Rules.keyReturn, []) }
        }
        if isOurs { filter.take(key: code) }
        return isOurs
    }

    // MARK: Finder cut and move

    /// ⌘X becomes ⌘C; the next ⌘V becomes "move here" if the pasteboard still
    /// holds what that ⌘C put there.
    private func handleFinderCut(via outlet: KeyOutlet) -> Bool {
        guard !environment.isEditingText(frontmostPID) else { return false }

        cutTracker.cut(changeCount: environment.pasteboardChangeCount(), at: environment.now())
        outlet.press(Rules.keyC, .maskCommand)

        // Settle the cut early, so a paste long after doesn't depend on timing it.
        for delay in [0.3, FinderCutTracker.copyWindow + 0.05] {
            environment.after(delay) { [weak self] in self?.settleCut() }
        }
        return true
    }

    private func settleCut() {
        cutTracker.observe(changeCount: environment.pasteboardChangeCount(), at: environment.now())
    }

    private func handleFinderPaste(via outlet: KeyOutlet) -> Bool {
        guard environment.pasteboardHoldsFiles(),
              !environment.isEditingText(frontmostPID),
              cutTracker.paste(changeCount: environment.pasteboardChangeCount(), at: environment.now())
        else { return false }

        // ⌘⌥V is the Finder's "Move Item Here".
        outlet.press(Rules.keyV, [.maskCommand, .maskAlternate])
        return true
    }

    // MARK: Hold ⌘Q

    /// A ⌘Q went down at `time` and is being held, or was: with the main thread held up, this
    /// can be told late, and with the Q already up.
    fileprivate func quitHoldBegan(_ held: HeldQuit, at time: TimeInterval) {
        _ = quit.release() // the last one is over, or this would be part of it
        _ = quit.press(isRepeat: false, at: time)
        heldQuit = held
        guard filter.isHolding(held.number) else { return } // how it ended is next in line

        let left = QuitHold.duration - (environment.now() - time)
        guard left > 0 else { return checkQuitHold(held.number) }
        hud.show(icon: environment.icon(held.pid), duration: left, tint: tint)
        environment.after(left) { [weak self] in self?.checkQuitHold(held.number) }
    }

    /// Q came up or ⌘ was let go, at `time`; `nil` when the tap may have missed one of those.
    fileprivate func quitHoldEnded(_ number: Int, at time: TimeInterval?) {
        guard heldQuit?.number == number else { return }
        // Held for long enough, with the main thread too busy to see it happen.
        if let time, quit.shouldQuit(at: time) { quitHeldApp() }
        if quit.release() { hud.hide() }
        heldQuit = nil
    }

    private func checkQuitHold(_ number: Int) {
        // The filter knows first: with the main thread held up, Q can be up already and the
        // word of it, which says for how long it was held, still on its way here.
        guard heldQuit?.number == number, filter.isHolding(number),
              quit.shouldQuit(at: environment.now())
        else { return }
        quitHeldApp()
    }

    private func quitHeldApp() {
        hud.hide()
        // The app in front changed while holding: don't quit a different one.
        guard let heldQuit, environment.frontmostPID() == heldQuit.pid else { return }
        // Secure input came on during a hold the tap started: it would not have seen Q come
        // up, so there is no telling whether it is still held.
        if !heldQuit.isFromHotKey, fallback.isSecureInputOn() { return }

        // ⌘Q is a hotkey of ours right now and a press at the HID level would set it off, so
        // it goes straight to the app.
        if fallback.isActive {
            fallback.outlet(to: heldQuit.pid).press(Rules.keyQ, .maskCommand)
            return
        }

        environment.postQuitToSystem()
    }

    // MARK: Green button

    /// A click on a window's green button maximizes instead of opening full screen
    /// (⌥ + click opens it). The down is swallowed so the app never starts the full
    /// screen transition, and the up goes with it.
    fileprivate func handleGreenButtonClick(at point: CGPoint, mode: Rules.GreenButtonMode) -> Bool {
        snapper.handleGreenButtonClick(at: point, option: mode == .fullScreen)
    }

    // MARK: Helpers

    /// Whether the Finder's keyboard focus is in a field you type into (renaming a
    /// file, the search box, a Go to Folder sheet). Only asked for ⌘X, ⌘V and F2
    /// with the Finder in front — never per keystroke — and short on patience: if
    /// the Finder doesn't answer in time or the answer is unclear, assume it is
    /// editing and leave the key alone.
    private nonisolated static func finderIsEditingText(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)

        var focused: CFTypeRef?
        switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) {
        case .success: break
        case .noValue, .attributeUnsupported: return false
        default: return true
        }
        guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement // checked just above
        // The deadline is per element: what the app hands back doesn't inherit it.
        AXUIElementSetMessagingTimeout(element, 0.2)

        var role: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) {
        case .success: return WindowShortcutRules.isTextInput(role: role as? String)
        case .noValue, .attributeUnsupported: return false
        default: return true
        }
    }
}

// MARK: - Secure input

extension WindowsShortcutsTap: SecureInputShortcutsClient {
    var hotKeyState: SecureInputHotKeys.Shortcuts {
        SecureInputHotKeys.Shortcuts(finderCutPaste: settings.finderCutPaste, f2Rename: settings.f2Rename,
                                     holdToQuit: settings.holdToQuit, snapWindows: settings.snapWindows,
                                     quitExceptions: settings.quitExceptions,
                                     snapExceptions: settings.snapExceptions,
                                     isCutting: cutTracker.phase != .idle)
    }

    /// Any ⌘V gets here, one Clippy posts included. That is fine: what Clippy pastes is not
    /// what was cut, so it goes on to the Finder as the plain ⌘V it is.
    func hotKeyPressed(code: Int64, flags: CGEventFlags, via outlet: KeyOutlet) -> Bool {
        publish() // already on the main thread: no need to go by what it was last told
        switch filter.key(code: code, isDown: true, isRepeat: false, flags: flags, isHotKey: true) {
        case .pass: return false
        case .swallow, .holdQuit: return true
        case .ask(let shortcut): return perform(shortcut, code: code, flags: flags, via: outlet)
        }
    }

    func hotKeyReleased(code: Int64) {
        _ = filter.key(code: code, isDown: false, isRepeat: false, flags: [], isHotKey: true)
    }
}

// MARK: - The taps' thread

/// The gate behind a lock, answering on the taps' thread. An ordinary key or click never
/// waits for the main thread, and neither does ⌘Q. One that can be another shortcut does, but
/// not for long: if the main thread doesn't take it in time, it goes to the app as it was typed
/// and is not looked at again.
final class WindowsShortcutsFilter: @unchecked Sendable {
    /// How long the main thread has to take the question (it can still be busy with the
    /// shortcut before), and then to answer it. Past a second in all the system stops waiting
    /// for the tap and turns it off.
    static let startLimit: TimeInterval = 0.4
    static let finishLimit: TimeInterval = 0.4

    private let gate = OSAllocatedUnfairLock(initialState: WindowsShortcutsGate())
    private let relay: MainRelay
    private let clock: () -> TimeInterval
    private let isTrafficLightClick: (CGPoint) -> Bool
    /// Set before the tap is installed and only followed on the main thread.
    fileprivate weak var owner: WindowsShortcutsTap?

    init(relay: MainRelay, clock: @escaping () -> TimeInterval, isTrafficLightClick: @escaping (CGPoint) -> Bool) {
        self.relay = relay
        self.clock = clock
        self.isTrafficLightClick = isTrafficLightClick
    }

    /// That ⌘Q is still down.
    func isHolding(_ number: Int) -> Bool { gate.withLock { $0.isQuitHeld && $0.quitHold == number } }

    func setContext(_ context: WindowShortcutRules.Context) { gate.withLock { $0.context = context } }

    func take(key: Int64) { gate.withLock { $0.take(key: key) } }

    /// The system had the tap off for a moment.
    func interrupted() { change(at: nil) { $0.interrupted() } }

    func key(code: Int64, isDown: Bool, isRepeat: Bool, flags: CGEventFlags,
             isHotKey: Bool = false) -> WindowsShortcutsGate.Verdict {
        change(at: clock(), isHotKey: isHotKey) {
            $0.key(code: code, isDown: isDown, isRepeat: isRepeat, flags: flags)
        }
    }

    /// Returns `nil` to swallow the event, or the event itself to let it through. `outlet` is
    /// where what it becomes is sent, before this returns.
    func handle(type: CGEventType, event: CGEvent, outlet: KeyOutlet) -> Unmanaged<CGEvent>? {
        swallows(type, event, outlet) ? nil : Unmanaged.passUnretained(event)
    }

    private func swallows(_ type: CGEventType, _ event: CGEvent, _ outlet: KeyOutlet) -> Bool {
        // An event another process posted — Clippy pasting with ⌘V, a launcher replaying a
        // shortcut, our own ⌘Q — means "run this", not "the user pressed it". Hardware
        // events carry source pid 0.
        let isHardware = event.getIntegerValueField(.eventSourceUnixProcessID) == 0
        let flags = event.flags

        switch type {
        case .keyDown, .keyUp:
            guard isHardware else { return false }
            let time = clock()
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let isDown = type == .keyDown
            let isRepeat = isDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0

            let isOurs: Bool
            switch key(code: code, isDown: isDown, isRepeat: isRepeat, flags: flags) {
            case .pass: isOurs = false
            case .swallow, .holdQuit: isOurs = true
            case .ask(let shortcut): isOurs = ask(shortcut, code: code, flags: flags, outlet: outlet)
            }
            if isOurs, isDown {
                tell { $0.fallback.tapHandled(code: code, at: time) }
                relay.flush()
            }
            return isOurs

        case .flagsChanged:
            if isHardware { change(at: clock()) { $0.modifiersChanged(flags) } }
            return false // modifiers always go through

        case .otherMouseDown:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard let direction = gate.withLock({ $0.sideButtonDown(button) }) else { return false }
            outlet.press(direction == .back ? WindowShortcutRules.keyLeftBracket : WindowShortcutRules.keyRightBracket,
                         .maskCommand)
            return true

        case .otherMouseUp:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            return gate.withLock { $0.sideButtonUp(button) }

        case .leftMouseDown:
            let point = event.location
            // Cheap checks first — this runs for every click in the system.
            guard let mode = gate.withLock({ $0.leftButtonDown(flags: flags, isHardware: isHardware) }),
                  isTrafficLightClick(point)
            else { return false }
            switch ask({ $0.handleGreenButtonClick(at: point, mode: mode) }, otherwise: false) {
            case .answered(false), .notStarted: return false
            case .answered(true), .unfinished: break
            }
            gate.withLock { $0.takeLeftButton() }
            return true

        case .leftMouseUp:
            return gate.withLock { $0.leftButtonUp() }

        default:
            return false
        }
    }

    /// Has the main thread do the shortcut. What it types instead comes back with the answer,
    /// because only here, and only until this event is let go, can it be put in its place.
    private func ask(_ shortcut: WindowShortcutRules.Shortcut, code: Int64, flags: CGEventFlags,
                     outlet: KeyOutlet) -> Bool {
        typealias Outcome = (isOurs: Bool, presses: [(key: Int64, flags: CGEventFlags)], pid: pid_t)
        let reply = ask({ owner -> Outcome in
            var presses: [(key: Int64, flags: CGEventFlags)] = []
            let pid = owner.frontmostPID
            let isOurs = owner.perform(shortcut, code: code, flags: flags,
                                       via: KeyOutlet { presses.append(($0, $1)) })
            return (isOurs, presses, pid)
        }, otherwise: (isOurs: false, presses: [], pid: 0), late: { owner, outcome in
            // The event is gone by now, and the app got nothing. What the key turned out to
            // be, itself included, goes straight to the app it was pressed in.
            guard outcome.pid > 0 else { return }
            let app = owner.fallback.outlet(to: outcome.pid)
            if outcome.isOurs {
                outcome.presses.forEach { app.press($0.key, $0.flags) }
            } else {
                app.press(code, flags)
            }
        })

        switch reply {
        case .answered(let answer):
            answer.presses.forEach { outlet.press($0.key, $0.flags) }
            return answer.isOurs
        case .notStarted:
            return false
        case .unfinished:
            // It is being done, so the app must not get the key as well, nor its release.
            take(key: code)
            return true
        }
    }

    /// Changes the gate, and lets the main thread know of a ⌘Q that started or stopped being
    /// held with that, and when (`nil`: there is no telling). The word of it takes its place in
    /// line with the lock still held, so two threads can't leave it out of order.
    private func change<Answer>(at time: TimeInterval?, isHotKey: Bool = false,
                                _ change: (inout WindowsShortcutsGate) -> Answer) -> Answer {
        let answer = gate.withLockUnchecked { gate in
            let wasHeld = gate.isQuitHeld
            let answer = change(&gate)
            let number = gate.quitHold
            if wasHeld, !gate.isQuitHeld {
                tell { $0.quitHoldEnded(number, at: time) }
            } else if !wasHeld, gate.isQuitHeld, let time {
                let held = WindowsShortcutsTap.HeldQuit(number: number, pid: gate.context.frontPID,
                                                        isFromHotKey: isHotKey)
                tell { $0.quitHoldBegan(held, at: time) }
            }
            return answer
        }
        relay.flush()
        return answer
    }

    /// Puts work in the main thread's line, dropped if the tap was replaced before it got
    /// there. `relay.flush()` sends it on its way.
    private func tell(_ work: @escaping @MainActor (WindowsShortcutsTap) -> Void) {
        relay.enqueue { [weak self] in
            guard let self, let owner, owner.filter === self else { return }
            work(owner)
        }
    }

    /// The same, waiting for the answer within the limits above. `late` gets one that came
    /// after them.
    private func ask<Answer>(_ question: @escaping @MainActor (WindowsShortcutsTap) -> Answer,
                             otherwise nothing: Answer,
                             late: @escaping @MainActor (WindowsShortcutsTap, Answer) -> Void = { _, _ in }
    ) -> MainRelay.Reply<Answer> {
        relay.ask(startLimit: Self.startLimit, finishLimit: Self.finishLimit, { [weak self] in
            guard let self, let owner, owner.filter === self else { return nothing }
            return question(owner)
        }, late: { [weak self] answer in
            guard let owner = self?.owner else { return }
            late(owner, answer)
        })
    }
}
