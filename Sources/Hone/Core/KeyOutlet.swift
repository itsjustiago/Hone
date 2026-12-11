import CoreGraphics

/// How a key press Hone makes up gets to the app: in place of the one being handled by an
/// event tap, or straight to a process when it was a hotkey and there is no event to replace.
struct KeyOutlet {
    /// A press and its release, with exactly these modifiers.
    let press: (_ key: Int64, _ flags: CGEventFlags) -> Void
    /// A modifier key going down or up (`flags` says which: the bit is in or out), for apps
    /// that follow the modifier itself and not only the flags on the keys.
    var modifier: (_ key: Int64, _ flags: CGEventFlags) -> Void = { _, _ in }

    /// Inserted where the event being handled is. Events inserted this way skip the tap that
    /// inserts them, so they are never rewritten twice.
    static func tap(_ proxy: CGEventTapProxy) -> KeyOutlet {
        KeyOutlet(
            press: { key, flags in events(key, flags).forEach { $0.tapPostEvent(proxy) } },
            modifier: { key, flags in flagsChanged(key, flags)?.tapPostEvent(proxy) })
    }

    /// To that process only: it passes no hotkey on the way, so it can't set ours off again.
    static func app(_ pid: pid_t) -> KeyOutlet {
        KeyOutlet(
            press: { key, flags in
                guard pid > 0 else { return }
                events(key, flags).forEach { $0.postToPid(pid) }
            },
            modifier: { key, flags in
                guard pid > 0 else { return }
                flagsChanged(key, flags)?.postToPid(pid)
            })
    }

    /// The flags are explicit and the source private, so nothing held on the real keyboard
    /// leaks into them.
    private static func events(_ key: Int64, _ flags: CGEventFlags) -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        return [true, false].compactMap { keyDown in
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: keyDown)
            event?.flags = flags
            return event
        }
    }

    private static func flagsChanged(_ key: Int64, _ flags: CGEventFlags) -> CGEvent? {
        let source = CGEventSource(stateID: .privateState)
        let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true)
        event?.type = .flagsChanged
        event?.flags = flags
        return event
    }
}
