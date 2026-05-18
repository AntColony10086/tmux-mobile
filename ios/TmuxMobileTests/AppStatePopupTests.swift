import XCTest
@testable import TmuxMobile

@MainActor
final class AppStatePopupTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            let s = AppState.shared
            s.directShells.removeAll()
            s.warmTerminals.removeAll()
            s.activeKey = nil
            s.popupTerminal = nil
            s.popupActiveForTmuxId = nil
            s.arcPreviewKey = nil
        }
    }

    private func makeFakePopupTerminal() -> TerminalSession {
        TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: AppState.shared.config,
            password: ""
        )
    }

    func testClosePopupClearsBothFields() {
        let s = AppState.shared
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5
        s.closePopup()
        XCTAssertNil(s.popupTerminal)
        XCTAssertNil(s.popupActiveForTmuxId)
    }

    func testCollapseToListClosesPopup() {
        let s = AppState.shared
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5
        s.collapseToList()
        XCTAssertNil(s.popupTerminal)
        XCTAssertNil(s.activeKey)
    }

    func testEnterDifferentTmuxClosesPopup() {
        let s = AppState.shared
        s.warmTerminals[.tmux(5)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 5),
            config: s.config,
            password: ""
        )
        s.warmTerminals[.tmux(9)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 9),
            config: s.config,
            password: ""
        )
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5

        s.enter(.tmux(9))
        XCTAssertNil(s.popupTerminal)
        XCTAssertEqual(s.activeKey, .tmux(9))
    }

    func testEnterSameTmuxKeepsPopup() {
        let s = AppState.shared
        s.warmTerminals[.tmux(5)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 5),
            config: s.config,
            password: ""
        )
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5

        s.enter(.tmux(5))
        XCTAssertNotNil(s.popupTerminal)
    }

    func testDeactivatePopupHostClosesPopup() {
        let s = AppState.shared
        s.warmTerminals[.tmux(5)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 5),
            config: s.config,
            password: ""
        )
        s.activeKey = .tmux(5)
        s.popupTerminal = makeFakePopupTerminal()
        s.popupActiveForTmuxId = 5

        s.deactivate(.tmux(5))
        XCTAssertNil(s.popupTerminal)
    }
}
