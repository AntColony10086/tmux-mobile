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

    func testFingerDownAdvancesFocus() {
        // dragYPerItem = 30pt → 60pt down should shift focus by +2.
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedIndex(dragDy: 60), 5)
    }

    func testFingerUpRetreatsFocus() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedIndex(dragDy: -60), 1)
    }

    func testFocusClampsAtUpperBound() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 5)
        // 5 + 5 = 10, clamped to 6.
        XCTAssertEqual(model.focusedIndex(dragDy: 150), 6)
    }

    func testFocusClampsAtLowerBound() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 2)
        XCTAssertEqual(model.focusedIndex(dragDy: -150), 0)
    }

    func testFocusFloatIsContinuous() {
        let model = ArcSwitcherModel(sessions: sessions, currentId: 3)
        XCTAssertEqual(model.focusedFloatIndex(dragDy: 15), 3.5, accuracy: 0.01)
        XCTAssertEqual(model.focusedFloatIndex(dragDy: -45), 1.5, accuracy: 0.01)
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
        let items = model.visibleItems(dragDy: 15)  // float focus = 3.5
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
