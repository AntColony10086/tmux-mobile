import XCTest
@testable import TmuxMobile

final class WarmKeyTests: XCTestCase {
    func testTmuxKeyEqualityBySessionId() {
        XCTAssertEqual(WarmKey.tmux(3), WarmKey.tmux(3))
        XCTAssertNotEqual(WarmKey.tmux(3), WarmKey.tmux(4))
    }

    func testDirectKeyEqualityByUuid() {
        let id = UUID()
        XCTAssertEqual(WarmKey.direct(id), WarmKey.direct(id))
        XCTAssertNotEqual(WarmKey.direct(UUID()), WarmKey.direct(UUID()))
    }

    func testTmuxAndDirectNeverEqualEvenWithSameNumeric() {
        XCTAssertNotEqual(WarmKey.tmux(0), WarmKey.direct(UUID()))
    }

    func testHashableUsableInDictionary() {
        var dict: [WarmKey: String] = [:]
        dict[.tmux(1)] = "tmux-1"
        dict[.direct(UUID())] = "direct"
        XCTAssertEqual(dict.count, 2)
    }

    func testTmuxSessionIdAccessor() {
        XCTAssertEqual(WarmKey.tmux(7).tmuxSessionId, 7)
        XCTAssertNil(WarmKey.direct(UUID()).tmuxSessionId)
    }

    func testDirectUuidAccessor() {
        let id = UUID()
        XCTAssertEqual(WarmKey.direct(id).directShellId, id)
        XCTAssertNil(WarmKey.tmux(0).directShellId)
    }

    func testIsTmuxIsDirect() {
        XCTAssertTrue(WarmKey.tmux(0).isTmux)
        XCTAssertFalse(WarmKey.tmux(0).isDirect)
        XCTAssertTrue(WarmKey.direct(UUID()).isDirect)
        XCTAssertFalse(WarmKey.direct(UUID()).isTmux)
    }
}
