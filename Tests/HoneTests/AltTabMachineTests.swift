import XCTest
import CoreGraphics
@testable import Hone

/// What the window switcher makes of the keyboard, without a tap or a switcher.
final class AltTabMachineTests: XCTestCase {
    private typealias Order = AltTabMachine.Order

    private var machine = AltTabMachine()

    override func setUp() {
        machine = AltTabMachine()
        machine.modifier = .maskAlternate
    }

    private func press(_ code: Int64, _ flags: CGEventFlags = .maskAlternate,
                       isRepeat: Bool = false) -> (isOurs: Bool, order: Order?) {
        machine.keyDown(code: code, hasModifier: flags.contains(machine.eventModifier),
                        backward: flags.contains(.maskShift), isRepeat: isRepeat)
    }

    func testTheFirstTabOpensAndTheNextOnesMove() {
        _ = machine.modifiersChanged(.maskAlternate)
        let first = press(AltTabKeys.tab)
        XCTAssertTrue(first.isOurs)
        XCTAssertEqual(first.order, Order(command: .activate(backward: false), session: 1))
        XCTAssertTrue(machine.isActive, "modal at once, before anyone says whether it opened")

        XCTAssertEqual(press(AltTabKeys.tab).order?.command, .step(backward: false))
        XCTAssertEqual(press(AltTabKeys.tab, [.maskAlternate, .maskShift]).order?.command, .step(backward: true))
        XCTAssertEqual(press(AltTabKeys.down).order?.command, .step(backward: false))
        XCTAssertEqual(press(AltTabKeys.up).order?.command, .step(backward: true))
    }

    func testShiftTabOpensBackwards() {
        XCTAssertEqual(press(AltTabKeys.tab, [.maskAlternate, .maskShift]).order?.command, .activate(backward: true))
    }

    func testAHeldTabIsEatenAndDoesNothingElse() {
        let idle = press(AltTabKeys.tab, isRepeat: true)
        XCTAssertTrue(idle.isOurs)
        XCTAssertNil(idle.order)
        XCTAssertFalse(machine.isActive)

        _ = press(AltTabKeys.tab)
        for key in [AltTabKeys.tab, AltTabKeys.right, AltTabKeys.left] {
            let held = press(key, isRepeat: true)
            XCTAssertTrue(held.isOurs)
            XCTAssertNil(held.order)
        }
    }

    func testLettingGoPicksOnce() {
        _ = press(AltTabKeys.tab)
        XCTAssertNil(machine.modifiersChanged([.maskAlternate, .maskShift]), "⇧ is not the modifier")
        XCTAssertEqual(machine.modifiersChanged([]), Order(command: .commit, session: 1))
        XCTAssertFalse(machine.isActive)
        XCTAssertNil(machine.modifiersChanged([]))
    }

    func testEscAndReturnEndIt() {
        _ = press(AltTabKeys.tab)
        XCTAssertEqual(press(AltTabKeys.esc).order?.command, .cancel)
        XCTAssertFalse(machine.isActive)
        XCTAssertNil(machine.modifiersChanged([]), "already over")

        _ = press(AltTabKeys.tab)
        XCTAssertEqual(press(AltTabKeys.return).order, Order(command: .commit, session: 2))
        XCTAssertFalse(machine.isActive)
    }

    func testOtherKeysAreEatenOnlyWhileItIsOpen() {
        for code: Int64 in [0x0D, AltTabKeys.esc, AltTabKeys.return, AltTabKeys.left] {
            XCTAssertFalse(press(code).isOurs)
        }
        XCTAssertFalse(press(AltTabKeys.tab, []).isOurs, "a Tab on its own is the app's")
        _ = press(AltTabKeys.tab)
        let w = press(0x0D)
        XCTAssertTrue(w.isOurs)
        XCTAssertNil(w.order)
    }

    func testASummonThatOpenedNothingEndsOnlyItsOwnSession() {
        _ = press(AltTabKeys.tab)
        machine.end(session: 1)
        XCTAssertFalse(machine.isActive)
        XCTAssertFalse(press(0x0D).isOurs, "the keys are the app's again")

        _ = press(AltTabKeys.tab) // 2
        _ = machine.modifiersChanged([])
        _ = press(AltTabKeys.tab) // 3, before the word about 2 got here
        machine.end(session: 2)
        XCTAssertTrue(machine.isActive)
        XCTAssertEqual(machine.session, 3)
        XCTAssertNil(machine.commit(session: 2))
        XCTAssertEqual(machine.commit(session: 3)?.command, .commit)
    }

    func testTheModifierIsOnlyTakenAsUpWhenNothingSaysItIsDown() {
        XCTAssertNil(machine.sessionWithModifierUp, "nothing open")
        _ = machine.modifiersChanged(.maskAlternate)
        _ = press(AltTabKeys.tab)
        XCTAssertNil(machine.sessionWithModifierUp)
        machine.interrupted()
        XCTAssertEqual(machine.sessionWithModifierUp, 1, "a change may have been missed")
    }

    func testTheModifierFollowsTheSwapInTheMapping() {
        machine.modifier = .maskCommand
        XCTAssertTrue(press(AltTabKeys.tab, .maskCommand).isOurs)
        _ = machine.modifiersChanged([])
        machine.isSwappedInHID = true
        XCTAssertFalse(press(AltTabKeys.tab, .maskCommand).isOurs)
        XCTAssertTrue(press(AltTabKeys.tab, .maskControl).isOurs)
    }

    // MARK: Key-ups

    func testOnlyAKeyTheAppNeverGotIsKeptFromComingUp() {
        XCTAssertFalse(press(0x0D, []).isOurs) // W, down since before the session
        _ = press(AltTabKeys.tab)
        XCTAssertTrue(press(0x00).isOurs) // A, eaten by it
        XCTAssertFalse(machine.keyUp(code: 0x0D), "the app has it down")
        XCTAssertTrue(machine.keyUp(code: 0x00))
        XCTAssertFalse(machine.keyUp(code: 0x00), "only the one")
    }

    func testTheKeyThatEndsTheSessionStaysEatenUntilItIsUp() {
        _ = press(AltTabKeys.tab)
        XCTAssertTrue(press(AltTabKeys.return).isOurs)
        XCTAssertFalse(machine.isActive)
        XCTAssertTrue(machine.keyUp(code: AltTabKeys.return))
        XCTAssertTrue(machine.keyUp(code: AltTabKeys.tab), "let go after the modifier")
    }

    func testAPressTheAppGetsIsOwedItsKeyUp() {
        _ = press(AltTabKeys.tab) // its key-up never comes
        _ = machine.modifiersChanged([])
        XCTAssertFalse(press(AltTabKeys.tab, []).isOurs)
        XCTAssertFalse(machine.keyUp(code: AltTabKeys.tab))

        XCTAssertFalse(press(0x0D, []).isOurs)
        _ = press(AltTabKeys.tab)
        XCTAssertTrue(press(0x0D, isRepeat: true).isOurs)
        XCTAssertFalse(machine.keyUp(code: 0x0D), "eating its repeats doesn't take the press back")
    }

    func testAnInterruptionForgetsWhatWasDown() {
        _ = press(AltTabKeys.tab)
        machine.interrupted()
        XCTAssertFalse(machine.keyUp(code: AltTabKeys.tab))
    }
}
