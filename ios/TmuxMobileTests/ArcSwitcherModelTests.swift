import XCTest
@testable import TmuxMobile

final class ArcSwitcherModelTests: XCTestCase {
    private let keys: [WarmKey] = (0..<7).map { .tmux($0) }
    private let names: [String] = ["a", "b", "c", "d", "e", "f", "g"]

    // MARK: - baseIndex

    func testBaseIndexFromCurrentKey() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        XCTAssertEqual(model.baseIndex, 3)
    }

    func testBaseIndexZeroWhenCurrentNotFound() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(99))
        XCTAssertEqual(model.baseIndex, 0)
    }

    func testBaseIndexZeroWhenCurrentNil() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: nil)
        XCTAssertEqual(model.baseIndex, 0)
    }

    // MARK: - focusedIndex math

    func testZeroDragKeepsBaseFocused() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        XCTAssertEqual(model.focusedIndex(dragDy: 0), 3)
    }

    func testDragInsideDeadZoneKeepsBaseFocused() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        XCTAssertEqual(model.focusedIndex(dragDy: 40), 3)
        XCTAssertEqual(model.focusedIndex(dragDy: -40), 3)
        XCTAssertEqual(model.focusedIndex(dragDy: 45), 3, "boundary still neutral")
        XCTAssertEqual(model.focusedIndex(dragDy: -45), 3, "boundary still neutral")
    }

    func testFingerDownAdvancesFocus() {
        // deadZone = 45, dragYPerItem = 70 → 185pt down = (185-45)/70 = +2 shift.
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        XCTAssertEqual(model.focusedIndex(dragDy: 185), 5)
    }

    func testFingerUpRetreatsFocus() {
        // -185pt = (-185+45)/70 = -2 shift.
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        XCTAssertEqual(model.focusedIndex(dragDy: -185), 1)
    }

    func testFocusClampsAtUpperBound() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(5))
        XCTAssertEqual(model.focusedIndex(dragDy: 300), 6)
    }

    func testFocusClampsAtLowerBound() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(2))
        XCTAssertEqual(model.focusedIndex(dragDy: -300), 0)
    }

    func testFocusFloatIsContinuous() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        // 80pt = (80-45)/70 = +0.5 → float focus = 3.5
        XCTAssertEqual(model.focusedFloatIndex(dragDy: 80), 3.5, accuracy: 0.01)
        // -150pt = (-150+45)/70 = -1.5 → float focus = 1.5
        XCTAssertEqual(model.focusedFloatIndex(dragDy: -150), 1.5, accuracy: 0.01)
    }

    // MARK: - visibleItems

    func testVisibleItemsCenterOfList() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        let items = model.visibleItems(dragDy: 0)
        XCTAssertEqual(items.map(\.index), [0, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(items.first(where: { $0.index == 3 })?.slotOffset ?? .nan, 0, accuracy: 0.01)
    }

    func testVisibleItemsTruncateAtListStart() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(0))
        let items = model.visibleItems(dragDy: 0)
        XCTAssertEqual(items.map(\.index), [0, 1, 2, 3])
    }

    func testVisibleItemsTruncateAtListEnd() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(6))
        let items = model.visibleItems(dragDy: 0)
        XCTAssertEqual(items.map(\.index), [3, 4, 5, 6])
    }

    func testSlotOffsetsAreRelativeToFloatFocus() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        // 80pt past anchor = (80-45)/70 = +0.5 → float focus = 3.5
        let items = model.visibleItems(dragDy: 80)
        let focus = items.first { $0.index == 3 }
        XCTAssertNotNil(focus)
        XCTAssertEqual(focus!.slotOffset, -0.5, accuracy: 0.01)
        let above = items.first { $0.index == 4 }
        XCTAssertEqual(above?.slotOffset ?? 0, 0.5, accuracy: 0.01)
    }

    func testVisibleItemNameMatchesParallelArray() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        let items = model.visibleItems(dragDy: 0)
        for item in items {
            XCTAssertEqual(item.name, names[item.index])
        }
    }

    func testVisibleItemKeyMatchesParallelArray() {
        let model = ArcSwitcherModel(keys: keys, names: names, currentKey: .tmux(3))
        let items = model.visibleItems(dragDy: 0)
        for item in items {
            XCTAssertEqual(item.key, keys[item.index])
        }
    }

    // MARK: - Edge cases

    func testEmptyKeys() {
        let model = ArcSwitcherModel(keys: [], names: [], currentKey: nil)
        XCTAssertEqual(model.baseIndex, 0)
        XCTAssertEqual(model.focusedIndex(dragDy: 100), 0)
        XCTAssertTrue(model.visibleItems(dragDy: 0).isEmpty)
    }

    func testFewerKeysThanWindow() {
        let smallKeys = Array(keys.prefix(3))
        let smallNames = Array(names.prefix(3))
        let model = ArcSwitcherModel(keys: smallKeys, names: smallNames, currentKey: .tmux(1))
        let items = model.visibleItems(dragDy: 0)
        XCTAssertEqual(items.count, 3)
    }

    func testDirectKeyMixedWithTmuxFindsBaseIndex() {
        let mixed: [WarmKey] = [
            .tmux(0),
            .direct(UUID()),
            .tmux(2),
        ]
        let mixedNames = ["a", "b", "c"]
        let directKey = mixed[1]
        let model = ArcSwitcherModel(keys: mixed, names: mixedNames, currentKey: directKey)
        XCTAssertEqual(model.baseIndex, 1)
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
