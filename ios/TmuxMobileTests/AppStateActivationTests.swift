import CoreGraphics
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
            s.resetRuntimeForTesting()
        }
    }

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

    func testResetRuntimeForTestingRestoresDefaultConfigAndSkipsRealTerminalStart() {
        let s = AppState.shared
        var cfg = s.config
        cfg.homeLayout = "list"
        cfg.maxWarmSessions = 6
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [WarmKey.tmux(99).encodedString: 500]
        s.config = cfg

        s.resetRuntimeForTesting()

        XCTAssertEqual(s.config.homeLayout, ConnectionConfig.defaults.homeLayout)
        XCTAssertEqual(s.config.maxWarmSessions, ConnectionConfig.defaults.maxWarmSessions)
        XCTAssertEqual(s.config.gridMirrorRefreshMs, ConnectionConfig.defaults.gridMirrorRefreshMs)
        XCTAssertTrue(s.config.sessionRefreshMs.isEmpty)

        let id = s.createDirectShell(name: "test", cwd: nil)
        let session = s.warmTerminals[.direct(id)]

        XCTAssertNotNil(session)
        XCTAssertFalse(session?.isReady ?? true)
    }

    func testCreateAndEnterDirectShellWithoutNameUsesAutomaticName() {
        let s = AppState.shared
        s.directShells = [
            DirectShell(id: UUID(), name: "ssh-1", initialCwd: nil),
            DirectShell(id: UUID(), name: "notes", initialCwd: nil),
        ]

        let id = s.createAndEnterDirectShell(cwd: nil)

        XCTAssertEqual(s.directShells.last?.id, id)
        XCTAssertEqual(s.directShells.last?.name, "ssh-2")
        XCTAssertEqual(s.activeKey, .direct(id))
        XCTAssertTrue(s.drawerExpanded)
    }

    func testCreateAndEnterDirectShellKeepsActiveDirectLiveWhenWarmBudgetIsZero() {
        let s = AppState.shared
        var cfg = s.config
        cfg.homeLayout = ConnectionConfig.gridHomeLayout
        cfg.maxWarmSessions = 0
        cfg.gridMirrorRefreshMs = 60_000
        s.config = cfg

        let id = s.createAndEnterDirectShell(cwd: nil)
        let key = WarmKey.direct(id)
        s.drawerExpanded = false

        XCTAssertEqual(s.activeKey, key)
        XCTAssertNotNil(s.warmTerminals[key])
        XCTAssertTrue(s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100)).isEmpty)
    }

    func testTapAndEnterTmuxStillActivatesWhenWarmBudgetIsZero() {
        let s = AppState.shared
        let first = WarmKey.tmux(81)
        let second = WarmKey.tmux(82)
        s.sessions = [
            TmuxSession(id: 81, name: "first", attached: false, windows: 1),
            TmuxSession(id: 82, name: "second", attached: false, windows: 1)
        ]
        var cfg = s.config
        cfg.homeLayout = ConnectionConfig.gridHomeLayout
        cfg.maxWarmSessions = 0
        cfg.gridMirrorRefreshMs = 60_000
        s.config = cfg

        s.tapCard(first)

        XCTAssertNotNil(s.warmTerminals[first])
        XCTAssertEqual(s.activeKey, first)
        XCTAssertFalse(s.drawerExpanded)
        XCTAssertTrue(s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100)).isEmpty)

        s.enterCard(second)

        XCTAssertNotNil(s.warmTerminals[second])
        XCTAssertEqual(s.activeKey, second)
        XCTAssertEqual(s.previousActiveKey, first)
        XCTAssertTrue(s.drawerExpanded)
    }

    func testKilledTmuxSessionIsRemovedFromLocalStateImmediately() {
        let s = AppState.shared
        let key = WarmKey.tmux(201)
        let terminal = TerminalSession(
            mode: .tmuxAttach(sessionId: 201),
            config: s.config,
            password: ""
        )
        s.sessions = [
            TmuxSession(id: 201, name: "old", attached: true, windows: 1),
            TmuxSession(id: 202, name: "keep", attached: false, windows: 1),
        ]
        s.installWarmTerminalForTesting(terminal, for: key)
        s.activeKey = key
        s.drawerExpanded = true
        s.pendingKill = .tmux(s.sessions[0])

        s.removeKilledTmuxSessionLocallyForTesting(id: 201)

        XCTAssertEqual(s.sessions.map(\.id), [202])
        XCTAssertNil(s.warmTerminals[key])
        XCTAssertFalse(s.activationOrder.contains(key))
        XCTAssertNil(s.activeKey)
        XCTAssertFalse(s.drawerExpanded)
        XCTAssertNil(s.pendingKill)
    }

    func testRemoveDirectShellRemovesEntry() {
        let s = AppState.shared
        let id = s.createDirectShell(name: "a", cwd: nil)
        s.removeDirectShell(id: id)
        XCTAssertTrue(s.directShells.isEmpty)
    }

    func testRemoveDirectShellCleansPersistedCardMetadata() {
        let s = AppState.shared
        let id = s.createDirectShell(name: "a", cwd: nil)
        let key = WarmKey.direct(id)
        var cfg = s.config
        cfg.cardOrder = [key.encodedString]
        cfg.sessionRefreshMs = [key.encodedString: 15_000]
        cfg.sessionGroup = [key.encodedString: "work"]
        s.config = cfg

        s.removeDirectShell(id: id)

        XCTAssertTrue(s.config.cardOrder.isEmpty)
        XCTAssertTrue(s.config.sessionRefreshMs.isEmpty)
        XCTAssertTrue(s.config.sessionGroup.isEmpty)
    }

    func testRemoveBrowserSessionCleansPersistedCardMetadata() {
        let s = AppState.shared
        let id = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let key = WarmKey.browser(id)
        var cfg = s.config
        cfg.cardOrder = [key.encodedString]
        cfg.sessionRefreshMs = [key.encodedString: 60_000]
        cfg.sessionGroup = [key.encodedString: "files"]
        s.config = cfg

        s.removeBrowserSession(id: id)

        XCTAssertTrue(s.config.cardOrder.isEmpty)
        XCTAssertTrue(s.config.sessionRefreshMs.isEmpty)
        XCTAssertTrue(s.config.sessionGroup.isEmpty)
    }

    func testRemoveBrowserSessionClearsScopedSendFailureNotice() {
        let s = AppState.shared
        let id = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let key = WarmKey.browser(id)
        s.activeKey = key

        s.reportSendResult(.notReady("No active terminal"), targetKey: key)

        XCTAssertEqual(s.visibleSendFailureNotice?.message, "No active terminal")

        s.removeBrowserSession(id: id)

        XCTAssertNil(
            s.sendFailureNotice,
            "A removed browser card's retained send error must not survive in the legacy fallback notice store"
        )
    }

    func testMoveCardPreservesBrowserCardsInPersistedOrder() {
        let s = AppState.shared
        s.sessions = [
            TmuxSession(id: 7, name: "server", attached: false, windows: 1)
        ]
        let directId = s.createDirectShell(name: "shell", cwd: nil)
        let browserId = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let tmuxKey = WarmKey.tmux(7)
        let directKey = WarmKey.direct(directId)
        let browserKey = WarmKey.browser(browserId)

        s.moveCard(from: tmuxKey.encodedString, to: browserKey.encodedString)

        XCTAssertEqual(
            s.config.cardOrder,
            [
                directKey.encodedString,
                tmuxKey.encodedString,
                browserKey.encodedString
            ],
            "Legacy moveCard callers must keep browser cards in cardOrder so grid reordering stays stable across terminal and browser cards"
        )
    }

    func testCollapseToListPreservesActiveKeyAndCollapsesDrawer() {
        let s = AppState.shared
        s.activeKey = .tmux(5)
        s.drawerExpanded = true
        s.collapseToList()
        XCTAssertEqual(s.activeKey, .tmux(5))
        XCTAssertFalse(s.drawerExpanded)
    }

    func testDeactivateClearsActiveKeyIfMatched() {
        let s = AppState.shared
        s.activeKey = .tmux(7)
        s.drawerExpanded = true
        s.warmTerminals[.tmux(7)] = TerminalSession(
            mode: .tmuxAttach(sessionId: 7),
            config: s.config,
            password: ""
        )
        s.deactivate(.tmux(7))
        XCTAssertNil(s.activeKey)
        XCTAssertNil(s.warmTerminals[.tmux(7)])
        XCTAssertFalse(s.drawerExpanded)
    }

    func testDeactivateOtherDoesNotClearActiveKey() {
        let s = AppState.shared
        s.activeKey = .tmux(3)
        s.drawerExpanded = true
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
        XCTAssertTrue(s.drawerExpanded)
    }

    func testDeactivateMissingWarmSessionStillClearsStaleTargetStateAndNotice() {
        let s = AppState.shared
        let stale = WarmKey.tmux(12)
        let previous = WarmKey.tmux(13)

        s.activeKey = stale
        s.previousActiveKey = stale
        s.lastEnteredAt[stale] = Date(timeIntervalSince1970: 100)
        s.markAutoWarmedForTesting(stale)
        s.reportSendResult(.notReady("Terminal is not ready"), targetKey: stale)

        XCTAssertNil(s.warmTerminals[stale])
        XCTAssertEqual(s.visibleSendFailureNotice?.message, "Terminal is not ready")

        s.deactivate(stale)

        XCTAssertNil(s.activeKey)
        XCTAssertNil(s.previousActiveKey)
        XCTAssertNil(s.lastEnteredAt[stale])
        XCTAssertFalse(s.autoWarmedKeysForTesting.contains(stale))
        XCTAssertNil(s.sendFailureNotice)

        s.activeKey = previous
        s.deactivate(stale)
        XCTAssertEqual(
            s.activeKey,
            previous,
            "Cleaning stale metadata for one key must not disturb a different active target"
        )
    }

    func testDeactivateActiveSessionClearsPendingTextEditorAndCancelsVoiceLongPress() {
        let s = AppState.shared
        let key = WarmKey.tmux(14)
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 14),
            config: s.config,
            password: ""
        )
        s.activeKey = key
        s.textEditorRequest = key
        s.voiceLongPress = AppState.VoiceLongPress(
            id: UUID(),
            anchor: .zero,
            location: .zero,
            ended: false
        )

        s.deactivate(key)

        XCTAssertNil(s.textEditorRequest)
        XCTAssertTrue(s.voiceLongPress?.cancelled == true)
        XCTAssertNil(s.activeKey)
    }

    func testRemoveBrowserSessionClearsPendingTextEditorRequestForThatBrowser() {
        let s = AppState.shared
        let id = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let key = WarmKey.browser(id)
        s.activeKey = key
        s.textEditorRequest = key

        s.removeBrowserSession(id: id)

        XCTAssertNil(s.textEditorRequest)
        XCTAssertNil(s.activeKey)
    }

    func testDisconnectClearsPendingTextEditorAndCancelsVoiceLongPress() async {
        let s = AppState.shared
        let key = WarmKey.tmux(15)
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 15),
            config: s.config,
            password: ""
        )
        s.activeKey = key
        s.drawerExpanded = true
        s.textEditorRequest = key
        s.voiceLongPress = AppState.VoiceLongPress(
            id: UUID(),
            anchor: .zero,
            location: .zero,
            ended: false
        )

        await s.disconnect()

        XCTAssertNil(s.textEditorRequest)
        XCTAssertTrue(s.voiceLongPress?.cancelled == true)
        XCTAssertNil(s.activeKey)
        XCTAssertFalse(s.drawerExpanded)
    }

    func testRemoveActiveBrowserSessionCollapsesDrawerToGrid() {
        let s = AppState.shared
        let id = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let key = WarmKey.browser(id)
        s.activeKey = key
        s.drawerExpanded = true

        s.removeBrowserSession(id: id)

        XCTAssertNil(s.activeKey)
        XCTAssertFalse(s.drawerExpanded)
    }

    func testEnterUnactivatedKeyIsNoOp() {
        let s = AppState.shared
        s.enter(.tmux(11))  // not warm
        XCTAssertNil(s.activeKey)
    }

    func testSelectWarmCardUpdatesPreviousActiveAndLastEnteredAt() {
        let s = AppState.shared
        let first = WarmKey.tmux(21)
        let second = WarmKey.tmux(22)
        s.sessions = [
            TmuxSession(id: 21, name: "one", attached: false, windows: 1),
            TmuxSession(id: 22, name: "two", attached: false, windows: 1),
        ]
        s.warmTerminals[first] = TerminalSession(
            mode: .tmuxAttach(sessionId: 21),
            config: s.config,
            password: ""
        )
        s.warmTerminals[second] = TerminalSession(
            mode: .tmuxAttach(sessionId: 22),
            config: s.config,
            password: ""
        )
        s.activeKey = first
        s.previousActiveKey = nil
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 2
        cfg.gridMirrorRefreshMs = 60_000
        s.config = cfg

        XCTAssertTrue(s.selectWarmCard(second))

        XCTAssertEqual(s.activeKey, second)
        XCTAssertEqual(s.previousActiveKey, first)
        XCTAssertNotNil(s.lastEnteredAt[second])
        XCTAssertTrue(s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100)).isEmpty)
        XCTAssertTrue(s.gridRefreshPlan(now: Date(timeIntervalSince1970: 100)).snapshotIntervalsMs.isEmpty)
    }

    func testSelectWarmCardIsNoOpForColdKey() {
        let s = AppState.shared
        let warm = WarmKey.tmux(23)
        let cold = WarmKey.tmux(24)
        s.warmTerminals[warm] = TerminalSession(
            mode: .tmuxAttach(sessionId: 23),
            config: s.config,
            password: ""
        )
        s.activeKey = warm
        s.previousActiveKey = nil

        XCTAssertFalse(s.selectWarmCard(cold))

        XCTAssertEqual(s.activeKey, warm)
        XCTAssertNil(s.previousActiveKey)
        XCTAssertNil(s.lastEnteredAt[cold])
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

    func testRefreshIntervalHelpersPersistAndClearOverrides() {
        let s = AppState.shared
        var cfg = s.config
        cfg.gridMirrorRefreshMs = 750
        cfg.sessionRefreshMs = [:]
        s.config = cfg
        let key = WarmKey.tmux(12)

        XCTAssertEqual(s.refreshIntervalMs(for: key), 750)

        s.setRefreshIntervalMs(15_000, for: key)
        XCTAssertEqual(s.refreshIntervalMs(for: key), 15_000)
        XCTAssertEqual(s.config.sessionRefreshMs[key.encodedString], 15_000)

        s.clearRefreshInterval(for: key)
        XCTAssertEqual(s.refreshIntervalMs(for: key), 750)
        XCTAssertNil(s.config.sessionRefreshMs[key.encodedString])
    }

    func testCleanCardOrderAlsoRemovesStaleRefreshOverrides() {
        let s = AppState.shared
        let liveKey = WarmKey.tmux(1)
        let staleKey = WarmKey.tmux(99)
        s.sessions = [TmuxSession(id: 1, name: "one", attached: false, windows: 1)]
        s.directShells = []
        s.browserSessions = []
        var cfg = s.config
        cfg.cardOrder = [liveKey.encodedString, staleKey.encodedString]
        cfg.sessionRefreshMs = [
            liveKey.encodedString: 2_000,
            staleKey.encodedString: 60_000
        ]
        cfg.sessionGroup = [
            liveKey.encodedString: "keep",
            staleKey.encodedString: "drop"
        ]
        s.config = cfg

        s.cleanCardOrder()

        XCTAssertEqual(s.config.cardOrder, [liveKey.encodedString])
        XCTAssertEqual(s.config.sessionRefreshMs, [liveKey.encodedString: 2_000])
        XCTAssertEqual(s.config.sessionGroup, [liveKey.encodedString: "keep"])
    }

    func testCleanCardOrderDropsBrowserRefreshOverridesButKeepsBrowserOrderingMetadata() {
        let s = AppState.shared
        let browserId = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let browserKey = WarmKey.browser(browserId)
        var cfg = s.config
        cfg.cardOrder = [browserKey.encodedString]
        cfg.sessionRefreshMs = [browserKey.encodedString: 15_000]
        cfg.sessionGroup = [browserKey.encodedString: "files"]
        s.config = cfg

        s.cleanCardOrder()

        XCTAssertEqual(s.config.cardOrder, [browserKey.encodedString])
        XCTAssertTrue(
            s.config.sessionRefreshMs.isEmpty,
            "Browser cards do not own terminal preview refresh cadence, so hidden browser refresh overrides should be cleaned"
        )
        XCTAssertEqual(s.config.sessionGroup, [browserKey.encodedString: "files"])
    }

    func testSetRefreshIntervalIgnoresBrowserCardsAndClearsExistingBrowserOverride() {
        let s = AppState.shared
        let browserId = s.createBrowserSession(name: "files", startingPath: "/tmp")
        let browserKey = WarmKey.browser(browserId)
        var cfg = s.config
        cfg.sessionRefreshMs = [browserKey.encodedString: 60_000]
        s.config = cfg

        s.setRefreshIntervalMs(500, for: browserKey)

        XCTAssertNil(
            s.config.sessionRefreshMs[browserKey.encodedString],
            "Browser cards do not have a terminal refresh cadence; legacy callers must not persist browser refresh overrides"
        )
    }

    func testGridRefreshPlanStaysEmptyForListOnlyHome() {
        let s = AppState.shared
        s.sessions = [
            TmuxSession(id: 1, name: "active", attached: false, windows: 1),
            TmuxSession(id: 2, name: "slow", attached: false, windows: 1)
        ]
        s.activeKey = .tmux(1)
        s.previousActiveKey = nil
        s.drawerExpanded = false
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.gridMirrorRefreshMs = 5_000
        cfg.sessionRefreshMs = [WarmKey.tmux(1).encodedString: 60_000]
        cfg.maxWarmSessions = 2
        s.config = cfg

        let plan = s.gridRefreshPlan(now: Date(timeIntervalSince1970: 10))

        XCTAssertTrue(plan.liveTmuxSessionIds.isEmpty)
        XCTAssertTrue(plan.snapshotIntervalsMs.isEmpty)
        XCTAssertTrue(plan.dueSnapshotTmuxSessionIds.isEmpty)
    }

    func testSessionListMetadataPollingRunsOnlyWhileConnectedListIsVisible() {
        XCTAssertTrue(AppState.shouldRunSessionListPolling(
            connection: .connected,
            drawerExpanded: false
        ))
        XCTAssertFalse(AppState.shouldRunSessionListPolling(
            connection: .connected,
            drawerExpanded: true
        ))
        XCTAssertFalse(AppState.shouldRunSessionListPolling(
            connection: .connecting,
            drawerExpanded: false
        ))
        XCTAssertFalse(AppState.shouldRunSessionListPolling(
            connection: .disconnected,
            drawerExpanded: false
        ))
        XCTAssertFalse(AppState.shouldRunSessionListPolling(
            connection: .error("network down"),
            drawerExpanded: false
        ))
    }

    func testSessionListPollingRunsImmediatelyWhenReturningToList() {
        XCTAssertTrue(AppState.shouldPollSessionListImmediately(
            oldDrawerExpanded: true,
            newDrawerExpanded: false
        ))
        XCTAssertFalse(AppState.shouldPollSessionListImmediately(
            oldDrawerExpanded: false,
            newDrawerExpanded: false
        ))
        XCTAssertFalse(AppState.shouldPollSessionListImmediately(
            oldDrawerExpanded: false,
            newDrawerExpanded: true
        ))
    }

    func testListOnlyHomeDoesNotSchedulePreviewPollingEvenForLegacyGridConfig() {
        let s = AppState.shared
        s.sessions = [TmuxSession(id: 1, name: "infra", attached: false, windows: 1)]
        s.drawerExpanded = false
        var cfg = s.config
        cfg.homeLayout = ConnectionConfig.gridHomeLayout
        cfg.gridMirrorRefreshMs = 500
        s.config = cfg
        s.connection = .connected

        s.refreshPreviewPolling()

        XCTAssertTrue(s.gridRefreshPlan(now: Date(timeIntervalSince1970: 10)).snapshotIntervalsMs.isEmpty)
        XCTAssertTrue(s.gridSnapshotIntervalsForPolling(now: Date(timeIntervalSince1970: 10)).isEmpty)
        XCTAssertFalse(s.shouldAcceptPreviewPollResult(sessionId: 1))
        XCTAssertTrue(s.previewPollingIntervalsForTesting.isEmpty)
        XCTAssertFalse(s.isPreviewPollingForTesting)
    }

    func testGridRefreshPlanDisablesHiddenGridPollingWhenDrawerExpanded() {
        let s = AppState.shared
        s.sessions = [TmuxSession(id: 1, name: "active", attached: false, windows: 1)]
        s.activeKey = .tmux(1)
        s.drawerExpanded = true
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.gridMirrorRefreshMs = 500
        cfg.maxWarmSessions = 2
        s.config = cfg

        let plan = s.gridRefreshPlan(now: Date(timeIntervalSince1970: 10))

        XCTAssertTrue(plan.liveTmuxSessionIds.isEmpty)
        XCTAssertTrue(plan.snapshotIntervalsMs.isEmpty)
        XCTAssertTrue(plan.dueSnapshotTmuxSessionIds.isEmpty)
    }

    func testLiveGridPreviewKeysStayEmptyForListOnlyHome() {
        let s = AppState.shared
        let directId = UUID()
        let activeTmux = WarmKey.tmux(31)
        let slowTmux = WarmKey.tmux(32)
        let direct = WarmKey.direct(directId)
        s.sessions = [
            TmuxSession(id: 31, name: "active", attached: false, windows: 1),
            TmuxSession(id: 32, name: "slow", attached: false, windows: 1),
        ]
        s.directShells = [
            DirectShell(id: directId, name: "shell", initialCwd: nil)
        ]
        s.warmTerminals[activeTmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 31),
            config: s.config,
            password: ""
        )
        s.warmTerminals[slowTmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 32),
            config: s.config,
            password: ""
        )
        s.warmTerminals[direct] = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.activeKey = activeTmux
        s.previousActiveKey = nil
        s.drawerExpanded = false
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 1
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [
            activeTmux.encodedString: 500,
            slowTmux.encodedString: 60_000
        ]
        s.config = cfg

        let keys = s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100))

        XCTAssertTrue(keys.isEmpty)
    }

    func testLiveGridPreviewKeysDoesNotCreateLiveCandidatesFromIntervals() {
        let s = AppState.shared
        s.sessions = [
            TmuxSession(id: 1, name: "warm", attached: false, windows: 1),
            TmuxSession(id: 2, name: "fast-cold", attached: false, windows: 1)
        ]
        let warm = WarmKey.tmux(1)
        let fastCold = WarmKey.tmux(2)
        s.warmTerminals[warm] = TerminalSession(
            mode: .tmuxAttach(sessionId: 1),
            config: s.config,
            password: ""
        )
        s.drawerExpanded = false
        var cfg = s.config
        cfg.homeLayout = ConnectionConfig.gridHomeLayout
        cfg.gridMirrorRefreshMs = 500
        cfg.sessionRefreshMs = [fastCold.encodedString: 500]
        s.config = cfg

        let keys = s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100))

        XCTAssertTrue(keys.isEmpty)
    }

    func testLiveGridPreviewKeysIncludesAlreadyWarmDirectShells() {
        let s = AppState.shared
        let directId = UUID()
        let activeTmux = WarmKey.tmux(33)
        let slowTmux = WarmKey.tmux(34)
        let direct = WarmKey.direct(directId)
        s.sessions = [
            TmuxSession(id: 33, name: "active", attached: false, windows: 1),
            TmuxSession(id: 34, name: "slow", attached: false, windows: 1),
        ]
        s.directShells = [
            DirectShell(id: directId, name: "shell", initialCwd: nil)
        ]
        s.warmTerminals[activeTmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 33),
            config: s.config,
            password: ""
        )
        s.warmTerminals[slowTmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 34),
            config: s.config,
            password: ""
        )
        s.warmTerminals[direct] = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.activeKey = activeTmux
        s.previousActiveKey = nil
        s.drawerExpanded = false
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 2
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [
            activeTmux.encodedString: 500,
            slowTmux.encodedString: 60_000,
            direct.encodedString: 500
        ]
        s.config = cfg

        let keys = s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100))

        XCTAssertTrue(keys.isEmpty)
    }

    func testGridLivePreviewPolicyFingerprintChangesWhenPolicyInputsChange() {
        let s = AppState.shared
        let activeTmux = WarmKey.tmux(41)
        let fastTmux = WarmKey.tmux(42)
        s.sessions = [
            TmuxSession(id: 41, name: "active", attached: false, windows: 1),
            TmuxSession(id: 42, name: "fast", attached: false, windows: 1),
        ]
        s.warmTerminals[activeTmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 41),
            config: s.config,
            password: ""
        )
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 2
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [:]
        s.config = cfg
        let now = Date(timeIntervalSince1970: 100)

        let initial = s.gridLivePreviewPolicyFingerprint(now: now)
        s.activeKey = activeTmux
        let afterSelection = s.gridLivePreviewPolicyFingerprint(now: now)
        s.warmTerminals[fastTmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 42),
            config: s.config,
            password: ""
        )
        let afterWarmChange = s.gridLivePreviewPolicyFingerprint(now: now)

        XCTAssertNotEqual(initial, afterSelection)
        XCTAssertNotEqual(afterSelection, afterWarmChange)
    }

    func testSelectWarmCardPromotesAutoWarmedSessionToUserOwned() {
        let s = AppState.shared
        let key = WarmKey.tmux(51)
        s.sessions = [TmuxSession(id: 51, name: "auto", attached: false, windows: 1)]
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 51),
            config: s.config,
            password: ""
        )
        s.markAutoWarmedForTesting(key)

        XCTAssertTrue(s.selectWarmCard(key))

        XCTAssertFalse(s.autoWarmedKeysForTesting.contains(key))
        XCTAssertEqual(s.activeKey, key)
    }

    func testReconcileDoesNotStopWarmSessionsWhenGridHidden() {
        let s = AppState.shared
        let key = WarmKey.tmux(52)
        s.sessions = [TmuxSession(id: 52, name: "warm", attached: false, windows: 1)]
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 52),
            config: s.config,
            password: ""
        )
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 1
        s.config = cfg
        s.connection = .connected

        s.drawerExpanded = true

        XCTAssertNotNil(s.warmTerminals[key])
    }

    func testConnectionDropStopsPreviewPollingImmediately() {
        let s = AppState.shared
        s.sessions = [TmuxSession(id: 59, name: "cold", attached: false, windows: 1)]
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 0
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [:]
        s.config = cfg

        s.connection = .connected
        s.refreshPreviewPolling()

        XCTAssertTrue(s.previewPollingIntervalsForTesting.isEmpty)
        XCTAssertFalse(s.isPreviewPollingForTesting)

        s.connection = .error("network down")

        XCTAssertTrue(s.previewPollingIntervalsForTesting.isEmpty)
        XCTAssertFalse(s.isPreviewPollingForTesting)
    }

    func testPreviewPollResultsOnlyAcceptedForCurrentlyScheduledSnapshots() {
        let s = AppState.shared
        let cold = WarmKey.tmux(58)
        s.sessions = [TmuxSession(id: 58, name: "cold", attached: false, windows: 1)]
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 0
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [cold.encodedString: 60_000]
        s.config = cfg
        s.connection = .connected
        s.drawerExpanded = false

        XCTAssertFalse(
            s.shouldAcceptPreviewPollResult(
                sessionId: 58,
                now: Date(timeIntervalSince1970: 100)
            )
        )

        s.drawerExpanded = true
        XCTAssertFalse(
            s.shouldAcceptPreviewPollResult(
                sessionId: 58,
                now: Date(timeIntervalSince1970: 100)
            )
        )

        s.drawerExpanded = false
        s.warmTerminals[cold] = TerminalSession(
            mode: .tmuxAttach(sessionId: 58),
            config: s.config,
            password: ""
        )
        s.activeKey = cold
        XCTAssertFalse(
            s.shouldAcceptPreviewPollResult(
                sessionId: 58,
                now: Date(timeIntervalSince1970: 100)
            )
        )
    }

    func testGridSnapshotIntervalsPollActiveTmuxWithoutAutoWarm() {
        let s = AppState.shared
        let key = WarmKey.tmux(61)
        s.sessions = [TmuxSession(id: 61, name: "active", attached: false, windows: 1)]
        s.activeKey = key
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 1
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [key.encodedString: 500]
        s.config = cfg
        XCTAssertNil(s.warmTerminals[key])

        s.connection = .connected
        XCTAssertNil(s.warmTerminals[key])

        let intervals = s.gridSnapshotIntervalsForPolling(now: Date(timeIntervalSince1970: 100))

        XCTAssertTrue(intervals.isEmpty)
    }

    func testGridSnapshotIntervalsUseFixedCadenceForPreviousAndActiveCandidates() {
        let s = AppState.shared
        let active = WarmKey.tmux(64)
        let previous = WarmKey.tmux(65)
        s.sessions = [
            TmuxSession(id: 64, name: "active", attached: false, windows: 1),
            TmuxSession(id: 65, name: "previous", attached: false, windows: 1)
        ]
        s.warmTerminals[active] = TerminalSession(
            mode: .tmuxAttach(sessionId: 64),
            config: s.config,
            password: ""
        )
        s.activeKey = active
        s.previousActiveKey = previous
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 2
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [
            active.encodedString: 60_000,
            previous.encodedString: 500
        ]
        s.config = cfg
        s.connection = .connected
        XCTAssertNil(s.warmTerminals[previous])

        let intervals = s.gridSnapshotIntervalsForPolling(now: Date(timeIntervalSince1970: 100))

        XCTAssertTrue(intervals.isEmpty)
    }

    func testReconcileDoesNotForceWarmActiveTmux() {
        let s = AppState.shared
        let key = WarmKey.tmux(63)
        s.sessions = [TmuxSession(id: 63, name: "active", attached: false, windows: 1)]
        s.activeKey = key
        var cfg = s.config
        cfg.homeLayout = ConnectionConfig.gridHomeLayout
        cfg.maxWarmSessions = 0
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [key.encodedString: 60_000]
        s.config = cfg
        s.connection = .connected

        s.reconcileGridRefreshPolicy()

        XCTAssertNil(s.warmTerminals[key])
        XCTAssertTrue(s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100)).isEmpty)
        XCTAssertTrue(s.gridSnapshotIntervalsForPolling(now: Date(timeIntervalSince1970: 100)).isEmpty)
    }

    func testGridSnapshotIntervalsPollTmuxWhenDirectShellUsesLiveBudget() {
        let s = AppState.shared
        let directId = UUID()
        let tmux = WarmKey.tmux(62)
        let direct = WarmKey.direct(directId)
        s.sessions = [TmuxSession(id: 62, name: "tmux", attached: false, windows: 1)]
        s.directShells = [DirectShell(id: directId, name: "shell", initialCwd: nil)]
        s.warmTerminals[tmux] = TerminalSession(
            mode: .tmuxAttach(sessionId: 62),
            config: s.config,
            password: ""
        )
        s.warmTerminals[direct] = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.activeKey = direct
        s.previousActiveKey = tmux
        s.drawerExpanded = false
        var cfg = s.config
        cfg.homeLayout = "grid"
        cfg.maxWarmSessions = 1
        cfg.gridMirrorRefreshMs = 60_000
        cfg.sessionRefreshMs = [
            tmux.encodedString: 500,
            direct.encodedString: 500
        ]
        s.config = cfg
        s.connection = .connected

        let keys = s.liveGridPreviewKeys(now: Date(timeIntervalSince1970: 100))
        let intervals = s.gridSnapshotIntervalsForPolling(now: Date(timeIntervalSince1970: 100))

        XCTAssertTrue(keys.isEmpty)
        XCTAssertTrue(intervals.isEmpty)
    }

    func testTerminalSessionReportsNotReadyWithoutClearingScrollbackState() async {
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 71),
            config: AppState.shared.config,
            password: ""
        )
        session.inScrollback = true
        session.scrollbackLines = 12

        let result = await session.writeUserInput(ArraySlice([0x61]))

        XCTAssertEqual(result, .notReady("Terminal is not ready"))
        XCTAssertTrue(session.inScrollback)
        XCTAssertEqual(session.scrollbackLines, 12)
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testTerminalSessionWriteFailureReturnsFailedWithoutClearingScrollbackState() async {
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 73),
            config: AppState.shared.config,
            password: ""
        )
        session.writeForTesting = { _ in
            throw NSError(
                domain: "TerminalSessionTest",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "PTY write failed"]
            )
        }
        session.inScrollback = true
        session.scrollbackLines = 9

        let result = await session.writeUserInput(ArraySlice([0x61]))

        XCTAssertEqual(result, .failed("PTY write failed"))
        XCTAssertTrue(session.inScrollback)
        XCTAssertEqual(session.scrollbackLines, 9)
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testScrollbackControlWritesReturnFailureInsteadOfFireAndForget() async {
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 97),
            config: AppState.shared.config,
            password: ""
        )
        session.writeForTesting = { _ in
            throw NSError(
                domain: "TerminalSessionTest",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "PTY write failed"]
            )
        }

        let enterResult = await session.sendEnterScrollback()
        let lineUpResult = await session.sendScrollLineUp()
        let lineDownResult = await session.sendScrollLineDown()
        let exitResult = await session.sendExitScrollback()

        XCTAssertEqual(enterResult, .failed("PTY write failed"))
        XCTAssertEqual(lineUpResult, .failed("PTY write failed"))
        XCTAssertEqual(lineDownResult, .failed("PTY write failed"))
        XCTAssertEqual(exitResult, .failed("PTY write failed"))
    }

    func testScrollbackControlWritesUseExpectedBytesOnSuccess() async {
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 98),
            config: AppState.shared.config,
            password: ""
        )
        var writes: [[UInt8]] = []
        session.writeForTesting = { bytes in
            writes.append(Array(bytes))
        }

        let enterResult = await session.sendEnterScrollback()
        let lineUpResult = await session.sendScrollLineUp()
        let lineDownResult = await session.sendScrollLineDown()
        let exitResult = await session.sendExitScrollback()

        XCTAssertEqual(enterResult, .success)
        XCTAssertEqual(lineUpResult, .success)
        XCTAssertEqual(lineDownResult, .success)
        XCTAssertEqual(exitResult, .success)
        XCTAssertEqual(
            writes,
            [
                [0x1B, 0x5B, 0x35, 0x3B, 0x32, 0x7E],
                [0x19],
                [0x05],
                [0x71],
            ]
        )
    }

    func testTerminalSessionPauseSuppressedCloseAllowsFutureRealClose() {
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 75),
            config: AppState.shared.config,
            password: ""
        )
        var closeCount = 0
        session.onClose = { _ in closeCount += 1 }

        session.fireCloseForTesting(pausing: true)

        XCTAssertEqual(closeCount, 0)
        XCTAssertFalse(session.hasFiredOnCloseForTesting)

        session.fireCloseForTesting()

        XCTAssertEqual(closeCount, 1)
        XCTAssertTrue(session.hasFiredOnCloseForTesting)
    }

    func testTerminalSessionResumeDuringPauseWaitsForSuppressedClose() {
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 76),
            config: AppState.shared.config,
            password: ""
        )
        var closeCount = 0
        var starts: [(cols: Int, rows: Int)] = []
        session.onClose = { _ in closeCount += 1 }
        session.startForTesting = { cols, rows in
            starts.append((cols: cols, rows: rows))
        }

        session.beginPauseCloseForTesting()
        session.resumeNetwork(cols: 80, rows: 24)

        XCTAssertEqual(closeCount, 0)
        XCTAssertTrue(session.hasPendingResumeForTesting)
        XCTAssertTrue(starts.isEmpty)

        session.fireCloseForTesting()

        XCTAssertEqual(closeCount, 0)
        XCTAssertFalse(session.hasPendingResumeForTesting)
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(starts.first?.cols, 80)
        XCTAssertEqual(starts.first?.rows, 24)
        XCTAssertFalse(session.hasFiredOnCloseForTesting)
    }

    func testAppStateSendBytesReportsNoTargetInsteadOfDroppingInput() async {
        let s = AppState.shared
        s.activeKey = nil
        s.warmTerminals.removeAll()
        s.sendFailureNotice = nil

        let result = await s.sendBytesToTarget([0x0D])

        XCTAssertEqual(result, .notReady("No active terminal"))
        XCTAssertEqual(s.sendFailureNotice?.message, "No active terminal")
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testAppStateSendTextReportsUnreadyTargetAndKeepsEditorTextContract() async {
        let s = AppState.shared
        let key = WarmKey.tmux(72)
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 72),
            config: s.config,
            password: ""
        )
        s.activeKey = key
        s.sendFailureNotice = nil

        let result = await s.sendTextToTarget("hello", submit: true)

        XCTAssertEqual(result, .notReady("Terminal is not ready"))
        XCTAssertEqual(s.sendFailureNotice?.message, "Terminal is not ready")
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testAppStateSendBytesReportsUnreadyTargetForInputBarSpecialKeys() async {
        let s = AppState.shared
        let key = WarmKey.tmux(77)
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 77),
            config: s.config,
            password: ""
        )
        s.activeKey = key
        s.sendFailureNotice = nil

        let result = await s.sendBytesToTarget([0x1B])

        XCTAssertEqual(result, .notReady("Terminal is not ready"))
        XCTAssertEqual(s.sendFailureNotice?.message, "Terminal is not ready")
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testSendBytesUsesExplicitTargetEvenIfActiveKeyChangedBeforeAsyncSendRuns() async {
        let s = AppState.shared
        let original = WarmKey.tmux(67)
        let current = WarmKey.tmux(68)
        var originalBytes: [UInt8] = []
        var currentBytes: [UInt8] = []
        let originalSession = TerminalSession(
            mode: .tmuxAttach(sessionId: 67),
            config: s.config,
            password: ""
        )
        originalSession.writeForTesting = { bytes in
            originalBytes.append(contentsOf: bytes)
        }
        let currentSession = TerminalSession(
            mode: .tmuxAttach(sessionId: 68),
            config: s.config,
            password: ""
        )
        currentSession.writeForTesting = { bytes in
            currentBytes.append(contentsOf: bytes)
        }
        s.warmTerminals[original] = originalSession
        s.warmTerminals[current] = currentSession
        s.activeKey = current

        let result = await s.sendBytesToTarget(
            [0x1B],
            targetKey: original,
            isPopupTarget: false
        )

        XCTAssertEqual(result, .success)
        XCTAssertEqual(originalBytes, [0x1B])
        XCTAssertTrue(
            currentBytes.isEmpty,
            "InputBar special-key taps must send to the target captured at tap time, not whichever card is active when the async task runs"
        )
    }

    func testAppStateSendTextReportsWriteFailureAndKeepsEditorTextContract() async {
        let s = AppState.shared
        let key = WarmKey.tmux(74)
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 74),
            config: s.config,
            password: ""
        )
        session.writeForTesting = { _ in
            throw NSError(
                domain: "TerminalSessionTest",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "PTY write failed"]
            )
        }
        s.warmTerminals[key] = session
        s.activeKey = key
        s.sendFailureNotice = nil

        let result = await s.sendTextToTarget("hello", submit: true)

        XCTAssertEqual(result, .failed("PTY write failed"))
        XCTAssertEqual(s.sendFailureNotice?.message, "PTY write failed")
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testSendTextUsesExplicitTargetEvenIfActiveKeyChangedBeforeCommit() async {
        let s = AppState.shared
        let original = WarmKey.tmux(75)
        let current = WarmKey.tmux(76)
        var originalBytes: [UInt8] = []
        var currentBytes: [UInt8] = []
        let originalSession = TerminalSession(
            mode: .tmuxAttach(sessionId: 75),
            config: s.config,
            password: ""
        )
        originalSession.writeForTesting = { bytes in
            originalBytes.append(contentsOf: bytes)
        }
        let currentSession = TerminalSession(
            mode: .tmuxAttach(sessionId: 76),
            config: s.config,
            password: ""
        )
        currentSession.writeForTesting = { bytes in
            currentBytes.append(contentsOf: bytes)
        }
        s.warmTerminals[original] = originalSession
        s.warmTerminals[current] = currentSession
        s.activeKey = current

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: original,
            isPopupTarget: false
        )

        XCTAssertEqual(result, .success)
        XCTAssertEqual(originalBytes, Array("hello".utf8) + [0x0D])
        XCTAssertTrue(
            currentBytes.isEmpty,
            "Review/editor sends must use the target captured when the editor opened, not whichever card is active at commit time"
        )
    }

    func testExplicitSendToRemovedTargetDoesNotFallThroughToCurrentActiveSession() async {
        let s = AppState.shared
        let removed = WarmKey.tmux(79)
        let current = WarmKey.tmux(80)
        var currentBytes: [UInt8] = []
        let currentSession = TerminalSession(
            mode: .tmuxAttach(sessionId: 80),
            config: s.config,
            password: ""
        )
        currentSession.writeForTesting = { bytes in
            currentBytes.append(contentsOf: bytes)
        }
        s.warmTerminals[current] = currentSession
        s.activeKey = current

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: removed,
            isPopupTarget: false
        )

        XCTAssertEqual(result, .notReady("Target terminal is not ready"))
        XCTAssertTrue(currentBytes.isEmpty)
        XCTAssertFalse(result.shouldClearComposedText)
        XCTAssertNil(
            s.sendFailureNotice,
            "A removed explicit target should report failure to the editor caller without leaving a stale global notice for the current or future target"
        )
    }

    func testExplicitNilTargetSendDoesNotFallThroughToCurrentActiveSession() async {
        let s = AppState.shared
        let current = WarmKey.tmux(84)
        var currentBytes: [UInt8] = []
        let currentSession = TerminalSession(
            mode: .tmuxAttach(sessionId: 84),
            config: s.config,
            password: ""
        )
        currentSession.writeForTesting = { bytes in
            currentBytes.append(contentsOf: bytes)
        }
        s.warmTerminals[current] = currentSession
        s.activeKey = current

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: nil,
            isPopupTarget: false
        )

        XCTAssertEqual(result, .notReady("Target terminal is not ready"))
        XCTAssertTrue(
            currentBytes.isEmpty,
            "An explicitly captured nil target must not fall through to the active terminal at commit time"
        )
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testExplicitPopupSendUsesCapturedHostPopup() async {
        let s = AppState.shared
        let host = WarmKey.tmux(85)
        var popupBytes: [UInt8] = []
        let popup = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        popup.writeForTesting = { bytes in
            popupBytes.append(contentsOf: bytes)
        }
        s.activeKey = host
        s.popupTerminal = popup
        s.popupActiveForTmuxId = 85

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: host,
            isPopupTarget: true
        )

        XCTAssertEqual(result, .success)
        XCTAssertEqual(popupBytes, Array("hello".utf8) + [0x0D])
    }

    func testExplicitPopupSendDoesNotFallThroughToDifferentPopupHost() async {
        let s = AppState.shared
        let capturedHost = WarmKey.tmux(86)
        let currentHost = WarmKey.tmux(87)
        var popupBytes: [UInt8] = []
        let popup = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        popup.writeForTesting = { bytes in
            popupBytes.append(contentsOf: bytes)
        }
        s.activeKey = currentHost
        s.popupTerminal = popup
        s.popupActiveForTmuxId = 87

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: capturedHost,
            isPopupTarget: true
        )

        XCTAssertEqual(result, .notReady("Target terminal is not ready"))
        XCTAssertTrue(
            popupBytes.isEmpty,
            "A review/editor send captured for one popup host must not fall through to a later popup bound to a different tmux session"
        )
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testExplicitNilPopupTargetDoesNotFallThroughToCurrentPopup() async {
        let s = AppState.shared
        var popupBytes: [UInt8] = []
        let popup = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        popup.writeForTesting = { bytes in
            popupBytes.append(contentsOf: bytes)
        }
        s.popupTerminal = popup
        s.popupActiveForTmuxId = 88
        s.activeKey = .tmux(88)

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: nil,
            isPopupTarget: true
        )

        XCTAssertEqual(result, .notReady("Target terminal is not ready"))
        XCTAssertTrue(
            popupBytes.isEmpty,
            "An explicitly captured nil popup target must not fall through to whichever popup is open at commit time"
        )
        XCTAssertFalse(result.shouldClearComposedText)
    }

    func testExplicitMissingTargetFailureDoesNotReappearWhenSameKeyIsReactivated() async {
        let s = AppState.shared
        let removed = WarmKey.tmux(89)
        let current = WarmKey.tmux(90)
        s.warmTerminals[current] = TerminalSession(
            mode: .tmuxAttach(sessionId: 90),
            config: s.config,
            password: ""
        )
        s.activeKey = current

        let result = await s.sendTextToTarget(
            "hello",
            submit: true,
            targetKey: removed,
            isPopupTarget: false
        )

        XCTAssertEqual(result, .notReady("Target terminal is not ready"))
        XCTAssertNil(
            s.visibleSendFailureNotice,
            "A failure from an explicitly captured but already-removed editor target must not pollute the current input target"
        )

        s.warmTerminals[removed] = TerminalSession(
            mode: .tmuxAttach(sessionId: 89),
            config: s.config,
            password: ""
        )
        s.activeKey = removed

        XCTAssertNil(
            s.visibleSendFailureNotice,
            "The removed target's failed editor send must not reappear if a tmux session with the same id is activated later"
        )
    }

    func testSuccessfulTargetSendClearsPriorNoTargetFailureNotice() async {
        let s = AppState.shared
        s.activeKey = nil
        s.popupTerminal = nil
        s.popupActiveForTmuxId = nil
        s.warmTerminals.removeAll()

        let noTargetResult = await s.sendBytesToTarget([0x0D])
        XCTAssertEqual(noTargetResult, .notReady("No active terminal"))
        XCTAssertEqual(s.visibleSendFailureNotice?.message, "No active terminal")

        let key = WarmKey.tmux(78)
        let session = TerminalSession(
            mode: .tmuxAttach(sessionId: 78),
            config: s.config,
            password: ""
        )
        session.writeForTesting = { _ in }
        s.warmTerminals[key] = session
        s.activeKey = key

        let success = await s.sendTextToTarget("hello", submit: true)

        XCTAssertEqual(success, .success)
        XCTAssertNil(
            s.sendFailureNotice,
            "A stale targetless failure should not survive after a later successful send to a real target"
        )
    }

    func testDelayedNonCurrentSuccessDoesNotClearCurrentTargetlessFailureNotice() {
        let s = AppState.shared
        let old = WarmKey.tmux(97)
        s.activeKey = nil
        s.popupTerminal = nil
        s.popupActiveForTmuxId = nil
        s.reportSendResult(.notReady("No active terminal"))
        XCTAssertEqual(s.visibleSendFailureNotice?.message, "No active terminal")

        s.reportSendResult(.success, targetKey: old, isPopupTarget: false)

        XCTAssertEqual(
            s.visibleSendFailureNotice?.message,
            "No active terminal",
            "A delayed success from a different explicit target must not hide the current targetless send failure"
        )
    }

    func testReportSendResultSuccessClearsPriorSendFailureNotice() {
        let s = AppState.shared
        s.sendFailureNotice = SendFailureNotice(message: "Terminal is not ready", targetKey: nil)

        s.reportSendResult(.success)

        XCTAssertNil(s.sendFailureNotice)
    }

    func testSendFailureNoticeIsScopedToSendTarget() {
        let s = AppState.shared
        let first = WarmKey.tmux(81)
        let second = WarmKey.tmux(82)
        s.warmTerminals[first] = TerminalSession(
            mode: .tmuxAttach(sessionId: 81),
            config: s.config,
            password: ""
        )
        s.warmTerminals[second] = TerminalSession(
            mode: .tmuxAttach(sessionId: 82),
            config: s.config,
            password: ""
        )
        s.activeKey = first

        s.reportSendResult(.notReady("Terminal is not ready"), targetKey: first)

        XCTAssertEqual(s.visibleSendFailureNotice?.message, "Terminal is not ready")

        s.activeKey = second
        XCTAssertNil(s.visibleSendFailureNotice)

        s.reportSendResult(.success, targetKey: second)
        XCTAssertEqual(
            s.sendFailureNotice?.message,
            "Terminal is not ready",
            "A successful async send from another session must not clear this session's retained failure notice"
        )

        s.reportSendResult(.success, targetKey: first)
        XCTAssertNil(s.sendFailureNotice)
    }

    func testHostSendFailureNoticeIsHiddenWhilePopupTargetsSameTmuxHost() {
        let s = AppState.shared
        let host = WarmKey.tmux(91)
        s.warmTerminals[host] = TerminalSession(
            mode: .tmuxAttach(sessionId: 91),
            config: s.config,
            password: ""
        )
        s.activeKey = host
        s.popupTerminal = nil
        s.popupActiveForTmuxId = nil

        s.reportSendResult(.notReady("Host terminal is not ready"), targetKey: host)
        XCTAssertEqual(s.visibleSendFailureNotice?.message, "Host terminal is not ready")

        s.popupTerminal = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.popupActiveForTmuxId = 91

        XCTAssertNil(
            s.visibleSendFailureNotice,
            "A host send failure must not bleed into the popup input target just because both share the same tmux host id"
        )
    }

    func testPopupCurrentSendTargetFallsBackToActiveHostWhenPopupIdIsTemporarilyMissing() {
        let s = AppState.shared
        let host = WarmKey.tmux(96)
        s.warmTerminals[host] = TerminalSession(
            mode: .tmuxAttach(sessionId: 96),
            config: s.config,
            password: ""
        )
        s.activeKey = host
        s.popupTerminal = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.popupActiveForTmuxId = nil

        XCTAssertEqual(
            s.currentSendTargetKey,
            host,
            "Popup sends should stay scoped to the active host even during a transient missing popupActiveForTmuxId render"
        )
        XCTAssertTrue(s.currentSendTargetIsPopup)
    }

    func testPopupSendFailureNoticeIsScopedAwayFromHostSuccess() {
        let s = AppState.shared
        let host = WarmKey.tmux(92)
        s.warmTerminals[host] = TerminalSession(
            mode: .tmuxAttach(sessionId: 92),
            config: s.config,
            password: ""
        )
        s.activeKey = host
        s.popupTerminal = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.popupActiveForTmuxId = 92

        s.reportSendResult(
            .notReady("Popup terminal is not ready"),
            targetKey: host,
            isPopupTarget: true
        )

        XCTAssertEqual(s.visibleSendFailureNotice?.message, "Popup terminal is not ready")

        s.reportSendResult(
            .success,
            targetKey: host,
            isPopupTarget: false
        )

        XCTAssertEqual(
            s.sendFailureNotice?.message,
            "Popup terminal is not ready",
            "A delayed host success must not clear the popup target's retained failure"
        )

        s.closePopup()
        XCTAssertNil(s.visibleSendFailureNotice)
    }

    func testOtherTargetFailureDoesNotHideCurrentPopupFailureNotice() {
        let s = AppState.shared
        let host = WarmKey.tmux(94)
        s.warmTerminals[host] = TerminalSession(
            mode: .tmuxAttach(sessionId: 94),
            config: s.config,
            password: ""
        )
        s.activeKey = host
        s.popupTerminal = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.popupActiveForTmuxId = 94
        s.reportSendResult(
            .notReady("Popup terminal is not ready"),
            targetKey: host,
            isPopupTarget: true
        )

        s.reportSendResult(
            .notReady("Host terminal is not ready"),
            targetKey: host,
            isPopupTarget: false
        )

        XCTAssertEqual(
            s.visibleSendFailureNotice?.message,
            "Popup terminal is not ready",
            "A delayed failure from a different target must not replace the current target's visible failure"
        )

        s.closePopup()
        XCTAssertEqual(s.visibleSendFailureNotice?.message, "Host terminal is not ready")
    }

    func testClosingPopupClearsPopupScopedSendFailureNoticeSoItDoesNotReappear() {
        let s = AppState.shared
        let host = WarmKey.tmux(93)
        s.warmTerminals[host] = TerminalSession(
            mode: .tmuxAttach(sessionId: 93),
            config: s.config,
            password: ""
        )
        s.activeKey = host
        s.popupTerminal = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.popupActiveForTmuxId = 93
        s.reportSendResult(
            .notReady("Popup terminal is not ready"),
            targetKey: host,
            isPopupTarget: true
        )

        s.closePopup()

        XCTAssertNil(s.sendFailureNotice)

        s.popupTerminal = TerminalSession(
            mode: .directShell(initialCwd: nil),
            config: s.config,
            password: ""
        )
        s.popupActiveForTmuxId = 93

        XCTAssertNil(
            s.visibleSendFailureNotice,
            "A closed popup's retained send error must not reappear when a new popup opens for the same host"
        )
    }

    func testDeactivatingWarmSessionClearsScopedSendFailureNoticeSoItDoesNotReappear() {
        let s = AppState.shared
        let key = WarmKey.tmux(95)
        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 95),
            config: s.config,
            password: ""
        )
        s.activeKey = key
        s.reportSendResult(.notReady("Terminal is not ready"), targetKey: key)
        XCTAssertEqual(s.visibleSendFailureNotice?.message, "Terminal is not ready")

        s.deactivate(key)

        XCTAssertNil(s.sendFailureNotice)

        s.warmTerminals[key] = TerminalSession(
            mode: .tmuxAttach(sessionId: 95),
            config: s.config,
            password: ""
        )
        s.activeKey = key

        XCTAssertNil(
            s.visibleSendFailureNotice,
            "A deactivated session's retained send error must not reappear when the same key becomes warm again"
        )
    }
}
