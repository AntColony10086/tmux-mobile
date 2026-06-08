import CoreGraphics
import XCTest
@testable import TmuxMobile

final class TmuxScrollbackPlannerTests: XCTestCase {
    func testDirectTerminalScrollGestureOnlyEngagesVerticalDrags() {
        XCTAssertFalse(TerminalDirectScrollPolicy.shouldEngage(translation: .zero))
        XCTAssertFalse(TerminalDirectScrollPolicy.shouldEngage(translation: CGSize(width: 30, height: 12)))
        XCTAssertTrue(TerminalDirectScrollPolicy.shouldEngage(translation: CGSize(width: 4, height: 18)))
    }

    func testTmuxDirectScrollGestureInvertsFingerDirection() {
        let directLines = TerminalDirectScrollPolicy.lines(forFingerDelta: 24, velocity: 60)
        let tmuxLines = TerminalDirectScrollPolicy.tmuxLines(forFingerDelta: 24, velocity: 60)

        XCTAssertEqual(tmuxLines, -directLines, accuracy: 1e-9)
        XCTAssertLessThan(tmuxLines, 0)
    }

    func testUpwardSwipeEntersTmuxScrollbackBeforeLineScrolling() {
        let plan = TmuxScrollbackPlanner.plan(
            lines: -3,
            inScrollback: false,
            scrollbackLines: 0
        )

        XCTAssertEqual(plan.commands, [.enter])
        XCTAssertEqual(plan.finalScrollbackLines, TmuxScrollbackPlanner.enterSeedLines)
        XCTAssertTrue(plan.finalInScrollback)
    }

    func testDownwardSwipeAtLiveTailExitsTmuxScrollback() {
        let plan = TmuxScrollbackPlanner.plan(
            lines: 2,
            inScrollback: true,
            scrollbackLines: 2
        )

        XCTAssertEqual(plan.commands, [.lineDown, .lineDown, .exit])
        XCTAssertEqual(plan.finalScrollbackLines, 0)
        XCTAssertFalse(plan.finalInScrollback)
    }
}
