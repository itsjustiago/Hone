import Carbon.HIToolbox
import CoreGraphics

/// Which system hotkeys stand in for the event taps while secure input blinds them, worked
/// out from a plain description of the moment (`State`) so it is tested without a keyboard.
///
/// Keys and modifiers are the ones on the event: with the swap in the HID mapping the key
/// marked ⌃ already says ⌘ here.
enum SecureInputHotKeys {
    /// Who a hotkey is for.
    enum Action: Hashable {
        /// The Alt-Tab switcher: opens it, steps it, picks or closes.
        case switcher
        /// Taken and dropped: would do harm in the app behind the open switcher.
        case swallow
        /// The key marked ⌃ with Tab, which has to keep changing tabs.
        case controlTab
        /// Windows Shortcuts.
        case shortcut
    }

    struct Combo: Hashable {
        let code: Int64
        /// Carbon's `cmdKey`, `controlKey`, `optionKey`, `shiftKey`: what `RegisterEventHotKey` takes.
        let modifiers: UInt32

        init(_ code: Int64, _ flags: CGEventFlags = []) {
            self.code = code
            modifiers = Self.modifierTable.reduce(0) { flags.contains($1.flag) ? $0 | UInt32($1.carbon) : $0 }
        }

        var flags: CGEventFlags {
            Self.modifierTable.reduce(into: []) { if modifiers & UInt32($1.carbon) != 0 { $0.insert($1.flag) } }
        }

        /// The modifiers as a real press of the key has them, to hand it on to an app: arrows
        /// and F keys carry fn, and arrows numpad too.
        var typedFlags: CGEventFlags {
            if WindowShortcutRules.arrowKeys.contains(code) { return flags.union([.maskSecondaryFn, .maskNumericPad]) }
            return code == WindowShortcutRules.keyF2 ? flags.union(.maskSecondaryFn) : flags
        }

        private static let modifierTable: [(flag: CGEventFlags, carbon: Int)] = [
            (.maskCommand, cmdKey), (.maskControl, controlKey), (.maskAlternate, optionKey), (.maskShift, shiftKey),
        ]

        /// The system's own hotkey on this combination, which has to be off for ours to fire:
        /// the Dock's ⌘Tab, or ⌃ + arrows (Spaces, Mission Control, App Exposé).
        var systemSwitcherKey: SystemSwitcherKeys.Key? {
            typealias Key = SystemSwitcherKeys.Key
            switch self {
            case Combo(WindowShortcutRules.keyTab, .maskCommand): return .commandTab
            case Combo(WindowShortcutRules.keyTab, [.maskCommand, .maskShift]): return .shiftCommandTab
            case Combo(WindowShortcutRules.keyLeftArrow, .maskControl): return Key.spaceLeft
            case Combo(WindowShortcutRules.keyLeftArrow, [.maskControl, .maskShift]): return Key.spaceLeftShifted
            case Combo(WindowShortcutRules.keyRightArrow, .maskControl): return Key.spaceRight
            case Combo(WindowShortcutRules.keyRightArrow, [.maskControl, .maskShift]): return Key.spaceRightShifted
            case Combo(WindowShortcutRules.keyUpArrow, .maskControl): return Key.missionControl
            case Combo(WindowShortcutRules.keyUpArrow, [.maskControl, .maskShift]): return Key.missionControlShifted
            case Combo(WindowShortcutRules.keyDownArrow, .maskControl): return Key.applicationWindows
            case Combo(WindowShortcutRules.keyDownArrow, [.maskControl, .maskShift]): return Key.applicationWindowsShifted
            default: return nil
            }
        }
    }

    struct Key: Hashable {
        let combo: Combo
        let action: Action
    }

    struct AltTab: Equatable {
        /// As chosen in the settings, before any swap.
        var modifier: CGEventFlags
        var isOpen = false
    }

    struct Shortcuts: Equatable {
        var finderCutPaste = false
        var f2Rename = false
        var holdToQuit = false
        var snapWindows = false
        var quitExceptions: [String] = []
        var snapExceptions: [String] = []
        /// A ⌘X in the Finder is waiting for its ⌘V.
        var isCutting = false
    }

    struct State: Equatable {
        /// The taps are blind.
        var isBlocked = false
        /// ⌘ ⇄ ⌃ is in the HID mapping.
        var isSwapped = false
        /// The Dock's ⌘Tab can be turned off.
        var canTakeCommandTab = true
        var frontmostBundleID: String?
        /// `nil` when the tool is off.
        var altTab: AltTab?
        var shortcuts: Shortcuts?
    }

    /// The hotkeys wanted right now; none outside a block.
    static func wanted(_ state: State) -> Set<Key> {
        guard state.isBlocked else { return [] }
        // One owner per combination. The switcher goes first: with it open its keys are its
        // own, as in the tap (⌥ + arrows walk the list instead of snapping).
        var actions: [Combo: Action] = [:]
        func add(_ code: Int64, _ flags: CGEventFlags, _ action: Action) {
            let combo = Combo(code, flags)
            // Only the Tabs need the Dock's switch; the arrows work or not on their own.
            if combo.systemSwitcherKey?.isTab == true, !state.canTakeCommandTab { return }
            if actions[combo] == nil { actions[combo] = action }
        }

        if let altTab = state.altTab {
            let modifier = effectiveModifier(altTab.modifier, swapped: state.isSwapped)
            var codes = [WindowShortcutRules.keyTab]
            if altTab.isOpen { codes += AltTabKeys.navigation }
            for code in codes {
                add(code, modifier, .switcher)
                add(code, [modifier, .maskShift], .switcher)
            }
            // The modifier held with the list open, and a Q, W, H or M: in the tap they go
            // nowhere, here they would quit, close, hide or minimize the app behind the list.
            // Taken after the switcher's own keys, which keep any combination they share.
            if altTab.isOpen {
                for code in AltTabKeys.swallowed { add(code, modifier, .swallow) }
            }
            // The switcher took the key marked ⌘ (⌃ on the event), so the ⌘Tab event is the
            // key marked ⌃, and ⌃Tab changes tabs. Only in that pairing: with the switcher
            // on another modifier, or off, the two Tabs stay crossed during a block (the
            // marked ⌘ changes tabs, the marked ⌃ opens the Dock's switcher).
            if state.isSwapped, modifier == .maskControl {
                add(WindowShortcutRules.keyTab, .maskCommand, .controlTab)
                add(WindowShortcutRules.keyTab, [.maskCommand, .maskShift], .controlTab)
            }
        }

        if let shortcuts = state.shortcuts {
            let front = state.frontmostBundleID
            if shortcuts.holdToQuit,
               WindowShortcutRules.holdToQuitApplies(bundleID: front, exceptions: shortcuts.quitExceptions) {
                add(WindowShortcutRules.keyQ, .maskCommand, .shortcut)
            }
            if front == WindowShortcutRules.finderBundleID {
                if shortcuts.finderCutPaste {
                    add(WindowShortcutRules.keyX, .maskCommand, .shortcut)
                    if shortcuts.isCutting { add(WindowShortcutRules.keyV, .maskCommand, .shortcut) }
                }
                if shortcuts.f2Rename { add(WindowShortcutRules.keyF2, [], .shortcut) }
            }
            if shortcuts.snapWindows,
               WindowShortcutRules.snapApplies(bundleID: front, exceptions: shortcuts.snapExceptions) {
                for code in WindowShortcutRules.arrowKeys { add(code, .maskAlternate, .shortcut) }
            }
        }

        return Set(actions.map { Key(combo: $0.key, action: $0.value) })
    }

    /// What a modifier chosen in the settings looks like on the event: crossed when the swap
    /// is in the HID mapping, since it also crosses Tab's, which the tap never does.
    static func effectiveModifier(_ modifier: CGEventFlags, swapped: Bool) -> CGEventFlags {
        guard swapped else { return modifier }
        switch modifier {
        case .maskCommand: return .maskControl
        case .maskControl: return .maskCommand
        default: return modifier
        }
    }
}

/// Where hotkeys are registered. The real one is Carbon; tests pass their own.
@MainActor
protocol HotKeyBackend: AnyObject {
    /// Told of a press (`true`) and of the release (`false`) of the hotkey with that id.
    var onEvent: ((_ id: UInt32, _ isPress: Bool) -> Void)? { get set }
    func register(_ combo: SecureInputHotKeys.Combo, id: UInt32) -> Bool
    func unregister(id: UInt32)
}

/// Keeps the registered hotkeys equal to the wanted ones and says whose each press is.
///
/// A hotkey that stops being wanted while its key is down stays until the key comes up:
/// dropping it there would send the repeats to whatever app is in front by then (a held ⌘Q
/// that quit one app would go on to quit the next).
@MainActor
final class SecureInputHotKeyCenter {
    typealias Combo = SecureInputHotKeys.Combo
    typealias Key = SecureInputHotKeys.Key

    private struct Entry {
        var key: Key
        let id: UInt32
        /// Who got the press of the key that is down now, and will get its release.
        var pressed: Key?
        var isWanted = true
    }

    /// A press. `nil` as the action: the hotkey is only there until its key comes up, so this
    /// press (the release was missed) belongs to the app in front.
    var onPress: ((_ combo: Combo, _ action: SecureInputHotKeys.Action?) -> Void)?
    var onRelease: ((Key) -> Void)?

    private let backend: any HotKeyBackend
    private let switcherKeys: SystemSwitcherKeys
    private var entries: [Combo: Entry] = [:]
    private var lastID: UInt32 = 0

    init(backend: any HotKeyBackend, switcherKeys: SystemSwitcherKeys) {
        self.backend = backend
        self.switcherKeys = switcherKeys
        backend.onEvent = { [weak self] id, isPress in self?.handle(id: id, isPress: isPress) }
    }

    var registered: Set<Combo> { Set(entries.keys) }
    var hasAny: Bool { !entries.isEmpty }

    func apply(_ wanted: Set<Key>) {
        let byCombo = Dictionary(wanted.map { ($0.combo, $0) }, uniquingKeysWith: { first, _ in first })
        for (combo, entry) in entries {
            if let key = byCombo[combo] {
                entries[combo]?.key = key
                entries[combo]?.isWanted = true
            } else if entry.pressed != nil {
                entries[combo]?.isWanted = false
            } else {
                remove(combo)
            }
        }
        for (combo, key) in byCombo where entries[combo] == nil { add(key) }
    }

    /// Everything off at once, keys down or not: the taps see the keyboard again.
    func removeAll() {
        for combo in Array(entries.keys) { remove(combo) }
        switcherKeys.restoreAll()
    }

    private func add(_ key: Key) {
        lastID += 1
        guard backend.register(key.combo, id: lastID) else { return }
        // Ours first and the system's off after, so there is always somebody on ⌘Tab. A Tab
        // the system keeps is no use to us; an arrow it keeps just never reaches ours, and
        // that must not take the other keys down with it.
        if let system = key.combo.systemSwitcherKey, !switcherKeys.turnOff(system), system.isTab {
            backend.unregister(id: lastID)
            return
        }
        entries[key.combo] = Entry(key: key, id: lastID)
    }

    private func remove(_ combo: Combo) {
        guard let entry = entries[combo] else { return }
        if let system = combo.systemSwitcherKey { switcherKeys.turnBackOn(system) }
        backend.unregister(id: entry.id)
        entries[combo] = nil
    }

    private func handle(id: UInt32, isPress: Bool) {
        // Not one of the current ones: an event that was on its way when its hotkey went.
        guard let (combo, entry) = entries.first(where: { $0.value.id == id }) else { return }
        if isPress {
            guard entry.isWanted else {
                remove(combo)
                onPress?(combo, nil)
                return
            }
            entries[combo]?.pressed = entry.key
            onPress?(combo, entry.key.action)
        } else if let pressed = entry.pressed {
            entries[combo]?.pressed = nil
            if !entry.isWanted { remove(combo) }
            onRelease?(pressed)
        }
    }
}

/// Carbon's `RegisterEventHotKey`, which the system serves even under secure input. It only
/// tells of the combinations asked for, so nothing typed is read.
@MainActor
final class CarbonHotKeyBackend: HotKeyBackend {
    /// 'HFBK': tells these apart from the other Carbon hotkeys in the process.
    private static let signature = OSType(0x4846_424B)

    var onEvent: ((_ id: UInt32, _ isPress: Bool) -> Void)?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?

    func register(_ combo: SecureInputHotKeys.Combo, id: UInt32) -> Bool {
        guard installHandler() else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(combo.code), combo.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    /// Installed with the first hotkey and kept: the backend lives as long as Hone. The
    /// handler is app-wide, so anything that isn't 'HFBK' gets `eventNotHandledErr` and flows
    /// on to Clippy's, Screenly's and the hand mouse's.
    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, userInfo -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == CarbonHotKeyBackend.signature, let userInfo else {
                return OSStatus(eventNotHandledErr)
            }
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hotKeyID.id
            let backend = Unmanaged<CarbonHotKeyBackend>.fromOpaque(userInfo).takeUnretainedValue()
            MainActor.assumeIsolated { backend.onEvent?(id, isPress) }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }
}
