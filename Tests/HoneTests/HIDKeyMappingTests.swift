import XCTest
@testable import Hone

// Nothing here touches the HID system or `UserDefaults.standard`: the store is a list in
// memory and the defaults are a throwaway suite.

private func pair(_ src: UInt64, _ dst: UInt64) -> KeyRemapPair { KeyRemapPair(src: src, dst: dst) }

private let fn: UInt64 = 0xFF_0000_0003
private let capsLock: UInt64 = 0x7_0000_0039
private let escape: UInt64 = 0x7_0000_0029
private let leftControl: UInt64 = 0x7_0000_00E0
private let rightControl: UInt64 = 0x7_0000_00E4
private let leftOption: UInt64 = 0x7_0000_00E2
private let leftCommand: UInt64 = 0x7_0000_00E3
private let rightCommand: UInt64 = 0x7_0000_00E7

private let swap = [
    pair(leftControl, leftCommand), pair(leftCommand, leftControl),
    pair(rightControl, rightCommand), pair(rightCommand, rightControl),
]

/// The system's mapping, in memory.
@MainActor
final class FakeKeyMappingStore: HIDKeyMappingStore {
    var pairs: [KeyRemapPair]
    var refuses = false
    private(set) var writes = 0
    /// Called just before a write goes through.
    var onWrite: (() -> Void)?

    init(_ pairs: [KeyRemapPair] = []) { self.pairs = pairs }

    func read() -> [KeyRemapPair] { pairs }

    func write(_ pairs: [KeyRemapPair]) -> Bool {
        guard !refuses else { return false }
        onWrite?()
        writes += 1
        self.pairs = pairs
        return true
    }
}

/// A defaults suite that is gone when the test ends.
extension XCTestCase {
    func throwawayDefaults() throws -> UserDefaults {
        let name = "hone.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }
}

// MARK: - Composition

@MainActor
final class HIDKeyMappingCompositionTests: XCTestCase {
    func testAnEmptyBaseIsJustTheSwap() {
        XCTAssertEqual(HIDKeyMapping.composed([]), swap)
    }

    func testFnAsControlBecomesFnAsCommand() {
        XCTAssertEqual(HIDKeyMapping.composed([pair(fn, leftControl)]), [pair(fn, leftCommand)] + swap)
    }

    func testADestinationOnTheRightCrossesToTheRight() {
        XCTAssertEqual(HIDKeyMapping.composed([pair(capsLock, rightCommand)]), [pair(capsLock, rightControl)] + swap)
    }

    func testAModifierTheBaseAlreadyMapsGetsNoSecondPair() {
        // ⌘ is ⌥ in the base: the swap has nothing to say about it, and ⌃ is still ⌘.
        let composed = HIDKeyMapping.composed([pair(leftCommand, leftOption)])
        XCTAssertEqual(composed, [pair(leftCommand, leftOption), pair(leftControl, leftCommand),
                                  pair(rightControl, rightCommand), pair(rightCommand, rightControl)])
        XCTAssertEqual(Set(composed.map(\.src)).count, composed.count, "each key is mapped once")
    }

    func testABaseThatAlreadyTradesThemCancelsOut() {
        XCTAssertEqual(HIDKeyMapping.composed([pair(leftControl, leftCommand), pair(leftCommand, leftControl)]).prefix(2),
                       [pair(leftControl, leftControl), pair(leftCommand, leftCommand)])
    }

    func testOtherPairsAreLeftAlone() {
        XCTAssertEqual(HIDKeyMapping.composed([pair(capsLock, escape)]), [pair(capsLock, escape)] + swap)
    }

    /// The mapping sends each key once; the tap then swaps what comes out. Both ways have to
    /// agree for every key and every base.
    func testComposingIsTheBaseFollowedByTheSwap() {
        func lookUp(_ key: UInt64, _ pairs: [KeyRemapPair]) -> UInt64 { pairs.first { $0.src == key }?.dst ?? key }
        let keys = [fn, capsLock, escape, leftControl, rightControl, leftOption, leftCommand, rightCommand]
        for from in keys {
            for to in keys {
                let base = [pair(from, to)]
                for key in keys {
                    XCTAssertEqual(lookUp(key, HIDKeyMapping.composed(base)), lookUp(lookUp(key, base), swap))
                }
                XCTAssertEqual(HIDKeyMapping.base(in: HIDKeyMapping.composed(base), saved: base), base)
            }
        }
    }

    func testGoingBackKeepsWhatSomebodyElseAdded() {
        let saved = [pair(fn, leftControl)]
        let actual = HIDKeyMapping.composed(saved) + [pair(capsLock, escape)]
        XCTAssertEqual(HIDKeyMapping.base(in: actual, saved: saved), saved + [pair(capsLock, escape)])
    }

    func testGoingBackNeverLeavesTheSwapBehind() {
        // Somebody rewrote one of our pairs: that one is theirs, the rest of the swap goes.
        let actual = [pair(leftControl, escape)] + swap.dropFirst()
        XCTAssertEqual(HIDKeyMapping.base(in: actual, saved: []), [pair(leftControl, escape)])
    }
}

// MARK: - The swap in the system

@MainActor
final class HIDKeyMappingTests: XCTestCase {
    private var saved: UserDefaults!
    private var store: FakeKeyMappingStore!
    private var mapping: HIDKeyMapping!

    private func make(_ pairs: [KeyRemapPair] = []) throws {
        saved = try throwawayDefaults()
        store = FakeKeyMappingStore(pairs)
        mapping = HIDKeyMapping(store: store, defaults: saved)
    }

    private var hasSavedBase: Bool { saved.object(forKey: HIDKeyMapping.baseKey) != nil }

    func testOnAndOffPutsBackExactlyWhatWasThere() throws {
        let before = [pair(fn, leftControl), pair(capsLock, escape)]
        try make(before)
        XCTAssertTrue(mapping.setSwapped(true))
        XCTAssertTrue(mapping.isSwapped)
        XCTAssertEqual(store.pairs, HIDKeyMapping.composed(before))
        XCTAssertEqual(mapping.current(), before, "everybody else sees the base")
        XCTAssertTrue(hasSavedBase)

        XCTAssertTrue(mapping.setSwapped(false))
        XCTAssertFalse(mapping.isSwapped)
        XCTAssertEqual(store.pairs, before)
        XCTAssertFalse(hasSavedBase)
    }

    func testSettingWhatItAlreadyIsWritesNothing() throws {
        try make()
        XCTAssertTrue(mapping.setSwapped(false))
        XCTAssertEqual(store.writes, 0)
        mapping.setSwapped(true)
        mapping.setSwapped(true)
        XCTAssertEqual(store.writes, 1)
    }

    func testABaseWrittenDuringTheSwapGoesInWithItAndStaysAfter() throws {
        try make([pair(capsLock, escape)])
        mapping.setSwapped(true)
        let new = [pair(capsLock, escape), pair(fn, leftControl)]
        XCTAssertTrue(mapping.write(new))
        XCTAssertEqual(store.pairs, HIDKeyMapping.composed(new))
        XCTAssertEqual(mapping.current(), new)
        mapping.setSwapped(false)
        XCTAssertEqual(store.pairs, new)
    }

    func testARefusedSwapChangesNothing() throws {
        try make([pair(capsLock, escape)])
        store.refuses = true
        XCTAssertFalse(mapping.setSwapped(true))
        XCTAssertFalse(mapping.isSwapped)
        XCTAssertFalse(hasSavedBase)
    }

    func testARefusedWayBackStaysSwappedToTryAgain() throws {
        try make()
        mapping.setSwapped(true)
        store.refuses = true
        XCTAssertFalse(mapping.setSwapped(false))
        XCTAssertTrue(mapping.isSwapped)
        XCTAssertTrue(hasSavedBase)
        store.refuses = false
        XCTAssertTrue(mapping.setSwapped(false))
        XCTAssertEqual(store.pairs, [])
    }

    func testARefusedBaseKeepsTheOldOne() throws {
        try make([pair(capsLock, escape)])
        mapping.setSwapped(true)
        store.refuses = true
        XCTAssertFalse(mapping.write([pair(fn, leftControl)]))
        store.refuses = false
        mapping.setSwapped(false)
        XCTAssertEqual(store.pairs, [pair(capsLock, escape)])
    }

    func testAForgottenMappingIsWrittenAgain() throws {
        let before = [pair(fn, leftControl)]
        try make(before)
        mapping.setSwapped(true)
        store.pairs = []
        XCTAssertEqual(mapping.current(), before)
        mapping.rewrite()
        XCTAssertEqual(store.pairs, HIDKeyMapping.composed(before))
    }

    func testRewritingDoesNothingWithoutTheSwap() throws {
        try make([pair(capsLock, escape)])
        mapping.rewrite()
        XCTAssertEqual(store.writes, 0)
    }

    // MARK: After a crash

    func testTheNextLaunchTakesTheSwapOut() throws {
        let before = [pair(fn, leftControl)]
        try make(before)
        mapping.setSwapped(true) // and Hone dies here

        let next = HIDKeyMapping(store: store, defaults: saved)
        next.recover()
        XCTAssertEqual(store.pairs, before)
        XCTAssertFalse(next.isSwapped)
        XCTAssertFalse(hasSavedBase)
    }

    func testAfterARestartThereIsNothingToTakeOut() throws {
        try make([pair(fn, leftControl)])
        mapping.setSwapped(true)
        store.pairs = [pair(capsLock, escape)] // the Mac restarted and somebody set their own
        let writes = store.writes
        HIDKeyMapping(store: store, defaults: saved).recover()
        XCTAssertEqual(store.pairs, [pair(capsLock, escape)])
        XCTAssertEqual(store.writes, writes)
        XCTAssertFalse(hasSavedBase)
    }

    func testARefusedRecoveryIsTriedAgainNextTime() throws {
        try make()
        mapping.setSwapped(true)
        store.refuses = true
        HIDKeyMapping(store: store, defaults: saved).recover()
        XCTAssertTrue(hasSavedBase)
        store.refuses = false
        HIDKeyMapping(store: store, defaults: saved).recover()
        XCTAssertEqual(store.pairs, [])
    }

    func testALaunchWithNothingSavedTouchesNothing() throws {
        try make(swap) // the user's own swap, not ours
        mapping.recover()
        XCTAssertEqual(store.pairs, swap)
        XCTAssertEqual(store.writes, 0)
    }

    // MARK: With Key Remap

    func testKeyRemapWorksTheSameUnderTheSwap() throws {
        try make([pair(capsLock, escape)])
        let engine = KeyRemapEngine(defaults: saved, mapping: mapping)
        engine.start(map: ["fn": "control"])
        XCTAssertEqual(store.pairs, [pair(capsLock, escape), pair(fn, leftControl)])

        mapping.setSwapped(true)
        engine.update(map: ["fn": "option"])
        XCTAssertEqual(store.pairs, HIDKeyMapping.composed([pair(capsLock, escape), pair(fn, leftOption)]))

        engine.stop()
        XCTAssertEqual(store.pairs, HIDKeyMapping.composed([pair(capsLock, escape)]))
        mapping.setSwapped(false)
        XCTAssertEqual(store.pairs, [pair(capsLock, escape)])
    }

    func testACrashWithBothOnIsCleanedInOrder() throws {
        try make([pair(capsLock, escape)])
        let engine = KeyRemapEngine(defaults: saved, mapping: mapping)
        addTeardownBlock { @MainActor in engine.stop() } // lets go of its keyboard watcher
        engine.start(map: ["fn": "control"])
        mapping.setSwapped(true) // and Hone dies here

        let next = HIDKeyMapping(store: store, defaults: saved)
        next.recover()
        KeyRemapEngine(defaults: saved, mapping: next).clearLeftovers()
        XCTAssertEqual(store.pairs, [pair(capsLock, escape)])
    }
}
