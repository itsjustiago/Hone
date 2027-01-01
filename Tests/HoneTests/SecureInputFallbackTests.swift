import XCTest
import CoreGraphics
import SwiftUI
@testable import Hone

// Nothing here registers a real hotkey, touches the HID mapping, the Dock's ⌘Tab or
// `UserDefaults.standard`, posts a key or looks at the real keyboard: everything the
// fallback reads or sends is a fake.

private typealias HotKeys = SecureInputHotKeys
private typealias Combo = SecureInputHotKeys.Combo
private typealias Rules = WindowShortcutRules

private let safari = "com.apple.Safari"
private let finder = Rules.finderBundleID
private let machine = "com.utmapp.UTM"

// MARK: - Which hotkeys

final class SecureInputHotKeysTests: XCTestCase {
    private func wanted(_ change: (inout HotKeys.State) -> Void) -> [Combo: HotKeys.Action] {
        var state = HotKeys.State(isBlocked: true, frontmostBundleID: safari)
        change(&state)
        let keys = HotKeys.wanted(state)
        let byCombo = Dictionary(keys.map { ($0.combo, $0.action) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(byCombo.count, keys.count, "one owner per combination")
        return byCombo
    }

    private let everything = HotKeys.Shortcuts(finderCutPaste: true, f2Rename: true, holdToQuit: true,
                                               snapWindows: true, isCutting: true)

    func testNothingOutsideABlock() {
        XCTAssertTrue(wanted {
            $0.isBlocked = false
            $0.isSwapped = true
            $0.altTab = .init(modifier: .maskCommand, isOpen: true)
            $0.shortcuts = everything
        }.isEmpty)
    }

    func testNothingWithEveryToolOff() {
        XCTAssertTrue(wanted { $0.isSwapped = true }.isEmpty)
    }

    // MARK: Alt-Tab

    func testAClosedSwitcherIsTabAndShiftTab() {
        for modifier: CGEventFlags in [.maskAlternate, .maskControl, .maskCommand] {
            XCTAssertEqual(wanted { $0.altTab = .init(modifier: modifier) },
                           [Combo(Rules.keyTab, modifier): .switcher,
                            Combo(Rules.keyTab, [modifier, .maskShift]): .switcher])
        }
    }

    func testAnOpenSwitcherAlsoHasItsNavigationKeys() {
        let keys = wanted { $0.altTab = .init(modifier: .maskAlternate, isOpen: true) }
        XCTAssertEqual(keys.values.filter { $0 == .switcher }.count, 16,
                       "Tab, Esc, Return, Enter and four arrows, with and without ⇧")
        XCTAssertEqual(keys.count, 20, "and Q, W, H, M kept from the app behind")
        for code in [AltTabKeys.tab] + AltTabKeys.navigation {
            XCTAssertEqual(keys[Combo(code, .maskAlternate)], .switcher)
            XCTAssertEqual(keys[Combo(code, [.maskAlternate, .maskShift])], .switcher)
        }
    }

    func testTheSwapCrossesTheSwitchersModifier() {
        let option = wanted { $0.isSwapped = true; $0.altTab = .init(modifier: .maskAlternate) }
        XCTAssertEqual(option, [Combo(Rules.keyTab, .maskAlternate): .switcher,
                                Combo(Rules.keyTab, [.maskAlternate, .maskShift]): .switcher],
                       "⌥ isn't part of the swap, and Tab is left alone")

        let control = wanted { $0.isSwapped = true; $0.altTab = .init(modifier: .maskControl) }
        XCTAssertEqual(control, [Combo(Rules.keyTab, .maskCommand): .switcher,
                                 Combo(Rules.keyTab, [.maskCommand, .maskShift]): .switcher])
    }

    /// The set-up it was built for: Key Swap on, Alt-Tab on ⌘.
    func testWithTheSwapAndTheSwitcherOnCommandBothTabsAreTaken() {
        let keys = wanted { $0.isSwapped = true; $0.altTab = .init(modifier: .maskCommand) }
        XCTAssertEqual(keys, [
            Combo(Rules.keyTab, .maskControl): .switcher,
            Combo(Rules.keyTab, [.maskControl, .maskShift]): .switcher,
            Combo(Rules.keyTab, .maskCommand): .controlTab,
            Combo(Rules.keyTab, [.maskCommand, .maskShift]): .controlTab,
        ])
    }

    func testWithoutTheDocksSwitchCommandTabIsNeverAskedFor() {
        XCTAssertTrue(wanted { $0.canTakeCommandTab = false; $0.altTab = .init(modifier: .maskCommand) }.isEmpty)

        let swapped = wanted {
            $0.canTakeCommandTab = false
            $0.isSwapped = true
            $0.altTab = .init(modifier: .maskCommand)
        }
        XCTAssertEqual(Set(swapped.values), [.switcher])
        XCTAssertEqual(swapped.count, 2)
    }

    func testAnOpenSwitcherOnCommandKeepsQFromTheAppBehind() {
        let open = wanted { $0.altTab = .init(modifier: .maskCommand, isOpen: true); $0.shortcuts = everything }
        XCTAssertEqual(open[Combo(Rules.keyQ, .maskCommand)], .swallow)
        let closed = wanted { $0.altTab = .init(modifier: .maskCommand); $0.shortcuts = everything }
        XCTAssertEqual(closed[Combo(Rules.keyQ, .maskCommand)], .shortcut)
    }

    func testAnOpenSwitcherKeepsQWHMFromTheAppBehindOnAnyModifier() {
        for modifier: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate] {
            let open = wanted { $0.altTab = .init(modifier: modifier, isOpen: true); $0.shortcuts = everything }
            for code in [Rules.keyQ, 0x0D, 0x04, 0x2E] as [Int64] {
                XCTAssertEqual(open[Combo(code, modifier)], .swallow, "key \(code) with \(modifier)")
            }
            // Its own keys stay its own.
            for code in [Rules.keyTab] + AltTabKeys.navigation {
                XCTAssertEqual(open[Combo(code, modifier)], .switcher)
                XCTAssertEqual(open[Combo(code, [modifier, .maskShift])], .switcher)
            }
            let closed = wanted { $0.altTab = .init(modifier: modifier); $0.shortcuts = everything }
            for code in [0x0D, 0x04, 0x2E] as [Int64] { XCTAssertNil(closed[Combo(code, modifier)]) }
        }
    }

    func testAnOpenSwitcherWinsHoldToQuitOnTheSameCombination() {
        let open = wanted { $0.altTab = .init(modifier: .maskCommand, isOpen: true); $0.shortcuts = everything }
        XCTAssertEqual(open[Combo(Rules.keyQ, .maskCommand)], .swallow)
    }

    func testControlAndArrowsAreTheSystemsOwnHotkeys() {
        typealias Key = SystemSwitcherKeys.Key
        let expected: [(Int64, Bool, Key)] = [
            (Rules.keyLeftArrow, false, .spaceLeft), (Rules.keyLeftArrow, true, .spaceLeftShifted),
            (Rules.keyRightArrow, false, .spaceRight), (Rules.keyRightArrow, true, .spaceRightShifted),
            (Rules.keyUpArrow, false, .missionControl), (Rules.keyUpArrow, true, .missionControlShifted),
            (Rules.keyDownArrow, false, .applicationWindows), (Rules.keyDownArrow, true, .applicationWindowsShifted),
        ]
        for (code, shifted, key) in expected {
            let flags: CGEventFlags = shifted ? [.maskControl, .maskShift] : .maskControl
            XCTAssertEqual(Combo(code, flags).systemSwitcherKey, key)
            XCTAssertFalse(key.isTab)
        }
        XCTAssertNil(Combo(Rules.keyLeftArrow, .maskAlternate).systemSwitcherKey)
        XCTAssertNil(Combo(Rules.keyLeftArrow, .maskCommand).systemSwitcherKey)
        XCTAssertEqual(Combo(Rules.keyTab, .maskCommand).systemSwitcherKey, .commandTab)
        XCTAssertTrue(Key.commandTab.isTab)
    }

    func testTheArrowsDoNotNeedTheDocksSwitch() {
        let open = wanted {
            $0.canTakeCommandTab = false
            $0.altTab = .init(modifier: .maskControl, isOpen: true)
        }
        XCTAssertEqual(open[Combo(AltTabKeys.left, .maskControl)], .switcher)
        XCTAssertEqual(open[Combo(Rules.keyTab, .maskControl)], .switcher)
    }

    func testAnOpenSwitcherOnOptionWinsTheArrows() {
        let open = wanted { $0.altTab = .init(modifier: .maskAlternate, isOpen: true); $0.shortcuts = everything }
        let closed = wanted { $0.altTab = .init(modifier: .maskAlternate); $0.shortcuts = everything }
        for code in Rules.arrowKeys {
            XCTAssertEqual(open[Combo(code, .maskAlternate)], .switcher)
            XCTAssertEqual(closed[Combo(code, .maskAlternate)], .shortcut)
        }
    }

    // MARK: Windows Shortcuts

    func testEachSwitchBringsOnlyItsKeys() {
        func keys(in bundleID: String?, _ shortcuts: HotKeys.Shortcuts) -> Set<Combo> {
            Set(wanted { $0.frontmostBundleID = bundleID; $0.shortcuts = shortcuts }.keys)
        }
        let quit = Combo(Rules.keyQ, .maskCommand), cut = Combo(Rules.keyX, .maskCommand)
        let paste = Combo(Rules.keyV, .maskCommand), rename = Combo(Rules.keyF2)
        let arrows = Set(Rules.arrowKeys.map { Combo($0, .maskAlternate) })

        XCTAssertEqual(keys(in: safari, .init()), [])
        XCTAssertEqual(keys(in: finder, .init()), [])
        XCTAssertEqual(keys(in: safari, .init(holdToQuit: true)), [quit])
        XCTAssertEqual(keys(in: finder, .init(holdToQuit: true)), [], "the Finder has no Quit")
        XCTAssertEqual(keys(in: finder, .init(finderCutPaste: true)), [cut])
        XCTAssertEqual(keys(in: finder, .init(finderCutPaste: true, isCutting: true)), [cut, paste])
        XCTAssertEqual(keys(in: safari, .init(finderCutPaste: true, f2Rename: true, isCutting: true)), [])
        XCTAssertEqual(keys(in: finder, .init(f2Rename: true)), [rename])
        XCTAssertEqual(keys(in: safari, .init(snapWindows: true)), arrows)
        XCTAssertEqual(keys(in: finder, .init(snapWindows: true)), arrows)
        XCTAssertEqual(keys(in: nil, everything), arrows.union([quit]), "an unknown app counts as any other")
    }

    func testExceptionsAndVirtualMachinesKeepTheirKeys() {
        var shortcuts = everything
        shortcuts.quitExceptions = [safari]
        XCTAssertNil(wanted { $0.shortcuts = shortcuts }[Combo(Rules.keyQ, .maskCommand)])

        shortcuts = everything
        shortcuts.snapExceptions = [safari]
        XCTAssertEqual(Set(wanted { $0.shortcuts = shortcuts }.keys), [Combo(Rules.keyQ, .maskCommand)])

        let inMachine = wanted { $0.frontmostBundleID = machine; $0.shortcuts = everything }
        XCTAssertEqual(Set(inMachine.keys), [Combo(Rules.keyQ, .maskCommand)], "the same as the tap: no snapping there")
    }

    func testTheSwapDoesNotMoveTheShortcuts() {
        // They are in event terms, and the event already comes swapped.
        let plain = wanted { $0.frontmostBundleID = finder; $0.shortcuts = everything }
        let swapped = wanted { $0.isSwapped = true; $0.frontmostBundleID = finder; $0.shortcuts = everything }
        XCTAssertEqual(plain, swapped)
    }

    // MARK: Combinations

    func testModifiersSurviveTheWayToCarbonAndBack() {
        for flags: CGEventFlags in [[], .maskCommand, [.maskCommand, .maskShift], [.maskControl, .maskAlternate]] {
            XCTAssertEqual(Combo(1, flags).flags, flags)
        }
    }

    func testAKeyHandedOnLooksLikeTheRealOne() {
        XCTAssertEqual(Combo(Rules.keyX, .maskCommand).typedFlags, .maskCommand)
        XCTAssertEqual(Combo(Rules.keyF2).typedFlags, .maskSecondaryFn)
        XCTAssertEqual(Combo(Rules.keyLeftArrow, .maskAlternate).typedFlags,
                       [.maskAlternate, .maskSecondaryFn, .maskNumericPad])
    }
}

// MARK: - Fakes

/// The Dock's two hotkeys.
private final class FakeDock {
    var on: Set<Int32> = [1, 2]
    var refuses: Set<Int32> = []
    /// What the system says each key is on; none means it won't say.
    var bindings: [Int32: SystemSwitcherKeys.Binding] = [:]
    /// Called with the key just before it is turned off.
    var beforeOff: ((Int32) -> Void)?
    var system: SystemSwitcherKeys.System {
        var system = SystemSwitcherKeys.System(isEnabled: { self.on.contains($0) }, setEnabled: { key, isOn in
            guard !self.refuses.contains(key) else { return }
            if isOn { self.on.insert(key) } else { self.beforeOff?(key); self.on.remove(key) }
        })
        system.binding = { self.bindings[$0] }
        return system
    }

    static let arrows: Set<Int32> = [32, 33, 34, 35, 79, 80, 81, 82]
    static let all: Set<Int32> = [1, 2, 32, 33, 34, 35, 79, 80, 81, 82]

    /// Every key on, the arrow ones where macOS puts them out of the box (⌃ + arrows; the
    /// system also sets fn on the ← and → ones).
    func everythingOnItsStockKey() {
        on = Self.all
        let fn: UInt64 = 0x80_0000, control: UInt64 = 0x4_0000, shift: UInt64 = 0x2_0000
        bindings = [
            79: .init(code: 123, modifiers: fn | control), 80: .init(code: 123, modifiers: fn | control | shift),
            81: .init(code: 124, modifiers: fn | control), 82: .init(code: 124, modifiers: fn | control | shift),
            32: .init(code: 126, modifiers: control), 34: .init(code: 126, modifiers: control | shift),
            33: .init(code: 125, modifiers: control), 35: .init(code: 125, modifiers: control | shift),
        ]
    }
}

@MainActor
private final class FakeHotKeys: HotKeyBackend {
    var onEvent: ((UInt32, Bool) -> Void)?
    var taken: Set<Combo> = []
    private(set) var ids: [Combo: UInt32] = [:]

    func register(_ combo: Combo, id: UInt32) -> Bool {
        guard !taken.contains(combo), ids[combo] == nil else { return false }
        ids[combo] = id
        return true
    }

    func unregister(id: UInt32) { ids = ids.filter { $0.value != id } }

    func press(_ combo: Combo) { if let id = ids[combo] { onEvent?(id, true) } }
    func release(_ combo: Combo) { if let id = ids[combo] { onEvent?(id, false) } }
    func tap(_ combo: Combo) { press(combo); release(combo) }
}

@MainActor
private final class FakeKeySwap: SecureInputKeySwapClient {
    var excluded: Set<String> = []
    var onChange: (() -> Void)?
    func isExcluded(bundleID: String?) -> Bool { bundleID.map(excluded.contains) ?? false }
    func hidSwapChanged() { onChange?() }
}

@MainActor
private final class FakeShortcuts: SecureInputShortcutsClient {
    var hotKeyState = HotKeys.Shortcuts()
    var isOurs = true
    var pressed: [Int64] = []
    var released: [Int64] = []
    func hotKeyPressed(code: Int64, flags: CGEventFlags, via outlet: KeyOutlet) -> Bool {
        pressed.append(code)
        return isOurs
    }
    func hotKeyReleased(code: Int64) { released.append(code) }
}

// MARK: - The Dock's ⌘Tab

@MainActor
final class SystemSwitcherKeysTests: XCTestCase {
    private let dock = FakeDock()

    func testOffAndBackOn() throws {
        let defaults = try throwawayDefaults()
        let keys = SystemSwitcherKeys(system: dock.system, defaults: defaults)
        XCTAssertTrue(keys.turnOff(.commandTab))
        XCTAssertEqual(dock.on, [2])
        XCTAssertTrue(keys.needsRestoring)
        keys.restoreAll()
        XCTAssertEqual(dock.on, [1, 2])
        XCTAssertFalse(keys.needsRestoring)
        XCTAssertNil(defaults.object(forKey: SystemSwitcherKeys.offKey))
    }

    func testOneThatWasAlreadyOffIsNotOursToTurnOn() throws {
        dock.on = [2]
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertTrue(keys.turnOff(.commandTab), "off is off, so the hotkey works")
        XCTAssertTrue(keys.turnOff(.shiftCommandTab))
        keys.restoreAll()
        XCTAssertEqual(dock.on, [2])
    }

    func testTheNextLaunchAfterACrashTurnsThemOn() throws {
        let defaults = try throwawayDefaults()
        let keys = SystemSwitcherKeys(system: dock.system, defaults: defaults)
        _ = keys.turnOff(.commandTab)
        _ = keys.turnOff(.shiftCommandTab)
        XCTAssertEqual(dock.on, []) // and Hone dies here

        SystemSwitcherKeys(system: dock.system, defaults: defaults).restoreAll()
        XCTAssertEqual(dock.on, [1, 2])
    }

    func testOneThatWouldNotComeBackIsTriedAgain() throws {
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        _ = keys.turnOff(.commandTab)
        dock.refuses = [1]
        keys.restoreAll()
        XCTAssertTrue(keys.needsRestoring)
        dock.refuses = []
        keys.restoreAll()
        XCTAssertEqual(dock.on, [1, 2])
        XCTAssertFalse(keys.needsRestoring)
    }

    func testOneThatWouldNotGoOffIsReported() throws {
        dock.refuses = [1]
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertFalse(keys.turnOff(.commandTab))
        XCTAssertFalse(keys.needsRestoring)
    }

    func testWithoutTheFunctionsThereIsNothingToTake() throws {
        let keys = SystemSwitcherKeys(system: nil, defaults: try throwawayDefaults())
        XCTAssertFalse(keys.isAvailable)
        XCTAssertFalse(keys.turnOff(.commandTab))
        keys.restoreAll()
    }

    // MARK: The arrows

    func testTheArrowsGoOffAndBackOnLikeTheTabs() throws {
        dock.everythingOnItsStockKey()
        let defaults = try throwawayDefaults()
        let keys = SystemSwitcherKeys(system: dock.system, defaults: defaults)
        for key in SystemSwitcherKeys.Key.allCases where !key.isTab { XCTAssertTrue(keys.turnOff(key)) }
        XCTAssertEqual(dock.on, [1, 2], "only the arrows went")
        XCTAssertTrue(keys.needsRestoring)
        keys.restoreAll()
        XCTAssertEqual(dock.on, FakeDock.all)
        XCTAssertFalse(keys.needsRestoring)
        XCTAssertNil(defaults.object(forKey: SystemSwitcherKeys.offKey))
    }

    func testAKeyIsWrittenDownBeforeItIsTurnedOff() throws {
        dock.everythingOnItsStockKey()
        let defaults = try throwawayDefaults()
        let keys = SystemSwitcherKeys(system: dock.system, defaults: defaults)
        var written: [[Int]] = []
        dock.beforeOff = { _ in written.append(defaults.array(forKey: SystemSwitcherKeys.offKey) as? [Int] ?? []) }
        _ = keys.turnOff(.spaceLeft)
        XCTAssertEqual(written, [[79]])
    }

    func testTheNextLaunchAfterACrashTurnsTheArrowsOnToo() throws {
        dock.everythingOnItsStockKey()
        let defaults = try throwawayDefaults()
        let keys = SystemSwitcherKeys(system: dock.system, defaults: defaults)
        _ = keys.turnOff(.spaceLeft)
        _ = keys.turnOff(.missionControl)
        _ = keys.turnOff(.commandTab)
        XCTAssertEqual(dock.on, [2, 33, 34, 35, 80, 81, 82]) // and Hone dies here

        SystemSwitcherKeys(system: dock.system, defaults: defaults).restoreAll()
        XCTAssertEqual(dock.on, FakeDock.all)
    }

    func testAnArrowThatWasAlreadyOffIsLeftOff() throws {
        dock.everythingOnItsStockKey()
        dock.on.remove(79)
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertTrue(keys.turnOff(.spaceLeft))
        XCTAssertFalse(keys.needsRestoring)
        keys.restoreAll()
        XCTAssertFalse(dock.on.contains(79))
    }

    /// Mission Control is on F9 here, not on ⌃↑: ours is not in its way and it stays as it is.
    func testAnArrowKeyTheUserMovedElsewhereIsNotTouched() throws {
        dock.everythingOnItsStockKey()
        dock.bindings[32] = .init(code: 101, modifiers: 0x80_0000) // F9
        dock.bindings[81] = .init(code: 124, modifiers: 0x84_0000 | 0x10_0000) // ⌘⌃→
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertTrue(keys.turnOff(.missionControl))
        XCTAssertTrue(keys.turnOff(.spaceRight))
        XCTAssertTrue(dock.on.contains(32))
        XCTAssertTrue(dock.on.contains(81))
        XCTAssertFalse(keys.needsRestoring)
    }

    func testTheShiftedKeyIsTheOneWithShift() throws {
        dock.everythingOnItsStockKey()
        dock.bindings[80] = .init(code: 123, modifiers: 0x84_0000) // ⇧ dropped: not the stock one
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertTrue(keys.turnOff(.spaceLeftShifted))
        XCTAssertTrue(dock.on.contains(80))
        XCTAssertTrue(keys.turnOff(.spaceLeft))
        XCTAssertFalse(dock.on.contains(79))
    }

    func testAnArrowTheSystemWontDescribeIsTakenForTheStockOne() throws {
        dock.everythingOnItsStockKey()
        dock.bindings = [:]
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertTrue(keys.turnOff(.spaceLeft))
        XCTAssertFalse(dock.on.contains(79))
    }

    func testAnArrowThatWontGoOffIsReportedAndForgotten() throws {
        dock.everythingOnItsStockKey()
        dock.refuses = [79]
        let keys = SystemSwitcherKeys(system: dock.system, defaults: try throwawayDefaults())
        XCTAssertFalse(keys.turnOff(.spaceLeft))
        XCTAssertFalse(keys.needsRestoring)
    }
}

// MARK: - The whole thing

@MainActor
final class SecureInputFallbackTests: XCTestCase {
    private let dock = FakeDock()
    private let hotKeys = FakeHotKeys()
    private let store = FakeKeyMappingStore()
    private let keySwap = FakeKeySwap()
    private let shortcuts = FakeShortcuts()
    private var defaults: UserDefaults!
    private var mapping: HIDKeyMapping!
    private var fallback: SecureInputFallback!

    private var isSecure = false
    private var session: [String: Any]? = ["kCGSSessionOnConsoleKey": true]
    private var keysDown: Set<CGKeyCode> = []
    private var now: TimeInterval = 100
    private var waits = 0
    private var onWait: (() -> Void)?
    /// What reached an app, and which.
    private var sent: [(pid: pid_t, key: Int64, flags: CGEventFlags)] = []
    /// Keys and modifier changes that reached an app, in the order they did.
    private var events: [Sent] = []
    private enum Sent: Equatable {
        case key(pid: pid_t, code: Int64, flags: CGEventFlags)
        case modifier(pid: pid_t, code: Int64, flags: CGEventFlags)
    }
    /// What the fallback told the watchdog, each time.
    private var watchdog: [Bool] = []
    private var keptAlive: AltTabHotKeyTap?

    private let leftCommand: CGKeyCode = 0x37
    private let leftOption: CGKeyCode = 0x3A
    private var swap: [KeyRemapPair] { HIDKeyMapping.composed([]) }

    override func setUp() async throws {
        defaults = try throwawayDefaults()
        mapping = HIDKeyMapping(store: store, defaults: defaults)
        fallback = SecureInputFallback(
            mapping: mapping, switcherKeys: SystemSwitcherKeys(system: dock.system, defaults: defaults),
            backend: hotKeys,
            environment: .init(
                isSecureInputOn: { self.isSecure }, session: { self.session },
                isKeyDown: { self.keysDown.contains($0) },
                frontmost: { .init(bundleID: safari, pid: 42) },
                outlet: { pid in
                    KeyOutlet(press: { key, flags in
                        self.sent.append((pid, key, flags))
                        self.events.append(.key(pid: pid, code: key, flags: flags))
                    }, modifier: { key, flags in
                        self.events.append(.modifier(pid: pid, code: key, flags: flags))
                    })
                },
                now: { self.now }, wait: { self.waits += 1; self.onWait?() },
                keepWatchdog: { self.watchdog.append($0) }))
    }

    override func tearDown() async throws {
        onWait = nil
        keptAlive = nil
        fallback.shutDown()
        fallback = nil
    }

    private func block(_ on: Bool) {
        isSecure = on
        fallback.evaluate()
    }

    /// Alt-Tab as the app has it, without its tap: the switcher opens, and nothing is drawn.
    private func altTab(_ modifier: CGEventFlags, log: @escaping (String) -> Void = { _ in }) -> AltTabHotKeyTap {
        let tap = AltTabHotKeyTap(fallback: fallback, relay: MainRelay { $0() })
        tap.modifierFlag = modifier
        tap.onActivate = { backward in log(backward ? "open back" : "open"); return true }
        tap.onStep = { log($0 ? "back" : "next") }
        tap.onCommit = { log("commit") }
        tap.onCancel = { log("cancel") }
        fallback.attach(altTab: tap)
        return tap
    }

    private func flagsChanged(_ flags: CGEventFlags, to tap: AltTabHotKeyTap) throws {
        let event = try XCTUnwrap(CGEvent(source: nil)) // made, never posted
        event.flags = flags
        _ = tap.filter.handle(type: .flagsChanged, event: event)
    }

    // MARK: Going in and out

    func testABlockSwapsTheMappingAndItsEndPutsItBack() {
        fallback.attach(keySwap: keySwap)
        var told: [Bool] = []
        keySwap.onChange = { told.append(self.fallback.isSwappedInHID) }

        fallback.evaluate()
        XCTAssertEqual(store.writes, 0, "nothing happens outside a block")

        block(true)
        XCTAssertTrue(fallback.isActive)
        XCTAssertTrue(fallback.isSwappedInHID)
        XCTAssertEqual(store.pairs, swap)

        block(false)
        XCTAssertFalse(fallback.isActive)
        XCTAssertFalse(fallback.isSwappedInHID)
        XCTAssertEqual(store.pairs, [])
        XCTAssertEqual(told, [true, false])
    }

    func testAModifierThatIsDownHoldsEverythingBackOnTheWayIn() {
        let tap = altTab(.maskAlternate)
        fallback.attach(keySwap: keySwap)
        keysDown = [leftCommand]
        block(true)
        XCTAssertFalse(fallback.isActive)
        XCTAssertEqual(store.writes, 0)
        XCTAssertTrue(hotKeys.ids.isEmpty, "the hotkeys only change with the mapping")

        keysDown = []
        fallback.evaluate()
        XCTAssertTrue(fallback.isActive)
        XCTAssertEqual(store.pairs, swap)
        XCTAssertFalse(hotKeys.ids.isEmpty)
        withExtendedLifetime(tap) {}
    }

    func testAModifierThatIsDownHoldsEverythingBackOnTheWayOut() {
        let tap = altTab(.maskCommand)
        fallback.attach(keySwap: keySwap)
        block(true)
        let before = hotKeys.ids
        XCTAssertEqual(dock.on, [])

        for key: CGKeyCode in [0x37, 0x36, 0x3B, 0x3E, 0x3A, 0x3D, 0x38, 0x3C, 0x3F] {
            keysDown = [key]
            block(false)
            XCTAssertTrue(fallback.isActive)
            XCTAssertEqual(store.pairs, swap)
            XCTAssertEqual(hotKeys.ids, before)
        }

        keysDown = []
        fallback.evaluate()
        XCTAssertFalse(fallback.isActive)
        XCTAssertEqual(store.pairs, [])
        XCTAssertTrue(hotKeys.ids.isEmpty)
        XCTAssertEqual(dock.on, [1, 2])
        withExtendedLifetime(tap) {}
    }

    func testWithoutTheSwapAModifierHoldsNothingBack() {
        let tap = altTab(.maskAlternate)
        keysDown = [leftOption]
        block(true)
        XCTAssertTrue(fallback.isActive)
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(Set(hotKeys.ids.keys), [Combo(Rules.keyTab, .maskAlternate), Combo(Rules.keyTab, [.maskAlternate, .maskShift])])
        block(false)
        XCTAssertTrue(hotKeys.ids.isEmpty)
        withExtendedLifetime(tap) {}
    }

    func testALockedScreenOrAnotherSessionIsNotABlock() {
        fallback.attach(keySwap: keySwap)
        for away: [String: Any]? in [nil, ["CGSSessionScreenIsLocked": true, "kCGSSessionOnConsoleKey": true],
                                     ["kCGSSessionOnConsoleKey": false]] {
            session = away
            block(true)
            XCTAssertFalse(fallback.isActive)
            XCTAssertEqual(store.writes, 0)
        }
        session = ["kCGSSessionOnConsoleKey": true]
        fallback.evaluate()
        XCTAssertTrue(fallback.isActive)

        session = ["CGSSessionScreenIsLocked": true]
        fallback.evaluate()
        XCTAssertFalse(fallback.isActive, "locking the screen mid-block puts everything back")
        XCTAssertEqual(store.pairs, [])
    }

    func testAnExcludedAppInFrontKeepsItsKeys() {
        let tap = altTab(.maskCommand)
        keySwap.excluded = [machine]
        fallback.attach(keySwap: keySwap)
        block(true)
        XCTAssertNotNil(hotKeys.ids[Combo(Rules.keyTab, .maskControl)])

        // Held down while switching: nothing changes until it is up.
        keysDown = [leftCommand]
        fallback.frontmostChanged(to: .init(bundleID: machine, pid: 7))
        XCTAssertTrue(fallback.isSwappedInHID)
        XCTAssertNotNil(hotKeys.ids[Combo(Rules.keyTab, .maskControl)])

        keysDown = []
        fallback.evaluate()
        XCTAssertTrue(fallback.isActive)
        XCTAssertFalse(fallback.isSwappedInHID)
        XCTAssertEqual(store.pairs, [])
        XCTAssertEqual(Set(hotKeys.ids.keys), [Combo(Rules.keyTab, .maskCommand), Combo(Rules.keyTab, [.maskCommand, .maskShift])])

        fallback.frontmostChanged(to: .init(bundleID: safari, pid: 42))
        XCTAssertTrue(fallback.isSwappedInHID)
        withExtendedLifetime(tap) {}
    }

    func testTurningKeySwapOffPutsTheMappingBackButNotTheHotkeys() {
        let tap = altTab(.maskAlternate)
        fallback.attach(keySwap: keySwap)
        block(true)
        fallback.detach(keySwap: keySwap)
        fallback.evaluate()
        XCTAssertEqual(store.pairs, [])
        XCTAssertTrue(fallback.isActive)
        XCTAssertFalse(hotKeys.ids.isEmpty)

        fallback.detach(altTab: tap)
        fallback.evaluate()
        XCTAssertFalse(fallback.isActive)
        XCTAssertTrue(hotKeys.ids.isEmpty)
    }

    func testARefusedSwapIsNotTriedAgainUntilTheNextBlock() {
        fallback.attach(keySwap: keySwap)
        store.refuses = true
        block(true)
        XCTAssertTrue(fallback.isActive)
        XCTAssertFalse(fallback.isSwappedInHID)
        store.refuses = false
        fallback.evaluate()
        XCTAssertFalse(fallback.isSwappedInHID)
        block(false)
        block(true)
        XCTAssertTrue(fallback.isSwappedInHID)
    }

    func testARefusedWayBackIsTriedAgain() {
        fallback.attach(keySwap: keySwap)
        block(true)
        store.refuses = true
        block(false)
        XCTAssertTrue(fallback.isSwappedInHID, "the tap must keep letting swapped keys through")
        store.refuses = false
        fallback.evaluate()
        XCTAssertFalse(fallback.isSwappedInHID)
        XCTAssertEqual(store.pairs, [])
    }

    func testANewKeyboardGetsTheMappingOnceTheModifiersAreUp() {
        fallback.attach(keySwap: keySwap)
        block(true)
        store.pairs = []
        keysDown = [leftCommand]
        fallback.mappingMayBeLost()
        XCTAssertEqual(store.pairs, [])
        keysDown = []
        fallback.evaluate()
        XCTAssertEqual(store.pairs, swap)
    }

    // MARK: Quitting and crashing

    func testQuittingPutsEverythingBack() {
        let tap = altTab(.maskCommand)
        fallback.attach(keySwap: keySwap)
        block(true)
        fallback.shutDown()
        XCTAssertEqual(store.pairs, [])
        XCTAssertEqual(dock.on, [1, 2])
        XCTAssertTrue(hotKeys.ids.isEmpty)
        XCTAssertEqual(waits, 0)

        fallback.evaluate()
        XCTAssertEqual(store.pairs, [], "nothing starts again after that")
        withExtendedLifetime(tap) {}
    }

    func testQuittingWaitsForTheModifierToComeUp() {
        fallback.attach(keySwap: keySwap)
        block(true)
        keysDown = [leftCommand]
        onWait = { if self.waits == 3 { XCTAssertEqual(self.store.pairs, self.swap); self.keysDown = [] } }
        fallback.shutDown()
        XCTAssertEqual(waits, 3)
        XCTAssertEqual(store.pairs, [])
    }

    func testQuittingDoesNotWaitForever() {
        fallback.attach(keySwap: keySwap)
        block(true)
        keysDown = [leftCommand]
        fallback.shutDown()
        XCTAssertEqual(store.pairs, [])
    }

    func testALaunchAfterACrashPutsEverythingBack() {
        let tap = altTab(.maskCommand)
        fallback.attach(keySwap: keySwap)
        block(true)
        XCTAssertEqual(dock.on, []) // and Hone dies here

        let next = SecureInputFallback(
            mapping: HIDKeyMapping(store: store, defaults: defaults),
            switcherKeys: SystemSwitcherKeys(system: dock.system, defaults: defaults), backend: FakeHotKeys(),
            environment: .init(isSecureInputOn: { true }, session: { nil }, isKeyDown: { _ in false },
                               frontmost: { .init() }, outlet: { _ in KeyOutlet { _, _ in } }, now: { 0 }, wait: {}))
        next.recover()
        XCTAssertEqual(store.pairs, [])
        XCTAssertEqual(dock.on, [1, 2])
        withExtendedLifetime(tap) {}
    }

    // MARK: ⌘Tab

    func testCommandTabIsOnlyTakenWhenAHotkeyIsReallyThere() {
        let tap = altTab(.maskCommand)
        hotKeys.taken = [Combo(Rules.keyTab, .maskCommand)]
        block(true)
        XCTAssertEqual(dock.on, [1], "somebody else has ⌘Tab, so the Dock keeps its own")

        dock.refuses = [2]
        block(false)
        XCTAssertEqual(dock.on, [1])
        dock.refuses = []
        fallback.evaluate()
        XCTAssertEqual(dock.on, [1, 2])
        withExtendedLifetime(tap) {}
    }

    func testWhenTheDockWontLetGoTheHotkeyGoes() {
        let tap = altTab(.maskCommand)
        dock.refuses = [1, 2]
        block(true)
        XCTAssertTrue(hotKeys.ids.isEmpty)
        XCTAssertEqual(dock.on, [1, 2])
        withExtendedLifetime(tap) {}
    }

    func testTheKeyMarkedControlStillChangesTabs() {
        let tap = altTab(.maskCommand)
        fallback.attach(keySwap: keySwap)
        block(true)
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        hotKeys.press(Combo(Rules.keyTab, [.maskCommand, .maskShift]))
        XCTAssertEqual(sent.map(\.key), [Rules.keyTab, Rules.keyTab])
        XCTAssertEqual(sent.map(\.flags), [.maskControl, [.maskControl, .maskShift]])
        XCTAssertEqual(sent.map(\.pid), [42, 42])
        withExtendedLifetime(tap) {}
    }

    // MARK: The switcher

    func testTheSwitcherOpensStepsAndCommits() throws {
        var log: [String] = []
        let tap = altTab(.maskCommand) { log.append($0) }
        fallback.attach(keySwap: keySwap)
        block(true)

        // Key Swap on and the key marked ⌘ held: ⌃ on the events.
        keysDown = [0x3B]
        try flagsChanged(.maskControl, to: tap)
        hotKeys.tap(Combo(Rules.keyTab, .maskControl))
        XCTAssertNil(hotKeys.ids[Combo(AltTabKeys.right, .maskControl)])
        fallback.evaluate()
        hotKeys.tap(Combo(AltTabKeys.right, .maskControl))
        hotKeys.tap(Combo(AltTabKeys.left, .maskControl))
        hotKeys.tap(Combo(Rules.keyTab, [.maskControl, .maskShift]))
        try flagsChanged([.maskControl, .maskShift], to: tap)
        XCTAssertEqual(log, ["open", "next", "back", "back"])

        keysDown = []
        try flagsChanged([], to: tap)
        XCTAssertEqual(log.last, "commit")
        fallback.evaluate()
        XCTAssertEqual(log.count, 5, "committed once")
        XCTAssertNil(hotKeys.ids[Combo(AltTabKeys.right, .maskControl)])
    }

    func testAQuickTapCommitsEvenIfTheReleaseCameFirst() throws {
        var log: [String] = []
        let tap = altTab(.maskAlternate) { log.append($0) }
        block(true)
        try flagsChanged(.maskAlternate, to: tap)
        try flagsChanged([], to: tap)
        hotKeys.press(Combo(Rules.keyTab, .maskAlternate))
        XCTAssertEqual(log, ["open", "commit"])
        XCTAssertFalse(tap.isActive)
    }

    func testOneReadingAloneNeverClosesAHeldSwitcher() throws {
        var log: [String] = []
        let tap = altTab(.maskAlternate) { log.append($0) }
        block(true)
        try flagsChanged(.maskAlternate, to: tap) // the key's own state says it is up
        hotKeys.press(Combo(Rules.keyTab, .maskAlternate))
        fallback.evaluate()
        XCTAssertEqual(log, ["open"])
        try flagsChanged([], to: tap)
        XCTAssertEqual(log, ["open", "commit"])
    }

    func testEscClosesAndItsHotkeyStaysUntilTheKeyIsUp() throws {
        var log: [String] = []
        let tap = altTab(.maskAlternate) { log.append($0) }
        block(true)
        keysDown = [leftOption]
        try flagsChanged(.maskAlternate, to: tap)
        hotKeys.press(Combo(Rules.keyTab, .maskAlternate))
        hotKeys.release(Combo(Rules.keyTab, .maskAlternate))
        fallback.evaluate()
        let esc = Combo(AltTabKeys.esc, .maskAlternate)
        hotKeys.press(esc)
        XCTAssertEqual(log, ["open", "cancel"])
        fallback.evaluate()
        XCTAssertNotNil(hotKeys.ids[esc], "its repeats must not reach the app")
        XCTAssertNil(hotKeys.ids[Combo(AltTabKeys.return, .maskAlternate)])
        hotKeys.release(esc)
        XCTAssertNil(hotKeys.ids[esc])
    }

    // MARK: ⌃ + arrows

    private let control: CGEventFlags = .maskControl
    private let leftControlDevice = CGEventFlags(rawValue: KeySwapTap.deviceLeftControl)

    func testAnOpenSwitcherTakesTheArrowsFromTheSystemAndGivesThemBack() throws {
        dock.everythingOnItsStockKey()
        let tap = altTab(.maskControl)
        block(true)
        XCTAssertEqual(dock.on, FakeDock.all, "closed: ⌃Tab is no key of the system's, nothing is in the way")

        keysDown = [0x3B]
        try flagsChanged(.maskControl, to: tap)
        hotKeys.tap(Combo(Rules.keyTab, .maskControl))
        fallback.evaluate()
        XCTAssertEqual(dock.on, [1, 2], "open: the arrows are the switcher's")
        XCTAssertNotNil(hotKeys.ids[Combo(AltTabKeys.left, [.maskControl, .maskShift])])

        keysDown = []
        try flagsChanged([], to: tap)
        fallback.evaluate()
        XCTAssertEqual(dock.on, FakeDock.all, "closed again")

        block(false)
        XCTAssertEqual(dock.on, FakeDock.all)
    }

    func testArrowsTheSystemKeepsDoNotTakeTheTabsDown() throws {
        dock.everythingOnItsStockKey()
        dock.refuses = FakeDock.arrows
        let tap = altTab(.maskCommand)
        fallback.attach(keySwap: keySwap)
        block(true)
        keysDown = [0x3B]
        try flagsChanged(.maskControl, to: tap)
        hotKeys.tap(Combo(Rules.keyTab, .maskControl))
        fallback.evaluate()

        XCTAssertNotNil(hotKeys.ids[Combo(Rules.keyTab, .maskCommand)], "⌘Tab (the key marked ⌃) is there")
        XCTAssertNotNil(hotKeys.ids[Combo(Rules.keyTab, .maskControl)])
        XCTAssertFalse(dock.on.contains(1) || dock.on.contains(2))
        XCTAssertNotNil(hotKeys.ids[Combo(AltTabKeys.right, .maskControl)], "the arrows are still asked for")
        keysDown = []
        block(false)
        XCTAssertEqual(dock.on, FakeDock.all)
    }

    func testArrowsOnOtherKeysAreLeftWhereTheyAre() throws {
        dock.everythingOnItsStockKey()
        dock.bindings[32] = .init(code: 101, modifiers: 0x80_0000)
        let tap = altTab(.maskControl)
        block(true)
        keysDown = [0x3B]
        try flagsChanged(.maskControl, to: tap)
        hotKeys.tap(Combo(Rules.keyTab, .maskControl))
        fallback.evaluate()
        XCTAssertTrue(dock.on.contains(32))
        XCTAssertFalse(dock.on.contains(79))
    }

    func testAnArrowThatWasOffBeforeStaysOffAfterABlock() throws {
        dock.everythingOnItsStockKey()
        dock.on.remove(81)
        let tap = altTab(.maskControl)
        block(true)
        keysDown = [0x3B]
        try flagsChanged(.maskControl, to: tap)
        hotKeys.tap(Combo(Rules.keyTab, .maskControl))
        fallback.evaluate()
        block(false)
        XCTAssertEqual(dock.on, FakeDock.all.subtracting([81]))
    }

    // MARK: ⌃Tab

    /// Key Swap on and Alt-Tab on ⌘: the key marked ⌃ comes as ⌘, so its Tab is ⌘Tab.
    private func physicalControlTab() throws -> AltTabHotKeyTap {
        let tap = altTab(.maskCommand)
        keptAlive = tap // the fallback only holds it weakly
        fallback.attach(keySwap: keySwap)
        block(true)
        keysDown = [0x37]
        try flagsChanged(.maskCommand, to: tap)
        return tap
    }

    func testControlTabHoldsControlDownOnceAndLetsGoWithTheKey() throws {
        let tap = try physicalControlTab()
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        hotKeys.release(Combo(Rules.keyTab, .maskCommand))
        hotKeys.press(Combo(Rules.keyTab, [.maskCommand, .maskShift]))
        hotKeys.release(Combo(Rules.keyTab, [.maskCommand, .maskShift]))
        XCTAssertEqual(events, [
            .modifier(pid: 42, code: 0x3B, flags: [.maskControl, leftControlDevice]),
            .key(pid: 42, code: Rules.keyTab, flags: .maskControl),
            .key(pid: 42, code: Rules.keyTab, flags: [.maskControl, .maskShift]),
        ], "⌃ goes down before the first Tab only")

        keysDown = []
        try flagsChanged([], to: tap)
        XCTAssertEqual(events.last, .modifier(pid: 42, code: 0x3B, flags: []))
        XCTAssertEqual(events.count, 4)

        keysDown = [0x37]
        try flagsChanged(.maskCommand, to: tap)
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        XCTAssertEqual(events.count, 6, "a new sequence puts it down again")
    }

    func testTheReleaseOfControlKeepsTheOtherModifiers() throws {
        let tap = try physicalControlTab()
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        keysDown = []
        try flagsChanged(.maskShift, to: tap)
        XCTAssertEqual(events.last, .modifier(pid: 42, code: 0x3B, flags: .maskShift))
    }

    func testControlIsLetGoByTheNextLookWhenTheReleaseNeverCame() throws {
        _ = try physicalControlTab()
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        fallback.evaluate()
        XCTAssertEqual(events.count, 2, "still held")
        keysDown = []
        fallback.evaluate()
        XCTAssertEqual(events.last, .modifier(pid: 42, code: 0x3B, flags: []))
        fallback.evaluate()
        XCTAssertEqual(events.count, 3, "once")
    }

    func testAQuickControlTabIsLetGoAtOnce() throws {
        _ = try physicalControlTab()
        keysDown = [] // the release was here before the hotkey was
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        XCTAssertEqual(events, [
            .modifier(pid: 42, code: 0x3B, flags: [.maskControl, leftControlDevice]),
            .key(pid: 42, code: Rules.keyTab, flags: .maskControl),
            .modifier(pid: 42, code: 0x3B, flags: []),
        ])
    }

    func testControlIsLetGoWhenTheBlockEnds() throws {
        _ = try physicalControlTab()
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        isSecure = false
        fallback.evaluate() // ⌘ is still down, so the mapping waits, but not ⌃
        XCTAssertEqual(events.last, .modifier(pid: 42, code: 0x3B, flags: []))
    }

    func testControlIsLetGoWhenTheAppInFrontChanges() throws {
        _ = try physicalControlTab()
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        fallback.frontmostChanged(to: .init(bundleID: "com.apple.Notes", pid: 77))
        XCTAssertEqual(events.last, .modifier(pid: 42, code: 0x3B, flags: []), "to the app that had it")
    }

    func testControlIsLetGoWhenHoneQuits() throws {
        _ = try physicalControlTab()
        hotKeys.press(Combo(Rules.keyTab, .maskCommand))
        onWait = { self.keysDown = [] }
        fallback.shutDown()
        XCTAssertEqual(events.last, .modifier(pid: 42, code: 0x3B, flags: []))
    }

    func testOtherKeysDoNotHoldControl() throws {
        let tap = altTab(.maskAlternate)
        block(true)
        keysDown = [leftOption]
        try flagsChanged(.maskAlternate, to: tap)
        hotKeys.tap(Combo(Rules.keyTab, .maskAlternate))
        XCTAssertTrue(events.isEmpty)
    }

    // MARK: The watchdog

    func testTheWatchdogLivesOnlyWhileSomethingIsOutOfPlace() {
        fallback.attach(keySwap: keySwap)
        fallback.evaluate()
        XCTAssertFalse(watchdog.contains(true), "nothing to put back outside a block")

        block(true)
        XCTAssertEqual(watchdog.last, true)

        keysDown = [leftCommand]
        block(false)
        XCTAssertEqual(watchdog.last, true, "the mapping is still swapped: a modifier is down")

        keysDown = []
        fallback.evaluate()
        XCTAssertEqual(watchdog.last, false)
    }

    func testTheWatchdogStaysWhileTheDocksSwitchIsOff() {
        let tap = altTab(.maskCommand)
        block(true)
        XCTAssertEqual(watchdog.last, true)
        dock.refuses = [1, 2]
        block(false)
        XCTAssertEqual(watchdog.last, true, "⌘Tab would not come back")
        dock.refuses = []
        fallback.evaluate()
        XCTAssertEqual(watchdog.last, false)
        withExtendedLifetime(tap) {}
    }

    /// If Hone died between the first change and the watchdog, nobody would put it back.
    func testTheWatchdogIsThereBeforeAnythingIsChanged() {
        let tap = altTab(.maskControl) // with the swap, ⌘Tab: the Dock's key has to go as well
        defer { withExtendedLifetime(tap) {} }
        fallback.attach(keySwap: keySwap)
        var told: [String: Bool?] = [:]
        store.onWrite = { told["mapping"] = self.watchdog.last }
        dock.beforeOff = { _ in told["dock"] = self.watchdog.last }
        block(true)
        XCTAssertEqual(told["mapping"], true, "the mapping was written")
        XCTAssertEqual(told["dock"], true, "⌘Tab was turned off")
    }

    func testQuittingStopsTheWatchdog() {
        fallback.attach(keySwap: keySwap)
        block(true)
        fallback.shutDown()
        XCTAssertEqual(watchdog.last, false)
    }

    func testQuittingStopsTheWatchdogOnlyAfterTheModifiersAreGivenTheirMoment() {
        fallback.attach(keySwap: keySwap)
        block(true)
        keysDown = [leftCommand]
        var seen: [Bool] = []
        onWait = { seen.append(self.watchdog.last ?? false); self.keysDown = [] }
        fallback.shutDown()
        XCTAssertEqual(seen, [true])
        XCTAssertEqual(watchdog.last, false)
    }

    // MARK: Windows Shortcuts

    func testAKeyThatIsNotOursGoesOnAsItWas() {
        fallback.attach(shortcuts: shortcuts)
        shortcuts.hotKeyState = .init(snapWindows: true)
        shortcuts.isOurs = false
        block(true)
        let left = Combo(Rules.keyLeftArrow, .maskAlternate)
        hotKeys.press(left)
        XCTAssertEqual(shortcuts.pressed, [Rules.keyLeftArrow])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.pid, 42)
        XCTAssertEqual(sent.first?.flags, [.maskAlternate, .maskSecondaryFn, .maskNumericPad])

        shortcuts.isOurs = true
        hotKeys.press(left)
        XCTAssertEqual(sent.count, 1)
    }

    /// Quitting an app with ⌘Q held brings another one to the front: the Q still down must
    /// not go on to quit that one too.
    func testAHeldQKeepsItsHotkeyWhenTheAppInFrontChanges() {
        fallback.attach(shortcuts: shortcuts)
        shortcuts.hotKeyState = .init(holdToQuit: true)
        block(true)
        let quit = Combo(Rules.keyQ, .maskCommand)
        hotKeys.press(quit)
        fallback.frontmostChanged(to: .init(bundleID: finder, pid: 7))
        XCTAssertNotNil(hotKeys.ids[quit])
        hotKeys.release(quit)
        XCTAssertNil(hotKeys.ids[quit])
        XCTAssertEqual(shortcuts.released, [Rules.keyQ])
        XCTAssertTrue(sent.isEmpty)
    }

    func testAMissedReleaseDoesNotKeepTheKeyFromTheApp() {
        fallback.attach(shortcuts: shortcuts)
        shortcuts.hotKeyState = .init(holdToQuit: true)
        block(true)
        let quit = Combo(Rules.keyQ, .maskCommand)
        hotKeys.press(quit)
        fallback.frontmostChanged(to: .init(bundleID: finder, pid: 7))
        hotKeys.press(quit)
        XCTAssertEqual(shortcuts.pressed.count, 1)
        XCTAssertEqual(sent.map(\.pid), [7])
        XCTAssertNil(hotKeys.ids[quit])
    }

    func testTheEndOfTheBlockDropsEveryHotkeyEvenWithAKeyDown() {
        fallback.attach(shortcuts: shortcuts)
        shortcuts.hotKeyState = .init(holdToQuit: true)
        block(true)
        hotKeys.press(Combo(Rules.keyQ, .maskCommand))
        block(false)
        XCTAssertTrue(hotKeys.ids.isEmpty)
    }

    func testAKeyTheTapJustHandledIsNotHandledTwice() {
        fallback.attach(shortcuts: shortcuts)
        shortcuts.hotKeyState = .init(holdToQuit: true)
        block(true)
        let quit = Combo(Rules.keyQ, .maskCommand)
        fallback.tapHandled(code: Rules.keyQ, at: now)
        now += 0.05
        hotKeys.press(quit)
        XCTAssertTrue(shortcuts.pressed.isEmpty)
        XCTAssertTrue(sent.isEmpty)
        hotKeys.release(quit)
        now += 0.2
        hotKeys.press(quit)
        XCTAssertEqual(shortcuts.pressed, [Rules.keyQ])
    }
}

// MARK: - The mouse

@MainActor
final class KeySwapFlagsTests: XCTestCase {
    /// With the swap in the mapping a ⌃ + click arrives as ⌘ + click; crossing its flags
    /// once more has to give back exactly the ⌃ + click, left and right bits included.
    func testCrossingTwiceIsTheOriginal() {
        let leftControl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
        let rightCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10 | CGEventFlags.maskShift.rawValue)
        XCTAssertEqual(KeySwapTap.swappedFlags(leftControl).rawValue, CGEventFlags.maskCommand.rawValue | 0x8)
        for flags in [leftControl, rightCommand, [], .maskAlternate] {
            XCTAssertEqual(KeySwapTap.swappedFlags(KeySwapTap.swappedFlags(flags)), flags)
        }
    }

    // MARK: Smooth scroll

    /// The system's ⌃ + scroll (zoom) has to stay ⌃ + scroll once the mapping is swapping the
    /// keys under it: the event Hone re-emits carries what the system holds, which is crossed.
    func testASmoothScrollGetsItsFlagsCrossedWhileTheMappingIsSwapped() throws {
        let crossedControl = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8) // ⌘, left
        let swapped = try XCTUnwrap(ScrollEventFactory.makePixelScroll(x: 0, y: 12, swappedInHID: true, flags: crossedControl))
        XCTAssertEqual(swapped.flags.rawValue, CGEventFlags.maskControl.rawValue | 0x1)
        XCTAssertEqual(swapped.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
    }

    func testASmoothScrollIsLeftAloneWhenNothingIsSwapped() throws {
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8 | CGEventFlags.maskShift.rawValue)
        let plain = try XCTUnwrap(ScrollEventFactory.makePixelScroll(x: 3, y: -7, swappedInHID: false, flags: flags))
        XCTAssertEqual(plain.flags, flags)
        XCTAssertEqual(plain.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -7)
        XCTAssertEqual(plain.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 3)
        XCTAssertEqual(plain.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
    }

    func testASmoothScrollWithoutModifiersStaysWithoutThemWhenSwapped() throws {
        let event = try XCTUnwrap(ScrollEventFactory.makePixelScroll(x: 0, y: 1, swappedInHID: true, flags: []))
        XCTAssertEqual(event.flags, [])
    }
}

// MARK: - Windows Shortcuts through hotkeys

@MainActor
private final class FakeQuitHUD: QuitHoldDisplay {
    var shown = 0
    var hidden = 0
    func show(icon: NSImage?, duration: TimeInterval, tint: Color) { shown += 1 }
    func hide() { hidden += 1 }
}

@MainActor
private final class FakeSnapper: WindowSnapping {
    var snapped: [(key: WindowSnap.Key, pid: pid_t)] = []
    var canSnap = true
    func reset() {}
    func snapFocusedWindow(_ key: WindowSnap.Key, pid: pid_t) -> Bool {
        snapped.append((key, pid))
        return canSnap
    }
    func handleGreenButtonClick(at point: CGPoint, option: Bool) -> Bool { false }
}

/// The real `WindowsShortcutsTap` behind the real `SecureInputFallback`: what a Windows
/// habit becomes when the tap is blind and the key comes as a hotkey. The tap is never
/// started, and everything it reads or sends outside the process is a fake.
@MainActor
final class WindowsShortcutsHotKeyTests: XCTestCase {
    private let dock = FakeDock()
    private let hotKeys = FakeHotKeys()
    private let store = FakeKeyMappingStore()
    private let hud = FakeQuitHUD()
    private let snapper = FakeSnapper()
    private var settings: WindowsShortcutsSettings!
    private var defaults: UserDefaults!
    private var fallback: SecureInputFallback!
    private var tap: WindowsShortcutsTap!

    private var now: TimeInterval = 100
    private var frontBundle: String? = safari
    private var frontPID: pid_t = 42
    private var changeCount = 5
    private var holdsFiles = true
    private var isEditing = false
    private var postedToSystem = 0
    private var pending: [(delay: TimeInterval, block: @MainActor () -> Void)] = []
    private var sent: [(pid: pid_t, key: Int64, flags: CGEventFlags)] = []

    private let command: CGEventFlags = .maskCommand

    override func setUp() async throws {
        defaults = try throwawayDefaults()
        settings = WindowsShortcutsSettings(defaults: defaults)
        fallback = SecureInputFallback(
            mapping: HIDKeyMapping(store: store, defaults: defaults),
            switcherKeys: SystemSwitcherKeys(system: dock.system, defaults: defaults),
            backend: hotKeys,
            environment: .init(
                isSecureInputOn: { true }, session: { ["kCGSSessionOnConsoleKey": true] },
                isKeyDown: { _ in false },
                frontmost: { .init(bundleID: self.frontBundle, pid: self.frontPID) },
                outlet: { pid in KeyOutlet { key, flags in self.sent.append((pid, key, flags)) } },
                now: { self.now }, wait: {}, keepWatchdog: { _ in }))
        tap = WindowsShortcutsTap(
            settings: settings, fallback: fallback, relay: MainRelay { $0() },
            environment: .init(
                now: { self.now },
                pasteboardChangeCount: { self.changeCount },
                pasteboardHoldsFiles: { self.holdsFiles },
                isEditingText: { _ in self.isEditing },
                after: { delay, block in self.pending.append((delay, block)) },
                frontmostPID: { self.frontPID },
                icon: { _ in nil },
                postQuitToSystem: { self.postedToSystem += 1 }),
            hud: hud, snapper: snapper)
        fallback.attach(shortcuts: tap)
        tap.frontmostChanged(bundleID: frontBundle, pid: frontPID)
    }

    override func tearDown() async throws {
        fallback.shutDown()
        fallback = nil
        tap = nil
    }

    private func bringToFront(_ bundleID: String, pid: pid_t) {
        frontBundle = bundleID
        frontPID = pid
        tap.frontmostChanged(bundleID: bundleID, pid: pid)
        fallback.frontmostChanged(to: .init(bundleID: bundleID, pid: pid))
    }

    private func block() { fallback.evaluate() }

    /// Runs what the tap asked to have run after `delay` (and shorter), as the clock gets there.
    private func advance(to seconds: TimeInterval) {
        now = 100 + seconds
        let due = pending.filter { $0.delay <= seconds }
        pending.removeAll { $0.delay <= seconds }
        for item in due { item.block() }
    }

    private func isRegistered(_ code: Int64, _ flags: CGEventFlags) -> Bool {
        hotKeys.ids[Combo(code, flags)] != nil
    }

    // MARK: Finder: cut and paste

    func testACutCopiesAndTheNextPasteMovesTheFiles() {
        bringToFront(finder, pid: 7)
        block()
        XCTAssertTrue(isRegistered(Rules.keyX, command))
        XCTAssertFalse(isRegistered(Rules.keyV, command), "nothing to paste yet")

        hotKeys.press(Combo(Rules.keyX, command))
        XCTAssertEqual(sent.map(\.key), [Rules.keyC])
        XCTAssertEqual(sent.first?.pid, 7)
        XCTAssertEqual(sent.first?.flags, command)
        hotKeys.release(Combo(Rules.keyX, command))
        XCTAssertEqual(sent.count, 1, "the release of the X is not passed on")

        changeCount = 6 // the Finder put the files on the pasteboard
        advance(to: 0.3)
        block()
        XCTAssertTrue(isRegistered(Rules.keyV, command), "now there is a cut to paste")

        hotKeys.press(Combo(Rules.keyV, command))
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last?.key, Rules.keyV)
        XCTAssertEqual(sent.last?.flags, [.maskCommand, .maskAlternate], "Move Item Here")
        XCTAssertEqual(sent.last?.pid, 7)
        hotKeys.release(Combo(Rules.keyV, command))
        XCTAssertEqual(sent.count, 2)

        block()
        XCTAssertFalse(isRegistered(Rules.keyV, command), "a cut is spent by its paste")
    }

    func testAPasteAfterSomethingElseWasCopiedIsAPlainPaste() {
        bringToFront(finder, pid: 7)
        block()
        hotKeys.press(Combo(Rules.keyX, command))
        changeCount = 6
        advance(to: 0.3)
        block()
        changeCount = 7 // another copy since
        hotKeys.press(Combo(Rules.keyV, command))
        XCTAssertEqual(sent.last?.key, Rules.keyV)
        XCTAssertEqual(sent.last?.flags, command, "as it was typed")
    }

    func testACutThatCopiedNothingPastesAsAPlainPaste() {
        bringToFront(finder, pid: 7)
        block()
        hotKeys.press(Combo(Rules.keyX, command))
        // The pasteboard never changed.
        block()
        hotKeys.press(Combo(Rules.keyV, command))
        XCTAssertEqual(sent.last?.flags, command)
    }

    func testAPasteOfSomethingThatIsNotFilesIsAPlainPaste() {
        bringToFront(finder, pid: 7)
        block()
        hotKeys.press(Combo(Rules.keyX, command))
        changeCount = 6
        advance(to: 0.3)
        block()
        holdsFiles = false
        hotKeys.press(Combo(Rules.keyV, command))
        XCTAssertEqual(sent.last?.flags, command)
    }

    func testACutInATextFieldIsLeftToTheField() {
        bringToFront(finder, pid: 7)
        block()
        isEditing = true
        hotKeys.press(Combo(Rules.keyX, command))
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.key, Rules.keyX, "the X goes on, it is not turned into a copy")
        XCTAssertEqual(sent.first?.flags, command)
        block()
        XCTAssertFalse(isRegistered(Rules.keyV, command))
    }

    func testF2IsReturnInTheFinder() {
        bringToFront(finder, pid: 7)
        block()
        hotKeys.press(Combo(Rules.keyF2, []))
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.pid, 7)
        XCTAssertEqual(sent.first?.key, Rules.keyReturn)
        XCTAssertEqual(sent.first?.flags, [])
        hotKeys.release(Combo(Rules.keyF2, []))
        XCTAssertEqual(sent.count, 1)
    }

    func testF2WhileTypingARenameGoesOnAsF2() {
        bringToFront(finder, pid: 7)
        block()
        isEditing = true
        hotKeys.press(Combo(Rules.keyF2, []))
        XCTAssertEqual(sent.first?.key, Rules.keyF2)
        XCTAssertEqual(sent.first?.flags, .maskSecondaryFn)
    }

    func testTheFinderOnesAreNotHotKeysInOtherApps() {
        block()
        XCTAssertFalse(isRegistered(Rules.keyX, command))
        XCTAssertFalse(isRegistered(Rules.keyF2, []))
    }

    func testTheSwitchesOffTakeTheirHotKeysOff() {
        settings.finderCutPaste = false
        settings.f2Rename = false
        bringToFront(finder, pid: 7)
        block()
        XCTAssertFalse(isRegistered(Rules.keyX, command))
        XCTAssertFalse(isRegistered(Rules.keyF2, []))
    }

    // MARK: Hold ⌘Q

    func testACommandQLetGoEarlyDoesNothing() {
        block()
        hotKeys.press(Combo(Rules.keyQ, command))
        XCTAssertEqual(hud.shown, 1)
        XCTAssertTrue(sent.isEmpty, "not passed on while it is being held")
        advance(to: 0.1)
        hotKeys.release(Combo(Rules.keyQ, command))
        XCTAssertEqual(hud.hidden, 1)

        advance(to: 0.6)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(postedToSystem, 0)
    }

    func testACommandQThatIsHeldReachesTheAppAndNotTheSystem() {
        block()
        hotKeys.press(Combo(Rules.keyQ, command))
        advance(to: 0.6)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.pid, 42)
        XCTAssertEqual(sent.first?.key, Rules.keyQ)
        XCTAssertEqual(sent.first?.flags, command)
        XCTAssertEqual(postedToSystem, 0, "it would set off our own hotkey")

        hotKeys.release(Combo(Rules.keyQ, command))
        XCTAssertEqual(sent.count, 1, "the release is not passed on either")
    }

    func testACommandQHeldWhileAnotherAppComesToTheFrontQuitsNothing() {
        block()
        hotKeys.press(Combo(Rules.keyQ, command))
        bringToFront("com.apple.Notes", pid: 77)
        advance(to: 0.6)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(postedToSystem, 0)
    }

    func testWithoutABlockTheHeldQuitIsPostedToTheSystem() {
        // What the tap does when it can see keys never gets here, but a hotkey that outlives
        // the block can: the fallback is not active, so the system gets it.
        XCTAssertFalse(fallback.isActive)
        XCTAssertTrue(tap.hotKeyPressed(code: Rules.keyQ, flags: command, via: KeyOutlet { _, _ in }))
        advance(to: 0.6)
        XCTAssertEqual(postedToSystem, 1)
        XCTAssertTrue(sent.isEmpty)
    }

    func testTheFinderAndTheExceptionsKeepTheirCommandQ() {
        settings.add(safari)
        block()
        XCTAssertFalse(isRegistered(Rules.keyQ, command), "an exception")
        bringToFront(finder, pid: 7)
        XCTAssertFalse(isRegistered(Rules.keyQ, command), "the Finder has no ⌘Q to hold")
        // And a Q that reaches the tap anyway, in one of them, is not held.
        XCTAssertFalse(tap.hotKeyPressed(code: Rules.keyQ, flags: command, via: KeyOutlet { _, _ in }))
        bringToFront("com.apple.Notes", pid: 77)
        XCTAssertTrue(isRegistered(Rules.keyQ, command))
        XCTAssertEqual(hud.shown, 0)
    }

    func testAQThatIsNotAPlainCommandQIsNotOurs() {
        block()
        XCTAssertFalse(tap.hotKeyPressed(code: Rules.keyQ, flags: [.maskCommand, .maskShift], via: KeyOutlet { _, _ in }))
        XCTAssertFalse(tap.hotKeyPressed(code: Rules.keyQ, flags: [.maskCommand, .maskControl], via: KeyOutlet { _, _ in }))
        XCTAssertEqual(hud.shown, 0)
    }

    // MARK: Snap

    func testOptionArrowMovesTheWindowAndStaysFromTheApp() {
        settings.snapWindows = true
        block()
        hotKeys.press(Combo(Rules.keyLeftArrow, .maskAlternate))
        XCTAssertEqual(snapper.snapped.count, 1)
        XCTAssertEqual(snapper.snapped.first?.key, .left)
        XCTAssertEqual(snapper.snapped.first?.pid, 42)
        XCTAssertTrue(sent.isEmpty)
        hotKeys.release(Combo(Rules.keyLeftArrow, .maskAlternate))
        XCTAssertTrue(sent.isEmpty)
    }

    func testAWindowThatCannotBeMovedGetsTheKeyAsTyped() {
        settings.snapWindows = true
        snapper.canSnap = false
        block()
        hotKeys.press(Combo(Rules.keyRightArrow, .maskAlternate))
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.key, Rules.keyRightArrow)
        XCTAssertEqual(sent.first?.flags, [.maskAlternate, .maskSecondaryFn, .maskNumericPad])
    }

    func testMachinesAndExceptionsAreNotSnapped() {
        settings.snapWindows = true
        settings.addSnapException(safari)
        block()
        XCTAssertFalse(isRegistered(Rules.keyLeftArrow, .maskAlternate), "an exception")
        bringToFront(machine, pid: 9)
        XCTAssertFalse(isRegistered(Rules.keyLeftArrow, .maskAlternate), "a virtual machine")
        bringToFront("com.apple.Notes", pid: 77)
        XCTAssertTrue(isRegistered(Rules.keyLeftArrow, .maskAlternate))
        XCTAssertTrue(snapper.snapped.isEmpty)
    }

    func testSnappingIsOffUntilItIsAskedFor() {
        block()
        XCTAssertFalse(isRegistered(Rules.keyLeftArrow, .maskAlternate))
    }
}
