import Foundation

/// Writes Key Remap's pairs into the system's key mapping: the same `UserKeyMapping`
/// property `hidutil` sets and System Settings' Modifier Keys write. The remap happens
/// in the HID layer, before an event exists, so a remapped Fn is wholly the new key
/// (Fn as ⌃ + arrows is ⌃ + arrows; an event tap would already get Home/End) and every
/// app, shortcut and password field sees it.
/// It needs no permission: nothing here reads the keyboard.
///
/// The mapping is one list shared with whoever else writes to it, so the engine reads it
/// first, keeps what isn't its own, and remembers what it wrote (`keyRemap.applied`) to
/// take exactly that back on `stop()`, or after a crash that never got to.
///
/// The system forgets the mapping on a restart, and a keyboard plugged in later may not
/// have it, so it is written again after the Mac wakes and whenever a keyboard appears.
///
/// It reads and writes through `HIDKeyMapping`, which keeps Key Swap's ⌘ ⇄ ⌃ out of sight
/// while that one is in the same mapping.
@MainActor
final class KeyRemapEngine {
    static let appliedKey = "keyRemap.applied"

    private let defaults: UserDefaults
    private let mapping: HIDKeyMapping
    private let watcher = HIDKeyboardWatcher()
    private var map: [String: String] = [:]
    private(set) var isRunning = false

    init(defaults: UserDefaults = .standard, mapping: HIDKeyMapping? = nil) {
        self.defaults = defaults
        self.mapping = mapping ?? .shared
    }

    /// Pairs this engine wrote and hasn't taken back yet.
    private var applied: [KeyRemapPair] {
        get { KeyRemapRules.decode(defaults.array(forKey: Self.appliedKey)) }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.appliedKey)
            } else {
                defaults.set(KeyRemapRules.encode(newValue), forKey: Self.appliedKey)
            }
        }
    }

    // MARK: Lifecycle

    func start(map: [String: String]) {
        guard !isRunning else { return }
        isRunning = true
        self.map = map
        apply()
        watcher.start { [weak self] in self?.apply() }
    }

    /// The choices changed. Does nothing unless running.
    func update(map: [String: String]) {
        self.map = map
        guard isRunning else { return }
        apply()
    }

    /// Takes our pairs back out and lets go of every observer.
    func stop() {
        watcher.stop()
        isRunning = false
        removeOurs()
    }

    /// Launch while the tool is off: pairs a crash left in the system are taken out.
    func clearLeftovers() {
        guard !isRunning else { return }
        removeOurs()
    }

    // MARK: The system's mapping

    /// Writes the mapping with the current choices. Always writes, even if the list looks the
    /// same: a keyboard that came up after the last write needs it again.
    private func apply() {
        let ours = KeyRemapRules.pairs(from: map)
        let previous = applied
        // Nothing wanted and nothing of ours to take back: leave the system's mapping untouched.
        guard !ours.isEmpty || !previous.isEmpty else { return }
        let merged = KeyRemapRules.merged(existing: mapping.current(), applying: ours, replacing: previous)
        if mapping.write(merged) { applied = ours }
    }

    private func removeOurs() {
        let ours = applied
        guard !ours.isEmpty else { return }
        if mapping.write(KeyRemapRules.removing(ours, from: mapping.current())) { applied = [] }
    }
}
