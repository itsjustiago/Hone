import CoreGraphics

/// The first answer to a key or a click: whether it can be one of the shortcuts at all. Nearly
/// nothing is, and this says so from what it already knows, without asking the main thread or
/// another app. What can be one still has to be looked into there (`Verdict.ask`).
///
/// It also keeps what was swallowed, so the rest of a press goes the way its beginning did.
struct WindowsShortcutsGate {
    private typealias Rules = WindowShortcutRules

    enum Verdict: Equatable {
        case pass
        case swallow
        /// A ⌘Q going down: swallowed, and a hold (`quitHold`) has started. There is nothing
        /// to ask about it, and letting it through for lack of an answer would quit the app.
        case holdQuit
        /// It is this shortcut, if the main thread finds it can be done right now.
        case ask(WindowShortcutRules.Shortcut)
    }

    /// The switches, the exceptions and the app in front, as the main thread last told.
    var context = WindowShortcutRules.Context()

    /// The Dock's ⌘Tab switcher is open: a Q there quits the app picked in it.
    private(set) var commandTabOpen = false
    /// A ⌘Q is being held, or was held for long enough and hasn't come up yet.
    private(set) var isQuitHeld = false
    /// The number of that hold, or of the last one. The main thread hears of them later, and
    /// has to know which one it is being told about.
    private(set) var quitHold = 0

    /// Keys whose press was swallowed: their repeats and their key-up go too, so
    /// the app never sees half a press. A set, because a held ⌘Q can overlap with
    /// another swallowed key.
    private var swallowedKeys: Set<Int64> = []
    /// Same for mouse buttons: the up of a click whose down was swallowed.
    private var swallowedButtons: Set<Int64> = []

    private static let leftButton: Int64 = 0

    // MARK: Keys

    mutating func key(code: Int64, isDown: Bool, isRepeat: Bool, flags: CGEventFlags) -> Verdict {
        // A key whose press was swallowed: its repeats and its release go too.
        // A fresh press means the release was missed, so it is handled as new.
        if swallowedKeys.contains(code) {
            if isRepeat { return .swallow }
            swallowedKeys.remove(code)
            if !isDown {
                if code == Rules.keyQ { isQuitHeld = false }
                return .swallow
            }
        }

        if isDown, code == Rules.keyTab, flags.contains(.maskCommand) {
            commandTabOpen = true
        }

        // A hold is on: every Q is part of it, whatever the modifiers.
        if code == Rules.keyQ, isQuitHeld {
            if isDown { swallowedKeys.insert(code) } else { isQuitHeld = false }
            return .swallow
        }

        // A repeat that wasn't already swallowed above was never ours (the first press
        // passed), so it passes as well.
        guard isDown, !isRepeat, let shortcut = Rules.shortcut(code: code, flags: flags, in: context),
              !(shortcut == .quit && commandTabOpen)
        else { return .pass }
        guard shortcut == .quit else { return .ask(shortcut) }
        swallowedKeys.insert(code)
        isQuitHeld = true
        quitHold += 1
        return .holdQuit
    }

    /// ⌘ let go: the hold is off, fired or not — so a Q release that never arrived
    /// can't leave the next ⌘Q stuck. A Q still down stays swallowed until it's up.
    mutating func modifiersChanged(_ flags: CGEventFlags) {
        guard !flags.contains(.maskCommand) else { return }
        commandTabOpen = false
        isQuitHeld = false
    }

    /// The press of this key was swallowed.
    mutating func take(key: Int64) { swallowedKeys.insert(key) }

    /// The system had the tap off for a moment. Releases may have been missed meanwhile, so a
    /// hold can't be trusted; keys already swallowed stay so until they come up, or a Q that
    /// is still down could leak out as a ⌘Q.
    mutating func interrupted() {
        commandTabOpen = false
        isQuitHeld = false
        // A click cut in half: its up must not be swallowed on its own, or the
        // app would think the button is still down.
        swallowedButtons.remove(Self.leftButton)
    }

    // MARK: Mouse

    /// The side button went down. Where it navigates to, and then it is swallowed.
    mutating func sideButtonDown(_ button: Int64) -> WindowShortcutRules.NavDirection? {
        guard context.mouseButtons,
              let direction = Rules.navigation(button: button, bundleID: context.frontBundleID)
        else { return nil }
        swallowedButtons.insert(button)
        return direction
    }

    /// The up of a click whose down was swallowed goes too; any other passes.
    mutating func sideButtonUp(_ button: Int64) -> Bool {
        swallowedButtons.remove(button) != nil
    }

    /// What this click would do on a window's green button; `nil` if nothing of ours.
    mutating func leftButtonDown(flags: CGEventFlags, isHardware: Bool) -> WindowShortcutRules.GreenButtonMode? {
        // A fresh down means the last up never came: forget it, so it can't take the
        // up of this click with it.
        swallowedButtons.remove(Self.leftButton)
        // A click replayed by a script is not the user's.
        guard context.greenButtonMaximizes, isHardware else { return nil }
        return Rules.greenButtonMode(flags: flags)
    }

    mutating func leftButtonUp() -> Bool { sideButtonUp(Self.leftButton) }

    mutating func takeLeftButton() { swallowedButtons.insert(Self.leftButton) }
}
