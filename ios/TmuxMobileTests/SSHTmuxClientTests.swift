import XCTest
import CoreGraphics
@testable import TmuxMobile

final class SSHTmuxClientTests: XCTestCase {
    func testParseSessionsLine() throws {
        let raw = "$0|main|1|3\n$2|build|0|1\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed, [
            TmuxSession(id: 0, name: "main", attached: true, windows: 3),
            TmuxSession(id: 2, name: "build", attached: false, windows: 1),
        ])
    }

    func testParseSessionsIncludesActivePaneBorderTitle() throws {
        let sep = SSHTmuxClient.sessionFieldSeparator
        let raw = "$1\(sep)infra\(sep)0\(sep)1\(sep)1\(sep)⠏ infra\(sep)codex\n"

        let parsed = SSHTmuxClient.parseSessions(raw)

        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].activePaneIndex, 1)
        XCTAssertEqual(parsed[0].activePaneTitle, "⠏ infra")
        XCTAssertEqual(parsed[0].activePaneCommand, "codex")
        XCTAssertEqual(parsed[0].paneBorderTitle, "[1] ⠏ infra")
        XCTAssertTrue(parsed[0].activePaneShowsActivity)
    }

    func testSessionListSeparatorIsPrintableForSSHExec() throws {
        XCTAssertFalse(SSHTmuxClient.sessionFieldSeparator.isEmpty)
        XCTAssertFalse(
            SSHTmuxClient.sessionFieldSeparator.unicodeScalars.contains { scalar in
                scalar.isASCII && scalar.value < 0x20
            }
        )
    }

    func testParseSessionsIgnoresBlankAndMalformed() throws {
        let raw = "\n$1|only-three-fields|0\n$3|good|1|2\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed, [
            TmuxSession(id: 3, name: "good", attached: true, windows: 2),
        ])
    }

    func testParseSessionsHandlesDashesInName() throws {
        let raw = "$10|my-session-with-dashes|1|5\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed.first?.name, "my-session-with-dashes")
        XCTAssertEqual(parsed.first?.windows, 5)
    }

    func testParseSessionsHandlesCRLFLineEndings() throws {
        // SSH exec channels commonly emit \r\n line endings; the parser must
        // strip them before converting the trailing field to Int.
        let raw = "$0|main|1|3\r\n$2|build|0|1\r\n"
        let parsed = SSHTmuxClient.parseSessions(raw)
        XCTAssertEqual(parsed, [
            TmuxSession(id: 0, name: "main", attached: true, windows: 3),
            TmuxSession(id: 2, name: "build", attached: false, windows: 1),
        ])
    }

    func testTmuxAttachBootstrapAttachesWithoutTTYProbe() throws {
        let command = TerminalSession.tmuxAttachBootstrapCommand(sessionId: 5)

        XCTAssertEqual(command, "exec tmux attach -t '$5'\n")
        XCTAssertFalse(command.contains("tty"))
        XCTAssertFalse(command.contains("tmuxmobile-tty"))
        XCTAssertFalse(command.contains("\u{1B}"))
        XCTAssertFalse(command.contains("\u{7}"))
    }

    func testPathPrefix() {
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("LC_ALL=C.UTF-8"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("LANG=C.UTF-8"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("/opt/homebrew/bin"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.contains("/usr/local/bin"))
        XCTAssertTrue(SSHTmuxClient.pathPrefix.hasSuffix(" "))
    }

    func testParsePanesLine() throws {
        let raw = "%1|0|0|80|24|1\n%2|80|0|80|24|0\n"
        let parsed = SSHTmuxClient.parsePanes(raw)
        XCTAssertEqual(parsed, [
            TmuxPaneGeometry(id: "%1", left: 0, top: 0, width: 80, height: 24, active: true),
            TmuxPaneGeometry(id: "%2", left: 80, top: 0, width: 80, height: 24, active: false),
        ])
    }

    func testParsePanesIgnoresBlankAndMalformed() throws {
        let raw = """

        %1|0|0|80|24
        $not-a-pane|0|0|80|24|1
        %bad|left|0|80|24|0
        %zero|0|0|0|24|0
        %3|0|24|160|24|0
        """
        let parsed = SSHTmuxClient.parsePanes(raw)
        XCTAssertEqual(parsed, [
            TmuxPaneGeometry(id: "%3", left: 0, top: 24, width: 160, height: 24, active: false),
        ])
    }

    func testParsePanesHandlesCRLFLineEndings() throws {
        let raw = "%1|0|0|80|24|1\r\n%2|0|24|80|24|0\r\n"
        let parsed = SSHTmuxClient.parsePanes(raw)
        XCTAssertEqual(parsed.map(\.id), ["%1", "%2"])
        XCTAssertTrue(parsed[0].active)
        XCTAssertFalse(parsed[1].active)
    }

    func testPaneHitTestLeftRightSplit() throws {
        let panes = [
            TmuxPaneGeometry(id: "%1", left: 0, top: 0, width: 80, height: 24, active: true),
            TmuxPaneGeometry(id: "%2", left: 80, top: 0, width: 80, height: 24, active: false),
        ]
        XCTAssertEqual(TmuxPaneGeometry.hitTest(col: 10, row: 5, panes: panes)?.id, "%1")
        XCTAssertEqual(TmuxPaneGeometry.hitTest(col: 80, row: 5, panes: panes)?.id, "%2")
    }

    func testPaneHitTestTopBottomSplit() throws {
        let panes = [
            TmuxPaneGeometry(id: "%1", left: 0, top: 0, width: 120, height: 20, active: false),
            TmuxPaneGeometry(id: "%2", left: 0, top: 20, width: 120, height: 20, active: true),
        ]
        XCTAssertEqual(TmuxPaneGeometry.hitTest(col: 100, row: 0, panes: panes)?.id, "%1")
        XCTAssertEqual(TmuxPaneGeometry.hitTest(col: 100, row: 20, panes: panes)?.id, "%2")
    }

    func testPaneHitTestUsesExclusiveRightAndBottomEdges() throws {
        let panes = [
            TmuxPaneGeometry(id: "%1", left: 10, top: 5, width: 20, height: 10, active: true),
        ]
        XCTAssertEqual(TmuxPaneGeometry.hitTest(col: 10, row: 5, panes: panes)?.id, "%1")
        XCTAssertNil(TmuxPaneGeometry.hitTest(col: 30, row: 5, panes: panes))
        XCTAssertNil(TmuxPaneGeometry.hitTest(col: 10, row: 15, panes: panes))
        XCTAssertNil(TmuxPaneGeometry.hitTest(col: 9, row: 5, panes: panes))
        XCTAssertNil(TmuxPaneGeometry.hitTest(col: 10, row: 4, panes: panes))
    }

    func testPaneHitTestDoesNotPreferActivePane() throws {
        let panes = [
            TmuxPaneGeometry(id: "%1", left: 0, top: 0, width: 80, height: 24, active: true),
            TmuxPaneGeometry(id: "%2", left: 80, top: 0, width: 80, height: 24, active: false),
        ]
        XCTAssertEqual(TmuxPaneGeometry.hitTest(col: 100, row: 5, panes: panes)?.id, "%2")
    }

    func testPaneSelectionDecisionSkipsActivePane() throws {
        let active = TmuxPaneGeometry(id: "%1", left: 0, top: 0, width: 80, height: 24, active: true)
        XCTAssertFalse(TmuxPaneSelectionDecision.shouldIssueSelect(
            target: active,
            lastSelectedPaneId: nil,
            lastSelectAt: nil,
            now: Date(timeIntervalSince1970: 1_000)
        ))
    }

    func testPaneSelectionDecisionDebouncesRepeatedInactivePane() throws {
        let pane = TmuxPaneGeometry(id: "%2", left: 80, top: 0, width: 80, height: 24, active: false)
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertFalse(TmuxPaneSelectionDecision.shouldIssueSelect(
            target: pane,
            lastSelectedPaneId: "%2",
            lastSelectAt: now.addingTimeInterval(-0.10),
            now: now
        ))
        XCTAssertTrue(TmuxPaneSelectionDecision.shouldIssueSelect(
            target: pane,
            lastSelectedPaneId: "%2",
            lastSelectAt: now.addingTimeInterval(-0.50),
            now: now
        ))
    }

    func testPaneSelectionDecisionAllowsDifferentPaneDuringDebounce() throws {
        let pane = TmuxPaneGeometry(id: "%3", left: 0, top: 24, width: 160, height: 24, active: false)
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertTrue(TmuxPaneSelectionDecision.shouldIssueSelect(
            target: pane,
            lastSelectedPaneId: "%2",
            lastSelectAt: now,
            now: now
        ))
    }

    func testTerminalTapMapperMapsCellsAndRejectsOutsideBounds() throws {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)

        XCTAssertEqual(
            TerminalTapMapper.cellCoordinate(
                point: CGPoint(x: 0, y: 0),
                bounds: bounds,
                cols: 100,
                rows: 50
            ),
            TerminalCellCoordinate(col: 0, row: 0)
        )
        XCTAssertEqual(
            TerminalTapMapper.cellCoordinate(
                point: CGPoint(x: 100, y: 50),
                bounds: bounds,
                cols: 100,
                rows: 50
            ),
            TerminalCellCoordinate(col: 50, row: 25)
        )
        XCTAssertEqual(
            TerminalTapMapper.cellCoordinate(
                point: CGPoint(x: 199.9, y: 99.9),
                bounds: bounds,
                cols: 100,
                rows: 50
            ),
            TerminalCellCoordinate(col: 99, row: 49)
        )
        XCTAssertNil(TerminalTapMapper.cellCoordinate(
            point: CGPoint(x: 200, y: 50),
            bounds: bounds,
            cols: 100,
            rows: 50
        ))
        XCTAssertNil(TerminalTapMapper.cellCoordinate(
            point: CGPoint(x: 100, y: 100),
            bounds: bounds,
            cols: 100,
            rows: 50
        ))
        XCTAssertNil(TerminalTapMapper.cellCoordinate(
            point: CGPoint(x: -0.1, y: 50),
            bounds: bounds,
            cols: 100,
            rows: 50
        ))
    }

    func testGestureAwareScrollViewMapsVisibleTapToScrollContentPoint() throws {
        XCTAssertEqual(
            GestureAwareScrollPointMapper.contentPoint(
                locationInScrollView: CGPoint(x: 40, y: 90),
                contentOffset: CGPoint(x: 0, y: 120)
            ),
            CGPoint(x: 40, y: 210)
        )
    }

    func testGestureAwareScrollViewMapsHorizontalContentOffsetToo() throws {
        XCTAssertEqual(
            GestureAwareScrollPointMapper.contentPoint(
                locationInScrollView: CGPoint(x: 40, y: 90),
                contentOffset: CGPoint(x: 12, y: 120)
            ),
            CGPoint(x: 52, y: 210)
        )
    }

    func testGestureAwareLongPressPolicyCancelsOnlyCancelledOrFailedStates() throws {
        XCTAssertTrue(
            GestureAwareLongPressStatePolicy.shouldCancelVoiceOverlay(for: .cancelled)
        )
        XCTAssertTrue(
            GestureAwareLongPressStatePolicy.shouldCancelVoiceOverlay(for: .failed)
        )
        XCTAssertFalse(
            GestureAwareLongPressStatePolicy.shouldCancelVoiceOverlay(for: .ended),
            "A normal release is handled by the ended path because it may send or open the review editor"
        )
        XCTAssertFalse(
            GestureAwareLongPressStatePolicy.shouldCancelVoiceOverlay(for: .began)
        )
        XCTAssertFalse(
            GestureAwareLongPressStatePolicy.shouldCancelVoiceOverlay(for: .changed)
        )
    }

    func testVoiceLongPressCancellationPolicyDoesNotTreatNormalEndedCleanupAsCancel() throws {
        XCTAssertFalse(
            VoiceLongPressCancellationPolicy.shouldDismissWithoutCommit(
                ended: true,
                cancelled: false
            ),
            "Normal release may send/open the editor; later nil cleanup must not be interpreted as cancellation"
        )
        XCTAssertTrue(
            VoiceLongPressCancellationPolicy.shouldDismissWithoutCommit(
                ended: false,
                cancelled: true
            )
        )
        XCTAssertFalse(
            VoiceLongPressCancellationPolicy.shouldDismissWithoutCommit(
                ended: true,
                cancelled: true
            ),
            "Ended wins over cancellation so the normal release path is not retroactively cancelled"
        )
    }

    func testTextEditorRequestPolicyOnlyAllowsTerminalTargets() throws {
        XCTAssertTrue(TextEditorRequestPolicy.shouldOpenTerminalEditor(for: .tmux(1)))
        XCTAssertTrue(TextEditorRequestPolicy.shouldOpenTerminalEditor(for: .direct(UUID())))
        XCTAssertFalse(
            TextEditorRequestPolicy.shouldOpenTerminalEditor(for: .browser(UUID())),
            "File-browser cards have no PTY send target, so they must not open the terminal text editor"
        )
    }

    func testVoiceCommitTargetSnapshotPolicyKeepsNilTargetExplicit() throws {
        let noTarget = VoiceCommitTargetSnapshotPolicy.snapshot(
            currentKey: nil,
            isPopup: false
        )

        XCTAssertNil(noTarget.key)
        XCTAssertEqual(
            noTarget.isPopupArgument,
            false,
            "A nil target captured when editing starts must remain explicit so Send cannot fall through to a later active session"
        )

        let tmux = VoiceCommitTargetSnapshotPolicy.snapshot(
            currentKey: .tmux(1),
            isPopup: false
        )
        XCTAssertEqual(tmux.key, .tmux(1))
        XCTAssertEqual(tmux.isPopupArgument, false)

        let popup = VoiceCommitTargetSnapshotPolicy.snapshot(
            currentKey: .tmux(1),
            isPopup: true
        )
        XCTAssertEqual(popup.key, .tmux(1))
        XCTAssertEqual(popup.isPopupArgument, true)
    }

    func testSessionListHitTesterDoesNotDoubleApplyScrollOffset() throws {
        // GestureAwareScrollView tap callbacks use scroll-content coordinates.
        let scrollOffsetY: CGFloat = 120
        let visibleTapY: CGFloat = 90
        let scrollContentTap = GestureAwareScrollPointMapper.contentPoint(
            locationInScrollView: CGPoint(x: 20, y: visibleTapY),
            contentOffset: CGPoint(x: 0, y: scrollOffsetY)
        )

        XCTAssertEqual(
            SessionListHitTester.rowIndex(
                fromScrollContentPoint: scrollContentTap,
                topPadding: 60,
                rowHeight: 62
            ),
            2
        )
    }

    func testSessionListHitTesterRejectsChromeAndBadGeometry() throws {
        XCTAssertNil(SessionListHitTester.rowIndex(
            fromScrollContentPoint: CGPoint(x: 20, y: 59.9),
            topPadding: 60,
            rowHeight: 62
        ))
        XCTAssertNil(SessionListHitTester.rowIndex(
            fromScrollContentPoint: CGPoint(x: 20, y: 100),
            topPadding: 60,
            rowHeight: 0
        ))
    }

}
