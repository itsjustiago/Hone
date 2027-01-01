import XCTest
import CoreGraphics
@testable import Hone

private typealias Rules = WindowShortcutRules

/// The first answer to a key or a click: pass, swallow or look into it.
final class WindowsShortcutsGateTests: XCTestCase {
    private var gate = WindowsShortcutsGate()

    override func setUp() {
        gate = WindowsShortcutsGate()
        gate.context = Rules.Context(finderCutPaste: true, f2Rename: true, mouseButtons: true, holdToQuit: true,
                                     snapWindows: true, greenButtonMaximizes: true,
                                     frontBundleID: "com.apple.Safari")
    }

    private func down(_ code: Int64, _ flags: CGEventFlags = [], isRepeat: Bool = false) -> WindowsShortcutsGate.Verdict {
        gate.key(code: code, isDown: true, isRepeat: isRepeat, flags: flags)
    }

    private func up(_ code: Int64, _ flags: CGEventFlags = []) -> WindowsShortcutsGate.Verdict {
        gate.key(code: code, isDown: false, isRepeat: false, flags: flags)
    }

    // MARK: What passes

    func testOrdinaryKeysPassWhateverIsHeld() {
        for bundleID in ["com.apple.Safari", Rules.finderBundleID] {
            gate.context.frontBundleID = bundleID
            for code: Int64 in [0x0D, 0x00, 0x31, Rules.keyC, Rules.keyTab, Rules.keyReturn] {
                for flags: CGEventFlags in [[], .maskShift, .maskControl, .maskAlternate, .maskCommand] {
                    XCTAssertEqual(down(code, flags), .pass)
                    XCTAssertEqual(down(code, flags, isRepeat: true), .pass)
                    XCTAssertEqual(up(code, flags), .pass)
                }
            }
            gate.modifiersChanged([]) // the ⌘Tab among them is over
        }
    }

    func testTheFinderOnesAreTheFinders() {
        XCTAssertEqual(down(Rules.keyX, .maskCommand), .pass)
        XCTAssertEqual(down(Rules.keyF2, .maskSecondaryFn), .pass)
        gate.context.frontBundleID = Rules.finderBundleID
        XCTAssertEqual(down(Rules.keyX, .maskCommand), .ask(.cut))
        XCTAssertEqual(down(Rules.keyF2, .maskSecondaryFn), .ask(.rename))
        XCTAssertEqual(down(Rules.keyV, .maskCommand), .pass, "nothing was cut")
        gate.context.isCutting = true
        XCTAssertEqual(down(Rules.keyV, .maskCommand), .ask(.paste))
        XCTAssertEqual(down(Rules.keyV, [.maskCommand, .maskShift]), .pass)
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .pass, "the Finder has no Quit")
    }

    func testASwitchThatIsOffAsksNothing() {
        gate.context = Rules.Context(frontBundleID: Rules.finderBundleID, isCutting: true)
        XCTAssertEqual(down(Rules.keyX, .maskCommand), .pass)
        XCTAssertEqual(down(Rules.keyV, .maskCommand), .pass)
        XCTAssertEqual(down(Rules.keyF2), .pass)
        XCTAssertEqual(down(Rules.keyLeftArrow, .maskAlternate), .pass)
        gate.context.frontBundleID = "com.apple.Safari"
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .pass)
        XCTAssertNil(gate.sideButtonDown(3))
        XCTAssertNil(gate.leftButtonDown(flags: [], isHardware: true))
    }

    func testOptionArrowsSnapExceptWhereTheyAreLeftAlone() {
        XCTAssertEqual(down(Rules.keyLeftArrow, [.maskAlternate, .maskNumericPad]), .ask(.snap(.left)))
        XCTAssertEqual(down(Rules.keyLeftArrow, .maskAlternate, isRepeat: true), .pass, "the press was not ours")
        XCTAssertEqual(down(Rules.keyLeftArrow), .pass)
        gate.context.snapExceptions = ["com.apple.Safari"]
        XCTAssertEqual(down(Rules.keyLeftArrow, .maskAlternate), .pass)
    }

    // MARK: The rest of a press

    func testTheRestOfASwallowedPressIsSwallowed() {
        XCTAssertEqual(down(Rules.keyLeftArrow, .maskAlternate), .ask(.snap(.left)))
        gate.take(key: Rules.keyLeftArrow, startsQuitHold: false)
        XCTAssertEqual(down(Rules.keyLeftArrow, .maskAlternate, isRepeat: true), .swallow)
        XCTAssertEqual(up(Rules.keyLeftArrow), .swallow)
        XCTAssertEqual(up(Rules.keyLeftArrow), .pass, "only the one")
    }

    func testAPressAfterAMissedReleaseIsANewOne() {
        gate.take(key: Rules.keyF2, startsQuitHold: false)
        XCTAssertEqual(down(Rules.keyF2), .pass)
        XCTAssertEqual(up(Rules.keyF2), .pass)
    }

    // MARK: Hold ⌘Q

    func testEveryQIsPartOfTheHoldUntilItComesUp() {
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .ask(.quit))
        XCTAssertFalse(gate.isQuitHeld, "not until the main thread takes it")
        gate.take(key: Rules.keyQ, startsQuitHold: true)
        XCTAssertEqual(down(Rules.keyQ, .maskCommand, isRepeat: true), .swallow)
        XCTAssertTrue(gate.isQuitHeld)
        XCTAssertEqual(up(Rules.keyQ, .maskCommand), .swallow)
        XCTAssertFalse(gate.isQuitHeld)
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .ask(.quit), "the next one is another hold")
    }

    func testLettingGoOfCommandEndsTheHoldAndStillEatsTheQ() {
        gate.take(key: Rules.keyQ, startsQuitHold: true)
        gate.modifiersChanged([.maskCommand, .maskShift])
        XCTAssertTrue(gate.isQuitHeld)
        gate.modifiersChanged([])
        XCTAssertFalse(gate.isQuitHeld)
        XCTAssertEqual(down(Rules.keyQ, isRepeat: true), .swallow)
        XCTAssertEqual(up(Rules.keyQ), .swallow)
    }

    func testAnInterruptionEndsTheHoldAndAClickCutInHalf() {
        gate.take(key: Rules.keyQ, startsQuitHold: true)
        gate.takeLeftButton()
        gate.interrupted()
        XCTAssertFalse(gate.isQuitHeld)
        XCTAssertEqual(up(Rules.keyQ), .swallow)
        XCTAssertFalse(gate.leftButtonUp())
    }

    func testAQInTheDocksSwitcherIsTheDocks() {
        XCTAssertEqual(down(Rules.keyTab, .maskCommand), .pass)
        XCTAssertTrue(gate.commandTabOpen)
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .pass)
        gate.modifiersChanged([])
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .ask(.quit))
    }

    func testOnlyAPlainCommandQOutsideTheExceptionsIsHeld() {
        XCTAssertEqual(down(Rules.keyQ, [.maskCommand, .maskShift]), .pass)
        XCTAssertEqual(down(Rules.keyQ), .pass)
        gate.context.quitExceptions = ["com.apple.Safari"]
        XCTAssertEqual(down(Rules.keyQ, .maskCommand), .pass)
    }

    // MARK: Mouse

    func testTheSideButtonsNavigateAndTheirUpGoesToo() {
        XCTAssertEqual(gate.sideButtonDown(3), .back)
        XCTAssertEqual(gate.sideButtonDown(4), .forward)
        XCTAssertNil(gate.sideButtonDown(2))
        XCTAssertTrue(gate.sideButtonUp(3))
        XCTAssertFalse(gate.sideButtonUp(3))
        XCTAssertFalse(gate.sideButtonUp(2))
        gate.context.frontBundleID = "com.apple.dt.Xcode"
        XCTAssertNil(gate.sideButtonDown(3))
    }

    func testAClickIsOnlyOursWithTheRightKeysAndFromTheMouse() {
        XCTAssertEqual(gate.leftButtonDown(flags: [], isHardware: true), .maximize)
        XCTAssertEqual(gate.leftButtonDown(flags: .maskAlternate, isHardware: true), .fullScreen)
        XCTAssertNil(gate.leftButtonDown(flags: .maskCommand, isHardware: true))
        XCTAssertNil(gate.leftButtonDown(flags: [], isHardware: false))
        XCTAssertFalse(gate.leftButtonUp())
        gate.takeLeftButton()
        XCTAssertTrue(gate.leftButtonUp())
        gate.takeLeftButton()
        _ = gate.leftButtonDown(flags: [], isHardware: true)
        XCTAssertFalse(gate.leftButtonUp(), "a fresh down forgets an up that never came")
    }
}
