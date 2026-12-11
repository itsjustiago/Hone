import CoreGraphics
import AppKit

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
    /// switcher eats them (`handleKey`). Only the hotkeys need them listed; the tap sees all.
    static let swallowed: [Int64] = [0x0C, 0x0D, 0x04, 0x2E]
}

/// A session event tap that turns "hold ⌥ and tap Tab" into switcher commands.
///
/// While the modifier is held the tap is *modal*: Tab (and Shift-Tab), the arrow
/// keys, Return and Esc drive the switcher and are swallowed so they never reach
/// the app underneath. Releasing the modifier commits the highlighted window.
/// Every other key passes through untouched until the switcher is summoned.
///
/// While an app holds secure input the tap gets no key presses, only modifier changes:
/// `SecureInputFallback` hands the same keys over as hotkeys, and both go through
/// `handleKey`.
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
    var modifierFlag: CGEventFlags = .maskAlternate

    private let fallback: SecureInputFallback
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private(set) var isRunning = false

    /// Whether a switch is currently in progress (the tap is modal).
    private(set) var isActive = false {
        didSet { if oldValue != isActive { fallback.setNeedsUpdate() } }
    }

    /// The modifiers on the last change that got here; `nil` when one may have been missed.
    private var lastFlags: CGEventFlags?

    /// The modifier as it comes on the events (see `SecureInputHotKeys.effectiveModifier`).
    private var eventModifier: CGEventFlags {
        SecureInputHotKeys.effectiveModifier(modifierFlag, swapped: fallback.isSwappedInHID)
    }

    init(fallback: SecureInputFallback? = nil) {
        self.fallback = fallback ?? .shared
    }

    /// Installs and enables the tap. Returns `false` if the OS refused — almost
    /// always the missing Accessibility permission.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: altTabTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.runLoopSource = source
        self.isRunning = true
        fallback.attach(altTab: self)
        return true
    }

    /// End the modal session from the outside (e.g. the mouse committed a pick),
    /// so a still-held modifier releasing later doesn't fire a second commit.
    func endSession() {
        isActive = false
    }

    func stop() {
        guard isRunning else { return }
        fallback.detach(altTab: self)
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        isRunning = false
        isActive = false
        lastFlags = nil
    }

    /// Called from the C callback (already on the main thread). Returns `nil` to
    /// swallow the event, or the event itself to let it through.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disables a slow / interrupted tap and tells us via these.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            lastFlags = nil
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged:
            // The modifier lifting is the "commit" gesture. Never swallow flag
            // changes — other modifiers must keep working normally.
            lastFlags = event.flags
            fallback.modifiersChanged(event.flags)
            if isActive && !event.flags.contains(eventModifier) {
                isActive = false
                onCommit?()
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let isOurs = handleKey(code: code, hasModifier: event.flags.contains(eventModifier),
                                   backward: event.flags.contains(.maskShift), isRepeat: isRepeat)
            if isOurs { fallback.tapHandled(code: code) }
            return isOurs ? nil : Unmanaged.passUnretained(event)

        case .keyUp:
            // Swallow key-ups while modal so a released Tab/arrow can't reach the app.
            return isActive ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// One key press, from the tap or from a hotkey. Returns `true` when it was the
    /// switcher's, so the app must not get it.
    private func handleKey(code: Int64, hasModifier: Bool, backward: Bool, isRepeat: Bool) -> Bool {
        // Summon or step with the modifier's Tab.
        if code == AltTabKeys.tab && hasModifier {
            if !isRepeat {
                if isActive {
                    onStep?(backward)
                } else if onActivate?(backward) == true {
                    isActive = true
                }
            }
            return true // always swallow the modifier-Tab
        }

        // While open the tap is modal: nav keys drive it, everything else is
        // eaten so nothing leaks into the app being switched away from.
        guard isActive else { return false }
        switch code {
        case AltTabKeys.esc:
            isActive = false
            onCancel?()
        case AltTabKeys.return, AltTabKeys.keypadEnter:
            isActive = false
            onCommit?()
        case AltTabKeys.right, AltTabKeys.down:
            if !isRepeat { onStep?(false) }
        case AltTabKeys.left, AltTabKeys.up:
            if !isRepeat { onStep?(true) }
        default:
            break
        }
        return true
    }
}

// MARK: - Secure input

extension AltTabHotKeyTap: SecureInputAltTabClient {
    var hotKeyState: SecureInputHotKeys.AltTab {
        SecureInputHotKeys.AltTab(modifier: modifierFlag, isOpen: isActive)
    }

    func hotKeyPressed(code: Int64, backward: Bool) {
        _ = handleKey(code: code, hasModifier: true, backward: backward, isRepeat: false)
        commitIfReleased()
    }

    /// The hotkey and the modifier's release come by different roads. On a quick tap the
    /// release can be here first, with nothing open yet to commit, and the switcher would
    /// then open and stay. The last change seen and the key itself both have to say it is
    /// up: one stale reading must not close a switcher that is being held open.
    func commitIfReleased() {
        guard isActive, lastFlags?.contains(eventModifier) != true,
              !fallback.isAnyKeyDown(Self.keyCodes(for: eventModifier))
        else { return }
        isActive = false
        onCommit?()
    }

    private static func keyCodes(for modifier: CGEventFlags) -> [CGKeyCode] {
        switch modifier {
        case .maskCommand: return [0x37, 0x36]
        case .maskControl: return [0x3B, 0x3E]
        default: return [0x3A, 0x3D]
        }
    }
}

/// C-compatible tap callback. Runs on the main run loop (where the source was
/// added), so it can re-enter the main-actor-isolated handler safely.
private func altTabTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<AltTabHotKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    return MainActor.assumeIsolated {
        tap.handle(type: type, event: event)
    }
}
