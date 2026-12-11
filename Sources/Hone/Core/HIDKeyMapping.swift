import AppKit
import IOKit
import IOKit.hidsystem

/// Where the key mapping lives. The real one is the system's; tests pass their own, so
/// they never touch the keyboard of the Mac they run on.
@MainActor
protocol HIDKeyMappingStore: AnyObject {
    func read() -> [KeyRemapPair]
    func write(_ pairs: [KeyRemapPair]) -> Bool
}

/// The system's `UserKeyMapping` property: what `hidutil property --set` writes.
@MainActor
final class SystemHIDKeyMappingStore: HIDKeyMappingStore {
    /// `kIOHIDUserKeyUsageMapKey`; the C macro doesn't reach Swift.
    private static let mappingKey = "UserKeyMapping" as CFString

    /// Made on first use: a Hone that never remaps a key never opens it.
    private lazy var client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)

    func read() -> [KeyRemapPair] {
        KeyRemapRules.decode(IOHIDEventSystemClientCopyProperty(client, Self.mappingKey))
    }

    func write(_ pairs: [KeyRemapPair]) -> Bool {
        let done = IOHIDEventSystemClientSetProperty(client, Self.mappingKey, KeyRemapRules.encode(pairs) as CFArray)
        if !done { NSLog("Hone: o sistema recusou o mapeamento de teclas") }
        return done
    }
}

/// The one owner of the system's key mapping. Key Remap writes its pairs through it, and
/// `SecureInputFallback` puts Key Swap's ⌘ ⇄ ⌃ on top while the event taps are blind.
///
/// Everybody else only ever sees the *base*: the mapping without the swap. `write` takes a
/// base and, while the swap is on, writes the base with the swap worked into it.
///
/// The base is kept in `keySwap.hidBase` for as long as the swap is on, so a launch after a
/// crash can put it back.
@MainActor
final class HIDKeyMapping {
    static let shared = HIDKeyMapping()
    static let baseKey = "keySwap.hidBase"

    private let store: any HIDKeyMappingStore
    private let defaults: UserDefaults

    /// Whether the swap is in the system's mapping right now.
    private(set) var isSwapped = false
    /// The mapping without the swap, while the swap is on.
    private var base: [KeyRemapPair] = []

    init(store: (any HIDKeyMappingStore)? = nil, defaults: UserDefaults = .standard) {
        self.store = store ?? SystemHIDKeyMappingStore()
        self.defaults = defaults
    }

    // MARK: The base

    /// The mapping without the swap.
    func current() -> [KeyRemapPair] {
        let actual = store.read()
        guard isSwapped else { return actual }
        // Forgotten by the system (it does that on its own): what was saved still stands.
        return actual.isEmpty ? base : Self.base(in: actual, saved: base)
    }

    @discardableResult
    func write(_ pairs: [KeyRemapPair]) -> Bool {
        guard isSwapped else { return store.write(pairs) }
        // Saved first: a crash right after the write must find the new base.
        save(pairs)
        guard store.write(Self.composed(pairs)) else {
            save(base)
            return false
        }
        base = pairs
        return true
    }

    // MARK: The swap

    /// Puts the swap in the mapping or takes it out. `false` when the system refused; the
    /// state is then what it was. Only to be called with every modifier up: a key that is
    /// down while its mapping changes comes up as another one.
    @discardableResult
    func setSwapped(_ swapped: Bool) -> Bool {
        guard swapped != isSwapped else { return true }
        if swapped {
            let pairs = store.read()
            save(pairs)
            guard store.write(Self.composed(pairs)) else {
                forget()
                return false
            }
            base = pairs
            isSwapped = true
        } else {
            guard store.write(current()) else { return false }
            isSwapped = false
            base = []
            forget()
        }
        return true
    }

    /// Writes the swapped mapping again, after something that may have lost it.
    func rewrite() {
        guard isSwapped else { return }
        write(current())
    }

    /// Launch: a swap left in the system by a Hone that never got to take it out goes. Has
    /// to run before Key Remap starts or cleans up, which would take the swap for the base.
    func recover() {
        guard !isSwapped, defaults.object(forKey: Self.baseKey) != nil else { return }
        let saved = KeyRemapRules.decode(defaults.array(forKey: Self.baseKey))
        let actual = store.read()
        let restored = Self.base(in: actual, saved: saved)
        // Nothing of ours in there (a restart clears the mapping): leave it alone. A refused
        // write keeps the saved base, for the next launch to try again.
        if restored != actual, !store.write(restored) { return }
        forget()
    }

    private func save(_ pairs: [KeyRemapPair]) {
        defaults.set(KeyRemapRules.encode(pairs), forKey: Self.baseKey)
        defaults.synchronize()
    }

    private func forget() {
        defaults.removeObject(forKey: Self.baseKey)
        defaults.synchronize()
    }

    // MARK: Composition

    private static let keyboardPage: UInt64 = 0x7 << 32
    /// Usages of the two pairs that trade places: left ⌃ ⇄ left ⌘, right ⌃ ⇄ right ⌘.
    static let swapPairs: [KeyRemapPair] = [
        KeyRemapPair(src: keyboardPage | 0xE0, dst: keyboardPage | 0xE3),
        KeyRemapPair(src: keyboardPage | 0xE3, dst: keyboardPage | 0xE0),
        KeyRemapPair(src: keyboardPage | 0xE4, dst: keyboardPage | 0xE7),
        KeyRemapPair(src: keyboardPage | 0xE7, dst: keyboardPage | 0xE4),
    ]

    private static func swapped(_ pair: KeyRemapPair) -> KeyRemapPair {
        guard let swap = swapPairs.first(where: { $0.src == pair.dst }) else { return pair }
        return KeyRemapPair(src: pair.src, dst: swap.dst)
    }

    /// `base` with ⌘ ⇄ ⌃ worked in. The system maps each key once and doesn't chain, so a
    /// key the base sends to ⌃ has to be sent to ⌘ here, and the swap itself is only added
    /// for the modifiers the base leaves alone. Same result as the base followed by Key
    /// Swap's tap.
    static func composed(_ base: [KeyRemapPair]) -> [KeyRemapPair] {
        let mapped = Set(base.map(\.src))
        return base.map(swapped) + swapPairs.filter { !mapped.contains($0.src) }
    }

    /// The way back: `actual` with what `composed(saved)` put there undone. Pair by pair,
    /// so one that somebody else added or changed meanwhile stays as it is, and the swap
    /// can never be left behind in the base.
    static func base(in actual: [KeyRemapPair], saved: [KeyRemapPair]) -> [KeyRemapPair] {
        var original: [KeyRemapPair: KeyRemapPair] = [:]
        for pair in saved { original[swapped(pair)] = pair }
        let added = Set(swapPairs).subtracting(original.keys)
        return actual.compactMap { pair in
            if let pair = original[pair] { return pair }
            return added.contains(pair) ? nil : pair
        }
    }
}

/// Tells when the system may have lost the key mapping: after the Mac wakes and whenever a
/// keyboard appears. Both arrive in bursts (a composite keyboard shows up as several
/// devices), so it waits for the burst to end, and for the devices to be ready.
@MainActor
final class HIDKeyboardWatcher {
    private static let delay: TimeInterval = 1

    private var onChange: (() -> Void)?
    private var wakeObserver: NSObjectProtocol?
    private var notifyPort: IONotificationPortRef?
    private var keyboardIterator: io_iterator_t = 0
    private var timer: Timer?

    func start(onChange: @escaping () -> Void) {
        guard self.onChange == nil else { return }
        self.onChange = onChange
        watchWake()
        watchKeyboards()
    }

    func stop() {
        onChange = nil
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if keyboardIterator != 0 {
            IOObjectRelease(keyboardIterator)
            keyboardIterator = 0
        }
        if let port = notifyPort {
            if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
    }

    private func watchWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
    }

    /// A notification when a keyboard shows up. Matching a service is not reading it, so this
    /// needs no Input Monitoring.
    private func watchKeyboards() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        guard let matching = IOServiceMatching("IOHIDDevice") else {
            IONotificationPortDestroy(port)
            return
        }
        // Keyboards only: usage page 1 (generic desktop), usage 6 (keyboard).
        (matching as NSMutableDictionary)["IOPropertyMatch"] = ["PrimaryUsagePage": 1, "PrimaryUsage": 6] as NSDictionary

        var iterator: io_iterator_t = 0
        let result = IOServiceAddMatchingNotification(
            port, kIOFirstMatchNotification, matching, Self.keyboardCallback,
            Unmanaged.passUnretained(self).toOpaque(), &iterator)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            return
        }
        if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        notifyPort = port
        keyboardIterator = iterator
        // The keyboards already there arrive in the iterator at once; it has to be emptied
        // for the notification to arm, and they are already covered by the write at start.
        drain(iterator)
    }

    private static let keyboardCallback: IOServiceMatchingCallback = { refCon, iterator in
        guard let refCon else { return }
        let watcher = Unmanaged<HIDKeyboardWatcher>.fromOpaque(refCon).takeUnretainedValue()
        MainActor.assumeIsolated {
            // Emptied every time, even when nothing is going to be done: a full iterator
            // stops the next notification.
            if watcher.drain(iterator) > 0 { watcher.schedule() }
        }
    }

    /// Empties the iterator and returns how many services were in it.
    @discardableResult
    private func drain(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
            count += 1
        }
        return count
    }

    private func schedule() {
        guard onChange != nil else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: Self.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                self.onChange?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
