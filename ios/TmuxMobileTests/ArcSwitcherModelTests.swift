import XCTest
@testable import TmuxMobile

final class ArcSwitcherModelTests: XCTestCase {
    private let sessions = [
        TmuxSession(id: 0, name: "a", attached: false, windows: 1),
        TmuxSession(id: 1, name: "b", attached: false, windows: 1),
        TmuxSession(id: 2, name: "c", attached: false, windows: 1),
        TmuxSession(id: 3, name: "d", attached: false, windows: 1),
        TmuxSession(id: 4, name: "e", attached: false, windows: 1),
        TmuxSession(id: 5, name: "f", attached: false, windows: 1),
        TmuxSession(id: 6, name: "g", attached: false, windows: 1),
    ]

    func testWindowSizeIsAtMostFive() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertLessThanOrEqual(model.visibleSessions.count, 5)
    }

    func testWindowCentersOnCurrent() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.visibleSessions.map(\.id), [1, 2, 3, 4, 5])
    }

    func testWindowClampsLeftWhenCurrentNearStart() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 0)
        XCTAssertEqual(model.visibleSessions.map(\.id), [0, 1, 2, 3, 4])
    }

    func testWindowClampsRightWhenCurrentNearEnd() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 6)
        XCTAssertEqual(model.visibleSessions.map(\.id), [2, 3, 4, 5, 6])
    }

    func testScrollUpAdvancesWindow() {
        var model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        model.scroll(by: 1)
        XCTAssertEqual(model.visibleSessions.map(\.id), [2, 3, 4, 5, 6])
    }

    func testScrollDownAdvancesWindow() {
        var model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        model.scroll(by: -1)
        XCTAssertEqual(model.visibleSessions.map(\.id), [0, 1, 2, 3, 4])
    }

    func testScrollClampsAtEnds() {
        var model = ArcSwitcherModel(sessions: sessions, currentId: 0)
        model.scroll(by: -5)
        XCTAssertEqual(model.visibleSessions.first?.id, 0)
    }

    func testFocusedIndexFromAngle() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.indexForAngle(degrees: -60), 0)
        XCTAssertEqual(model.indexForAngle(degrees: -30), 1)
        XCTAssertEqual(model.indexForAngle(degrees: 0), 2)
        XCTAssertEqual(model.indexForAngle(degrees: 30), 3)
        XCTAssertEqual(model.indexForAngle(degrees: 60), 4)
        XCTAssertEqual(model.indexForAngle(degrees: -100), 0)
        XCTAssertEqual(model.indexForAngle(degrees: 100), 4)
    }

    func testAngleForIndex() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.angleForIndex(0), -60, accuracy: 0.01)
        XCTAssertEqual(model.angleForIndex(2), 0, accuracy: 0.01)
        XCTAssertEqual(model.angleForIndex(4), 60, accuracy: 0.01)
    }

    func testFewerThanFiveSessionsAllVisible() {
        let small = Array(sessions.prefix(3))
        let model = ArcSwitcherModel(sessions: small, currentId: 1)
        XCTAssertEqual(model.visibleSessions.count, 3)
    }

    func testEmptySessions() {
        let model = ArcSwitcherModel(sessions: [], currentId: 0)
        XCTAssertTrue(model.visibleSessions.isEmpty)
    }
}
