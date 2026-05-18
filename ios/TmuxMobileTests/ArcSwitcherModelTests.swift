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

    // MARK: - baseIndex

    func testBaseIndexFromCurrentId() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.baseIndex, 3)
    }

    func testBaseIndexZeroWhenCurrentNotFound() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 99)
        XCTAssertEqual(model.baseIndex, 0)
    }

    // MARK: - focusedIndex math

    func testZeroDragKeepsBaseFocused() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedIndex(dragDy: 0), 3)
    }

    func testDragInsideDeadZoneKeepsBaseFocused() {
        // deadZone = 30pt → any |dy| ≤ 30 yields zero effective shift.
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedIndex(dragDy: 25), 3)
        XCTAssertEqual(model.focusedIndex(dragDy: -25), 3)
        XCTAssertEqual(model.focusedIndex(dragDy: 30), 3, "boundary still neutral")
        XCTAssertEqual(model.focusedIndex(dragDy: -30), 3, "boundary still neutral")
    }

    func testFingerDownAdvancesFocus() {
        // deadZone = 30, dragYPerItem = 50 → 130pt down = (130-30)/50 = +2 shift.
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedIndex(dragDy: 130), 5)
    }

    func testFingerUpRetreatsFocus() {
        // -130pt = (-130+30)/50 = -2 shift.
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedIndex(dragDy: -130), 1)
    }

    func testFocusClampsAtUpperBound() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 5)
        // 5 + (300-30)/50 = 10.4, clamped to 6.
        XCTAssertEqual(model.focusedIndex(dragDy: 300), 6)
    }

    func testFocusClampsAtLowerBound() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 2)
        // 2 + (-300+30)/50 = -3.4, clamped to 0.
        XCTAssertEqual(model.focusedIndex(dragDy: -300), 0)
    }

    func testFocusFloatIsContinuous() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        // 55pt = (55-30)/50 = +0.5 → float focus = 3.5
        XCTAssertEqual(model.focusedFloatIndex(dragDy: 55), 3.5, accuracy: 0.01)
        // -105pt = (-105+30)/50 = -1.5 → float focus = 1.5
        XCTAssertEqual(model.focusedFloatIndex(dragDy: -105), 1.5, accuracy: 0.01)
    }

    // MARK: - visibleItems

    func testVisibleItemsCenterOfList() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        let items = model.visibleItems(dragDy: 0)
        // Half-window = 3, so 7 items visible (idx 0..6 all fit in this case).
        XCTAssertEqual(items.map(\.index), [0, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(items.first(where: { $0.index == 3 })?.slotOffset ?? .nan, 0, accuracy: 0.01)
    }

    func testVisibleItemsTruncateAtListStart() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 0)
        let items = model.visibleItems(dragDy: 0)
        // Focus = 0, half-window = 3, so visible = 0..3 (above-start is clipped).
        XCTAssertEqual(items.map(\.index), [0, 1, 2, 3])
    }

    func testVisibleItemsTruncateAtListEnd() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 6)
        let items = model.visibleItems(dragDy: 0)
        XCTAssertEqual(items.map(\.index), [3, 4, 5, 6])
    }

    func testSlotOffsetsAreRelativeToFloatFocus() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        // 55pt past anchor = (55-30)/50 = +0.5 → float focus = 3.5
        let items = model.visibleItems(dragDy: 55)
        let focus = items.first { $0.index == 3 }
        XCTAssertNotNil(focus)
        XCTAssertEqual(focus!.slotOffset, -0.5, accuracy: 0.01)
        let above = items.first { $0.index == 4 }
        XCTAssertEqual(above?.slotOffset ?? 0, 0.5, accuracy: 0.01)
    }

    // MARK: - Edge cases

    func testEmptySessions() {
        let model = ArcSwitcherModel(sessions: [], currentId: 0)
        XCTAssertEqual(model.baseIndex, 0)
        XCTAssertEqual(model.focusedIndex(dragDy: 100), 0)
        XCTAssertTrue(model.visibleItems(dragDy: 0).isEmpty)
    }

    func testFewerSessionsThanWindow() {
        let small = Array(sessions.prefix(3))
        let model = ArcSwitcherModel(sessions: small, currentId: 1)
        let items = model.visibleItems(dragDy: 0)
        XCTAssertEqual(items.count, 3)
    }

    // MARK: - Pure helpers

    func testAngleScalesWithSlotOffset() {
        XCTAssertEqual(ArcSwitcherModel.angle(forSlotOffset: 0), 0, accuracy: 0.01)
        XCTAssertEqual(ArcSwitcherModel.angle(forSlotOffset: -1), -25, accuracy: 0.01)
        XCTAssertEqual(ArcSwitcherModel.angle(forSlotOffset: 3), 75, accuracy: 0.01)
    }

    func testScaleIsMaxAtFocus() {
        XCTAssertEqual(ArcSwitcherModel.scale(forSlotOffset: 0),
                       ArcSwitcherModel.maxScale, accuracy: 0.01)
    }

    func testScaleIsMinAtEdge() {
        XCTAssertEqual(ArcSwitcherModel.scale(forSlotOffset: 3),
                       ArcSwitcherModel.minScale, accuracy: 0.01)
        XCTAssertEqual(ArcSwitcherModel.scale(forSlotOffset: -3),
                       ArcSwitcherModel.minScale, accuracy: 0.01)
    }

    func testOpacityIsFullAtFocus() {
        XCTAssertEqual(ArcSwitcherModel.opacity(forSlotOffset: 0), 1.0, accuracy: 0.01)
    }

    func testOpacityIsEdgeAtEdge() {
        XCTAssertEqual(ArcSwitcherModel.opacity(forSlotOffset: 3),
                       ArcSwitcherModel.edgeOpacity, accuracy: 0.01)
    }
}
