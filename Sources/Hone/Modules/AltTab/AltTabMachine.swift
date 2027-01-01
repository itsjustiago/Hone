import CoreGraphics

/// What the keyboard means to the window switcher: which keys are its own, and what each
/// tells it to do. Kept free of threads and of the switcher itself, so it can answer a key
/// press without asking anybody and be tested without a keyboard.
///
/// A session starts with the modifier's Tab, before anyone knows whether there is anything to
/// switch between: finding that out takes the main thread. Until it says otherwise
/// (`end(session:)`) the session counts as open, so what is typed meanwhile drives the
/// switcher instead of leaking into the app. Sessions are numbered because that answer can
/// come late, with another one already going.
struct AltTabMachine {
    enum Command: Equatable {
        case activate(backward: Bool)
        case step(backward: Bool)
        case commit
        case cancel
    }

    /// A command and the session it is about.
    struct Order: Equatable {
        var command: Command
        var session: Int
    }

    /// The activation modifier, as chosen in the settings.
    var modifier: CGEventFlags = .maskAlternate
    /// ⌘ ⇄ ⌃ is in the HID mapping.
    var isSwappedInHID = false

    /// Whether a switch is in progress: every key is the switcher's.
    private(set) var isActive = false
    private(set) var session = 0
    /// The modifiers on the last change seen; `nil` when one may have been missed.
    private var lastFlags: CGEventFlags?
    /// Keys whose press the app never got, until they come up.
    private var swallowedKeys: Set<Int64> = []

    /// The modifier as it comes on the events (see `SecureInputHotKeys.effectiveModifier`).
    var eventModifier: CGEventFlags {
        SecureInputHotKeys.effectiveModifier(modifier, swapped: isSwappedInHID)
    }

    /// The modifier lifting is the "commit" gesture.
    mutating func modifiersChanged(_ flags: CGEventFlags) -> Order? {
        lastFlags = flags
        guard isActive, !flags.contains(eventModifier) else { return nil }
        return close(.commit)
    }

    /// Changes may have been missed, so the last one seen says nothing any more, and neither
    /// does what was down.
    mutating func interrupted() {
        lastFlags = nil
        swallowedKeys = []
    }

    /// One key press, from the tap or from a hotkey. `isOurs` when it was the switcher's, so
    /// the app must not get it.
    mutating func keyDown(code: Int64, hasModifier: Bool, backward: Bool,
                          isRepeat: Bool) -> (isOurs: Bool, order: Order?) {
        let answer = press(code, hasModifier: hasModifier, backward: backward, isRepeat: isRepeat)
        if !answer.isOurs {
            swallowedKeys.remove(code)
        } else if !isRepeat { // eating the repeats of a press the app did get changes nothing
            swallowedKeys.insert(code)
        }
        return answer
    }

    /// `true` when the app must not get this key-up: it never got the press. Whether a
    /// session is on says nothing about that. A key that was down before it (W, in a game)
    /// has to come up for the app, and the Tab or the Return that ended it must not.
    mutating func keyUp(code: Int64) -> Bool {
        swallowedKeys.remove(code) != nil
    }

    private mutating func press(_ code: Int64, hasModifier: Bool, backward: Bool,
                                isRepeat: Bool) -> (isOurs: Bool, order: Order?) {
        // Summon or step with the modifier's Tab, which is always swallowed.
        if code == AltTabKeys.tab && hasModifier {
            if isRepeat { return (true, nil) }
            if isActive { return (true, order(.step(backward: backward))) }
            isActive = true
            session += 1
            return (true, order(.activate(backward: backward)))
        }

        // While open the tap is modal: nav keys drive it, everything else is
        // eaten so nothing leaks into the app being switched away from.
        guard isActive else { return (false, nil) }
        switch code {
        case AltTabKeys.esc:
            return (true, close(.cancel))
        case AltTabKeys.return, AltTabKeys.keypadEnter:
            return (true, close(.commit))
        case AltTabKeys.right, AltTabKeys.down:
            return (true, isRepeat ? nil : order(.step(backward: false)))
        case AltTabKeys.left, AltTabKeys.up:
            return (true, isRepeat ? nil : order(.step(backward: true)))
        default:
            return (true, nil)
        }
    }

    /// The session in progress, if the last change seen doesn't say its modifier is down.
    var sessionWithModifierUp: Int? {
        isActive && lastFlags?.contains(eventModifier) != true ? session : nil
    }

    /// Picks the highlighted window, unless that session is already over.
    mutating func commit(session: Int) -> Order? {
        guard isActive, self.session == session else { return nil }
        return close(.commit)
    }

    /// That session is over and nobody has to be told: nothing opened, or the mouse picked.
    /// A newer one goes on.
    mutating func end(session: Int) {
        if self.session == session { isActive = false }
    }

    private func order(_ command: Command) -> Order {
        Order(command: command, session: session)
    }

    private mutating func close(_ command: Command) -> Order {
        isActive = false
        return order(command)
    }
}
