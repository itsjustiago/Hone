import AppKit
import Carbon.HIToolbox
import os

/// Key Swap, as the fallback sees it.
@MainActor
protocol SecureInputKeySwapClient: AnyObject {
    /// The app in front keeps the stock layout.
    func isExcluded(bundleID: String?) -> Bool
    /// ⌘ ⇄ ⌃ went into the HID mapping or came out of it.
    func hidSwapChanged()
}

/// Alt-Tab, as the fallback sees it.
@MainActor
protocol SecureInputAltTabClient: AnyObject {
    var hotKeyState: SecureInputHotKeys.AltTab { get }
    /// ⌘ ⇄ ⌃ went into the HID mapping or came out of it.
    func hidSwapChanged()
    func hotKeyPressed(code: Int64, backward: Bool)
    /// The switcher is open by a hotkey: pick if the modifier is already up.
    func commitIfReleased()
}

/// Windows Shortcuts, as the fallback sees it.
@MainActor
protocol SecureInputShortcutsClient: AnyObject {
    var hotKeyState: SecureInputHotKeys.Shortcuts { get }
    /// `false` when the key turned out not to be ours: it goes on to the app as it was.
    func hotKeyPressed(code: Int64, flags: CGEventFlags, via outlet: KeyOutlet) -> Bool
    func hotKeyReleased(code: Int64)
}

/// Keeps Hone's keyboard tools working while some app holds secure input.
///
/// Secure input (a password field, or an app that forgot to let go of it) stops every event
/// tap from getting key presses, sometimes for hours. Modifier changes still arrive, and so
/// do the system's hotkeys. So for as long as it lasts, ⌘ ⇄ ⌃ moves into the HID mapping
/// (`HIDKeyMapping`) and the combinations the taps would have acted on become hotkeys
/// (`SecureInputHotKeys`). None of it reads the keyboard. Outside a block nothing here acts.
///
/// It looks at the switch four times a second (there is no notification for it), and only
/// while one of the three tools is running.
///
/// Two rules keep the keyboard sane across the change:
/// - the mapping only changes with every modifier up: one that is down would come up as the
///   other and stay stuck. Until then nothing changes, the hotkeys included, so keys never
///   mean one thing in the mapping and another in the hotkeys;
/// - hotkeys and taps may overlap for a moment, but a key a tap handled never reaches a
///   hotkey (the tap swallowed it), and one that does within `tapEcho` of it is dropped.
@MainActor
final class SecureInputFallback {
    /// Everything this reads from or sends to the system; tests pass their own.
    struct Environment {
        var isSecureInputOn: () -> Bool
        /// The login session, only asked for while secure input is on.
        var session: () -> [String: Any]?
        var isKeyDown: (CGKeyCode) -> Bool
        var frontmost: () -> Frontmost
        var outlet: (pid_t) -> KeyOutlet
        var now: () -> TimeInterval
        /// Lets a moment pass while quitting, with the run loop turning.
        var wait: () -> Void
        /// Whether something is out of place in the system and Hone would have to be opened
        /// again to put it back if it died now.
        var keepWatchdog: @MainActor (Bool) -> Void = { _ in }
    }

    struct Frontmost: Equatable {
        var bundleID: String?
        var pid: pid_t = 0
    }

    static let shared = SecureInputFallback(mapping: .shared,
                                            switcherKeys: SystemSwitcherKeys(system: .skyLight),
                                            backend: CarbonHotKeyBackend(),
                                            environment: .system)

    private static let interval: TimeInterval = 0.25
    private static let tapEcho: TimeInterval = 0.1
    /// `wait`s to give a modifier to come up when quitting; about a second.
    private static let quitWaits = 50
    private static let journal = Logger(subsystem: "com.tiagof.hone", category: "secure-input")

    /// Every modifier key there is: both ⌘ ⌃ ⌥ ⇧, and Fn.
    private static let modifierKeys: [CGKeyCode] = [0x37, 0x36, 0x3B, 0x3E, 0x3A, 0x3D, 0x38, 0x3C, 0x3F]

    private let mapping: HIDKeyMapping
    private let switcherKeys: SystemSwitcherKeys
    private let hotKeys: SecureInputHotKeyCenter
    private let environment: Environment
    private let watcher = HIDKeyboardWatcher()

    private weak var keySwap: (any SecureInputKeySwapClient)?
    private weak var altTab: (any SecureInputAltTabClient)?
    private weak var shortcuts: (any SecureInputShortcutsClient)?

    /// A block is on and the hotkeys are standing in for the taps.
    private(set) var isActive = false
    /// ⌘ ⇄ ⌃ is in the HID mapping: keyboard events already come swapped. Can outlast the
    /// block by a moment, until the modifiers are up.
    var isSwappedInHID: Bool { mapping.isSwapped }

    private var front = Frontmost()
    private var timer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var isEvaluationScheduled = false
    /// The system refused the swap: don't insist until the next block.
    private var didSwapFail = false
    private var needsRewrite = false
    private var isShutDown = false
    private var lastTapKey: (code: Int64, at: TimeInterval)?
    /// The process that has a ⌃ held down on our say, from a ⌃Tab (see `controlTab`).
    private var controlHeldFor: pid_t?

    init(mapping: HIDKeyMapping, switcherKeys: SystemSwitcherKeys, backend: any HotKeyBackend,
         environment: Environment) {
        self.mapping = mapping
        self.switcherKeys = switcherKeys
        self.environment = environment
        hotKeys = SecureInputHotKeyCenter(backend: backend, switcherKeys: switcherKeys)
        hotKeys.onPress = { [weak self] combo, action in self?.pressed(combo, action) }
        hotKeys.onRelease = { [weak self] key in
            if key.action == .shortcut { self?.shortcuts?.hotKeyReleased(code: key.combo.code) }
        }
    }

    // MARK: Lifecycle

    /// Launch, before any tool is built: undoes what a Hone that crashed mid-block left in
    /// the system.
    func recover() {
        switcherKeys.restoreAll()
        mapping.recover()
    }

    /// Hone is quitting: everything goes back now, while there is still a process to do it.
    /// A modifier that is down is given a moment to come up first (Hone quit with ⌘Q).
    func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        releaseControl()
        // Last, so Hone is still covered while the modifiers are given their moment.
        defer { environment.keepWatchdog(false) }
        stopPolling()
        watcher.stop()
        hotKeys.removeAll()
        isActive = false
        guard mapping.isSwapped else { return }
        var waits = 0
        while isAnyModifierDown, waits < Self.quitWaits {
            environment.wait()
            waits += 1
        }
        mapping.setSwapped(false)
        tellSwapChanged()
    }

    // The tools join while their tap is running and leave when it stops.

    func attach(keySwap client: any SecureInputKeySwapClient) {
        keySwap = client
        clientsChanged()
    }

    func detach(keySwap client: any SecureInputKeySwapClient) {
        guard keySwap === client else { return }
        keySwap = nil
        clientsChanged()
    }

    func attach(altTab client: any SecureInputAltTabClient) {
        altTab = client
        clientsChanged()
    }

    func detach(altTab client: any SecureInputAltTabClient) {
        guard altTab === client else { return }
        altTab = nil
        clientsChanged()
    }

    func attach(shortcuts client: any SecureInputShortcutsClient) {
        shortcuts = client
        clientsChanged()
    }

    func detach(shortcuts client: any SecureInputShortcutsClient) {
        guard shortcuts === client else { return }
        shortcuts = nil
        clientsChanged()
    }

    private var hasClients: Bool { keySwap != nil || altTab != nil || shortcuts != nil }

    private func clientsChanged() {
        updatePolling()
        scheduleEvaluation()
    }

    // MARK: For the tools

    /// Something the hotkeys depend on changed. Free outside a block.
    func setNeedsUpdate() {
        if isActive { scheduleEvaluation() }
    }

    /// What tells the time here; also read on the taps' thread.
    var clock: () -> TimeInterval { environment.now }

    /// A tap acted on this key, so a hotkey on the same press must not. `time` is when the
    /// tap got it, by `clock`: this can be told much later, with the main thread busy.
    func tapHandled(code: Int64, at time: TimeInterval) {
        lastTapKey = (code, time)
    }

    func isSecureInputOn() -> Bool { environment.isSecureInputOn() }

    func isAnyKeyDown(_ keys: [CGKeyCode]) -> Bool { keys.contains(where: environment.isKeyDown) }

    func outlet(to pid: pid_t) -> KeyOutlet { environment.outlet(pid) }

    /// The modifiers moved (a change the Alt-Tab tap sees; they still arrive in a block).
    func modifiersChanged(_ flags: CGEventFlags) {
        guard controlHeldFor != nil, !flags.contains(.maskCommand) else { return }
        releaseControl(keeping: flags.intersection([.maskShift, .maskAlternate]))
    }

    // MARK: Looking

    private func updatePolling() {
        // Kept past the last tool until everything is back as it was.
        if hasClients || isActive || mapping.isSwapped || switcherKeys.needsRestoring {
            startPolling()
        } else {
            stopPolling()
        }
    }

    private func startPolling() {
        guard timer == nil, !isShutDown else { return }
        front = environment.frontmost()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        timer.tolerance = Self.interval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let front = Frontmost(bundleID: app?.bundleIdentifier, pid: app?.processIdentifier ?? 0)
            MainActor.assumeIsolated { self?.frontmostChanged(to: front) }
        }
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    func frontmostChanged(to front: Frontmost) {
        self.front = front
        evaluate()
    }

    /// On the next turn of the run loop: several changes at once make one look, and hotkeys
    /// never change from inside the handler of one.
    private func scheduleEvaluation() {
        guard !isEvaluationScheduled, !isShutDown else { return }
        isEvaluationScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isEvaluationScheduled = false
                self?.evaluate()
            }
        }
    }

    // MARK: The state

    /// Secure input is on in the session in front. With the screen locked, or another user's
    /// session on it, it is the login window's and there is nothing to stand in for.
    private var isBlocked: Bool {
        environment.isSecureInputOn() && !Self.isAway(environment.session())
    }

    static func isAway(_ session: [String: Any]?) -> Bool {
        guard let session else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true
            || session["kCGSSessionOnConsoleKey"] as? Bool == false
    }

    private var isAnyModifierDown: Bool { isAnyKeyDown(Self.modifierKeys) }

    /// Looks at the system and moves to the state it calls for, or waits for the next look
    /// when the mapping has to change and a modifier is down.
    func evaluate() {
        guard !isShutDown else { return }
        let isBlocked = hasClients && self.isBlocked
        if !isBlocked { didSwapFail = false }
        // The net for the release that never came: before anything below can return.
        if let held = controlHeldFor, !isBlocked || held != front.pid || !isAnyKeyDown(Self.commandKeys) {
            releaseControl()
        }
        // Before anything is changed, so there is no moment with something out of place and
        // nobody to put it back.
        if isBlocked { environment.keepWatchdog(true) }

        let wantsSwap = isBlocked && !didSwapFail && keySwap?.isExcluded(bundleID: front.bundleID) == false
        if wantsSwap != mapping.isSwapped {
            guard !isAnyModifierDown else { return }
            if mapping.setSwapped(wantsSwap) {
                swapChanged()
            } else if wantsSwap {
                didSwapFail = true // the hotkeys still work, on the keys as they are
            } else {
                return // still swapped, so everything stays for another try
            }
        } else if needsRewrite, !isAnyModifierDown {
            needsRewrite = false
            mapping.rewrite()
        }

        if isActive != isBlocked {
            isActive = isBlocked
            Self.journal.notice("secure input \(isBlocked ? "on" : "off", privacy: .public), swap in HID: \(self.isSwappedInHID, privacy: .public)")
        }
        if isActive {
            hotKeys.apply(SecureInputHotKeys.wanted(hotKeyState))
            altTab?.commitIfReleased()
        } else if hotKeys.hasAny || switcherKeys.needsRestoring {
            hotKeys.removeAll()
        }
        updatePolling()
        environment.keepWatchdog(isActive || mapping.isSwapped || switcherKeys.needsRestoring)
    }

    private var hotKeyState: SecureInputHotKeys.State {
        SecureInputHotKeys.State(isBlocked: isActive, isSwapped: isSwappedInHID,
                                 canTakeCommandTab: switcherKeys.isAvailable,
                                 frontmostBundleID: front.bundleID,
                                 altTab: altTab?.hotKeyState, shortcuts: shortcuts?.hotKeyState)
    }

    private func swapChanged() {
        needsRewrite = false
        // First: until they know, a key is swapped twice or not at all.
        tellSwapChanged()
        if isSwappedInHID {
            watcher.start { [weak self] in self?.mappingMayBeLost() }
        } else {
            watcher.stop()
        }
    }

    /// The taps answer on a thread of their own and keep a copy of this.
    private func tellSwapChanged() {
        keySwap?.hidSwapChanged()
        altTab?.hidSwapChanged()
    }

    /// The Mac woke up or a keyboard appeared.
    func mappingMayBeLost() {
        needsRewrite = true
        evaluate()
    }

    // MARK: ⌃Tab

    /// The ⌘ keys as they come on the events, which is the physical ⌃ with the swap in.
    private static let commandKeys: [CGKeyCode] = [0x37, 0x36]
    private static let controlKey: Int64 = 0x3B

    /// Some apps (VS Code, JetBrains) open their tab list on ⌃Tab and only pick when ⌃ comes
    /// up, and the Tab sent to them has no ⌃ going down before it. Once per sequence.
    private func holdControl(for pid: pid_t, flags: CGEventFlags) {
        if controlHeldFor != nil, controlHeldFor != pid { releaseControl() }
        guard controlHeldFor == nil, pid > 0 else { return }
        controlHeldFor = pid
        let device = CGEventFlags(rawValue: KeySwapTap.deviceLeftControl)
        environment.outlet(pid).modifier(Self.controlKey, flags.union(device))
    }

    /// ⌃ up, with `keeping` still down.
    private func releaseControl(keeping others: CGEventFlags = []) {
        guard let pid = controlHeldFor else { return }
        controlHeldFor = nil
        environment.outlet(pid).modifier(Self.controlKey, others)
    }

    // MARK: Hotkeys

    private func pressed(_ combo: SecureInputHotKeys.Combo, _ action: SecureInputHotKeys.Action?) {
        if let last = lastTapKey, last.code == combo.code, environment.now() - last.at < Self.tapEcho { return }
        let app = environment.outlet(front.pid)
        switch action {
        case .switcher:
            altTab?.hotKeyPressed(code: combo.code, backward: combo.flags.contains(.maskShift))
        case .swallow:
            break
        case .controlTab:
            let flags = combo.flags.subtracting(.maskCommand).union(.maskControl)
            holdControl(for: front.pid, flags: flags)
            app.press(combo.code, flags)
            // A tap quicker than the road the release takes: it was up before this was here.
            if !isAnyKeyDown(Self.commandKeys) { releaseControl() }
        case .shortcut:
            if shortcuts?.hotKeyPressed(code: combo.code, flags: combo.flags, via: app) != true {
                app.press(combo.code, combo.typedFlags)
            }
        case nil:
            app.press(combo.code, combo.typedFlags)
        }
    }
}

extension SecureInputFallback.Environment {
    static let system = SecureInputFallback.Environment(
        isSecureInputOn: { IsSecureEventInputEnabled() },
        session: { CGSessionCopyCurrentDictionary() as? [String: Any] },
        isKeyDown: { CGEventSource.keyState(.hidSystemState, key: $0) },
        frontmost: {
            let app = NSWorkspace.shared.frontmostApplication
            return SecureInputFallback.Frontmost(bundleID: app?.bundleIdentifier, pid: app?.processIdentifier ?? 0)
        },
        outlet: { .app($0) },
        now: { ProcessInfo.processInfo.systemUptime },
        wait: { _ = CFRunLoopRunInMode(.defaultMode, 0.02, false) },
        keepWatchdog: { SecureInputWatchdog.shared.update(needed: $0) })
}
