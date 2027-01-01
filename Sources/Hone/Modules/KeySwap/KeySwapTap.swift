import AppKit
import CoreGraphics
import os

/// Swaps ⌘ and ⌃ at the session level, so ⌃C / ⌃V / ⌃Z copy, paste and undo the
/// way they do on Windows. The swap is symmetric — whatever is physically marked
/// ⌃ produces ⌘ and vice-versa — and covers the left and right keys alike.
///
/// Tab is the one key that is never swapped: ⌘Tab stays the app switcher (⌘ sits
/// where Alt does on a PC keyboard, so it *is* Alt-Tab) and ⌃Tab keeps cycling
/// tabs, exactly as on Windows. See `KeySwapRewriter.handle` for how the held modifier
/// is kept consistent for the Dock.
///
/// Only keyboard events are tapped. Mouse events are deliberately left out: on
/// macOS ⌃+click *is* the right-click, and swapping the modifier there would turn
/// every ⌘+click (open link in a new tab, multi-select…) into a context menu.
///
/// While an app holds secure input no key press gets here, and `SecureInputFallback`
/// puts the swap in the HID mapping instead. Keyboard events then come swapped already,
/// so this tap lets them through, and mouse events come swapped too, which they never
/// should: for that time only, a second tap crosses theirs back.
///
/// This class is the main thread's half: it installs the taps and keeps `KeySwapRewriter`,
/// which answers them, up to date.
@MainActor
final class KeySwapTap {
    private let settings: KeySwapSettings
    private let fallback: SecureInputFallback
    /// What answers the keys.
    let rewriter = KeySwapRewriter()

    private var tap: EventTap?
    /// Only there while the swap is in the HID mapping.
    private var mouseTap: EventTap?
    private var activationObserver: NSObjectProtocol?

    /// Bundle id of the frontmost app, kept up to date by the activation observer.
    private var frontmostBundleID: String?

    private(set) var isRunning = false

    // Device-dependent modifier bits from `IOLLEvent.h`. `CGEventFlags` only names
    // the generic maskCommand/maskControl, but a lot of apps (Chrome, Electron,
    // games) read these left/right bits straight off the event, so they have to be
    // swapped too or the app sees a modifier that was never pressed.
    nonisolated static let deviceLeftControl: UInt64 = 0x0000_0001  // NX_DEVICELCTLKEYMASK
    fileprivate nonisolated static let deviceLeftCommand: UInt64 = 0x0000_0008  // NX_DEVICELCMDKEYMASK
    fileprivate nonisolated static let deviceRightControl: UInt64 = 0x0000_2000 // NX_DEVICERCTLKEYMASK
    fileprivate nonisolated static let deviceRightCommand: UInt64 = 0x0000_0010 // NX_DEVICERCMDKEYMASK

    fileprivate nonisolated static let allSwappedBits: UInt64 =
        CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue |
        deviceLeftCommand | deviceLeftControl | deviceRightCommand | deviceRightControl

    init(settings: KeySwapSettings, fallback: SecureInputFallback? = nil) {
        self.settings = settings
        self.fallback = fallback ?? .shared
    }

    /// Creates and enables the event tap. Returns `false` if the OS refused
    /// (almost always missing Accessibility permission).
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }

        // Before the tap, which starts answering right away on its own thread.
        rewriter.hidSwapChanged(isSwapped: fallback.isSwappedInHID)
        frontmostChanged(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        tap = EventTap(place: .headInsertEventTap, events: mask) { [rewriter] proxy, type, event in
            // The event is always passed on: this tool rewrites keys, it never eats them.
            // Events inserted with the proxy skip this tap, so they are never re-swapped.
            rewriter.handle(type: type, event: event) { $0.tapPostEvent(proxy) }
            return Unmanaged.passUnretained(event)
        }
        guard tap != nil else { return false }
        isRunning = true

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.frontmostChanged(bundleID: bundleID)
            }
        }

        fallback.attach(keySwap: self)
        return true
    }

    func stop() {
        guard isRunning else { return }
        fallback.detach(keySwap: self)
        stopMouseTap()
        tap?.remove()
        tap = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        frontmostBundleID = nil
        isRunning = false
    }

    /// The app in front, as the observer reports it.
    func frontmostChanged(bundleID: String?) {
        frontmostBundleID = bundleID
        exceptionsChanged()
    }

    /// The list of apps left alone changed, or the app in front did.
    func exceptionsChanged() {
        rewriter.frontChanged(isExcluded: isExcluded(bundleID: frontmostBundleID))
    }

    /// Cross the ⌘ and ⌃ bits — generic and device-dependent. Every bit is read
    /// from the original value first: rewriting in place would swap one pair and
    /// then swap it straight back.
    nonisolated static func swappedFlags(_ flags: CGEventFlags) -> CGEventFlags {
        let raw = flags.rawValue
        let command = raw & CGEventFlags.maskCommand.rawValue
        let control = raw & CGEventFlags.maskControl.rawValue
        let leftCommand = raw & deviceLeftCommand
        let leftControl = raw & deviceLeftControl
        let rightCommand = raw & deviceRightCommand
        let rightControl = raw & deviceRightControl

        var result = raw & ~allSwappedBits

        if command != 0 { result |= CGEventFlags.maskControl.rawValue }
        if control != 0 { result |= CGEventFlags.maskCommand.rawValue }
        if leftCommand != 0 { result |= deviceLeftControl }
        if leftControl != 0 { result |= deviceLeftCommand }
        if rightCommand != 0 { result |= deviceRightControl }
        if rightControl != 0 { result |= deviceRightCommand }

        return CGEventFlags(rawValue: result)
    }
}

// MARK: - Secure input

extension KeySwapTap: SecureInputKeySwapClient {
    func isExcluded(bundleID: String?) -> Bool {
        bundleID.map(settings.isExcluded) ?? false
    }

    func hidSwapChanged() {
        rewriter.hidSwapChanged(isSwapped: fallback.isSwappedInHID)
        fallback.isSwappedInHID ? startMouseTap() : stopMouseTap()
    }

    /// Crosses back the modifiers of clicks, drags and scrolls: ⌃ + click is the right click
    /// and has to stay one. Head insert, so the other taps of Hone's see the mouse as ever.
    private func startMouseTap() {
        guard mouseTap == nil else { return }
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .scrollWheel,
        ]
        mouseTap = EventTap(place: .headInsertEventTap,
                            events: types.reduce(0) { $0 | (1 << $1.rawValue) }) { _, _, event in
            KeySwapRewriter.crossMouse(event)
            return Unmanaged.passUnretained(event)
        }
    }

    private func stopMouseTap() {
        mouseTap?.remove()
        mouseTap = nil
    }
}

/// The swap itself, answering on the taps' thread.
///
/// It needs two things only the main thread knows: whether the app in front is left alone,
/// and whether the HID mapping is doing the swap. Those are told to it when they change, and
/// kept here under a lock, so a key press asks nobody.
final class KeySwapRewriter: @unchecked Sendable {
    private struct State {
        /// The app in front keeps the stock layout.
        var isFrontExcluded = false
        /// The HID mapping is doing the swap, and events come swapped already.
        var isSwappedInHID = false
        /// The physical modifier — `.maskCommand` or `.maskControl` — that Tab was
        /// pressed with. While set, that key is reported as itself (not swapped) until
        /// it comes back up. `nil` means swap as normal.
        var heldForTab: CGEventFlags?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    // Virtual key codes (`Carbon/Events.h`).
    private static let keyCodeCommand: Int64 = 0x37      // kVK_Command
    private static let keyCodeControl: Int64 = 0x3B      // kVK_Control
    private static let keyCodeRightCommand: Int64 = 0x36 // kVK_RightCommand
    private static let keyCodeRightControl: Int64 = 0x3E // kVK_RightControl
    private static let keyCodeTab: Int64 = 0x30          // kVK_Tab

    func frontChanged(isExcluded: Bool) {
        state.withLock { $0.isFrontExcluded = isExcluded }
    }

    func hidSwapChanged(isSwapped: Bool) {
        state.withLock {
            $0.isSwappedInHID = isSwapped
            $0.heldForTab = nil // every modifier is up when the mapping changes
        }
    }

    private enum Rewrite {
        case leave
        case swap
        /// Tab went down with this modifier, which the system was shown as the other one.
        case revert(CGEventFlags)
    }

    /// Rewrites a keyboard event in place. `emit` inserts an event ahead of it.
    func handle(type: CGEventType, event: CGEvent, emit: (CGEvent) -> Void) {
        // Only real key presses are swapped. An event posted by another process —
        // a clipboard manager firing ⌘V, a launcher replaying a shortcut, a text
        // expander — means "run this shortcut", not "the user pressed the key
        // marked ⌘": swapping it hands the app a shortcut nobody asked for, and
        // the paste silently does nothing. Events from the HID system carry a
        // source pid of 0; anything else was synthesised by an app.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }

        let flags = event.flags
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch rewrite(type: type, code: code, flags: flags) {
        case .leave:
            return
        case .revert(let held):
            revertModifier(held, flags: flags, emit: emit)
        case .swap:
            event.flags = KeySwapTap.swappedFlags(flags)
            // On flagsChanged the key code says *which* physical modifier moved. Apps
            // that track the physical key (rather than the flags) would otherwise see
            // Control go down while the flags claim Command.
            if type == .flagsChanged, let swapped = Self.swappedKeyCode(code) {
                event.setIntegerValueField(.keyboardEventKeycode, value: swapped)
            }
        }
    }

    private func rewrite(type: CGEventType, code: Int64, flags: CGEventFlags) -> Rewrite {
        state.withLock { state in
            // The HID mapping is doing the swap: events come swapped from there. Still so for
            // a moment after the block ends, until the mapping is back.
            if state.isSwappedInHID { return .leave }

            // Tab was pressed with ⌘ or ⌃: that physical key stays itself until it is
            // released. The Dock keeps the app switcher open for as long as ⌘ is down
            // and commits on its release, so the whole hold — Tab, Shift-Tab, arrows,
            // Q, the release — has to look like one plain ⌘ press. Checked before the
            // exception list so a hold that started elsewhere can never go stale.
            if let held = state.heldForTab {
                if !flags.contains(held) { state.heldForTab = nil }
                return .leave
            }

            if state.isFrontExcluded { return .leave }

            // Tab is never swapped: ⌘Tab stays the app switcher and ⌃Tab keeps cycling
            // tabs, as on Windows. The system has already been told the *swapped*
            // modifier went down, so hand it the release of that one and the press of
            // the real one first — then the Tab arrives on a modifier it has seen.
            if type == .keyDown, code == Self.keyCodeTab, let held = Self.tabModifier(flags) {
                state.heldForTab = held
                return .revert(held)
            }
            return .swap
        }
    }

    /// Crosses back the modifiers of a mouse event. Hardware only, as with the keys: a click
    /// an app made up has the flags it wants.
    static func crossMouse(_ event: CGEvent) {
        guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
        event.flags = KeySwapTap.swappedFlags(event.flags)
    }

    /// Which single modifier — ⌘ or ⌃ — Tab is being pressed with, or `nil` when
    /// neither or both are down (with both, the swap changes nothing anyway).
    private static func tabModifier(_ flags: CGEventFlags) -> CGEventFlags? {
        switch (flags.contains(.maskCommand), flags.contains(.maskControl)) {
        case (true, false): return .maskCommand
        case (false, true): return .maskControl
        default: return nil
        }
    }

    /// Posts, ahead of the current event, the release of the modifier the system
    /// was shown and the press of the one physically held — so the sequence it
    /// sees is a plain press of that key.
    private func revertModifier(_ held: CGEventFlags, flags: CGEventFlags, emit: (CGEvent) -> Void) {
        let isCommand = held == .maskCommand
        let rightBit = isCommand ? KeySwapTap.deviceRightCommand : KeySwapTap.deviceRightControl
        let isRight = flags.rawValue & rightBit != 0
        let physicalCode: Int64 = switch (isCommand, isRight) {
        case (true, false): Self.keyCodeCommand
        case (true, true): Self.keyCodeRightCommand
        case (false, false): Self.keyCodeControl
        case (false, true): Self.keyCodeRightControl
        }
        guard let reportedCode = Self.swappedKeyCode(physicalCode) else { return }

        let otherModifiers = CGEventFlags(rawValue: flags.rawValue & ~KeySwapTap.allSwappedBits)
        post(flagsChanged: reportedCode, flags: otherModifiers, emit: emit)
        post(flagsChanged: physicalCode, flags: flags, emit: emit)
    }

    private func post(flagsChanged code: Int64, flags: CGEventFlags, emit: (CGEvent) -> Void) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true) else {
            return
        }
        event.type = .flagsChanged
        event.flags = flags
        emit(event)
    }

    /// The matching key code for a modifier, or `nil` for any other key.
    private static func swappedKeyCode(_ code: Int64) -> Int64? {
        switch code {
        case keyCodeCommand: return keyCodeControl
        case keyCodeControl: return keyCodeCommand
        case keyCodeRightCommand: return keyCodeRightControl
        case keyCodeRightControl: return keyCodeRightCommand
        default: return nil
        }
    }
}
