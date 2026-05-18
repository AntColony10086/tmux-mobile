import XCTest
@testable import TmuxMobile

@MainActor
final class AppStateActivationTests: XCTestCase {
    // The shape we test here: directShells CRUD, key derivation,
    // collapseToList, deactivate-while-active-clears-active.
    // activate() itself spawns a real SSH connection so we don't test
    // it end-to-end here; we just verify the surrounding state
    // transitions via direct field manipulation.

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            let s = AppState.shared
            s.directShells.removeAll()
            s.warmTerminals.removeAll()
            s.activeKey = nil
        }
    }

    /// Note: `activationOrder` is `private(set)` and cannot be reset from
    /// tests. None of the current tests assert on its contents, so cross-
    /// test pollution is bounded. If a future test cares about activation
    /// order, expose a `resetForTesting()` helper on AppState.

    func testCreateDirectShellAppendsToList() {
        let s = AppState.shared
        let id = s.createDirectShell(name: "shell-1", cwd: nil)
        XCTAssertEqual(s.directShells.count, 1)
        XCTAssertEqual(s.directShells.first?.id, id)
        XCTAssertEqual(s.directShells.first?.name, "shell-1")
        XCTAssertNil(s.directShells.first?.initialCwd)
    }

    func testCreateDirectShellWithCwd() {
        let s = AppState.shared
        let id = s.createDirectShell(name: "log", cwd: "/var/log")
        XCTAssertEqual(s.directShells.first(where: { $0.id == id })?.initialCwd, "/var/log")
    }

    func testRemoveDirectShellRemovesEntry() {
        let s = AppState.shared
        let id = s.createDirectShell(name: "a", cwd: nil)
        s.removeDirectShell(id: id)
        XCTAssertTrue(s.directShells.isEmpty)
    }

    func testCollapseToListClearsActiveKey() {
        let s = AppState.shared
        s.activeKey = .tmux(5)
        s.collapseToList()
        XCTAssertNil(s.activeKey)
    }

    func testDeactivateClearsActiveKeyIfMatched() {
        let s = AppState.shared
        s.activeKey = .tmux(7)
        s.warmTerminals[.tmux(7)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 7),
            config: s.config,
            password: ""
        )
        s.deactivate(.tmux(7))
        XCTAssertNil(s.activeKey)
        XCTAssertNil(s.warmTerminals[.tmux(7)])
    }

    func testDeactivateOtherDoesNotClearActiveKey() {
        let s = AppState.shared
        s.activeKey = .tmux(3)
        s.warmTerminals[.tmux(3)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 3),
            config: s.config,
            password: ""
        )
        s.warmTerminals[.tmux(9)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 9),
            config: s.config,
            password: ""
        )
        s.deactivate(.tmux(9))
        XCTAssertEqual(s.activeKey, .tmux(3))
    }

    func testEnterUnactivatedKeyIsNoOp() {
        let s = AppState.shared
        s.enter(.tmux(11))  // not warm
        XCTAssertNil(s.activeKey)
    }

    func testIsWarmByWarmKey() {
        let s = AppState.shared
        XCTAssertFalse(s.isWarm(.tmux(1)))
        s.warmTerminals[.tmux(1)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 1),
            config: s.config,
            password: ""
        )
        XCTAssertTrue(s.isWarm(.tmux(1)))
        XCTAssertFalse(s.isWarm(.tmux(2)))
    }
}
