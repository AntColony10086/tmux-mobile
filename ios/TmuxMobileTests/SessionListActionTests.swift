import CoreGraphics
import XCTest
@testable import TmuxMobile

final class SessionListActionTests: XCTestCase {
    func testSessionListRowTapEntersRows() {
        let tmux = DrawerEntry.tmux(TmuxSession(id: 7, name: "infra", attached: false, windows: 1))
        let browserID = UUID()
        let browser = DrawerEntry.browser(BrowserSession(id: browserID, name: "files", startingPath: "/tmp"))

        XCTAssertEqual(SessionListTapAction.action(for: tmux), .enter(.tmux(7)))
        XCTAssertEqual(SessionListTapAction.action(for: browser), .enter(.browser(browserID)))
    }

    func testSessionListLongPressRenamesRows() {
        let tmux = DrawerEntry.tmux(TmuxSession(id: 7, name: "infra", attached: false, windows: 1))
        let direct = DrawerEntry.direct(DirectShell(id: UUID(), name: "ssh", initialCwd: nil))
        let browser = DrawerEntry.browser(BrowserSession(id: UUID(), name: "files", startingPath: "/tmp"))

        XCTAssertEqual(SessionListLongPressAction.action(for: tmux), .rename)
        XCTAssertEqual(SessionListLongPressAction.action(for: direct), .rename)
        XCTAssertEqual(SessionListLongPressAction.action(for: browser), .rename)
    }

    func testSessionListTrailingSwipeOnlyDeletesRows() {
        XCTAssertEqual(
            SessionListTrailingSwipeAction.visibleActions(for: .tmux(7)).map(\.accessibilityLabel),
            ["删除"]
        )
        XCTAssertEqual(
            SessionListTrailingSwipeAction.visibleActions(for: .browser(UUID())).map(\.accessibilityLabel),
            ["删除"]
        )
    }

    func testSessionListTrailingSwipeDeleteHitPolicyRequiresFullyOpenAction() {
        XCTAssertEqual(
            SessionListTrailingSwipeHitPolicy.actionRevealOffset(offset: 0, actionWidth: 78),
            78
        )
        XCTAssertEqual(
            SessionListTrailingSwipeHitPolicy.actionRevealOffset(offset: -20, actionWidth: 78),
            58
        )
        XCTAssertEqual(
            SessionListTrailingSwipeHitPolicy.actionRevealOffset(offset: -78, actionWidth: 78),
            0
        )

        XCTAssertFalse(SessionListTrailingSwipeHitPolicy.isActionVisible(offset: 0))
        XCTAssertTrue(SessionListTrailingSwipeHitPolicy.isActionVisible(offset: -20))
        XCTAssertFalse(
            SessionListTrailingSwipeHitPolicy.isActionInteractive(offset: -20, actionWidth: 78)
        )
        XCTAssertTrue(
            SessionListTrailingSwipeHitPolicy.isActionInteractive(offset: -78, actionWidth: 78)
        )
    }

    func testSessionListTapClosesOrDeletesBeforeEnteringWhenDeleteIsRevealed() {
        let entry = DrawerEntry.tmux(TmuxSession(id: 7, name: "infra", attached: false, windows: 1))

        XCTAssertEqual(
            SessionListTapAction.action(
                for: entry,
                revealedEntryID: .tmux(7),
                contentX: 330,
                containerWidth: 390,
                deleteActionWidth: SessionListSwipeMetrics.deleteActionWidth
            ),
            .delete(.tmux(7))
        )
        XCTAssertEqual(
            SessionListTapAction.action(
                for: entry,
                revealedEntryID: .tmux(7),
                contentX: 120,
                containerWidth: 390,
                deleteActionWidth: SessionListSwipeMetrics.deleteActionWidth
            ),
            .closeReveal
        )
        XCTAssertEqual(
            SessionListTapAction.action(
                for: entry,
                revealedEntryID: .tmux(8),
                contentX: 120,
                containerWidth: 390,
                deleteActionWidth: SessionListSwipeMetrics.deleteActionWidth
            ),
            .closeReveal
        )
    }

    func testSessionListHomeStateMakesEmptyListVisible() {
        XCTAssertEqual(
            SessionListHomeState.statusText(entryCount: 0, connection: .connected),
            "暂无会话"
        )
        XCTAssertEqual(
            SessionListHomeState.statusText(entryCount: 0, connection: .connecting),
            "正在连接"
        )
        XCTAssertEqual(
            SessionListHomeState.statusText(entryCount: 0, connection: .disconnected),
            "未连接"
        )
        XCTAssertEqual(
            SessionListHomeState.statusText(entryCount: 5, connection: .connected),
            "5 个会话"
        )
    }

    func testSessionListStatusKindUsesPaneActivityWithoutWarmState() {
        let running = DrawerEntry.tmux(TmuxSession(
            id: 1,
            name: "infra",
            attached: false,
            windows: 1,
            activePaneIndex: 1,
            activePaneTitle: "⠏ infra",
            activePaneCommand: "codex"
        ))
        let idle = DrawerEntry.tmux(TmuxSession(
            id: 2,
            name: "shell",
            attached: false,
            windows: 1,
            activePaneIndex: 1,
            activePaneTitle: "shell",
            activePaneCommand: "bash"
        ))
        let direct = DrawerEntry.direct(DirectShell(id: UUID(), name: "ssh", initialCwd: nil))
        let browser = DrawerEntry.browser(BrowserSession(id: UUID(), name: "files", startingPath: "/tmp"))

        XCTAssertEqual(SessionListStatusKind.kind(for: running), .running)
        XCTAssertEqual(SessionListStatusKind.kind(for: idle), .tmux)
        XCTAssertEqual(SessionListStatusKind.kind(for: direct), .direct)
        XCTAssertEqual(SessionListStatusKind.kind(for: browser), .browser)
    }

    func testDrawerKeyboardMovesTerminalInsteadOfResizingIt() {
        XCTAssertEqual(
            DrawerKeyboardLiftPolicy.lift(
                keyboardHeight: 280,
                drawerExpanded: true,
                terminalIsFirstResponder: true
            ),
            280
        )
        XCTAssertEqual(
            DrawerKeyboardLiftPolicy.lift(
                keyboardHeight: 280,
                drawerExpanded: false,
                terminalIsFirstResponder: true
            ),
            0
        )
        XCTAssertEqual(
            DrawerKeyboardLiftPolicy.lift(
                keyboardHeight: 280,
                drawerExpanded: true,
                terminalIsFirstResponder: false
            ),
            0
        )
    }

}
