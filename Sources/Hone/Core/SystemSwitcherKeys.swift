import Foundation

/// Turns off the system's own hotkeys that would win over one of Hone's: the Dock's ⌘Tab and
/// ⇧⌘Tab, and, while the Alt-Tab list is open, the ⌃ + arrows that go to Spaces and Mission
/// Control. Back on afterwards.
///
/// The system wins over any other hotkey on those combinations, so the only way to get them is
/// to switch off its own ("symbolic") hotkeys, which is private API in SkyLight. The switch
/// lives in the window server and outlives Hone, so what was turned off is written down in
/// `secureInput.symbolicHotKeysOff` *before* it is, and only forgotten once it is seen back
/// on: after a crash the next launch finds it there and puts it back. Keys that were already
/// off are somebody else's doing and are never touched, and neither are arrow ones the user
/// moved to another combination.
@MainActor
final class SystemSwitcherKeys {
    /// The system's number for each of them.
    enum Key: Int32, CaseIterable {
        case commandTab = 1
        case shiftCommandTab = 2
        // Mission Control and App Exposé, with their ⇧ twins.
        case missionControl = 32
        case applicationWindows = 33
        case missionControlShifted = 34
        case applicationWindowsShifted = 35
        // Move left / right a Space, with their ⇧ twins.
        case spaceLeft = 79
        case spaceLeftShifted = 80
        case spaceRight = 81
        case spaceRightShifted = 82

        /// The two Tabs: a hotkey of ours on them can't work with these on. For the arrows
        /// that is only a nicety, so turning them off is allowed to fail.
        var isTab: Bool { self == .commandTab || self == .shiftCommandTab }

        /// Where the system has the arrow ones out of the box (key code, ⇧ in it), always
        /// with ⌃. `nil` for the Tabs.
        var stockArrow: (code: Int, shift: Bool)? {
            switch self {
            case .commandTab, .shiftCommandTab: return nil
            case .missionControl: return (126, false)
            case .missionControlShifted: return (126, true)
            case .applicationWindows: return (125, false)
            case .applicationWindowsShifted: return (125, true)
            case .spaceLeft: return (123, false)
            case .spaceLeftShifted: return (123, true)
            case .spaceRight: return (124, false)
            case .spaceRightShifted: return (124, true)
            }
        }
    }

    /// A symbolic hotkey's key code and modifiers, with the modifiers as a `CGEventFlags` raw
    /// value.
    struct Binding: Equatable {
        var code: Int
        var modifiers: UInt64
    }

    /// The SkyLight functions, or a test's own.
    struct System {
        let isEnabled: (Int32) -> Bool
        let setEnabled: (Int32, Bool) -> Void
        /// What a key is on now; `nil` when the system won't say.
        var binding: (Int32) -> Binding? = { _ in nil }
    }

    static let offKey = "secureInput.symbolicHotKeysOff"

    /// ⇧ ⌃ ⌥ ⌘ of `CGEventFlags`; the binding also carries fn and numpad bits, which don't count.
    private static let modifierMask: UInt64 = 0x1E_0000
    private static let shiftBit: UInt64 = 0x2_0000
    private static let controlBit: UInt64 = 0x4_0000

    private let system: System?
    private let defaults: UserDefaults

    init(system: System?, defaults: UserDefaults = .standard) {
        self.system = system
        self.defaults = defaults
    }

    /// `false` when this macOS doesn't have the functions: ⌘Tab can't be had then.
    var isAvailable: Bool { system != nil }

    /// Keys this class turned off and hasn't seen back on yet.
    private var turnedOff: [Int32] {
        get { (defaults.array(forKey: Self.offKey) as? [Int])?.map(Int32.init) ?? [] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.offKey)
            } else {
                defaults.set(newValue.map(Int.init), forKey: Self.offKey)
            }
            defaults.synchronize()
        }
    }

    /// Something this class turned off may still be off.
    var needsRestoring: Bool { isAvailable && !turnedOff.isEmpty }

    /// `true` when the key is off, or was never in the way, so a hotkey on it will fire.
    func turnOff(_ key: Key) -> Bool {
        guard let system else { return false }
        guard system.isEnabled(key.rawValue) else { return true }
        if isElsewhere(key, system) { return true }
        if !turnedOff.contains(key.rawValue) { turnedOff.append(key.rawValue) }
        system.setEnabled(key.rawValue, false)
        guard !system.isEnabled(key.rawValue) else {
            turnBackOn(key)
            return false
        }
        return true
    }

    /// An arrow key the user has on another combination (neither Mission Control nor the
    /// Spaces ones are on ⌃ + arrows for everybody): it is not in the way. Only when the
    /// system says so; unknown counts as the stock one.
    private func isElsewhere(_ key: Key, _ system: System) -> Bool {
        guard let stock = key.stockArrow, let bound = system.binding(key.rawValue) else { return false }
        let isStock = bound.code == stock.code
            && bound.modifiers & Self.modifierMask == Self.controlBit | (stock.shift ? Self.shiftBit : 0)
        return !isStock
    }

    /// Back on, if it was this class that turned it off. Stays written down until it is on.
    func turnBackOn(_ key: Key) {
        guard let system, turnedOff.contains(key.rawValue) else { return }
        system.setEnabled(key.rawValue, true)
        if system.isEnabled(key.rawValue) { turnedOff.removeAll { $0 == key.rawValue } }
    }

    /// All of them: the block ended, Hone is quitting, or a launch after a crash.
    func restoreAll() {
        for key in Key.allCases { turnBackOn(key) }
    }
}

extension SystemSwitcherKeys.System {
    private typealias SetFn = @convention(c) (Int32, Bool) -> Int32
    private typealias GetFn = @convention(c) (Int32) -> Bool
    /// `(hotKey, &keyEquivalent, &virtualKeyCode, &modifiers)`: the same three numbers as
    /// `parameters` in `com.apple.symbolichotkeys`.
    private typealias ValueFn = @convention(c) (Int32, UnsafeMutablePointer<UInt16>?,
                                                UnsafeMutablePointer<UInt16>?, UnsafeMutablePointer<UInt32>?) -> Int32

    /// Looked up once; `nil` when either function is gone. Without the third one the arrow
    /// keys are taken to be on their stock combinations.
    static let skyLight: SystemSwitcherKeys.System? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let set = dlsym(handle, "CGSSetSymbolicHotKeyEnabled"),
              let get = dlsym(handle, "CGSIsSymbolicHotKeyEnabled")
        else { return nil }
        let setEnabled = unsafeBitCast(set, to: SetFn.self)
        let isEnabled = unsafeBitCast(get, to: GetFn.self)
        var system = SystemSwitcherKeys.System(isEnabled: { isEnabled($0) }, setEnabled: { _ = setEnabled($0, $1) })
        if let value = dlsym(handle, "CGSGetSymbolicHotKeyValue") {
            let read = unsafeBitCast(value, to: ValueFn.self)
            system.binding = { key in
                var equivalent: UInt16 = 0, code: UInt16 = 0, modifiers: UInt32 = 0
                guard read(key, &equivalent, &code, &modifiers) == 0 else { return nil }
                return SystemSwitcherKeys.Binding(code: Int(code), modifiers: UInt64(modifiers))
            }
        }
        return system
    }()
}
